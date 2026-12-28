// Links PGStubHitTest.m itself. Assertions are literal expectations, not a
// replacement implementation. Only PGFakeUIKit supplies platform boundaries.
#import "PGFakeUIKit.h"
#import "PGStubHitTest.h"
#import <dispatch/dispatch.h>
#include <float.h>
#include <math.h>
#include <stdio.h>
extern NSArray *PGDiagnosticsScenarios(void);

@interface PGHitRig : NSObject
@property (nonatomic, strong) PGHostWindow *window;
@property (nonatomic, strong) PGHostView *target;
@property (nonatomic, strong) PGStubHitTest *helper;
@end
@implementation PGHitRig
- (instancetype)init
{
    if((self = [super init]))
    {
        _window = [PGHostWindow new];
        _window.bounds = CGRectMake(0, 0, 300, 500);
        _target = [PGHostView new];
        [_window addSubview:_target];
        _window.transportHit = _target;
    }
    return self;
}
@end

static id Number(CGFloat n)
{
    if(isnan(n)) return @"NaN";
    if(isinf(n)) return n > 0 ? @"+Infinity" : @"-Infinity";
    return @(n);
}
static NSArray *PGPointArray(CGPoint p) { return @[Number(p.x), Number(p.y)]; }
static NSArray *PGRectArray(CGRect r) { return @[Number(r.origin.x), Number(r.origin.y), Number(r.size.width), Number(r.size.height)]; }
static CGRect Frame(void) { return CGRectMake(20, 30, 40, 60); } // center = (40,60)

static void Equal(NSMutableDictionary *record, NSString *label, id actual, id expected)
{
    actual = actual ?: NSNull.null; expected = expected ?: NSNull.null;
    [record[@"checks"] addObject:@{@"name": label, @"actual": actual,
        @"expected": expected, @"passed": @([actual isEqual:expected])}];
}
static void Init(PGHitRig *rig, NSArray<UIWindow *> *windows, NSUInteger limit, NSMutableDictionary *record)
{
    NSMutableArray *inputs = [NSMutableArray array];
    for(UIWindow *window in windows)
        [inputs addObject:@{@"identity": window == rig.window ? @"selected" : @"other",
            @"hidden": @(window.hidden), @"alpha": Number(window.alpha),
            @"interaction": @(window.userInteractionEnabled)}];
    record[@"initialization"] = @{@"windows": inputs, @"limit": @(limit), @"main_thread": @(NSThread.isMainThread)};
    rig.helper = [[PGStubHitTest alloc] initWithWindows:windows limit:limit];
}
static NSDictionary *Probe(PGHitRig *rig, UIView *view, CGRect frame, NSMutableDictionary *record)
{
    if(rig.helper == nil) Init(rig, @[rig.window], 128, record);
    NSDictionary *evidence = [rig.helper evidenceForView:view shownFrame:frame];
    PGHostWindow *w = rig.window;
    [record[@"queries"] addObject:@{@"shown_frame": PGRectArray(frame), @"main_thread": @(NSThread.isMainThread),
        @"attached_to_selected": @(view.window == w), @"window_bounds": PGRectArray(w.bounds),
        @"window_hidden": @(w.hidden), @"window_alpha": Number(w.alpha),
        @"window_interaction": @(w.userInteractionEnabled),
        @"window_to_screen": @[Number(w.windowToScreen.a), Number(w.windowToScreen.b), Number(w.windowToScreen.c),
                               Number(w.windowToScreen.d), Number(w.windowToScreen.tx), Number(w.windowToScreen.ty)],
        @"window_screen_is_main": @(w.screen == UIScreen.mainScreen),
        @"evidence": evidence ?: (id)NSNull.null,
        @"conversion_calls": @(w.conversionCalls), @"hit_test_calls": @(w.hitTestCalls),
        @"conversion_source_is_main": @(w.lastSourceSpace == UIScreen.mainScreen.coordinateSpace),
        @"conversion_source_is_window_screen": @(w.lastSourceSpace == w.screen.coordinateSpace),
        @"screen_point": w.conversionCalls ? PGPointArray(w.lastScreenPoint) : (id)NSNull.null,
        @"local_point": w.hitTestCalls ? PGPointArray(w.lastLocalPoint) : (id)NSNull.null,
        @"event_was_nil": w.hitTestCalls ? @(w.lastEventWasNil) : (id)NSNull.null}];
    return evidence;
}
static void Known(NSMutableDictionary *record, NSDictionary *value, NSArray *point, BOOL reachable)
{
    Equal(record, @"exact_public_evidence", value, @{@"basis": @"uikit_hit_test", @"point": point, @"reachable": @(reachable)});
}
static void Counts(PGHitRig *rig, NSMutableDictionary *record, NSUInteger conversions, NSUInteger hits)
{
    Equal(record, @"conversion_calls", @(rig.window.conversionCalls), @(conversions));
    Equal(record, @"public_hit_test_calls", @(rig.window.hitTestCalls), @(hits));
}
static void UnknownWithoutTransport(PGHitRig *rig, NSMutableDictionary *record)
{
    Equal(record, @"unknown_is_nil_not_reachable_false", Probe(rig, rig.target, Frame(), record), nil);
    Counts(rig, record, 0, 0);
}
static void OnWorker(NSMutableDictionary *record, dispatch_block_t body)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *failure = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        @autoreleasepool
        {
            @try { body(); }
            @catch(NSException *exception) { failure = exception.description; }
            dispatch_semaphore_signal(done);
        }
    });
    // A hung worker terminates this executable; partial stdout/stderr is still
    // captured by Python. Never read shared fixture state after a timed-out wait.
    if(dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) != 0)
    {
        fprintf(stderr, "off-main fixture timed out\n");
        exit(3);
    }
    Equal(record, @"worker_did_not_throw", failure, nil);
}

