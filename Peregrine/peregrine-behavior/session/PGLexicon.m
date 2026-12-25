#import "PGLexicon.h"
#import <os/lock.h>

static NSString *const PGLexiconExpectedSchemaVersion = @"peregrine-lexicon/v2";
static NSString *const PGLexiconResourceFileName = @"exploration-lexicon.json";

static BOOL PGStringIsASCIIOnly(NSString *text)
{
    NSUInteger len = text.length;
    for(NSUInteger i = 0; i < len; i++)
    {
        if([text characterAtIndex:i] >= 0x80) return NO;
    }
    return YES;
}

static NSArray<NSString *> *PGLexiconDeduplicatedStrings(id raw, BOOL preserveCase)
{
    if(![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for(id item in (NSArray *)raw)
    {
        if(![item isKindOfClass:[NSString class]]) continue;
        NSString *trimmed = [(NSString *)item stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trimmed.length == 0) continue;
        NSString *key = preserveCase ? trimmed : trimmed.lowercaseString;
        if([seen containsObject:key]) continue;
        [seen addObject:key];
        [out addObject:preserveCase ? trimmed : trimmed.lowercaseString];
    }
    return [out copy];
}

static NSArray<NSString *> *PGLexiconRawStrings(id raw)
{
    if(![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for(id item in (NSArray *)raw)
    {
        if([item isKindOfClass:[NSString class]] && [(NSString *)item length] > 0)
        {
            [out addObject:(NSString *)item];
        }
    }
    return [out copy];
}

static NSDictionary *PGLexiconParseJSONFile(NSString *path)
{
    if(path.length == 0) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if(data.length == 0) return nil;
    // UTF-8 BOM tolerance (0xEF 0xBB 0xBF)
    if(data.length >= 3)
    {
        const uint8_t *bytes = (const uint8_t *)data.bytes;
        if(bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF)
        {
            data = [data subdataWithRange:NSMakeRange(3, data.length - 3)];
        }
    }
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [json isKindOfClass:[NSDictionary class]] ? (NSDictionary *)json : nil;
}

static NSDictionary *PGLexiconMergeDictionaries(NSDictionary *base, NSDictionary *overrideDict)
{
    NSMutableDictionary *merged = [base mutableCopy] ?: [NSMutableDictionary dictionary];
    for(id key in overrideDict)
    {
        id ov = overrideDict[key];
        id bv = merged[key];
        if([ov isKindOfClass:[NSDictionary class]] && [bv isKindOfClass:[NSDictionary class]])
        {
            merged[key] = PGLexiconMergeDictionaries((NSDictionary *)bv, (NSDictionary *)ov);
        }
        else if([ov isKindOfClass:[NSArray class]] && [bv isKindOfClass:[NSArray class]])
        {
            NSMutableArray *combined = [(NSArray *)bv mutableCopy];
            [combined addObjectsFromArray:(NSArray *)ov];
            merged[key] = [combined copy];
        }
        else
        {
            merged[key] = ov;
        }
    }
    return [merged copy];
}

static NSString *PGLexiconWalkAncestorsForRepoConfig(NSString *startDir)
{
    if(startDir.length == 0) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *cursor = startDir;
    for(NSInteger depth = 0; depth < 12; depth++)
    {
        NSArray<NSString *> *candidates = @[
            [cursor stringByAppendingPathComponent:@"Peregrine/peregrine-behavior/config/exploration-lexicon.json"],
            [cursor stringByAppendingPathComponent:@"peregrine-behavior/config/exploration-lexicon.json"],
            [cursor stringByAppendingPathComponent:@"config/exploration-lexicon.json"],
        ];
        for(NSString *cand in candidates)
        {
            if([fm fileExistsAtPath:cand]) return cand;
        }
        NSString *parent = [cursor stringByDeletingLastPathComponent];
        if(parent.length == 0 || [parent isEqualToString:cursor]) break;
        cursor = parent;
    }
    return nil;
}

static NSString *PGLexiconFindBaseResourcePath(void)
{
    NSFileManager *fm = NSFileManager.defaultManager;
    NSBundle *code = [NSBundle bundleForClass:[PGLexicon class]];
    NSArray<NSString *> *bundlePaths = @[
        [code pathForResource:@"PGBehaviorConfig" ofType:@"bundle"] ?: @"",
        [code.bundlePath stringByAppendingPathComponent:@"PGBehaviorConfig.bundle"],
        [[code.bundlePath stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"PGBehaviorConfig.bundle"],
        [NSBundle.mainBundle pathForResource:@"PGBehaviorConfig" ofType:@"bundle"] ?: @"",
    ];
    for(NSString *bp in bundlePaths)
    {
        if(bp.length == 0) continue;
        NSBundle *b = [NSBundle bundleWithPath:bp];
        if(b == nil) continue;
        NSString *direct = [b.bundlePath stringByAppendingPathComponent:PGLexiconResourceFileName];
        if([fm fileExistsAtPath:direct]) return direct;
        NSString *res = [b.resourcePath stringByAppendingPathComponent:PGLexiconResourceFileName];
        if([fm fileExistsAtPath:res]) return res;
    }
    NSString *directInCode = [code pathForResource:@"exploration-lexicon" ofType:@"json"];
    if(directInCode.length > 0 && [fm fileExistsAtPath:directInCode]) return directInCode;

    // Host/source fallback: relative to __FILE__ or repo ancestor from cwd
    NSString *sourceFile = [NSString stringWithUTF8String:__FILE__];
    NSString *fromFile = PGLexiconWalkAncestorsForRepoConfig([sourceFile stringByDeletingLastPathComponent]);
    if(fromFile.length > 0) return fromFile;
    return PGLexiconWalkAncestorsForRepoConfig(fm.currentDirectoryPath);
}

static NSString *PGLexiconFindOverrideResourcePath(void)
{
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    NSString *override = env[@"PEREGRINE_CONFIG"] ?: env[@"TEST_RUNNER_PEREGRINE_CONFIG"];
    if(override.length == 0) return nil;
    NSFileManager *fm = NSFileManager.defaultManager;
    if([override hasSuffix:@".json"] && [fm fileExistsAtPath:override]) return override;
    NSString *direct = [override stringByAppendingPathComponent:PGLexiconResourceFileName];
    return [fm fileExistsAtPath:direct] ? direct : nil;
}

@implementation PGLexiconMatcher

+ (instancetype)matcherWithTerms:(NSArray<NSString *> *)terms
{
    PGLexiconMatcher *matcher = [[PGLexiconMatcher alloc] init];
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    NSMutableArray<NSString *> *ascii = [NSMutableArray array];
    NSMutableArray<NSString *> *nonAscii = [NSMutableArray array];
    NSMutableSet<NSString *> *exact = [NSMutableSet set];
    for(NSString *raw in terms ?: @[])
    {
        NSString *lower = [[raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
        if(lower.length == 0 || [exact containsObject:lower]) continue;
        [exact addObject:lower];
        [all addObject:lower];
        if(PGStringIsASCIIOnly(lower)) [ascii addObject:lower];
        else [nonAscii addObject:lower];
    }
    matcher->_terms = [all copy];
    matcher->_asciiTerms = [ascii copy];
    matcher->_nonAsciiTerms = [nonAscii copy];
    matcher->_exactLowerSet = [exact copy];
    return matcher;
}

static BOOL PGLexiconIsLetter(unichar c)
{
    if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return YES;
    if(c <= 0x7F) return NO;
    static NSCharacterSet *letters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        letters = [NSCharacterSet letterCharacterSet];
    });
    return [letters characterIsMember:c];
}

// Scripts written without spaces between words. A Latin keyword ("vip", "buy") right next to such a
// character is still its own word: "新朋友VIP专属特惠" must match "vip".
static BOOL PGLexiconIsUnspacedScript(unichar c)
{
    return (c >= 0x3040 && c <= 0x30FF) ||   // Hiragana / Katakana
           (c >= 0x3400 && c <= 0x4DBF) ||   // CJK extension A
           (c >= 0x4E00 && c <= 0x9FFF) ||   // CJK unified ideographs
           (c >= 0xF900 && c <= 0xFAFF) ||   // CJK compatibility ideographs
           (c >= 0xAC00 && c <= 0xD7AF) ||   // Hangul syllables
           (c >= 0x0E00 && c <= 0x0E7F);     // Thai
}

static BOOL PGLexiconIsWordLetterNextToLatinKeyword(unichar c)
{
    return PGLexiconIsLetter(c) && !PGLexiconIsUnspacedScript(c);
}

static BOOL PGLexiconStringHasKeyword(NSString *haystack, NSString *needle, NSStringCompareOptions options)
{
    if(haystack.length == 0 || needle.length == 0 || needle.length > haystack.length) return NO;
    unichar first = [needle characterAtIndex:0];
    NSRange search = NSMakeRange(0, haystack.length);
    while(search.length > 0)
    {
        NSRange range = [haystack rangeOfString:needle options:options range:search];
        if(range.location == NSNotFound) return NO;
        if(first > 0x7F) return YES;
        BOOL insideWord = (range.location > 0 && PGLexiconIsWordLetterNextToLatinKeyword([haystack characterAtIndex:range.location - 1]));
        NSUInteger end = NSMaxRange(range);
        if(!insideWord && end < haystack.length && PGLexiconIsWordLetterNextToLatinKeyword([haystack characterAtIndex:end]))
        {
            insideWord = YES;
        }
        if(!insideWord) return YES;
        if(end >= haystack.length) return NO;
        search = NSMakeRange(end, haystack.length - end);
    }
    return NO;
}

- (BOOL)containsSubstringIn:(NSString *)text
{
    if(text.length == 0 || _terms.count == 0) return NO;
    NSString *lower = text.lowercaseString;
    for(NSString *term in _asciiTerms)
    {
        if([lower rangeOfString:term options:NSLiteralSearch].location != NSNotFound) return YES;
    }
    if(_nonAsciiTerms.count == 0 || PGStringIsASCIIOnly(lower)) return NO;
    for(NSString *term in _nonAsciiTerms)
    {
        if([lower rangeOfString:term options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

- (BOOL)containsKeywordIn:(NSString *)text
{
    if(text.length == 0 || _terms.count == 0) return NO;
    NSString *lower = text.lowercaseString;
    for(NSString *term in _asciiTerms)
    {
        if(PGLexiconStringHasKeyword(lower, term, NSLiteralSearch)) return YES;
    }
    if(_nonAsciiTerms.count == 0 || PGStringIsASCIIOnly(lower)) return NO;
    for(NSString *term in _nonAsciiTerms)
    {
        if(PGLexiconStringHasKeyword(text, term, NSCaseInsensitiveSearch)) return YES;
    }
    return NO;
}

- (BOOL)matchesExact:(NSString *)text
{
    if(text.length == 0 || _exactLowerSet.count == 0) return NO;
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    return trimmed.length > 0 && [_exactLowerSet containsObject:trimmed];
}

@end

@implementation PGLexicon
{
    NSDictionary<NSString *, NSArray<NSString *> *> *_platform;
    NSDictionary<NSString *, NSSet<NSString *> *> *_platformSets;
    NSDictionary<NSString *, NSArray<NSString *> *> *_safetyLists;
    NSDictionary<NSString *, NSString *> *_safetyPatterns;
    NSDictionary<NSString *, PGLexiconMatcher *> *_safetyMatchers;
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *_gates;
    NSMutableDictionary<NSString *, PGLexiconMatcher *> *_gateMatchers;
    NSDictionary<NSString *, NSArray<NSString *> *> *_localeAggregated;
    NSDictionary<NSString *, PGLexiconMatcher *> *_localeMatchers;
    NSMutableDictionary<NSString *, NSRegularExpression *> *_regexCache;
    NSMutableOrderedSet<NSString *> *_regexCacheOrder;
    NSLock *_cacheLock;
}

static const NSUInteger PGLexiconMaxRegexCacheEntries = 256;

static PGLexicon *PGLexiconSharedOverride = nil;
static PGLexicon *PGLexiconSharedDefault = nil;
static dispatch_once_t PGLexiconSharedOnce;
static os_unfair_lock PGLexiconOverrideLock = OS_UNFAIR_LOCK_INIT;

+ (instancetype)sharedLexicon
{
    os_unfair_lock_lock(&PGLexiconOverrideLock);
    PGLexicon *override = PGLexiconSharedOverride;
    os_unfair_lock_unlock(&PGLexiconOverrideLock);
    if(override != nil) return override;
    dispatch_once(&PGLexiconSharedOnce, ^{
        NSString *base = PGLexiconFindBaseResourcePath();
        NSString *overridePath = PGLexiconFindOverrideResourcePath();
        PGLexicon *loaded = nil;
        if(base.length > 0 || overridePath.length > 0)
        {
            loaded = [self lexiconFromFile:base ?: overridePath overrideFile:(base.length > 0 ? overridePath : nil)];
        }
        if(loaded == nil)
        {
            NSLog(@"PGLexicon warning: failed to load lexicon (base=%@, override=%@); falling back to empty lexicon",
                  base ?: @"(missing)", overridePath ?: @"(none)");
            loaded = [self emptyLexicon];
        }
        PGLexiconSharedDefault = loaded;
    });
    return PGLexiconSharedDefault;
}

+ (void)setSharedLexicon:(PGLexicon *)lexicon
{
    os_unfair_lock_lock(&PGLexiconOverrideLock);
    PGLexiconSharedOverride = lexicon;
    os_unfair_lock_unlock(&PGLexiconOverrideLock);
}

+ (instancetype)emptyLexicon
{
    PGLexicon *lex = [[PGLexicon alloc] init];
    lex->_schemaVersion = PGLexiconExpectedSchemaVersion;
    lex->_loadedFromResource = NO;
    lex->_localeCodes = @[];
    lex->_platform = @{};
    lex->_platformSets = @{};
    lex->_safetyLists = @{};
    lex->_safetyPatterns = @{};
    lex->_safetyMatchers = @{};
    lex->_gates = @{};
    lex->_gateMatchers = [NSMutableDictionary dictionary];
    lex->_localeAggregated = @{};
    lex->_localeMatchers = @{};
    lex->_regexCache = [NSMutableDictionary dictionary];
    lex->_regexCacheOrder = [NSMutableOrderedSet orderedSet];
    lex->_cacheLock = [[NSLock alloc] init];
    return lex;
}

+ (instancetype)lexiconFromFile:(NSString *)path
{
    return [self lexiconFromFile:path overrideFile:nil];
}

+ (instancetype)lexiconFromFile:(NSString *)basePath overrideFile:(NSString *)overridePath
{
    NSDictionary *base = PGLexiconParseJSONFile(basePath);
    NSDictionary *overrideDict = overridePath.length > 0 ? PGLexiconParseJSONFile(overridePath) : nil;
    if(overridePath.length > 0 && overrideDict == nil)
    {
        NSLog(@"PGLexicon warning: failed to parse override lexicon at %@; falling back to base lexicon", overridePath);
    }
    if(base == nil && overrideDict == nil) return nil;

    if(overrideDict != nil)
    {
        NSString *mode = [overrideDict[@"overrideMode"] isKindOfClass:[NSString class]] ? overrideDict[@"overrideMode"] : @"";
        NSDictionary *effective = (base != nil && [mode isEqualToString:@"merge"])
            ? PGLexiconMergeDictionaries(base, overrideDict)
            : overrideDict;
        PGLexicon *overrideLex = [self lexiconFromDictionary:effective loadedFromResource:YES sourcePath:overridePath];
        if(overrideLex != nil)
        {
            return overrideLex;
        }
        NSLog(@"PGLexicon warning: override lexicon at %@ rejected (invalid schemaVersion); falling back to base lexicon", overridePath);
        if(base == nil) return nil;
    }
    return [self lexiconFromDictionary:base loadedFromResource:YES sourcePath:basePath];
}

+ (instancetype)lexiconFromDictionary:(NSDictionary *)dictionary
                   loadedFromResource:(BOOL)loaded
                           sourcePath:(NSString *)sourcePath
{
    if(![dictionary isKindOfClass:[NSDictionary class]]) return nil;
    id rawVersion = dictionary[@"schemaVersion"];
    if(![rawVersion isKindOfClass:[NSString class]] || ![(NSString *)rawVersion isEqualToString:PGLexiconExpectedSchemaVersion])
    {
        return nil;
    }

    PGLexicon *lex = [[PGLexicon alloc] init];
    lex->_schemaVersion = (NSString *)rawVersion;
    lex->_loadedFromResource = loaded;
    lex->_sourcePath = [sourcePath copy];
    lex->_cacheLock = [[NSLock alloc] init];
    lex->_regexCache = [NSMutableDictionary dictionary];
    lex->_regexCacheOrder = [NSMutableOrderedSet orderedSet];
    lex->_gateMatchers = [NSMutableDictionary dictionary];

    // 1. Platform (preserve case for controller names & prefixes; also provide lowercased set)
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *platform = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSSet<NSString *> *> *platformSets = [NSMutableDictionary dictionary];
    NSDictionary *rawPlatform = [dictionary[@"platform"] isKindOfClass:[NSDictionary class]] ? dictionary[@"platform"] : @{};
    for(id k in rawPlatform)
    {
        if(![k isKindOfClass:[NSString class]]) continue;
        NSArray<NSString *> *vals = PGLexiconDeduplicatedStrings(rawPlatform[k], YES);
        platform[(NSString *)k] = vals;
        platformSets[(NSString *)k] = [NSSet setWithArray:vals];
    }
    lex->_platform = [platform copy];
    lex->_platformSets = [platformSets copy];

    // 2. Safety
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *safetyLists = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *safetyPatterns = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, PGLexiconMatcher *> *safetyMatchers = [NSMutableDictionary dictionary];
    NSDictionary *rawSafety = [dictionary[@"safety"] isKindOfClass:[NSDictionary class]] ? dictionary[@"safety"] : @{};
    for(id k in rawSafety)
    {
        if(![k isKindOfClass:[NSString class]]) continue;
        id val = rawSafety[k];
        if([val isKindOfClass:[NSArray class]])
        {
            NSArray<NSString *> *list = PGLexiconDeduplicatedStrings(val, NO);
            safetyLists[(NSString *)k] = list;
            safetyMatchers[(NSString *)k] = [PGLexiconMatcher matcherWithTerms:list];
        }
        else if([val isKindOfClass:[NSString class]])
        {
            safetyPatterns[(NSString *)k] = (NSString *)val;
        }
    }
    lex->_safetyLists = [safetyLists copy];
    lex->_safetyPatterns = [safetyPatterns copy];
    lex->_safetyMatchers = [safetyMatchers copy];

    // 3. Gates (preserve original case on lists/patterns because case-exact symbols like "X"/"x" or regexes require it)
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *gates = [NSMutableDictionary dictionary];
    NSDictionary *rawGates = [dictionary[@"gates"] isKindOfClass:[NSDictionary class]] ? dictionary[@"gates"] : @{};
    for(id sectionKey in rawGates)
    {
        if(![sectionKey isKindOfClass:[NSString class]] || ![rawGates[sectionKey] isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *sec = (NSDictionary *)rawGates[sectionKey];
        NSMutableDictionary<NSString *, id> *cleanSec = [NSMutableDictionary dictionary];
        for(id k in sec)
        {
            if(![k isKindOfClass:[NSString class]]) continue;
            id v = sec[k];
            if([v isKindOfClass:[NSArray class]])
            {
                BOOL keepExact = [(NSString *)k hasSuffix:@"Patterns"] || [(NSString *)k isEqualToString:@"terminalMarks"];
                cleanSec[(NSString *)k] = keepExact ? PGLexiconRawStrings(v) : PGLexiconDeduplicatedStrings(v, YES);
            }
            else if([v isKindOfClass:[NSString class]])
            {
                cleanSec[(NSString *)k] = (NSString *)v;
            }
        }
        gates[(NSString *)sectionKey] = [cleanSec copy];
    }
    lex->_gates = [gates copy];

    // 4. Locales (aggregate every scene key across all locales into deduplicated lists + matchers)
    NSDictionary *rawLocales = [dictionary[@"locales"] isKindOfClass:[NSDictionary class]] ? dictionary[@"locales"] : @{};
    NSMutableArray<NSString *> *codes = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *agg = [NSMutableDictionary dictionary];
    for(id locKey in rawLocales)
    {
        if(![locKey isKindOfClass:[NSString class]] || ![rawLocales[locKey] isKindOfClass:[NSDictionary class]]) continue;
        [codes addObject:(NSString *)locKey];
        NSDictionary *locDict = (NSDictionary *)rawLocales[locKey];
        for(id sceneKey in locDict)
        {
            if(![sceneKey isKindOfClass:[NSString class]] || ![locDict[sceneKey] isKindOfClass:[NSArray class]]) continue;
            NSMutableArray<NSString *> *bucket = agg[(NSString *)sceneKey];
            if(bucket == nil)
            {
                bucket = [NSMutableArray array];
                agg[(NSString *)sceneKey] = bucket;
            }
            for(id item in (NSArray *)locDict[sceneKey])
            {
                if([item isKindOfClass:[NSString class]]) [bucket addObject:(NSString *)item];
            }
        }
    }
    [codes sortUsingSelector:@selector(compare:)];
    lex->_localeCodes = [codes copy];

    NSMutableDictionary<NSString *, NSArray<NSString *> *> *finalAgg = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, PGLexiconMatcher *> *finalMatchers = [NSMutableDictionary dictionary];
    for(NSString *sceneKey in agg)
    {
        NSArray<NSString *> *deduped = PGLexiconDeduplicatedStrings(agg[sceneKey], NO);
        finalAgg[sceneKey] = deduped;
        finalMatchers[sceneKey] = [PGLexiconMatcher matcherWithTerms:deduped];
    }
    lex->_localeAggregated = [finalAgg copy];
    lex->_localeMatchers = [finalMatchers copy];

    return lex;
}

- (NSArray<NSString *> *)platformWordsForKey:(NSString *)key
{
    return _platform[key] ?: @[];
}

- (NSSet<NSString *> *)platformSetForKey:(NSString *)key
{
    return _platformSets[key] ?: [NSSet set];
}

- (NSArray<NSString *> *)safetyWordsForKey:(NSString *)key
{
    return _safetyLists[key] ?: @[];
}

- (NSString *)safetyPatternForKey:(NSString *)key
{
    return _safetyPatterns[key] ?: @"";
}

- (PGLexiconMatcher *)safetyMatcherForKey:(NSString *)key
{
    return _safetyMatchers[key] ?: [PGLexiconMatcher matcherWithTerms:@[]];
}

- (NSArray<NSString *> *)gateWordsForSection:(NSString *)section key:(NSString *)key
{
    id v = _gates[section][key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray<NSString *> *)v : @[];
}

- (NSString *)gatePatternForSection:(NSString *)section key:(NSString *)key
{
    id v = _gates[section][key];
    return [v isKindOfClass:[NSString class]] ? (NSString *)v : @"";
}

- (NSArray<NSString *> *)gatePatternsForSection:(NSString *)section key:(NSString *)key
{
    id v = _gates[section][key];
    return [v isKindOfClass:[NSArray class]] ? (NSArray<NSString *> *)v : @[];
}

- (PGLexiconMatcher *)gateMatcherForSection:(NSString *)section key:(NSString *)key
{
    NSString *cacheKey = [NSString stringWithFormat:@"%@.%@", section ?: @"", key ?: @""];
    [_cacheLock lock];
    PGLexiconMatcher *matcher = _gateMatchers[cacheKey];
    if(matcher == nil)
    {
        matcher = [PGLexiconMatcher matcherWithTerms:[self gateWordsForSection:section key:key]];
        _gateMatchers[cacheKey] = matcher;
    }
    [_cacheLock unlock];
    return matcher;
}

- (NSArray<NSString *> *)localeWordsForKey:(NSString *)key
{
    return _localeAggregated[key] ?: @[];
}

- (PGLexiconMatcher *)localeMatcherForKey:(NSString *)key
{
    return _localeMatchers[key] ?: [PGLexiconMatcher matcherWithTerms:@[]];
}

- (NSRegularExpression *)regexForPattern:(NSString *)pattern caseInsensitive:(BOOL)caseInsensitive
{
    if(pattern.length == 0) return nil;
    NSString *cacheKey = [NSString stringWithFormat:@"%d:%@", caseInsensitive ? 1 : 0, pattern];
    [_cacheLock lock];
    NSRegularExpression *expr = _regexCache[cacheKey];
    if(expr != nil)
    {
        [_regexCacheOrder removeObject:cacheKey];
        [_regexCacheOrder addObject:cacheKey];
        [_cacheLock unlock];
        return expr;
    }
    [_cacheLock unlock];

    // Compile regex outside _cacheLock to avoid holding the lock across expensive ICU compilation.
    NSRegularExpressionOptions opts = caseInsensitive ? NSRegularExpressionCaseInsensitive : 0;
    NSError *regexError = nil;
    expr = [NSRegularExpression regularExpressionWithPattern:pattern options:opts error:&regexError];
    if(expr == nil)
    {
        NSLog(@"PGLexicon warning: invalid regex pattern %@: %@", pattern, regexError.localizedDescription ?: @"unknown");
        return nil;
    }

    [_cacheLock lock];
    NSRegularExpression *existing = _regexCache[cacheKey];
    if(existing != nil)
    {
        expr = existing;
    }
    else
    {
        _regexCache[cacheKey] = expr;
    }
    [_regexCacheOrder removeObject:cacheKey];
    [_regexCacheOrder addObject:cacheKey];
    while(_regexCacheOrder.count > PGLexiconMaxRegexCacheEntries)
    {
        NSString *oldest = _regexCacheOrder.firstObject;
        [_regexCacheOrder removeObjectAtIndex:0];
        if(oldest != nil) [_regexCache removeObjectForKey:oldest];
    }
    [_cacheLock unlock];
    return expr;
}

- (NSArray<NSRegularExpression *> *)regexesForPatterns:(NSArray<NSString *> *)patterns caseInsensitive:(BOOL)caseInsensitive
{
    NSMutableArray<NSRegularExpression *> *out = [NSMutableArray arrayWithCapacity:patterns.count];
    for(NSString *p in patterns)
    {
        NSRegularExpression *r = [self regexForPattern:p caseInsensitive:caseInsensitive];
        if(r != nil) [out addObject:r];
    }
    return [out copy];
}

// Convenience accessors
- (NSArray<NSString *> *)sensitiveInputKeywords { return [self safetyWordsForKey:@"sensitiveInputs"]; }
- (NSArray<NSString *> *)emailFieldHints { return [self safetyWordsForKey:@"emailFieldHints"]; }
- (NSArray<NSString *> *)numericFieldHints { return [self safetyWordsForKey:@"numericFieldHints"]; }
- (NSArray<NSString *> *)ocrNoiseWords { return [self gateWordsForSection:@"ocr" key:@"noiseWords"]; }
- (NSArray<NSString *> *)ocrActionHints { return [self gateWordsForSection:@"ocr" key:@"actionHints"]; }
- (NSArray<NSString *> *)ocrDismissWords { return [self gateWordsForSection:@"ocr" key:@"dismissWords"]; }
- (NSArray<NSString *> *)ocrAvoidWords { return [self gateWordsForSection:@"ocr" key:@"avoidWords"]; }
- (NSArray<NSString *> *)destructiveKeywords { return [self safetyWordsForKey:@"destructiveActions"]; }

@end
