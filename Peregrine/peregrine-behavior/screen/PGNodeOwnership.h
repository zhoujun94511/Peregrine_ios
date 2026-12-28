#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class PGElementNode;

// Original public-snapshot ancestry, independent of normalized action paths,
// geometry, enabled state and permission to act. Immutable after validation.
@interface PGNodeOwnership : NSObject
@property (nonatomic, copy, readonly) NSDictionary *fields;
+ (nullable instancetype)ownershipFromFields:(id)fields;
+ (nullable instancetype)ownershipWithGeneration:(NSString *)generation
                                           path:(NSString *)path
                                      ownerPath:(nullable NSString *)ownerPath;
// Only the nearest recorded control in the same raw snapshot may own a node.
- (BOOL)isOwnedBy:(PGNodeOwnership *)owner;
// Weak layout grouping only. Different text or overflow never grants the
// owner's action identity, a locator, or exemption from occlusion checks.
+ (nullable PGElementNode *)controlOwningLayoutImage:(PGElementNode *)node
                                            inNodes:(NSArray<PGElementNode *> *)nodes;
// Planning identity only. Never an input permit, locator or replacement frame.
// Call with the complete current flattened observation, including hidden nodes.
+ (nullable PGElementNode *)controlOwningRedundantDecoration:(PGElementNode *)node
                                                   inNodes:(NSArray<PGElementNode *> *)nodes;
@end

NS_ASSUME_NONNULL_END
