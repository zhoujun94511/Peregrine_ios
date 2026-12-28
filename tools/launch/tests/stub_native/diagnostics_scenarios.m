// Literal contract checks against the linked production helper AND stub.m.
// The new API is discovered dynamically so the frozen old sources still build.
#import "PGFakeUIKit.h"
#import "PGStubHitTest.h"
#import "stub.h"

@interface PGStub (HostEntryPoints)
- (NSArray *)elementTree;
- (NSDictionary *)appInfo;
- (NSArray<UIWindow *> *)applicationWindows;
@end
@interface PGTreeStub : PGStub
@property (nonatomic, copy) NSArray<UIWindow *> *hostWindows;
@property (nonatomic) BOOL filterAll;
@end
@implementation PGTreeStub
- (NSArray<UIWindow *> *)applicationWindows { return self.hostWindows; }
- (BOOL)shouldExposeView:(UIView *)view { return !self.filterAll && [super shouldExposeView:view]; }
@end

// This is only a guard-order tripwire, never a diagnostics implementation.
@interface PGNoWindowReadView : UIView @end
@implementation PGNoWindowReadView
- (UIWindow *)window
{ [NSException raise:@"UnexpectedWindowRead" format:@"An earlier guard should have returned"]; return nil; }
@end
@interface PGNoUIKitReadWindow : PGHostWindow
@property (nonatomic) BOOL rejectReads;
@end
@implementation PGNoUIKitReadWindow
- (BOOL)isHidden { if(self.rejectReads) [NSException raise:@"UnexpectedUIKitRead" format:@"hidden"]; return [super isHidden]; }
- (CGFloat)alpha { if(self.rejectReads) [NSException raise:@"UnexpectedUIKitRead" format:@"alpha"]; return [super alpha]; }
- (BOOL)userInteractionEnabled { if(self.rejectReads) [NSException raise:@"UnexpectedUIKitRead" format:@"interaction"]; return [super userInteractionEnabled]; }
- (CGRect)bounds { if(self.rejectReads) [NSException raise:@"UnexpectedUIKitRead" format:@"bounds"]; return [super bounds]; }
@end

