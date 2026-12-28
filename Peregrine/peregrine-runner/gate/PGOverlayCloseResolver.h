#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGOverlayGate.h"
#import "PGOverlayRules.h"

NS_ASSUME_NONNULL_BEGIN

@class PGEventLog;

// Pure close/exit candidate resolution, lexicon matching, and geometry helpers shared by
// PGOverlayGate and PGOverlayAdExit.
@interface PGOverlayCloseResolver : NSObject

+ (BOOL)paywallExitActionPhrase:(NSString *)text;
+ (BOOL)paywallResourceExitAction:(NSString *)text backOnly:(BOOL)backOnly;

+ (nullable PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes
                                  space:(CGSize)space
                                paywall:(BOOL)paywall
                                 points:(BOOL)points
                                   side:(NSInteger)side
                                   form:(BOOL)form
                              accepting:(nullable BOOL (^)(PGElementNode *node))accepting
                               eventLog:(nullable PGEventLog *)eventLog;
+ (nullable PGElementNode *)exitNodeIn:(NSArray<PGElementNode *> *)nodes
                                 space:(CGSize)space
                                points:(BOOL)points;
+ (BOOL)nodesConfirmExit:(NSArray<PGElementNode *> *)nodes;
+ (nullable NSString *)paywallExitBasisForNode:(PGElementNode *)node space:(CGSize)space;

+ (BOOL)node:(PGElementNode *)node coversSide:(NSInteger)side space:(CGSize)space;
+ (BOOL)nodeIsNamedClose:(nullable PGElementNode *)node;
+ (BOOL)nodeIsShortClose:(nullable PGElementNode *)node;
+ (BOOL)nodeIsWide:(nullable PGElementNode *)node;

+ (BOOL)nodesHaveText:(NSArray<PGElementNode *> *)nodes;
+ (BOOL)nodesHaveNonOCRText:(NSArray<PGElementNode *> *)nodes;
// Image-only ad / paywall evidence from synthetic visual-icon nodes when no real (non-OCR) text exists.
+ (PGOverlayKind)visualEvidenceKindForNodes:(NSArray<PGElementNode *> *)nodes
                             visualEvidence:(nullable NSArray<NSDictionary<NSString *, id> *> *)visualEvidence
                                      space:(CGSize)space;
+ (NSString *)textOfNode:(PGElementNode *)node;
+ (BOOL)textIsMark:(NSString *)text;

+ (CGRect)rect:(PGElementRect)rect inSpace:(CGSize)space;
+ (NSString *)cornerNameForRect:(PGElementRect)rect space:(CGSize)space;
+ (BOOL)rectIsCorner:(PGElementRect)rect inSpace:(CGSize)space;
+ (BOOL)rectIsTopCorner:(PGElementRect)rect inSpace:(CGSize)space;
+ (CGSize)space:(CGSize)space coveringNodes:(NSArray<PGElementNode *> *)nodes;

+ (BOOL)nodesArePurchaseOnly:(NSArray<PGElementNode *> *)nodes;
+ (PGOperate *)backOperate;
+ (PGOperate *)waitOperate;
+ (void)aimClose:(PGOperate *)operate node:(PGElementNode *)node end:(NSInteger)end;
+ (void)tapClose:(PGOverlayDecision *)decision node:(PGElementNode *)node end:(NSInteger)end name:(NSString *)name space:(CGSize)space;

@end

NS_ASSUME_NONNULL_END
