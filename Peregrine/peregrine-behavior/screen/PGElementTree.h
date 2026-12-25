#import <Foundation/Foundation.h>
#import "PGNodeOwnership.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    NSInteger left;
    NSInteger top;
    NSInteger width;
    NSInteger height;
} PGElementRect;

@class PGElementGeometry;
@class PGHitTestEvidence;
@class PGVisibilityEvidence;
@class PGTreeIntegrity;

@interface PGElementNode : NSObject
@property (nonatomic, copy) NSString *type;
@property (nonatomic, copy) NSString *rawType;
@property (nonatomic, assign) PGElementRect rect;
// Optional source-frame/clip provenance. rect remains the action region. nil
// means the producer did not supply clipping evidence, including legacy nodes.
@property (nonatomic, strong, nullable) PGElementGeometry *geometry;
// nil means unknown. This is source-time point routing, separate from visible.
@property (nonatomic, strong, nullable) PGHitTestEvidence *hitTest;
@property (nonatomic, strong, nullable) PGVisibilityEvidence *visibility;
// nil means no proven raw ancestry (legacy, stub or pixel source).
@property (nonatomic, strong, nullable) PGNodeOwnership *ownership;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *value;
@property (nonatomic, copy) NSString *controller;
@property (nonatomic, copy) NSString *path;
// nil = unknown (legacy/stub/pixels). Source enabled after disabled control ancestry;
// never a proof of visibility, hit testing, ownership, or future availability.
@property (nonatomic, strong, nullable) NSNumber *enabled;
@property (nonatomic, assign) BOOL visible;
@property (nonatomic, assign) BOOL interactive;
@property (nonatomic, assign) BOOL scrollable;
// Optional Stub UIScrollView boundary telemetry (nil = unknown on snapshot/pixel sources).
@property (nonatomic, strong, nullable) NSNumber *scrollAtBottom;
@property (nonatomic, strong, nullable) NSNumber *scrollAtRight;
@property (nonatomic, assign) BOOL clickable;
// The stub sets this on a tall page sheet or form sheet. Screenshot and snapshot trees leave it unset.
@property (nonatomic, assign) BOOL sheet;
@property (nonatomic, copy) NSArray<PGElementNode *> *children;

+ (NSArray<PGElementNode *> *)nodesFromResult:(nullable id)result;
// The returned partial tree is diagnostic only when integrity is invalid.
+ (NSArray<PGElementNode *> *)nodesFromResult:(nullable id)result integrity:(PGTreeIntegrity * _Nullable * _Nullable)integrity;
+ (void)assignPaths:(NSArray<PGElementNode *> *)nodes parentPath:(nullable NSString *)parent;
- (uint64_t)structureHashMixingIndex:(BOOL)mixIndex;
// Every node in depth-first order, parents before children. Flat input comes back unchanged.
+ (NSArray<PGElementNode *> *)flattenedNodes:(NSArray<PGElementNode *> *)nodes;
// Structure hash over all roots. Never 0, because 0 means "no fingerprint" to the gates.
+ (uint64_t)fingerprintOfNodes:(NSArray<PGElementNode *> *)nodes;

// Query is "Type" or "Type_index". An index selects one match.
// TableView and CollectionView queries name a list container. Matching stays by type.
+ (BOOL)queryNamesListContainer:(NSString *)query;
+ (NSArray<PGElementNode *> *)nodesMatchingQuery:(NSString *)query inNodes:(NSArray<PGElementNode *> *)nodes;
- (NSArray<PGElementNode *> *)nodesMatchingQuery:(NSString *)query;
- (NSString *)firstController;
// Deepest controller that is the screen itself. Skips navigation, tabs, and keyboard chrome.
// Later children are drawn on top, so they are searched first: a presented sheet wins
// over the screen still laid out beneath it.
- (NSString *)contentController;
+ (NSArray<PGElementNode *> *)combinedChildrenOfNodes:(NSArray<PGElementNode *> *)nodes;
+ (nullable PGElementNode *)nodeInNodes:(NSArray<PGElementNode *> *)nodes
                   matchingIdentifier:(nullable NSString *)identifier
                                 text:(nullable NSString *)text;
@end

NS_ASSUME_NONNULL_END
