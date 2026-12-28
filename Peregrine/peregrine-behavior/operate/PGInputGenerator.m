#import "PGInputGenerator.h"
#import "PGLexicon.h"

static const uint64_t PGInputDefaultSeed = 20261209ULL;
static const NSUInteger PGInputDefaultCasesPerField = 1;
static const NSUInteger PGInputDefaultMaxLength = 64;

static uint64_t PGFNV1a64(NSString *text)
{
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    const uint8_t *bytes = utf8.bytes;
    uint64_t h = 14695981039346656037ULL;
    for(NSUInteger i = 0; i < utf8.length; i++)
    {
        h ^= (uint64_t)bytes[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static uint64_t PGSplitMix64Next(uint64_t *state)
{
    uint64_t z = (*state += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    return z ^ (z >> 31);
}

static NSString *PGRandomFromAlphabet(NSArray<NSString *> *alphabet, NSUInteger count, uint64_t *state)
{
    if(alphabet.count == 0 || count == 0) return @"";
    NSMutableString *out = [NSMutableString stringWithCapacity:count * 2];
    for(NSUInteger i = 0; i < count; i++)
    {
        NSUInteger idx = (NSUInteger)(PGSplitMix64Next(state) % alphabet.count);
        [out appendString:alphabet[idx]];
    }
    return out;
}

static NSArray<NSString *> *PGASCIIAlphabet(void)
{
    static NSArray<NSString *> *chars;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *list = [NSMutableArray array];
        NSString *raw = @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789";
        for(NSUInteger i = 0; i < raw.length; i++) [list addObject:[raw substringWithRange:NSMakeRange(i, 1)]];
        chars = [list copy];
    });
    return chars;
}

@implementation PGInputCase
@end

@implementation PGInputGenerator
{
    NSMutableDictionary<NSString *, NSNumber *> *_cursorByField;
}

+ (NSArray<NSString *> *)equivalenceClasses
{
    static NSArray<NSString *> *classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        classes = @[
            @"ascii_short",
            @"empty",
            @"whitespace",
            @"ascii_min",
            @"ascii_boundary_minus_1",
            @"ascii_boundary",
            @"ascii_boundary_plus_1",
            @"ascii_max",
            @"cjk",
            @"symbols",
            @"emoji",
            @"mixed",
            @"numeric_zero",
            @"numeric_negative",
            @"numeric_decimal",
            @"email_valid",
            @"email_invalid",
            @"leading_trailing_space"
        ];
    });
    return classes;
}

+ (BOOL)nodeIsSensitiveField:(PGElementNode *)node
{
    if(node == nil) return NO;
    NSString *type = node.type.lowercaseString ?: @"";
    if([type containsString:@"secure"]) return YES;
    NSString *combined = [[NSString stringWithFormat:@"%@ %@", node.identifier ?: @"", node.label ?: @""] lowercaseString];
    if(combined.length == 0) return NO;
    return [[PGLexicon.sharedLexicon safetyMatcherForKey:@"sensitiveInputs"] containsSubstringIn:combined];
}

+ (NSUInteger)unicodeScalarLength:(NSString *)text
{
    if(text.length == 0) return 0;
    NSUInteger count = 0;
    NSUInteger i = 0;
    while(i < text.length)
    {
        unichar c = [text characterAtIndex:i];
        if(c >= 0xD800 && c <= 0xDBFF && i + 1 < text.length)
        {
            unichar low = [text characterAtIndex:i + 1];
            if(low >= 0xDC00 && low <= 0xDFFF)
            {
                i += 2;
                count += 1;
                continue;
            }
        }
        i += 1;
        count += 1;
    }
    return count;
}

+ (NSString *)truncate:(NSString *)text toUnicodeScalarLimit:(NSUInteger)limit
{
    if(text.length == 0 || limit == 0) return @"";
    NSUInteger count = 0;
    NSUInteger i = 0;
    while(i < text.length && count < limit)
    {
        NSRange seq = [text rangeOfComposedCharacterSequenceAtIndex:i];
        NSUInteger seqScalars = [self unicodeScalarLength:[text substringWithRange:seq]];
        if(count + seqScalars > limit)
        {
            break;
        }
        i = NSMaxRange(seq);
        count += seqScalars;
    }
    return [text substringToIndex:i];
}

