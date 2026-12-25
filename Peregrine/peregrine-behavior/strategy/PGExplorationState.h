#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN
// Pure semantic descriptors shared with recovery comparison, never locators.
// Two distinct visible named non-row texts may corroborate a narrow badge
// comparison. Their labels are content, never sufficient page identity.
FOUNDATION_EXPORT NSArray<NSArray *> *PGExplorationPageAnchors(NSArray<PGElementNode *> *flatNodes);
// Preserve the literal label except for a unique identified non-row button's
// terminal ASCII numeric badge that equals its value, with >=2 page anchors.
// Tagged tuples keep literal labels distinct from the badge representation.
FOUNDATION_EXPORT NSArray *PGExplorationLabelIdentity(PGElementNode *node,
    NSArray<PGElementNode *> *flatNodes, BOOL hasPageAnchors);
// Immutable bounded semantic contrast; retains no nodes, geometry or locators.
@interface PGExplorationContrast : NSObject
@end
// A structural exploration family is not a literal screen or business success.
// Content/values remain separate; only controls in this admitted observation
// can receive an action identity. No execution authority lives here.
@interface PGExplorationState : NSObject
@property (nonatomic, copy, readonly) NSString *pageKey;
@property (nonatomic, copy, readonly) NSString *activity;
@property (nonatomic, copy, readonly) NSString *contentKey;
@property (nonatomic, copy, readonly) NSString *valueKey;
@property (nonatomic, readonly) BOOL valuesKnown;
// Observation-local identity, never an executable locator. Ambiguous targets
// have no key. TYPE ignores values; other controls distinguish known form states.
- (nullable NSString *)actionKeyForNode:(PGElementNode *)node;
// Value-independent, observation-local control anchor for bounded secondary
// scheduling only. Never an action/receipt ID or a locator. Form-dependent
// primary action identities above remain unchanged.
- (nullable NSString *)secondaryProbeKeyForNode:(PGElementNode *)node;
// Hashes for one valued target and the other known values. No raw value,
// locator, focus or editability claim; nil for unknown/unanchored targets.
- (nullable NSDictionary<NSString *,NSString *> *)valueContextForTargetKey:(NSString *)target;
// Scheduling contrast only, never identity across pages or visibility evidence.
// Unique named non-row controls absent from the preceding admitted state may
// be preferred. Missing/bounded-out contrast or different activity returns nil.
@property (nonatomic, strong, readonly, nullable) PGExplorationContrast *schedulingContrast;
- (nullable NSSet<NSString *> *)newlyObservedActionIDsComparedWithContrast:(nullable PGExplorationContrast *)before;
// Weak point-region scheduling only. Unique visible named non-row controls;
// no source node, locator, visited claim or cross-page target identity retained.
- (nullable NSDictionary *)pointRegionForActionID:(NSString *)actionID;
- (NSDictionary<NSString *, NSNumber *> *)pointPressuresForRecentRegions:(NSArray<NSDictionary *> *)regions;
@end

@interface PGExplorationStateMemory : NSObject
// Gate-admitted semantic nodes only; missing public-snapshot activity becomes
// @"". No source, geometry validity or execution permission is inferred here.
// At most 128 LRU families. Anonymous/duplicate geometry matches within 3pt of
// immutable first observations; successive matches never move those anchors.
// Complete named non-row layout groups may move without changing a family only
// while at least six fixed controls retain >=90% correspondence. This does not
// identify the moved occurrences: their action anchors remain unchanged.
// Multiple compatible families yield nil. At most 512 first-seen target anchors
// per family; ambiguous/unanchored occurrences receive no action identity.
// Row ownership/content is prepared once in O(nodes * cells), not per action.
- (nullable PGExplorationState *)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(nullable NSString *)activity;
- (void)clear;
@end
NS_ASSUME_NONNULL_END
