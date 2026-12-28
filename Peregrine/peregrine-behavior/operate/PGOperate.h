#import "PGElementTree.h"
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

@interface PGOperate : NSObject
@property (nonatomic, copy) NSString *act;
@property (nonatomic, assign) PGElementRect rect;
@property (nonatomic, copy) NSString *stateID;
@property (nonatomic, copy) NSString *actionID;
@property (nonatomic, copy) NSString *name;
// Preserves the underlying PGElementNode.type across diagnostic name tags.
@property (nonatomic, copy, nullable) NSString *sourceNodeType;
@property (nonatomic, copy) NSString *text;
// Set when TYPE intentionally clears/leaves an empty field rather than defaulting to "peregrine".
@property (nonatomic, assign) BOOL clearOnly;
@property (nonatomic, copy, nullable) NSString *queryIdentifier;
@property (nonatomic, copy, nullable) NSString *queryText;
// Internal point-target confirmation. Not accepted from command JSON. Query
// fallback must retain exact text/type/bounds instead of a substring match.
@property (nonatomic, assign) BOOL exactTarget;
// A bounded, normalized interior point prepared for an ordinary named Button.
// Never accepted from command JSON or retained as an absolute screen coordinate.
@property (nonatomic, copy, nullable) NSArray<NSNumber *> *preparedTapOffset;
// Internal provenance, never accepted from remote command JSON.
@property (nonatomic, copy, nullable) NSString *restartSource;
@property (nonatomic, copy, nullable) NSString *restartID;
// Automatic non-lifecycle recovery provenance; not parsed from command JSON.
@property (nonatomic, copy, nullable) NSString *recoverySource;
@property (nonatomic, copy, nullable) NSArray<NSDictionary *> *path;
@property (nonatomic, assign) NSInteger waitTime;
@property (nonatomic, assign) double throttle;

- (NSDictionary *)dictionary;
- (NSString *)jsonString;
// Converts the rectangle and an optional gesture path in place, preserving identity.
- (void)scaleFromSize:(CGSize)source toSize:(CGSize)destination;
+ (PGOperate *)restart;
+ (PGOperate *)restartWithSource:(NSString *)source;
+ (PGOperate *)clickOnNode:(PGElementNode *)node;
+ (nullable PGOperate *)operateFromDictionary:(nullable NSDictionary *)json;
// Accepts {"act","pos","id","text","path"} JSON or a bare act name such as HOME.
+ (nullable PGOperate *)operateFromCommand:(nullable NSString *)command;
@end

NS_ASSUME_NONNULL_END
