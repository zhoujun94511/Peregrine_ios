#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Immutable script-partitioned matcher modeled after XTest-Nova's TermMatcher:
// ASCII-only inputs skip non-ASCII multi-locale terms in O(1).
@interface PGLexiconMatcher : NSObject
@property (nonatomic, copy, readonly) NSArray<NSString *> *terms;
@property (nonatomic, copy, readonly) NSArray<NSString *> *asciiTerms;
@property (nonatomic, copy, readonly) NSArray<NSString *> *nonAsciiTerms;
@property (nonatomic, copy, readonly) NSSet<NSString *> *exactLowerSet;

+ (instancetype)matcherWithTerms:(nullable NSArray<NSString *> *)terms;
- (BOOL)containsSubstringIn:(nullable NSString *)text;
- (BOOL)containsKeywordIn:(nullable NSString *)text;
- (BOOL)matchesExact:(nullable NSString *)text;
@end

// Unified read-only lexicon loaded strictly from exploration-lexicon.json
// (PGBehaviorConfig.bundle or PEREGRINE_CONFIG override) with zero duplicated
// hardcoded word lists in Objective-C source.
@interface PGLexicon : NSObject
@property (nonatomic, copy, readonly) NSString *schemaVersion;
@property (nonatomic, assign, readonly) BOOL loadedFromResource;
@property (nonatomic, copy, readonly, nullable) NSString *sourcePath;
@property (nonatomic, copy, readonly) NSArray<NSString *> *localeCodes;

// Convenience accessors
@property (nonatomic, copy, readonly) NSArray<NSString *> *sensitiveInputKeywords;
@property (nonatomic, copy, readonly) NSArray<NSString *> *emailFieldHints;
@property (nonatomic, copy, readonly) NSArray<NSString *> *numericFieldHints;
@property (nonatomic, copy, readonly) NSArray<NSString *> *ocrNoiseWords;
@property (nonatomic, copy, readonly) NSArray<NSString *> *ocrActionHints;
@property (nonatomic, copy, readonly) NSArray<NSString *> *ocrDismissWords;
@property (nonatomic, copy, readonly) NSArray<NSString *> *ocrAvoidWords;
@property (nonatomic, copy, readonly) NSArray<NSString *> *destructiveKeywords;

+ (instancetype)sharedLexicon;
+ (void)setSharedLexicon:(nullable PGLexicon *)lexicon;
+ (nullable instancetype)lexiconFromFile:(NSString *)path;
+ (nullable instancetype)lexiconFromFile:(NSString *)basePath overrideFile:(nullable NSString *)overridePath;
+ (nullable instancetype)lexiconFromDictionary:(nullable NSDictionary *)dictionary
                            loadedFromResource:(BOOL)loaded
                                    sourcePath:(nullable NSString *)sourcePath;

- (NSArray<NSString *> *)platformWordsForKey:(NSString *)key;
- (NSSet<NSString *> *)platformSetForKey:(NSString *)key;

- (NSArray<NSString *> *)safetyWordsForKey:(NSString *)key;
- (NSString *)safetyPatternForKey:(NSString *)key;
- (PGLexiconMatcher *)safetyMatcherForKey:(NSString *)key;

- (NSArray<NSString *> *)gateWordsForSection:(NSString *)section key:(NSString *)key;
- (NSString *)gatePatternForSection:(NSString *)section key:(NSString *)key;
- (NSArray<NSString *> *)gatePatternsForSection:(NSString *)section key:(NSString *)key;
- (PGLexiconMatcher *)gateMatcherForSection:(NSString *)section key:(NSString *)key;

- (NSArray<NSString *> *)localeWordsForKey:(NSString *)key;
- (PGLexiconMatcher *)localeMatcherForKey:(NSString *)key;

- (nullable NSRegularExpression *)regexForPattern:(NSString *)pattern caseInsensitive:(BOOL)caseInsensitive;
- (NSArray<NSRegularExpression *> *)regexesForPatterns:(NSArray<NSString *> *)patterns caseInsensitive:(BOOL)caseInsensitive;
@end

NS_ASSUME_NONNULL_END