static void Check(NSMutableDictionary *d, NSString *label, id actual, id expected)
{
    actual = actual ?: NSNull.null; expected = expected ?: NSNull.null;
    if([actual isKindOfClass:NSData.class]) actual = [actual base64EncodedStringWithOptions:0];
    if([expected isKindOfClass:NSData.class]) expected = [expected base64EncodedStringWithOptions:0];
    [d[@"checks"] addObject:@{@"name":label, @"actual":actual, @"expected":expected,
                              @"passed":@([actual isEqual:expected])}];
}
static CGRect Frame(void) { return CGRectMake(20, 30, 40, 60); }
static PGHostWindow *Window(PGHostView **target)
{
    PGHostWindow *w = [PGHostWindow new]; w.bounds = CGRectMake(0, 0, 300, 500);
    PGHostView *v = [PGHostView new]; [w addSubview:v]; w.transportHit = v;
    if(target) *target = v;
    return w;
}
static NSDictionary *Snapshot(PGStubHitTest *helper, NSMutableDictionary *d)
{
    SEL selector = NSSelectorFromString(@"diagnostics");
    BOOL exists = [helper respondsToSelector:selector];
    Check(d, @"production_has_diagnostics_selector", @(exists), @YES);
    if(!exists) return nil;
    id (*invoke)(id, SEL) = (id (*)(id, SEL))[helper methodForSelector:selector];
    id value = invoke(helper, selector);
    Check(d, @"snapshot_is_dictionary", @([value isKindOfClass:NSDictionary.class]), @YES);
    if(![value isKindOfClass:NSDictionary.class]) return nil;
    [d[@"snapshots"] addObject:value];
    return value;
}
static BOOL Valid(NSDictionary *s)
{
    if(![s isKindOfClass:NSDictionary.class] || ![s[@"version"] isEqual:@1] ||
       ![s[@"scope"] isEqual:@"eligible_probe_requests"] || ![s[@"unknown_reasons"] isKindOfClass:NSDictionary.class]) return NO;
    for(NSString *key in @[@"requests", @"attempts", @"hit_test_calls", @"target", @"blocked", @"unknown", @"limit"])
    {
        id n = s[key];
        if(![n isKindOfClass:NSNumber.class] || [n doubleValue] < 0 || [n doubleValue] != [n unsignedIntegerValue]) return NO;
    }
    NSUInteger reasons = 0;
    NSSet *allowed = [NSSet setWithArray:@[@"off_main", @"no_visible_window", @"multiple_windows", @"context_unavailable",
        @"budget_exhausted", @"detached", @"window_unavailable", @"invalid_geometry", @"outside_window", @"exception"]];
    for(NSString *key in s[@"unknown_reasons"])
    {
        id n = s[@"unknown_reasons"][key];
        if(![allowed containsObject:key] || ![n isKindOfClass:NSNumber.class] ||
           [n doubleValue] < 0 || [n doubleValue] != [n unsignedIntegerValue]) return NO;
        reasons += [n unsignedIntegerValue];
    }
    NSUInteger known = [s[@"target"] unsignedIntegerValue] + [s[@"blocked"] unsignedIntegerValue];
    return [s[@"requests"] unsignedIntegerValue] == known + [s[@"unknown"] unsignedIntegerValue] &&
        reasons == [s[@"unknown"] unsignedIntegerValue] && known <= [s[@"hit_test_calls"] unsignedIntegerValue] &&
        [s[@"hit_test_calls"] unsignedIntegerValue] <= [s[@"attempts"] unsignedIntegerValue] &&
        [s[@"attempts"] unsignedIntegerValue] <= [s[@"requests"] unsignedIntegerValue] &&
        [s[@"attempts"] unsignedIntegerValue] <= [s[@"limit"] unsignedIntegerValue] &&
        [s[@"limit"] unsignedIntegerValue] <= 128;
}
static void Expect(NSMutableDictionary *d, NSDictionary *s, NSUInteger limit, NSUInteger requests,
                   NSUInteger attempts, NSUInteger calls, NSUInteger target, NSUInteger blocked, NSDictionary *reasons)
{
    Check(d, @"snapshot_conservation_and_bounds", @(Valid(s)), @YES);
    Check(d, @"diagnostics_version", s[@"version"], @1);
    Check(d, @"diagnostics_scope", s[@"scope"], @"eligible_probe_requests");
    for(NSString *key in @[@"limit", @"requests", @"attempts", @"hit_test_calls", @"target", @"blocked", @"unknown"])
    {
        NSDictionary *expected = @{@"limit":@(limit), @"requests":@(requests), @"attempts":@(attempts),
            @"hit_test_calls":@(calls), @"target":@(target), @"blocked":@(blocked), @"unknown":@(requests-target-blocked)};
        Check(d, key, s[key], expected[key]);
    }
    // Sparse and zero-filled reason dictionaries are both valid v1 encodings.
    NSMutableDictionary *nonzero = [NSMutableDictionary dictionary];
    for(NSString *key in s[@"unknown_reasons"])
        if([s[@"unknown_reasons"][key] unsignedIntegerValue]) nonzero[key] = s[@"unknown_reasons"][key];
    Check(d, @"exact_unknown_reasons", nonzero, reasons);
}
static void Known(NSMutableDictionary *d, PGStubHitTest *h, UIView *v, BOOL target)
{
    Check(d, @"unchanged_exact_evidence", [h evidenceForView:v shownFrame:Frame()],
          @{@"basis":@"uikit_hit_test", @"point":@[@40,@60], @"reachable":@(target)});
}
static void Unknown(NSMutableDictionary *d, PGStubHitTest *h, UIView *v, CGRect frame)
{ Check(d, @"unknown_remains_nil", [h evidenceForView:v shownFrame:frame], nil); }
static void Wait(dispatch_group_t workers)
{
    if(dispatch_group_wait(workers, dispatch_time(DISPATCH_TIME_NOW, 10*NSEC_PER_SEC)))
    { fprintf(stderr, "diagnostics workers timed out\n"); exit(3); }
}
static void Worker(dispatch_block_t body)
{
    dispatch_group_t workers = dispatch_group_create();
    dispatch_group_async(workers, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ @autoreleasepool { body(); } });
    Wait(workers);
}
static void TreePlacement(NSMutableDictionary *d, NSArray *tree, BOOL first)
{
    for(NSUInteger i=0; i<tree.count; i++)
    {
        NSDictionary *node = tree[i];
        Check(d, @"diagnostics_only_first_outer_root", @(node[@"source_diagnostics"] != nil), @(first && i==0));
        Check(d, @"diagnostics_never_in_elem_info", node[@"elem_info"][@"source_diagnostics"], nil);
        Check(d, @"legacy_tree_keys_kept", @([node[@"elem_info"] isKindOfClass:NSDictionary.class] &&
                                             [node[@"children"] isKindOfClass:NSArray.class]), @YES);
        TreePlacement(d, node[@"children"], NO);
    }
}

