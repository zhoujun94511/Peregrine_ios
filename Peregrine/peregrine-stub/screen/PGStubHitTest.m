#import "PGStubHitTest.h"
#include <math.h>

@implementation PGStubHitTest
{
    UIWindow *_window;
    NSUInteger _limit, _reads;
    NSUInteger _requests, _hitTestCalls, _target, _blocked, _unknown;
    NSString *_contextReason;
    NSMutableDictionary<NSString *, NSNumber *> *_unknownReasons;
}
- (instancetype)initWithWindows:(NSArray<UIWindow *> *)windows limit:(NSUInteger)limit
{
    self = [super init];
    if(self)
    {
        _limit = MIN(limit,128);
        _unknownReasons = [NSMutableDictionary dictionary];
        _contextReason = @"context_unavailable";
        if(NSThread.isMainThread)
        {
            NSMutableSet *visible = [NSMutableSet set];
            for(UIWindow *window in windows)
                if(!window.hidden && window.alpha > 0.01) [visible addObject:window];
            if(visible.count == 1) _window = visible.anyObject;
            else _contextReason = visible.count == 0 ? @"no_visible_window" : @"multiple_windows";
        }
    }
    return self;
}
- (NSDictionary *)evidenceForView:(UIView *)view shownFrame:(CGRect)shown
{
    // Serialize a complete request with snapshots so readers never observe half
    // an outcome. Off-main requests still return before any UIKit access.
    @synchronized(self)
    {
        _requests++;
        @try
        {
            // Keep the original short-circuit order and property reads exactly.
            if(!NSThread.isMainThread) return [self unknownForReason:@"off_main"];
            if(_window == nil) return [self unknownForReason:_contextReason];
            if(_reads >= _limit) return [self unknownForReason:@"budget_exhausted"];
            if(view.window != _window) return [self unknownForReason:@"detached"];
            if(_window.hidden || _window.alpha <= 0.01 || !_window.userInteractionEnabled)
                return [self unknownForReason:@"window_unavailable"];
            if(CGRectIsNull(shown) || CGRectIsInfinite(shown) ||
               !isfinite(shown.origin.x) || !isfinite(shown.origin.y) || !isfinite(shown.size.width) || !isfinite(shown.size.height) ||
               shown.size.width < 1 || shown.size.height < 1) return [self unknownForReason:@"invalid_geometry"];
        }
        @catch(NSException *exception)
        {
            // Guard getter exceptions used to propagate; preserve that behavior.
            [self unknownForReason:@"exception"];
            @throw;
        }
        _reads++;
        @try
        {
            CGPoint point = CGPointMake(CGRectGetMidX(shown),CGRectGetMidY(shown));
            CGPoint local = [_window convertPoint:point fromCoordinateSpace:UIScreen.mainScreen.coordinateSpace];
            if(!CGRectContainsPoint(_window.bounds,local)) return [self unknownForReason:@"outside_window"];
            _hitTestCalls++;
            UIView *hit = [_window hitTest:local withEvent:nil];
            BOOL target = hit != nil && [hit isDescendantOfView:view];
            NSDictionary *evidence = @{@"basis":@"uikit_hit_test", @"point":@[@(point.x),@(point.y)], @"reachable":@(target)};
            if(target) _target++; else _blocked++;
            return evidence;
        }
        @catch(NSException *exception) { return [self unknownForReason:@"exception"]; }
    }
}

// Only called while holding the request lock. A missing observation stays nil.
- (NSDictionary *)unknownForReason:(NSString *)reason
{
    _unknown++;
    _unknownReasons[reason] = @([_unknownReasons[reason] unsignedIntegerValue] + 1);
    return nil;
}

- (NSDictionary *)diagnostics
{
    @synchronized(self)
    {
        return @{@"version":@1, @"scope":@"eligible_probe_requests", @"limit":@(_limit),
            @"requests":@(_requests), @"attempts":@(_reads), @"hit_test_calls":@(_hitTestCalls),
            @"target":@(_target), @"blocked":@(_blocked), @"unknown":@(_unknown),
            @"unknown_reasons":[_unknownReasons copy]};
    }
}
@end
