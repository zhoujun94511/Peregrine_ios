#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Immutable facts from one public snapshot. generation is an opaque, frame-local
// token, never permission to associate nodes across frames. Raw DFS order and
// elementType (including Sheet) imply no z-order, modality or action eligibility.
@interface PGSnapshotStructure : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSString *generation;
@property (nonatomic, copy, readonly) NSString *status;
@property (nonatomic, copy, readonly) NSArray<NSDictionary<NSString *, id> *> *nodes;
@property (nonatomic, copy, readonly) NSArray<NSString *> *reasons;

// Strictly validates a detached, deeply immutable copy; malformed input is nil.
// frame is [x, y, width, height]; paths use raw indices, e.g. "0/0/1".
+ (nullable instancetype)structureFromFields:(nullable id)fields;
- (NSDictionary<NSString *, id> *)fields;

// Only transport_error and invalid_structure are valid factory reasons.
+ (nullable instancetype)unavailableWithGeneration:(NSString *)generation
                                           reason:(NSString *)reason;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