NSArray *PGDiagnosticsScenarios(void)
{
    NSMutableArray *rows = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(NSMutableDictionary *)) = ^(NSString *name, void (^body)(NSMutableDictionary *)) {
        NSMutableDictionary *d = [@{@"name":[@"diagnostics_" stringByAppendingString:name],
            @"checks":[NSMutableArray array], @"snapshots":[NSMutableArray array]} mutableCopy];
        @try { body(d); }
        @catch(NSException *e) { Check(d, @"unexpected_exception", e.description, nil); }
        BOOL passed = [d[@"checks"] count] > 0;
        for(NSDictionary *c in d[@"checks"]) passed &= [c[@"passed"] boolValue];
        d[@"passed"] = @(passed); [rows addObject:d];
    };
    scenario(@"empty_snapshot", ^(NSMutableDictionary *d) {
        PGHostWindow *w = Window(NULL); PGStubHitTest *h = [[PGStubHitTest alloc] initWithWindows:@[w] limit:128];
        Expect(d, Snapshot(h,d), 128,0,0,0,0,0,@{});
        Check(d, @"snapshot_does_not_convert", @(w.conversionCalls), @0);
        Check(d, @"snapshot_does_not_hit_test", @(w.hitTestCalls), @0);
    });
    scenario(@"target_and_blocked", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w = Window(&v); PGStubHitTest *h = [[PGStubHitTest alloc] initWithWindows:@[w] limit:3];
        Known(d,h,v,YES); PGHostView *child = [PGHostView new]; [v addSubview:child]; w.transportHit=child;
        Known(d,h,v,YES); PGHostView *other=[PGHostView new]; w.transportHit=other; Known(d,h,v,NO);
        Expect(d,Snapshot(h,d),3,3,3,3,2,1,@{});
    });
    scenario(@"nil_hit_blocked", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); w.transportHit=nil;
        PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1]; Known(d,h,v,NO);
        Expect(d,Snapshot(h,d),1,1,1,1,0,1,@{});
    });
    for(NSString *name in @[@"budget_128_129", @"limit_clamped"])
        scenario(name, ^(NSMutableDictionary *d) {
            PGHostView *v; PGHostWindow *w=Window(&v);
            PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:[name isEqual:@"limit_clamped"] ? NSUIntegerMax : 128];
            for(NSUInteger i=0;i<128;i++) Known(d,h,v,YES);
            Expect(d,Snapshot(h,d),128,128,128,128,128,0,@{});
            Unknown(d,h,v,Frame()); Expect(d,Snapshot(h,d),128,129,128,128,128,0,@{@"budget_exhausted":@1});
            Check(d,@"actual_public_calls_128",@(w.hitTestCalls),@128);
        });
    for(NSString *kind in @[@"outside_window", @"hit_exception", @"conversion_exception", @"ancestry_exception"])
        scenario(kind, ^(NSMutableDictionary *d) {
            PGHostView *v; PGHostWindow *w=Window(&v);
            PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
            w.throwsOnHitTest=[kind isEqual:@"hit_exception"]; w.throwsOnConversion=[kind isEqual:@"conversion_exception"];
            v.throwsOnDescendant=[kind isEqual:@"ancestry_exception"];
            BOOL outside=[kind isEqual:@"outside_window"];
            Unknown(d,h,v,outside ? CGRectMake(400,30,40,60) : Frame());
            NSUInteger calls=(outside || w.throwsOnConversion) ? 0 : 1;
            Expect(d,Snapshot(h,d),1,1,1,calls,0,0,@{outside ? @"outside_window" : @"exception":@1});
            Unknown(d,h,v,Frame());
            Expect(d,Snapshot(h,d),1,2,1,calls,0,0,@{outside ? @"outside_window" : @"exception":@1,@"budget_exhausted":@1});
            Check(d,@"actual_calls_match",@(w.hitTestCalls),@(calls)); Check(d,@"one_conversion",@(w.conversionCalls),@1);
        });
    for(NSString *reason in @[@"no_visible_window", @"multiple_windows"])
        scenario(reason, ^(NSMutableDictionary *d) {
            PGHostWindow *w=Window(NULL);
            NSArray *windows=[reason isEqual:@"multiple_windows"] ? @[w,[PGHostWindow new]] : @[];
            PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:windows limit:0];
            Unknown(d,h,[PGNoWindowReadView new],CGRectNull);
            Expect(d,Snapshot(h,d),0,1,0,0,0,0,@{reason:@1});
        });
    scenario(@"off_main", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        Worker(^{ Check(d,@"real_background_thread",@(NSThread.isMainThread),@NO); Unknown(d,h,[PGNoWindowReadView new],CGRectNull); });
        Expect(d,Snapshot(h,d),1,1,0,0,0,0,@{@"off_main":@1}); Known(d,h,v,YES);
        Expect(d,Snapshot(h,d),1,2,1,1,1,0,@{@"off_main":@1});
    });
    scenario(@"context_unavailable", ^(NSMutableDictionary *d) {
        PGNoUIKitReadWindow *w=[PGNoUIKitReadWindow new]; w.rejectReads=YES; __block PGStubHitTest *h;
        Worker(^{ h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:0];
            Unknown(d,h,[PGNoWindowReadView new],CGRectNull); });
        Unknown(d,h,[PGNoWindowReadView new],CGRectNull);
        Expect(d,Snapshot(h,d),0,2,0,0,0,0,@{@"off_main":@1,@"context_unavailable":@1});
    });
    scenario(@"snapshot_no_uikit", ^(NSMutableDictionary *d) {
        PGNoUIKitReadWindow *w=[PGNoUIKitReadWindow new];
        PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1]; w.rejectReads=YES;
        Expect(d,Snapshot(h,d),1,0,0,0,0,0,@{});
    });
    scenario(@"zero_budget", ^(NSMutableDictionary *d) {
        PGHostWindow *w=Window(NULL); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:0];
        Unknown(d,h,[PGNoWindowReadView new],CGRectNull);
        Expect(d,Snapshot(h,d),0,1,0,0,0,0,@{@"budget_exhausted":@1});
    });
    scenario(@"guard_exception", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        NSString *name=nil;
        @try { [h evidenceForView:[PGNoWindowReadView new] shownFrame:Frame()]; }
        @catch(NSException *e) { name=e.name; }
        Check(d,@"original_guard_exception_still_propagates",name,@"UnexpectedWindowRead");
        Expect(d,Snapshot(h,d),1,1,0,0,0,0,@{@"exception":@1}); Known(d,h,v,YES);
        Expect(d,Snapshot(h,d),1,2,1,1,1,0,@{@"exception":@1});
    });
    scenario(@"guard_order", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        Known(d,h,v,YES); w.hidden=YES;
        Unknown(d,h,[PGNoWindowReadView new],CGRectNull);
        Worker(^{ Unknown(d,h,[PGNoWindowReadView new],CGRectNull); });
        Expect(d,Snapshot(h,d),1,3,1,1,1,0,@{@"budget_exhausted":@1,@"off_main":@1});
        Check(d,@"no_extra_transport",@(w.hitTestCalls),@1);
    });
    scenario(@"detached", ^(NSMutableDictionary *d) {
        PGHostWindow *w=Window(NULL); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1]; w.hidden=YES;
        Unknown(d,h,[UIView new],CGRectNull); w.hidden=NO;
        PGHostView *v=[PGHostView new]; PGHostWindow *other=[PGHostWindow new]; [other addSubview:v]; Unknown(d,h,v,Frame());
        Expect(d,Snapshot(h,d),1,2,0,0,0,0,@{@"detached":@2});
    });
    scenario(@"window_unavailable", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        w.hidden=YES; Unknown(d,h,v,CGRectNull); w.hidden=NO;
        w.alpha=0.01; Unknown(d,h,v,Frame()); w.alpha=1;
        w.userInteractionEnabled=NO; Unknown(d,h,v,Frame()); w.userInteractionEnabled=YES;
        Known(d,h,v,YES); Expect(d,Snapshot(h,d),1,4,1,1,1,0,@{@"window_unavailable":@3});
    });
    scenario(@"invalid_geometry", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        Unknown(d,h,v,CGRectNull); Unknown(d,h,v,CGRectInfinite); Unknown(d,h,v,CGRectMake(NAN,0,2,2));
        Unknown(d,h,v,CGRectMake(0,0,0.5,2)); Known(d,h,v,YES);
        Expect(d,Snapshot(h,d),1,5,1,1,1,0,@{@"invalid_geometry":@4});
    });
    scenario(@"snapshot_immutable", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:1];
        Unknown(d,h,[UIView new],Frame()); NSDictionary *saved=Snapshot(h,d);
        NSData *bytes=saved ? [NSJSONSerialization dataWithJSONObject:saved options:NSJSONWritingSortedKeys error:NULL] : nil;
        Known(d,h,v,YES); Unknown(d,h,v,Frame());
        Expect(d,saved,1,1,0,0,0,0,@{@"detached":@1});
        Expect(d,Snapshot(h,d),1,3,1,1,1,0,@{@"detached":@1,@"budget_exhausted":@1});
        Check(d,@"old_snapshot_bytes_stable",saved ? [NSJSONSerialization dataWithJSONObject:saved options:NSJSONWritingSortedKeys error:NULL] : nil,bytes);
        Check(d,@"outer_immutable",@(![saved isKindOfClass:NSMutableDictionary.class]),@YES);
        Check(d,@"reasons_immutable",@(![saved[@"unknown_reasons"] isKindOfClass:NSMutableDictionary.class]),@YES);
    });
    scenario(@"concurrent_snapshots", ^(NSMutableDictionary *d) {
        PGHostView *v; PGHostWindow *w=Window(&v); PGStubHitTest *h=[[PGStubHitTest alloc] initWithWindows:@[w] limit:128];
        if(!Snapshot(h,d)) return;
        SEL selector=NSSelectorFromString(@"diagnostics");
        id (*invoke)(id,SEL)=(id (*)(id,SEL))[h methodForSelector:selector];
        dispatch_group_t workers=dispatch_group_create(); NSMutableArray *results=[NSMutableArray array];
        for(NSUInteger i=0;i<8;i++) dispatch_group_async(workers,dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{
            @autoreleasepool {
                BOOL valid=YES;
                for(NSUInteger j=0;j<128;j++) {
                    valid &= [h evidenceForView:[PGNoWindowReadView new] shownFrame:Frame()] == nil;
                    valid &= Valid(invoke(h,selector));
                }
                @synchronized(results) { [results addObject:@(valid)]; }
            }
        });
        for(NSUInteger i=0;i<128;i++) { Known(d,h,v,YES); Check(d,@"main_snapshot_consistent",@(Valid(invoke(h,selector))),@YES); }
        Wait(workers); Check(d,@"all_eight_workers_finished",@(results.count),@8);
        for(NSNumber *valid in results) Check(d,@"worker_snapshots_consistent",valid,@YES);
        Expect(d,Snapshot(h,d),128,1152,128,128,128,0,@{@"off_main":@1024});
        Check(d,@"snapshot_never_spends_budget",@(w.hitTestCalls),@128);
    });
    scenario(@"tree_first_root_only", ^(NSMutableDictionary *d) {
        PGTreeStub *stub=[PGTreeStub new]; PGHostWindow *a=Window(NULL), *b=Window(NULL); b.windowLevel=1;
        UIControl *one=[UIControl new], *two=[UIControl new]; one.bounds=Frame(); two.bounds=Frame();
        [a addSubview:one]; [b addSubview:two]; stub.hostWindows=@[a,b];
        NSArray *tree=[stub elementTree]; Check(d,@"two_roots",@(tree.count),@2); TreePlacement(d,tree,YES);
        Expect(d,tree.firstObject[@"source_diagnostics"],128,2,0,0,0,0,@{@"multiple_windows":@2});
        Check(d,@"tree_json_serializable",@([NSJSONSerialization isValidJSONObject:tree]),@YES);
        d[@"tree"]=tree;
    });
    scenario(@"tree_nested_known", ^(NSMutableDictionary *d) {
        PGTreeStub *stub=[PGTreeStub new]; PGHostWindow *w=Window(NULL);
        UIControl *parent=[UIControl new], *child=[UIControl new], *sibling=[UIControl new];
        parent.bounds=Frame(); child.bounds=Frame(); sibling.bounds=Frame();
        [w addSubview:parent]; [parent addSubview:child]; [w addSubview:sibling]; w.transportHit=child;
        stub.hostWindows=@[w]; NSArray *tree=[stub elementTree]; d[@"tree"]=tree; TreePlacement(d,tree,YES);
        Expect(d,tree.firstObject[@"source_diagnostics"],128,3,3,3,2,1,@{});
        NSDictionary *first=tree.firstObject[@"children"][0][@"elem_info"];
        NSDictionary *last=tree.firstObject[@"children"][1][@"elem_info"];
        Check(d,@"parent_evidence_true",first[@"hit_test"][@"reachable"],@YES);
        Check(d,@"sibling_evidence_false",last[@"hit_test"][@"reachable"],@NO);
        Check(d,@"semantic_flags_not_denied_by_diagnostics",last[@"clickable"],@YES);
        Check(d,@"only_original_public_probes",@(w.hitTestCalls),@3);
    });
    for(NSString *name in @[@"tree_empty",@"tree_filtered_empty",@"tree_zero_requests"])
        scenario(name, ^(NSMutableDictionary *d) {
            PGTreeStub *stub=[PGTreeStub new]; PGHostWindow *w=Window(NULL);
            stub.hostWindows=[name isEqual:@"tree_empty"] ? @[] : @[w]; stub.filterAll=[name isEqual:@"tree_filtered_empty"];
            NSArray *tree=[stub elementTree]; d[@"tree"]=tree;
            if([name isEqual:@"tree_zero_requests"]) {
                Check(d,@"nonempty_root_no_eligible_views",@(tree.count),@1); TreePlacement(d,tree,YES);
                Expect(d,tree.firstObject[@"source_diagnostics"],128,0,0,0,0,0,@{});
            } else Check(d,@"empty_stays_empty_array",tree,@[]);
            Check(d,@"no_calls_for_empty_or_ineligible_tree",@(w.hitTestCalls),@0);
        });
    scenario(@"app_capabilities", ^(NSMutableDictionary *d) {
        NSDictionary *info=[[PGStub new] appInfo]; d[@"app_info"]=info;
        Check(d,@"capabilities_only",info[@"source_capabilities"],@{@"hit_test_version":@1,@"diagnostics_version":@1});
        for(NSString *key in @[@"bundle_id",@"name",@"version"]) Check(d,key,@([info[key] isKindOfClass:NSString.class]),@YES);
        Check(d,@"capability_is_not_loaded_proof",info[@"loaded"],nil);
    });
    return rows;
}