int main(void)
{
    @autoreleasepool
    {
        NSMutableArray *scenarios = [NSMutableArray array];
        void (^scenario)(NSString *, void (^)(PGHitRig *, NSMutableDictionary *)) =
        ^(NSString *name, void (^body)(PGHitRig *, NSMutableDictionary *)) {
            NSMutableDictionary *record = [@{@"name": name, @"checks": [NSMutableArray array],
                @"queries": [NSMutableArray array]} mutableCopy];
            @try { body([PGHitRig new], record); }
            @catch(NSException *exception)
            {
                Equal(record, @"unexpected_exception", exception.description, nil);
            }
            BOOL passed = [record[@"checks"] count] > 0;
            for(NSDictionary *check in record[@"checks"]) passed &= [check[@"passed"] boolValue];
            record[@"passed"] = @(passed);
            [scenarios addObject:record];
        };

        scenario(@"single_visible_attached_self_hit", ^(PGHitRig *r, NSMutableDictionary *d) {
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            Counts(r, d, 1, 1);
            Equal(d, @"source_is_main_screen_space", @(r.window.lastSourceSpace == UIScreen.mainScreen.coordinateSpace), @YES);
            Equal(d, @"public_event_is_nil", @(r.window.lastEventWasNil), @YES);
            Equal(d, @"ancestry_queried_on_hit", @(r.target.descendantCalls), @1);
        });
        scenario(@"descendant_hit", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostView *child = [PGHostView new]; [r.target addSubview:child]; r.window.transportHit = child;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            Equal(d, @"child_ancestry_queried", @(child.descendantCalls), @1);
        });
        scenario(@"deep_descendant_hit", ^(PGHitRig *r, NSMutableDictionary *d) {
            UIView *child = [UIView new]; PGHostView *grandchild = [PGHostView new];
            [r.target addSubview:child]; [child addSubview:grandchild]; r.window.transportHit = grandchild;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
        });
        scenario(@"other_sibling_hit_is_false", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostView *other = [PGHostView new]; [r.window addSubview:other]; r.window.transportHit = other;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], NO); Counts(r, d, 1, 1);
        });
        scenario(@"ancestor_hit_is_false", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.transportHit = r.window;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], NO);
        });
        scenario(@"detached_other_hit_is_false", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostView *other = [PGHostView new]; r.window.transportHit = other;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], NO);
        });
        scenario(@"nil_hit_is_known_false", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.transportHit = nil;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], NO); Counts(r, d, 1, 1);
            Equal(d, @"nil_does_not_query_target_ancestry", @(r.target.descendantCalls), @0);
        });
        scenario(@"window_itself_is_attached", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.transportHit = r.window;
            Known(d, Probe(r, r.window, Frame(), d), @[@40, @60], YES);
        });
        scenario(@"detached_target_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.target = [PGHostView new]; UnknownWithoutTransport(r, d);
        });
        scenario(@"different_window_attachment_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostWindow *other = [PGHostWindow new]; [other addSubview:r.target]; UnknownWithoutTransport(r, d);
        });
        scenario(@"no_windows_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[], 128, d); UnknownWithoutTransport(r, d);
        });
        scenario(@"multiple_visible_windows_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window, [PGHostWindow new]], 128, d); UnknownWithoutTransport(r, d);
        });
        scenario(@"disabled_second_window_still_ambiguous", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostWindow *other = [PGHostWindow new]; other.userInteractionEnabled = NO;
            Init(r, @[r.window, other], 128, d); UnknownWithoutTransport(r, d);
        });
        scenario(@"duplicate_window_identity_deduplicated", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window, r.window, r.window], 128, d);
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES); Counts(r, d, 1, 1);
        });
        scenario(@"duplicates_do_not_hide_other_window", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window, r.window, [PGHostWindow new]], 128, d); UnknownWithoutTransport(r, d);
        });
        scenario(@"hidden_second_window_ignored", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostWindow *other = [PGHostWindow new]; other.hidden = YES;
            Init(r, @[other, r.window], 128, d); Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
        });
        scenario(@"transparent_second_window_ignored", ^(PGHitRig *r, NSMutableDictionary *d) {
            PGHostWindow *other = [PGHostWindow new]; other.alpha = 0.01;
            Init(r, @[r.window, other], 128, d); Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
        });
        scenario(@"hidden_only_window_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.hidden = YES; UnknownWithoutTransport(r, d);
        });
        for(NSNumber *alpha in @[@0, @0.01, @(-1)])
            scenario([@"single_window_alpha_rejected_" stringByAppendingString:alpha.stringValue], ^(PGHitRig *r, NSMutableDictionary *d) {
                r.window.alpha = alpha.doubleValue; UnknownWithoutTransport(r, d);
            });
        scenario(@"single_window_alpha_above_threshold", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.alpha = 0.010001; Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
        });
        for(NSString *change in @[@"hidden", @"alpha", @"disabled"])
            scenario([@"selected_window_becomes_" stringByAppendingString:change], ^(PGHitRig *r, NSMutableDictionary *d) {
                Init(r, @[r.window], 1, d);
                if([change isEqual:@"hidden"]) r.window.hidden = YES;
                if([change isEqual:@"alpha"]) r.window.alpha = 0.01;
                if([change isEqual:@"disabled"]) r.window.userInteractionEnabled = NO;
                UnknownWithoutTransport(r, d);
                r.window.hidden = NO; r.window.alpha = 1; r.window.userInteractionEnabled = YES;
                Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            });

        scenario(@"limit_zero", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 0, d); UnknownWithoutTransport(r, d); UnknownWithoutTransport(r, d);
        });
        scenario(@"limit_one", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 1, d); Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            Equal(d, @"next_read_unknown", Probe(r, r.target, Frame(), d), nil); Counts(r, d, 1, 1);
        });
        for(NSString *name in @[@"limit_128", @"limit_above_128_clamped"])
            scenario(name, ^(PGHitRig *r, NSMutableDictionary *d) {
                Init(r, @[r.window], [name isEqual:@"limit_128"] ? 128 : NSUIntegerMax, d);
                for(NSUInteger i = 0; i < 130; i++)
                {
                    NSDictionary *value = Probe(r, r.target, Frame(), d);
                    if(i < 128) Known(d, value, @[@40, @60], YES);
                    else Equal(d, @"exhausted_budget_unknown", value, nil);
                }
                Counts(r, d, 128, 128);
            });
        scenario(@"budget_shared_across_views", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 2, d);
            PGHostView *child = [PGHostView new]; [r.target addSubview:child]; r.window.transportHit = child;
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            Known(d, Probe(r, child, Frame(), d), @[@40, @60], YES);
            Equal(d, @"shared_budget_exhausted", Probe(r, r.target, Frame(), d), nil); Counts(r, d, 2, 2);
        });
        scenario(@"helpers_have_independent_budgets", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 1, d); Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
            r.helper = [[PGStubHitTest alloc] initWithWindows:@[r.window] limit:1];
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES); Counts(r, d, 2, 2);
        });
        for(NSString *kind in @[@"nil_hit", @"other_hit", @"hit_exception", @"conversion_exception", @"ancestry_exception", @"outside_bounds"])
            scenario([kind stringByAppendingString:@"_consumes_budget"], ^(PGHitRig *r, NSMutableDictionary *d) {
                Init(r, @[r.window], 1, d);
                PGHostView *other = [PGHostView new];
                if([kind isEqual:@"nil_hit"]) r.window.transportHit = nil;
                if([kind isEqual:@"other_hit"]) r.window.transportHit = other;
                r.window.throwsOnHitTest = [kind isEqual:@"hit_exception"];
                r.window.throwsOnConversion = [kind isEqual:@"conversion_exception"];
                r.target.throwsOnDescendant = [kind isEqual:@"ancestry_exception"];
                CGRect frame = [kind isEqual:@"outside_bounds"] ? CGRectMake(400, 30, 40, 60) : Frame();
                NSDictionary *value = Probe(r, r.target, frame, d);
                if([kind isEqual:@"nil_hit"] || [kind isEqual:@"other_hit"]) Known(d, value, @[@40, @60], NO);
                else Equal(d, @"exception_or_outside_unknown", value, nil);
                r.window.throwsOnHitTest = NO; r.window.throwsOnConversion = NO;
                r.target.throwsOnDescendant = NO; r.window.transportHit = r.target;
                Equal(d, @"no_retry_after_budget_spent", Probe(r, r.target, Frame(), d), nil);
                Counts(r, d, 1, ([kind isEqual:@"conversion_exception"] || [kind isEqual:@"outside_bounds"]) ? 0 : 1);
            });

        NSArray *invalidFrames = @[
            @{@"name": @"zero_width", @"rect": @[@20, @30, @0, @60]},
            @{@"name": @"zero_height", @"rect": @[@20, @30, @40, @0]},
            @{@"name": @"negative_width", @"rect": @[@20, @30, @(-2), @60]},
            @{@"name": @"negative_height", @"rect": @[@20, @30, @40, @(-2)]},
            @{@"name": @"subpixel_width", @"rect": @[@20, @30, @0.999, @60]},
            @{@"name": @"subpixel_height", @"rect": @[@20, @30, @40, @0.999]}];
        for(NSDictionary *invalid in invalidFrames)
            scenario([@"invalid_frame_" stringByAppendingString:invalid[@"name"]], ^(PGHitRig *r, NSMutableDictionary *d) {
                NSArray *v = invalid[@"rect"]; Init(r, @[r.window], 1, d);
                CGRect frame = CGRectMake([v[0] doubleValue], [v[1] doubleValue], [v[2] doubleValue], [v[3] doubleValue]);
                Equal(d, @"invalid_unknown", Probe(r, r.target, frame, d), nil); Counts(r, d, 0, 0);
                Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES); Counts(r, d, 1, 1);
            });
        NSArray *fields = @[@"x", @"y", @"width", @"height"];
        const CGFloat values[] = {NAN, INFINITY, -INFINITY};
        NSArray *labels = @[@"nan", @"positive_infinity", @"negative_infinity"];
        for(NSUInteger field = 0; field < fields.count; field++)
            for(NSUInteger value = 0; value < labels.count; value++)
            {
                CGFloat invalid = values[value];
                scenario([NSString stringWithFormat:@"nonfinite_%@_%@", fields[field], labels[value]], ^(PGHitRig *r, NSMutableDictionary *d) {
                    CGFloat parts[] = {20, 30, 40, 60}; parts[field] = invalid;
                    Init(r, @[r.window], 1, d);
                    Equal(d, @"nonfinite_unknown", Probe(r, r.target, CGRectMake(parts[0], parts[1], parts[2], parts[3]), d), nil);
                    Counts(r, d, 0, 0); Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
                });
            }
        for(NSString *name in @[@"null", @"infinite"])
            scenario([@"invalid_frame_cgrect_" stringByAppendingString:name], ^(PGHitRig *r, NSMutableDictionary *d) {
                CGRect invalid = [name isEqual:@"null"] ? CGRectNull : CGRectInfinite;
                if([name isEqual:@"infinite"])
                    Equal(d, @"coregraphics_recognizes_infinite_sentinel", @(CGRectIsInfinite(invalid)), @YES);
                Equal(d, @"invalid_cgrect_unknown", Probe(r, r.target, invalid, d), nil);
                Counts(r, d, 0, 0);
            });
        scenario(@"minimum_one_by_one_frame", ^(PGHitRig *r, NSMutableDictionary *d) {
            Known(d, Probe(r, r.target, CGRectMake(20, 30, 1, 1), d), @[@20.5, @30.5], YES);
        });
        scenario(@"fractional_midpoint_preserved", ^(PGHitRig *r, NSMutableDictionary *d) {
            Known(d, Probe(r, r.target, CGRectMake(20.25, 30.5, 40.5, 60.5), d), @[@40.5, @60.75], YES);
        });
        scenario(@"finite_midpoint_overflow_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            Equal(d, @"overflow_never_hits", Probe(r, r.target, CGRectMake(DBL_MAX, 30, DBL_MAX, 60), d), nil);
            Counts(r, d, 1, 0);
        });
        NSArray *outside = @[
            @{@"name": @"left", @"rect": @[@(-3), @20, @2, @2]},
            @{@"name": @"top", @"rect": @[@20, @(-3), @2, @2]},
            @{@"name": @"right_edge", @"rect": @[@299, @20, @2, @2]},
            @{@"name": @"bottom_edge", @"rect": @[@20, @499, @2, @2]}];
        for(NSDictionary *item in outside)
            scenario([@"outside_bounds_" stringByAppendingString:item[@"name"]], ^(PGHitRig *r, NSMutableDictionary *d) {
                NSArray *v = item[@"rect"];
                Equal(d, @"outside_unknown_not_false", Probe(r, r.target, CGRectMake([v[0] doubleValue], [v[1] doubleValue], 2, 2), d), nil);
                Counts(r, d, 1, 0);
            });
        scenario(@"bounds_min_edge_included", ^(PGHitRig *r, NSMutableDictionary *d) {
            Known(d, Probe(r, r.target, CGRectMake(-1, -1, 2, 2), d), @[@0, @0], YES);
        });
        scenario(@"bounds_just_inside_max_edge", ^(PGHitRig *r, NSMutableDictionary *d) {
            Known(d, Probe(r, r.target, CGRectMake(298, 498, 2, 2), d), @[@299, @499], YES);
        });
        scenario(@"window_translation_conversion", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.windowToScreen = CGAffineTransformMakeTranslation(100, 200);
            Known(d, Probe(r, r.target, CGRectMake(120, 230, 40, 60), d), @[@140, @260], YES);
            Equal(d, @"hit_receives_local_point", PGPointArray(r.window.lastLocalPoint), @[@40, @60]);
            Equal(d, @"convert_receives_screen_point", PGPointArray(r.window.lastScreenPoint), @[@140, @260]);
        });
        scenario(@"window_scaled_conversion", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.windowToScreen = CGAffineTransformMake(2, 0, 0, 2, 100, 200);
            Known(d, Probe(r, r.target, CGRectMake(160, 300, 40, 40), d), @[@180, @320], YES);
            Equal(d, @"scaled_local_point", PGPointArray(r.window.lastLocalPoint), @[@40, @60]);
        });
        scenario(@"conversion_can_move_point_outside", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.windowToScreen = CGAffineTransformMakeTranslation(100, 200);
            Equal(d, @"screen_inside_but_local_outside_unknown", Probe(r, r.target, Frame(), d), nil); Counts(r, d, 1, 0);
        });
        scenario(@"nonzero_window_bounds_origin", ^(PGHitRig *r, NSMutableDictionary *d) {
            r.window.bounds = CGRectMake(30, 50, 300, 500);
            r.window.windowToScreen = CGAffineTransformMakeTranslation(100, 200);
            Known(d, Probe(r, r.target, CGRectMake(120, 230, 40, 60), d), @[@140, @260], YES);
            Equal(d, @"point_checked_in_nonzero_bounds", PGPointArray(r.window.lastLocalPoint), @[@40, @60]);
        });
        scenario(@"window_screen_space_differs_from_main", ^(PGHitRig *r, NSMutableDictionary *d) {
            // Production's caller uses mainScreen coordinates (stub.m's
            // screenRectOfView:). A window's screen is a separate boundary.
            r.window.screen = PGHostMakeScreen(CGAffineTransformMakeTranslation(1000, 2000));
            r.window.windowToScreen = CGAffineTransformMakeTranslation(100, 200);
            Known(d, Probe(r, r.target, CGRectMake(1120, 2230, 40, 60), d), @[@1140, @2260], YES);
            Equal(d, @"source_space_is_main", @(r.window.lastSourceSpace == UIScreen.mainScreen.coordinateSpace), @YES);
            Equal(d, @"source_space_is_not_window_screen", @(r.window.lastSourceSpace == r.window.screen.coordinateSpace), @NO);
            Equal(d, @"cross_screen_local_point", PGPointArray(r.window.lastLocalPoint), @[@40, @60]);
        });
        scenario(@"detached_rejection_does_not_spend_budget", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 1, d); PGHostView *detached = [PGHostView new];
            Equal(d, @"detached_unknown", Probe(r, detached, Frame(), d), nil); Counts(r, d, 0, 0);
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES);
        });
        scenario(@"off_main_initialization_unknown_on_main", ^(PGHitRig *r, NSMutableDictionary *d) {
            OnWorker(d, ^{ Equal(d, @"real_worker_thread", @(NSThread.isMainThread), @NO); Init(r, @[r.window], 1, d); });
            UnknownWithoutTransport(r, d);
        });
        scenario(@"off_main_probe_unknown_without_spending_budget", ^(PGHitRig *r, NSMutableDictionary *d) {
            Init(r, @[r.window], 1, d);
            OnWorker(d, ^{ Equal(d, @"real_worker_thread", @(NSThread.isMainThread), @NO); UnknownWithoutTransport(r, d); });
            Known(d, Probe(r, r.target, Frame(), d), @[@40, @60], YES); Counts(r, d, 1, 1);
        });
        scenario(@"off_main_initialization_and_probe_unknown", ^(PGHitRig *r, NSMutableDictionary *d) {
            OnWorker(d, ^{ Equal(d, @"real_worker_thread", @(NSThread.isMainThread), @NO); Init(r, @[r.window], 128, d); UnknownWithoutTransport(r, d); });
        });

        [scenarios addObjectsFromArray:PGDiagnosticsScenarios()];
        NSUInteger passed = 0;
        for(NSDictionary *record in scenarios) passed += [record[@"passed"] boolValue];
        NSDictionary *output = @{@"scope": @"macOS host; fake UIKit boundaries; actual PGStubHitTest.m; not real UIKit validation",
            @"scenarios": scenarios, @"scenario_count": @(scenarios.count), @"passed_count": @(passed),
            @"failed_count": @(scenarios.count - passed)};
        NSError *error = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:output options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:&error];
        if(data == nil) { fprintf(stderr, "%s\n", error.description.UTF8String); return 2; }
        fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout);
        return passed == scenarios.count ? 0 : 1;
    }
}
