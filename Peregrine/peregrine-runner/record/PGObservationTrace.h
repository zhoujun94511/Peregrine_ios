#import <Foundation/Foundation.h>
@class PGStepScreen, PGStepSnapshot, PGOverlayDecision, PGOperate;
NS_ASSUME_NONNULL_BEGIN

// Opt-in local diagnostic data. No device actions, scene policy or authorization.
// A missing footer, a gap, an unsupported record or a rejected frame is not a pass.
@interface PGObservationTrace : NSObject
@property (nonatomic, copy, readonly) NSString *filePath;
@property (nonatomic, assign, readonly) BOOL complete;
@property (nonatomic, copy, readonly, nullable) NSString *lastGateCallID;
- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID;
// Optional smaller total budget; valid values 1...8. Per-segment limits stay fixed.
- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID segmentLimit:(NSUInteger)segmentLimit;
- (void)recordKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime;
- (void)recordScreen:(PGStepScreen *)screen stage:(NSString *)stage uptime:(NSTimeInterval)uptime;
- (void)beginGate:(NSString *)gate screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime;
- (void)endGate:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime;
- (void)recordSnapshot:(PGStepSnapshot *)snapshot screen:(PGStepScreen *)screen reused:(BOOL)reused uptime:(NSTimeInterval)uptime;
- (void)finishAt:(NSTimeInterval)uptime;
+ (NSDictionary *)frameForScreen:(PGStepScreen *)screen;
+ (nullable PGStepScreen *)screenFromFrame:(id)frame error:(NSError * _Nullable * _Nullable)error;
+ (NSDictionary *)fieldsForSnapshot:(PGStepSnapshot *)snapshot;
+ (nullable PGStepSnapshot *)snapshotFromFields:(id)fields error:(NSError * _Nullable * _Nullable)error;
+ (NSDictionary *)fieldsForOperate:(nullable PGOperate *)operate;
+ (NSDictionary *)fieldsForDecision:(PGOverlayDecision *)decision;
@end

// Stateful transport decoder, one instance per run. Expands v2 to the legacy
// v1 logical envelope before semantic replay. Does not certify run success:
// callers must still reject gaps, incomplete/missing footers and unknown kinds.
// References address bounded sources in this same run. The optional structural
// capability adds one raw-structure slot; it does not prove interaction scope.
// With that capability all complete inline containers seed whole slots;
// minimum encoding size only controls whether the writer emits a reference.
@interface PGObservationTraceReader : NSObject
- (nullable NSDictionary *)decodeRecord:(id)record error:(NSError * _Nullable * _Nullable)error;
// Bounded local file adapter. Validates all declared segments before accepting
// completion. Semantic replay must still reject gaps and incomplete footers.
+ (nullable NSArray<NSDictionary *> *)recordsFromFile:(NSString *)path error:(NSError * _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