+ (instancetype)generatorFromEnvironment:(NSDictionary<NSString *, NSString *> *)environment
{
    NSString *seedRaw = environment[@"PEREGRINE_INPUT_SEED"] ?: environment[@"TEST_RUNNER_PEREGRINE_INPUT_SEED"];
    NSString *casesRaw = environment[@"PEREGRINE_INPUT_CASES"] ?: environment[@"TEST_RUNNER_PEREGRINE_INPUT_CASES"];
    NSString *maxRaw = environment[@"PEREGRINE_INPUT_MAX_LENGTH"] ?: environment[@"TEST_RUNNER_PEREGRINE_INPUT_MAX_LENGTH"];
    uint64_t seed = seedRaw.length > 0 ? (uint64_t)strtoull(seedRaw.UTF8String, NULL, 10) : PGInputDefaultSeed;
    if(seed == 0) seed = PGInputDefaultSeed;
    NSUInteger cases = casesRaw.length > 0 ? (NSUInteger)MAX(1, casesRaw.integerValue) : PGInputDefaultCasesPerField;
    NSUInteger maxLen = maxRaw.length > 0 ? (NSUInteger)MAX(1, maxRaw.integerValue) : PGInputDefaultMaxLength;
    return [[PGInputGenerator alloc] initWithSeed:seed casesPerField:cases maxLength:maxLen];
}

- (instancetype)init
{
    return [self initWithSeed:PGInputDefaultSeed casesPerField:PGInputDefaultCasesPerField maxLength:PGInputDefaultMaxLength];
}

