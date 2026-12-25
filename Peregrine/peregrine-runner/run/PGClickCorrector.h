#import <XCTest/XCTest.h>
#import "PGBehavior.h"
#import "PGStepScreen.h"

NS_ASSUME_NONNULL_BEGIN
@class PGEventLog;

// Result of correcting one screenshot click with a public snapshot.
@interface PGClickCorrection : NSObject
@property (nonatomic, strong) PGOperate *operate;
@property (nonatomic, copy) NSArray<PGElementNode *> *nodes;
@property (nonatomic, copy, nullable) NSString *pageName;
@property (nonatomic, assign) BOOL outside;
// YES when the snapshot was read. A thrown snapshot stays NO.
@property (nonatomic, assign) BOOL inspected;
@property (nonatomic, assign) BOOL slow;
@property (nonatomic, assign) BOOL corrected;
// Snapshot acquisition failed; separate from the slow/cooldown control flag.
@property (nonatomic, copy, nullable) NSString *failure;
@end

// Asks for a snapshot only when a click has no name or is a thin strip.
@interface PGClickCorrector : NSObject
- (BOOL)allowsCorrectionForOperate:(PGOperate *)operate modelClick:(BOOL)modelClick usePoints:(BOOL)usePoints correctionDone:(BOOL)correctionDone;
- (PGClickCorrection *)correctOperate:(PGOperate *)operate application:(XCUIApplication *)application screen:(PGStepScreen *)screen pixelNodes:(nullable NSArray<PGElementNode *> *)pixelNodes pixelSize:(CGSize)pixelSize;
// Preparation is measured separately from action execution; it can reject a click.
- (PGClickCorrection *)traceCorrectOperate:(PGOperate *)operate application:(XCUIApplication *)application screen:(PGStepScreen *)screen pixelNodes:(nullable NSArray<PGElementNode *> *)pixelNodes pixelSize:(CGSize)pixelSize log:(PGEventLog *)log;
@end

NS_ASSUME_NONNULL_END
