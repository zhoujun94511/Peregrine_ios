#import <XCTest/XCTest.h>
#import "PGBehavior.h"

NS_ASSUME_NONNULL_BEGIN
@class PGElementExclusion;
@class PGSnapshotStructure;

// One public accessibility snapshot for the whole screen.
// This does not require the in-app stub and does not resolve each element.
// The default run screenshots every step and asks this tree to correct a click.
typedef NS_ENUM(NSInteger, PGSnapshotSourceMode) {
    PGSnapshotSourceModeCombined = 0,
    PGSnapshotSourceModeScreenshot = 1,
    PGSnapshotSourceModeSnapshot = 2,
};

@interface PGSnapshotTree : NSObject
+ (PGSnapshotSourceMode)sourceModeInEnvironment:(NSDictionary *)environment;
+ (nullable PGElementNode *)controlCoveringRect:(PGElementRect)rect inNodes:(NSArray<PGElementNode *> *)nodes;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp;
// Structural evidence from the same read, before flattening/pruning. This is
// readiness evidence only; a navigation title never establishes UI ownership.
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly
                                     bodyAvailable:(BOOL * _Nullable)bodyAvailable;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly
                                     bodyAvailable:(BOOL * _Nullable)bodyAvailable
                                         exclusion:(nullable PGElementExclusion *)exclusion;
// Body StaticText ancestry, distinct from the existing readiness strategy.
// Paths refer only to retained noninteractive nodes in this returned array.
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly
                                     bodyAvailable:(BOOL * _Nullable)bodyAvailable
                                         exclusion:(nullable PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> * _Nullable * _Nullable)bodyTextPaths;
// Independent bounded facts from this SAME raw read, before any pruning. This
// is not foreground, modal, visibility or touch-routing authority. nil output
// opts out; old producers/recordings without the field remain unknown. The
// strong output preserves explicit unavailable evidence across a thrown read.
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly
                                     bodyAvailable:(BOOL * _Nullable)bodyAvailable
                                         exclusion:(nullable PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> * _Nullable * _Nullable)bodyTextPaths
                                         structure:(PGSnapshotStructure * _Nullable __strong * _Nullable)structure;
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString * _Nullable * _Nullable)pageName
                                        outsideApp:(BOOL * _Nullable)outsideApp
                                    navigationOnly:(BOOL * _Nullable)navigationOnly
                                     bodyAvailable:(BOOL * _Nullable)bodyAvailable
                                         exclusion:(nullable PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> * _Nullable * _Nullable)bodyTextPaths
                                         structure:(PGSnapshotStructure * _Nullable __strong * _Nullable)structure
                                   keyboardVisible:(BOOL * _Nullable)keyboardVisible
                                      keyboardTopY:(CGFloat * _Nullable)keyboardTopY
                                 keyboardHasSubmit:(BOOL * _Nullable)keyboardHasSubmit;
+ (NSArray<PGElementNode *> *)nodesByAddingHoles:(NSArray<PGElementNode *> *)holes
                                 toSnapshotNodes:(NSArray<PGElementNode *> *)snapshotNodes
                                       pixelSize:(CGSize)pixelSize
                                      screenSize:(CGSize)screenSize;
// Pixel candidates remain unknown; same-generation disabled semantics may veto any overlapping candidate (injection may randomize its point).
+ (NSArray<PGElementNode *> *)pixelNodes:(NSArray<PGElementNode *> *)pixels
        avoidingDisabledInSnapshotNodes:(NSArray<PGElementNode *> *)nodes
                              pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize;
+ (NSDictionary<NSString *, NSNumber *> *)enabledCountsInNodes:(NSArray<PGElementNode *> *)nodes;
@end

NS_ASSUME_NONNULL_END