- (instancetype)initWithSeed:(uint64_t)seed casesPerField:(NSUInteger)casesPerField maxLength:(NSUInteger)maxLength
{
    self = [super init];
    if(self != nil)
    {
        _seed = seed != 0 ? seed : PGInputDefaultSeed;
        _casesPerField = MIN(MAX(casesPerField, (NSUInteger)1), (NSUInteger)18);
        _maxLength = MIN(MAX(maxLength, (NSUInteger)1), (NSUInteger)256);
        _cursorByField = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)setCasesPerField:(NSUInteger)casesPerField
{
    _casesPerField = MIN(MAX(casesPerField, (NSUInteger)1), (NSUInteger)18);
}

- (void)setMaxLength:(NSUInteger)maxLength
{
    _maxLength = MIN(MAX(maxLength, (NSUInteger)1), (NSUInteger)256);
}

- (NSString *)stableFieldKeyForNode:(PGElementNode *)node
{
    // Value is intentionally excluded so generated inputs never change identity.
    return [NSString stringWithFormat:@"%@|%@|%@|%@",
            node.type ?: @"", node.identifier ?: @"", node.label ?: @"", node.path ?: @""];
}

- (NSString *)preferredInitialClassForNode:(PGElementNode *)node
{
    NSString *typeLower = (node.type ?: @"").lowercaseString;
    NSString *hint = [[NSString stringWithFormat:@"%@ %@", node.identifier ?: @"", node.label ?: @""] lowercaseString];
    if([typeLower containsString:@"search"] || [hint containsString:@"search"] ||
       [hint containsString:@"query"] || [hint containsString:@"recherch"] || [hint containsString:@"搜索"])
    {
        return @"search_probe";
    }
    for(NSString *word in PGLexicon.sharedLexicon.emailFieldHints)
    {
        if([hint containsString:word]) return @"email_valid";
    }
    for(NSString *word in PGLexicon.sharedLexicon.numericFieldHints)
    {
        if([hint containsString:word]) return @"numeric_decimal";
    }
    return @"ascii_short";
}

- (PGInputCase *)caseForNode:(PGElementNode *)node className:(NSString *)className
{
    if(node == nil || className.length == 0 || [PGInputGenerator nodeIsSensitiveField:node]) return nil;
    NSString *fieldKey = [self stableFieldKeyForNode:node];
    uint64_t state = PGFNV1a64([NSString stringWithFormat:@"%llu|%@|%@",
                                (unsigned long long)self.seed, fieldKey, className]);
    NSArray<NSString *> *ascii = PGASCIIAlphabet();
    NSString *raw = @"";
    BOOL clearOnly = NO;

    if([className isEqual:@"empty"])
    {
        raw = @"";
        clearOnly = YES;
    }
    else if([className isEqual:@"whitespace"])
    {
        raw = @"   ";
    }
    else if([className isEqual:@"ascii_min"])
    {
        raw = PGRandomFromAlphabet(ascii, 1, &state);
    }
    else if([className isEqual:@"search_probe"])
    {
        NSArray<NSString *> *probes = @[@"a", @"e", @"o", @"1", @"s"];
        raw = probes[(NSUInteger)(PGSplitMix64Next(&state) % probes.count)];
    }
    else if([className isEqual:@"ascii_short"])
    {
        NSUInteger len = 5 + (NSUInteger)(PGSplitMix64Next(&state) % 4);
        raw = PGRandomFromAlphabet(ascii, len, &state);
    }
    else if([className isEqual:@"ascii_boundary_minus_1"])
    {
        raw = PGRandomFromAlphabet(ascii, 31, &state);
    }
    else if([className isEqual:@"ascii_boundary"])
    {
        raw = PGRandomFromAlphabet(ascii, 32, &state);
    }
    else if([className isEqual:@"ascii_boundary_plus_1"])
    {
        raw = PGRandomFromAlphabet(ascii, 33, &state);
    }
    else if([className isEqual:@"ascii_max"])
    {
        raw = PGRandomFromAlphabet(ascii, self.maxLength, &state);
    }
    else if([className isEqual:@"cjk"])
    {
        NSArray *cjk = @[@"测", @"试", @"探", @"索", @"输", @"入", @"验", @"证", @"数", @"据", @"杭", @"州"];
        raw = PGRandomFromAlphabet(cjk, 6, &state);
    }
    else if([className isEqual:@"symbols"])
    {
        NSArray *syms = @[@"!", @"@", @"#", @"$", @"%", @"^", @"&", @"*", @"_", @"-", @"+", @"=", @"/", @"?", @"~"];
        raw = PGRandomFromAlphabet(syms, 8, &state);
    }
    else if([className isEqual:@"emoji"])
    {
        NSArray *emojis = @[@"🚀", @"🧪", @"📱", @"🔍", @"✨", @"🎯", @"🌟", @"⚡"];
        raw = PGRandomFromAlphabet(emojis, 4, &state);
    }
    else if([className isEqual:@"mixed"])
    {
        NSArray *mix = @[@"A", @"z", @"9", @"测", @"试", @"_", @"-", @"🚀", @"✨"];
        raw = PGRandomFromAlphabet(mix, 10, &state);
    }
    else if([className isEqual:@"numeric_zero"])
    {
        raw = @"0";
    }
    else if([className isEqual:@"numeric_negative"])
    {
        NSUInteger n = 1 + (NSUInteger)(PGSplitMix64Next(&state) % 999);
        raw = [NSString stringWithFormat:@"-%lu", (unsigned long)n];
    }
    else if([className isEqual:@"numeric_decimal"])
    {
        NSUInteger whole = 1 + (NSUInteger)(PGSplitMix64Next(&state) % 99);
        NSUInteger frac = 10 + (NSUInteger)(PGSplitMix64Next(&state) % 89);
        raw = [NSString stringWithFormat:@"%lu.%lu", (unsigned long)whole, (unsigned long)frac];
    }
    else if([className isEqual:@"email_valid"])
    {
        NSString *user = [PGRandomFromAlphabet(ascii, 6, &state) lowercaseString];
        raw = [NSString stringWithFormat:@"%@@example.test", user];
    }
    else if([className isEqual:@"email_invalid"])
    {
        NSString *user = [PGRandomFromAlphabet(ascii, 5, &state) lowercaseString];
        raw = [NSString stringWithFormat:@"%@@@invalid..test", user];
    }
    else if([className isEqual:@"leading_trailing_space"])
    {
        raw = [NSString stringWithFormat:@"  %@  ", PGRandomFromAlphabet(ascii, 6, &state)];
    }
    else
    {
        return nil;
    }

    NSString *bounded = clearOnly ? @"" : [PGInputGenerator truncate:raw toUnicodeScalarLimit:self.maxLength];
    PGInputCase *item = [[PGInputCase alloc] init];
    item.className = className;
    item.text = bounded;
    item.unicodeLength = [PGInputGenerator unicodeScalarLength:bounded];
    item.seed = self.seed;
    item.clearOnly = clearOnly;
    return item;
}

- (PGInputCase *)nextCaseForNode:(PGElementNode *)node
{
    if(node == nil || [PGInputGenerator nodeIsSensitiveField:node]) return nil;
    NSString *fieldKey = [self stableFieldKeyForNode:node];
    NSUInteger cursor = _cursorByField[fieldKey].unsignedIntegerValue;
    NSArray<NSString *> *classes = [PGInputGenerator equivalenceClasses];
    NSString *chosenClass = nil;
    if(self.casesPerField == 1)
    {
        chosenClass = [self preferredInitialClassForNode:node];
    }
    else
    {
        NSUInteger idx = cursor % MIN(self.casesPerField, classes.count);
        chosenClass = classes[idx];
        if(_cursorByField.count >= 1024 && _cursorByField[fieldKey] == nil)
        {
            [_cursorByField removeAllObjects];
        }
        _cursorByField[fieldKey] = @(cursor + 1);
    }
    return [self caseForNode:node className:chosenClass];
}

- (void)reset
{
    [_cursorByField removeAllObjects];
}

@end
