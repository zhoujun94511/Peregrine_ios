#import "source_diagnostics_scenarios.h"
#import "PGElementTree.h"
#import "PGActionFilter.h"
#import <math.h>

@protocol PGSourceDiagnosticsAPI
+ (NSDictionary *)observationFieldsForSource:(NSString *)source rawTree:(id)tree
    nodes:(NSArray *)nodes failed:(BOOL)failed durationMillis:(double)duration;
@end
static void Require(BOOL value, NSString *reason)
{ if(!value) @throw [NSException exceptionWithName:@"SourceDiagnostics" reason:reason userInfo:nil]; }
static NSDictionary *Probe(void)
{ return @{@"version":@1,@"scope":@"eligible_probe_requests",@"requests":@4,@"attempts":@3,@"hit_test_calls":@2,
    @"target":@1,@"blocked":@1,@"unknown":@2,@"unknown_reasons":@{@"outside_window":@1,@"budget_exhausted":@1}}; }
static NSArray *Tree(id probe)
{
    NSMutableDictionary *root=[@{@"elem_info":@{@"type":@"Button",@"label":@"Open details",@"visible":@YES,
        @"enabled":@YES,@"clickable":@YES,@"rect":@{@"left":@20,@"top":@100,@"width":@100,@"height":@44}},@"children":@[]} mutableCopy];
    if(probe) root[@"source_diagnostics"]=probe;
    return @[root];
}
static NSDictionary *Fields(NSString *source,id tree,NSArray *nodes,BOOL failed,double duration)
{
    Class cls=NSClassFromString(@"PGSourceDiagnostics");
    Require(cls!=Nil,@"production source diagnostics component is missing");
    return [(id<PGSourceDiagnosticsAPI>)cls observationFieldsForSource:source rawTree:tree nodes:nodes failed:failed durationMillis:duration];
}
NSArray<NSDictionary *> *PGSourceDiagnosticsScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    void (^run)(NSString *,void(^)(void))=^(NSString *name,void(^body)(void)) {
        @try {body();[results addObject:@{@"name":[@"source_diagnostics_" stringByAppendingString:name],@"passed":@YES}];}
        @catch(NSException *e) {[results addObject:@{@"name":[@"source_diagnostics_" stringByAppendingString:name],@"passed":@NO,@"reason":e.reason?:@"unknown"}];}
    };
    run(@"valid_separate_denominators",^{
        NSArray *tree=Tree(Probe()),*nodes=[PGElementNode nodesFromResult:tree];
        NSDictionary *f=Fields(@"stub",tree,nodes,NO,3.25);
        Require([f[@"source_probe"] isEqual:Probe()],@"preserve validated source request counters");
        Require([f[@"point_nodes"] isEqual:@{@"target":@0,@"blocked":@0,@"unknown":@1}],@"node universe must stay separate from probe requests");
        Require([f[@"stage"] isEqual:@"capture_end"]&&[f[@"read_status"] isEqual:@"available"],@"capture is not final selection");
        Require([f[@"duration_ms"] isEqual:@3.25],@"preserve monotonic duration");
    });
    for(NSString *source in @[@"snapshot",@"corrected",@"screenshot",@"snapshot-outside"]) run(source,^{
        NSArray *nodes=[PGElementNode nodesFromResult:Tree(nil)];
        NSDictionary *f=Fields(source,nil,nodes,NO,0);
        Require([f[@"source_probe_status"] isEqual:@"not_applicable"]&&!f[@"source_probe"],@"non-Stub must not fabricate probes");
        Require([f[@"capability"] isEqual:@"point_probe_not_reported"],@"unknown is not visibility");
    });
    run(@"old_stub_absent",^{
        NSArray *tree=Tree(nil);NSDictionary *f=Fields(@"stub",tree,[PGElementNode nodesFromResult:tree],NO,0);
        Require([f[@"source_probe_status"] isEqual:@"absent"],@"legacy metadata absent is distinct from invalid");
    });
    for(NSString *state in @[@"tree_unavailable",@"tree_empty",@"parsed_empty",@"capture_failed"]) run(state,^{
        id tree=[state isEqual:@"tree_unavailable"]?nil:([state isEqual:@"tree_empty"]?@[]:Tree(Probe()));
        NSDictionary *f=Fields(@"stub",tree,@[],[state isEqual:@"capture_failed"],1);
        Require([f[@"read_status"] isEqual:state],@"unreadable/empty/failed must be explicit");
    });
    NSArray *bad=@[@{@"version":@YES},@{@"version":@2},@{@"version":@1.0},@{@"scope":@"nodes"},@{@"requests":@YES},@{@"requests":@(-1)},
        @{@"requests":@4.5},@{@"requests":@5},@{@"attempts":@129},@{@"hit_test_calls":@4},
        @{@"target":@3,@"blocked":@0,@"unknown":@1,@"unknown_reasons":@{@"exception":@1}},
        @{@"unknown_reasons":@{@"exception":@1}},@{@"unknown_reasons":@{@"exception":@YES,@"outside_window":@1}},
        @{@"unknown_reasons":@{@"":@2}},@{@"unknown_reasons":@[]},@{@"unknown":@(INFINITY)}];
    for(NSUInteger i=0;i<bad.count;i++) run([NSString stringWithFormat:@"invalid_%lu",(unsigned long)i],^{
        NSMutableDictionary *p=[Probe() mutableCopy];[p addEntriesFromDictionary:bad[i]];
        NSArray *tree=Tree(p),*nodes=[PGElementNode nodesFromResult:tree];
        uint64_t before=[PGElementNode fingerprintOfNodes:nodes];
        NSDictionary *f=Fields(@"stub",tree,nodes,NO,0);
        Require([f[@"source_probe_status"] isEqual:@"invalid"]&&!f[@"source_probe"],@"invalid statistics must not become measured zero");
        Require(nodes.count==1&&[PGElementNode fingerprintOfNodes:nodes]==before,@"diagnostics must not mutate or drop semantic nodes");
    });
    run(@"zero_requests",^{
        NSDictionary *p=@{@"version":@1,@"scope":@"eligible_probe_requests",@"requests":@0,@"attempts":@0,@"hit_test_calls":@0,@"target":@0,@"blocked":@0,@"unknown":@0,@"unknown_reasons":@{}};
        NSDictionary *f=Fields(@"stub",Tree(p),@[],NO,0);
        Require([f[@"source_probe_status"] isEqual:@"valid"]&&[f[@"capability"] isEqual:@"source_point_probe"],@"supported zero requests differs from missing support");
    });
    run(@"ambiguous_root_diagnostics",^{
        NSDictionary *f=Fields(@"stub",@[Tree(Probe()).firstObject,Tree(Probe()).firstObject],@[],NO,0);
        Require([f[@"source_probe_status"] isEqual:@"invalid"]&&!f[@"source_probe"],@"two source claims are ambiguous");
    });
    run(@"metadata_on_wrong_root",^{
        NSDictionary *f=Fields(@"stub",@[Tree(nil).firstObject,Tree(Probe()).firstObject],@[],NO,0);
        Require([f[@"source_probe_status"] isEqual:@"invalid"],@"only first root owns envelope metadata");
    });
    run(@"untrusted_extensions_ignored",^{
        NSMutableDictionary *p=[Probe() mutableCopy];p[@"authorization"]=@YES;
        NSDictionary *f=Fields(@"stub",Tree(p),@[],NO,0);
        Require([f[@"source_probe"] isEqual:Probe()],@"extensions cannot add authorization semantics");
    });
    run(@"invalid_duration_is_unknown",^{
        NSDictionary *f=Fields(@"snapshot",nil,@[],NO,NAN);
        Require(f[@"duration_ms"]==NSNull.null&&[NSJSONSerialization isValidJSONObject:f],@"invalid clock is unknown, never zero or malformed JSON");
    });
    run(@"no_mutation_or_authorization",^{
        NSArray *tree=Tree(Probe()),*nodes=[PGElementNode nodesFromResult:tree];
        NSData *before=[NSJSONSerialization dataWithJSONObject:tree options:NSJSONWritingSortedKeys error:nil];
        BOOL eligible=[PGActionFilter includeNode:nodes.firstObject kind:PGActionFilterEnabled visits:0];
        (void)Fields(@"stub",tree,nodes,NO,NAN);
        Require([[NSJSONSerialization dataWithJSONObject:tree options:NSJSONWritingSortedKeys error:nil] isEqual:before]&&[PGActionFilter includeNode:nodes.firstObject kind:PGActionFilterEnabled visits:0]==eligible,@"diagnostics is not an admission policy");
    });
    return results;
}
