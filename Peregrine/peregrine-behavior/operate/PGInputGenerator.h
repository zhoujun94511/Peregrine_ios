#import <Foundation/Foundation.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

// One deterministically generated equivalence-class text input.
@interface PGInputCase : NSObject
@property (nonatomic, copy) NSString *className;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) NSUInteger unicodeLength;
@property (nonatomic, assign) uint64_t seed;
@property (nonatomic, assign) BOOL clearOnly;
@end

// Seed-driven deterministic 18-class input generator for safe text fields.
// Pure Foundation (no UIKit/XCTest). Excludes password/PIN/OTP/payment fields.
@interface PGInputGenerator : NSObject
@property (nonatomic, assign) uint64_t seed;
// Clamped to 1..18; default 1 for breadth-first exploration.
@property (nonatomic, assign) NSUInteger casesPerField;
// Clamped to 1..256; default 64 Unicode code points.
@property (nonatomic, assign) NSUInteger maxLength;

+ (NSArray<NSString *> *)equivalenceClasses;
+ (BOOL)nodeIsSensitiveField:(PGElementNode *)node;
+ (NSString *)truncate:(NSString *)text toUnicodeScalarLimit:(NSUInteger)limit;
+ (NSUInteger)unicodeScalarLength:(NSString *)text;
+ (instancetype)generatorFromEnvironment:(nullable NSDictionary<NSString *, NSString *> *)environment;

- (instancetype)initWithSeed:(uint64_t)seed casesPerField:(NSUInteger)casesPerField maxLength:(NSUInteger)maxLength;
- (nullable PGInputCase *)caseForNode:(PGElementNode *)node className:(NSString *)className;
- (nullable PGInputCase *)nextCaseForNode:(PGElementNode *)node;
- (void)reset;
@end

NS_ASSUME_NONNULL_END
