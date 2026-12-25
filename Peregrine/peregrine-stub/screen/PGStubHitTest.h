#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// Bounded public UIKit point observation. Multiple visible app windows, missing
// attachment, exhausted budget or a throwing custom hitTest remain unknown.
@interface PGStubHitTest : NSObject
- (instancetype)initWithWindows:(NSArray<UIWindow *> *)windows limit:(NSUInteger)limit;
- (nullable NSDictionary *)evidenceForView:(UIView *)view shownFrame:(CGRect)shown;
// Immutable, thread-safe v1 snapshot. Counts eligible helper requests, not tree
// nodes or future tap delivery. Reading this never touches UIKit or spends budget.
// attempts is the consumed probe budget; hit_test_calls counts public calls,
// including throwing ones. Unknown reasons partition unknown requests.
- (NSDictionary *)diagnostics;
@end
NS_ASSUME_NONNULL_END
