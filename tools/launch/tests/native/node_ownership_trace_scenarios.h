// Real codec scenarios compile against the frozen model without implementing
// any production validation or ancestry inference in a fallback.
#import "PGTreeIntegrity.h"
@interface PGTraceOldOwnershipInput : NSObject
@property (nonatomic, copy) NSDictionary *fields;
@end
@implementation PGTraceOldOwnershipInput
@end
static char PGTraceOwnershipInputKey;
static id TraceOwnershipGet(id object, SEL selector) { return objc_getAssociatedObject(object,&PGTraceOwnershipInputKey); }
static void TraceOwnershipSet(id object, SEL selector, id value) { objc_setAssociatedObject(object,&PGTraceOwnershipInputKey,value,OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
static id TraceOwnership(PGElementNode *node)
{ return [node respondsToSelector:NSSelectorFromString(@"ownership")] ? [node valueForKey:@"ownership"] : nil; }
static void TracePutOwnership(PGElementNode *node,id value)
{
    if(![node respondsToSelector:NSSelectorFromString(@"setOwnership:")])
    {
        Class cls=NSClassFromString(@"PGTraceLegacyOwnershipNode");
        if(!cls) {
            cls=objc_allocateClassPair(PGElementNode.class,"PGTraceLegacyOwnershipNode",0);
            class_addMethod(cls,NSSelectorFromString(@"ownership"),(IMP)TraceOwnershipGet,"@@:");
            class_addMethod(cls,NSSelectorFromString(@"setOwnership:"),(IMP)TraceOwnershipSet,"v@:@");
            objc_registerClassPair(cls);
        }
        object_setClass(node,cls);
    }
    [node setValue:value forKey:@"ownership"];
}
static NSDictionary *TraceOwnershipFields(NSString *generation,NSString *path,id owner)
{ return @{@"version":@1,@"basis":@"public_snapshot",@"generation":generation,@"path":path,@"ownerPath":owner?:NSNull.null}; }
static id TraceOwnershipInput(id fields)
{
    Class cls=NSClassFromString(@"PGNodeOwnership"); SEL factory=NSSelectorFromString(@"ownershipFromFields:");
    if([cls respondsToSelector:factory]) return ((id (*)(id,SEL,id))[cls methodForSelector:factory])(cls,factory,fields);
    PGTraceOldOwnershipInput *input=[PGTraceOldOwnershipInput new]; input.fields=fields; return input;
}
static BOOL TraceOwnedBy(id child,id owner)
{
    SEL method=NSSelectorFromString(@"isOwnedBy:");
    return [child respondsToSelector:method] && ((BOOL (*)(id,SEL,id))[child methodForSelector:method])(child,method,owner);
}
static NSMutableDictionary *TraceOwnershipNode(void)
{
    NSMutableDictionary *node=TraceWireNode(5); node[@"nodeVersion"]=@6;
    node[@"ownership"]=TraceOwnershipFields(@"opaque-generation",@"0/1/2",@"0/1");
    return node;
}
static void AddNodeOwnershipTraceScenarios(void (^scenario)(NSString *,void (^)(void)))
{
    for(NSInteger version=1;version<=5;version++)
    {
        scenario([NSString stringWithFormat:@"ownership_legacy_v%ld_exact",(long)version],^{
            NSDictionary *frame=TraceWireFrame(TraceWireNode(version));
            PGStepScreen *decoded=[PGObservationTrace screenFromFrame:frame error:NULL];
            Require(decoded && TraceOwnership(decoded.nodes[0])==nil && [[PGObservationTrace frameForScreen:decoded] isEqual:frame],@"legacy v1-v5 must remain exact and ownership unknown");
        });
        scenario([NSString stringWithFormat:@"ownership_upgrade_v%ld",(long)version],^{
            NSDictionary *frame=TraceWireFrame(TraceWireNode(version)); PGStepScreen *decoded=[PGObservationTrace screenFromFrame:frame error:NULL];
            id evidence=TraceOwnershipInput(TraceOwnershipFields(@"g",@"0/1/2",@"0/1")); TracePutOwnership(decoded.nodes[0],evidence);
            NSDictionary *encoded=[PGObservationTrace frameForScreen:decoded];
            Require([encoded[@"nodes"][0][@"nodeVersion"] isEqual:@6] && [encoded[@"nodes"][0][@"ownership"] isEqual:[evidence valueForKey:@"fields"]],@"encoder must retain supplied ownership and declare v6");
            PGStepScreen *again=[PGObservationTrace screenFromFrame:encoded error:NULL];
            Require(again && [[PGObservationTrace frameForScreen:again] isEqual:encoded],@"v6 upgrade must roundtrip existing optional evidence");
            TracePutOwnership(decoded.nodes[0],nil);
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame],@"removing ownership must restore original legacy schema");
        });
        scenario([NSString stringWithFormat:@"ownership_legacy_v%ld_cannot_smuggle",(long)version],^{
            NSMutableDictionary *node=TraceWireNode(version); node[@"ownership"]=TraceOwnershipFields(@"g",@"0/1",@"0");
            TraceRejectNode(node,@"v1-v5 cannot silently accept ownership");
        });
    }
    // In v6 all three evidence fields are independently optional; explicit
    // null and omitted remain distinguishable across an exact wire roundtrip.
    for(NSUInteger mask=0;mask<8;mask++)
        scenario([NSString stringWithFormat:@"ownership_v6_optional_null_mask_%lu",(unsigned long)mask],^{
            NSMutableDictionary *node=TraceOwnershipNode();
            NSArray *keys=@[@"geometry",@"hit_test",@"visibility"];
            for(NSUInteger i=0;i<keys.count;i++) { if(mask&(1<<i)) node[keys[i]]=NSNull.null; else [node removeObjectForKey:keys[i]]; }
            NSDictionary *frame=TraceWireFrame(node); NSError *error=nil;
            PGStepScreen *decoded=[PGObservationTrace screenFromFrame:frame error:&error];
            Require(decoded && !error && [[TraceOwnership(decoded.nodes[0]) valueForKey:@"fields"] isEqual:node[@"ownership"]],@"valid v6 with missing/null evidence must retain typed ownership");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame],@"v6 must preserve exact missing/null optional fields");
        });
    for(NSNumber *reachable in @[@YES,@NO])
        scenario([NSString stringWithFormat:@"ownership_v6_all_evidence_%@",reachable],^{
            NSMutableDictionary *node=TraceOwnershipNode(); node[@"geometry"]=TraceGeometry(); node[@"hit_test"]=TraceHit(reachable.boolValue); node[@"enabled"]=@NO; node[@"visible"]=@NO;
            NSDictionary *frame=TraceWireFrame(node); PGStepScreen *decoded=[PGObservationTrace screenFromFrame:frame error:NULL];
            Require(decoded && [[PGObservationTrace frameForScreen:decoded] isEqual:frame],@"v6 ownership cannot change enabled, visibility or hit evidence");
        });
    scenario(@"ownership_relation_exact_generation_and_nearest",^{
        id owner=TraceOwnershipInput(TraceOwnershipFields(@"g",@"0/1",nil));
        id child=TraceOwnershipInput(TraceOwnershipFields(@"g",@"0/1/2",@"0/1"));
        Require(TraceOwnedBy(child,owner),@"same generation exact owner path must relate");
        for(id other in @[owner,TraceOwnershipInput(TraceOwnershipFields(@"g",@"0",nil)),TraceOwnershipInput(TraceOwnershipFields(@"other",@"0/1",nil)),TraceOwnershipInput(TraceOwnershipFields(@"g",@"0/10",nil)),NSNull.null])
            if(other!=owner) Require(!TraceOwnedBy(child,other),@"transitive, cross-generation, prefix and untyped owners must fail");
        Require(!TraceOwnedBy(owner,owner) && !TraceOwnedBy(owner,child) && !TraceOwnedBy(child,nil),@"ownership is strict, directed, non-self");
    });
    NSDictionary *badValues=@{
        @"version":@[@YES,@NO,@1.0,@0,@2,@"1",NSNull.null],
        @"basis":@[@"pixels",@"uikit_hierarchy",@"PUBLIC_SNAPSHOT",NSNull.null,@1],
        @"generation":@[@"",NSNull.null,@1,@[],[@"g" stringByPaddingToLength:257 withString:@"g" startingAtIndex:0]],
        @"path":@[@"",@"1/2",@"0/",@"/0",@"0//1",@"0/-1",@"0/+1",@"0/01",@"0/1.0",@"0/١",@"0/a",@"0/1\n",@1,NSNull.null],
        @"ownerPath":@[@"",@"0/1/2",@"0/1/2/3",@"0/10",@"0/2",@"1",@YES,@[],@{}]};
    for(NSString *key in badValues) for(NSUInteger i=0;i<[badValues[key] count];i++)
        scenario([NSString stringWithFormat:@"ownership_invalid_%@_%lu",key,(unsigned long)i],^{
            NSMutableDictionary *node=TraceOwnershipNode(),*fields=[node[@"ownership"] mutableCopy]; fields[key]=badValues[key][i]; node[@"ownership"]=fields;
            TraceRejectNode(node,@"malformed declared ownership must reject entire frame with error");
            Class cls=NSClassFromString(@"PGNodeOwnership");
            if(cls) Require(TraceOwnershipInput(fields)==nil,@"ownership model factory must independently reject malformed fields");
        });
    for(NSString *key in TraceOwnershipFields(@"g",@"0/1/2",@"0/1"))
        scenario([@"ownership_missing_" stringByAppendingString:key],^{
            NSMutableDictionary *node=TraceOwnershipNode(),*fields=[node[@"ownership"] mutableCopy]; [fields removeObjectForKey:key]; node[@"ownership"]=fields;
            TraceRejectNode(node,@"ownership fields must be exact, including null ownerPath");
        });
    for(id bad in @[NSNull.null,@[],@YES,@"owned",@{}])
        scenario([NSString stringWithFormat:@"ownership_shape_%@_%@",[bad class],bad],^{
            NSMutableDictionary *node=TraceOwnershipNode(); node[@"ownership"]=bad; TraceRejectNode(node,@"untyped declared ownership cannot be downgraded to legacy");
        });
    for(NSString *kind in @[@"missing",@"extra",@"extra_evidence",@"float_version",@"hit_no_geometry",@"geometry_mismatch",@"bad_visibility"])
        scenario([@"ownership_v6_reject_" stringByAppendingString:kind],^{
            NSMutableDictionary *node=TraceOwnershipNode();
            if([kind isEqual:@"missing"]) [node removeObjectForKey:@"ownership"];
            else if([kind isEqual:@"extra"]) node[@"future"]=@1;
            else if([kind isEqual:@"extra_evidence"]) { NSMutableDictionary *fields=[node[@"ownership"] mutableCopy]; fields[@"future"]=@1; node[@"ownership"]=fields; }
            else if([kind isEqual:@"float_version"]) node[@"nodeVersion"]=@6.0;
            else if([kind isEqual:@"hit_no_geometry"]) node[@"hit_test"]=TraceHit(YES);
            else if([kind isEqual:@"geometry_mismatch"]) { node[@"geometry"]=TraceGeometry(); node[@"rect"]=@[@11,@40,@100,@60]; }
            else node[@"visibility"]=@{};
            TraceRejectNode(node,@"v6 must validate inherited fields and optional evidence when supplied");
        });
    for(id bad in @[NSNull.null,@{},@"owned",TraceOwnershipFields(@"g",@"0/1",@"0")])
        scenario([NSString stringWithFormat:@"ownership_encoder_untyped_%@_%@",[bad class],bad],^{
            PGStepScreen *screen=Screen(Home(),@"Ownership",1); TracePutOwnership(screen.nodes[0],bad);
            NSDictionary *frame=[PGObservationTrace frameForScreen:screen];
            Require([frame[@"complete"] isEqual:@NO] && [frame[@"reason"] isEqual:@"invalid_node_ownership"],@"encoder must reject untyped model ownership");
        });
    scenario(@"ownership_encoder_invalid_instance",^{
        Class cls=NSClassFromString(@"PGNodeOwnership"); PGStepScreen *screen=Screen(Home(),@"Ownership",1);
        TracePutOwnership(screen.nodes[0],cls?[cls new]:[PGTraceOldOwnershipInput new]);
        Require([[PGObservationTrace frameForScreen:screen][@"complete"] isEqual:@NO],@"default initialized ownership cannot be laundered");
    });
    scenario(@"ownership_factory_freezes_mutable_strings",^{
        NSMutableString *generation=[@"g" mutableCopy],*path=[@"0/1/2" mutableCopy],*owner=[@"0/1" mutableCopy];
        NSMutableDictionary *fields=[TraceOwnershipFields(generation,path,owner) mutableCopy]; id input=TraceOwnershipInput(fields);
        [generation appendString:@"x"]; [path appendString:@"/3"]; [owner appendString:@"/2"]; [fields removeAllObjects];
        Require([[input valueForKey:@"fields"] isEqual:TraceOwnershipFields(@"g",@"0/1/2",@"0/1")],@"typed ownership must freeze all incoming identity strings");
    });
    scenario(@"ownership_convenience_factory",^{
        Class cls=NSClassFromString(@"PGNodeOwnership"); SEL factory=NSSelectorFromString(@"ownershipWithGeneration:path:ownerPath:");
        Require([cls respondsToSelector:factory],@"shared convenience API must exist");
        id value=((id (*)(id,SEL,id,id,id))[cls methodForSelector:factory])(cls,factory,@"g",@"0/1",nil);
        Require([[value valueForKey:@"fields"] isEqual:TraceOwnershipFields(@"g",@"0/1",nil)],@"nil ownerPath must encode explicit null");
        Require(((id (*)(id,SEL,id,id,id))[cls methodForSelector:factory])(cls,factory,@"g",@"0/1",@"0/1")==nil,@"convenience API must enforce strict ancestry");
    });

    scenario(@"ownership_parser_preserves_valid_and_legacy",^{
        NSMutableDictionary *info=[@{@"type":@"StaticText",@"label":@"Caption",@"enabled":@NO,@"visible":@YES,
            @"rect":@{@"left":@10,@"top":@40,@"width":@100,@"height":@60}} mutableCopy];
        PGElementNode *legacy=[PGElementNode nodesFromResult:@[@{@"elem_info":info}]].firstObject;
        Require(legacy && TraceOwnership(legacy)==nil,@"missing declared ownership must remain nil");
        info[@"ownership"]=TraceOwnershipFields(@"g",@"0/1/2",@"0/1");
        NSArray *nodes=[PGElementNode nodesFromResult:@[@{@"elem_info":info}]];
        Require(nodes.count==1 && [[TraceOwnership(nodes[0]) valueForKey:@"fields"] isEqual:info[@"ownership"]],@"parser must retain validated typed ownership");
        PGElementNode *node=nodes[0];
        Require(!node.clickable && !node.interactive && [node.enabled isEqual:@NO],@"ownership cannot promote or enable a parsed label");
        [PGElementNode assignPaths:nodes parentPath:@"changed-action-path"];
        Require([[TraceOwnership(node) valueForKey:@"fields"] isEqual:info[@"ownership"]],@"normalized path reassignment cannot alter raw ancestry");
        PGStepScreen *decoded=[PGObservationTrace screenFromFrame:[PGObservationTrace frameForScreen:Screen(nodes,@"Ownership.Parser",1)] error:NULL];
        Require(decoded && [[TraceOwnership(decoded.nodes[0]) valueForKey:@"fields"] isEqual:info[@"ownership"]],@"parser evidence must survive production codec");
    });
    for(id bad in @[NSNull.null,@{},@"owned",TraceOwnershipFields(@"g",@"0/1",@"0/1")])
        scenario([NSString stringWithFormat:@"ownership_parser_rejects_%@_%@",[bad class],bad],^{
            NSDictionary *good=@{@"elem_info":@{@"type":@"Button",@"label":@"Continue"}};
            PGTreeIntegrity *integrity=nil;
            NSArray<PGElementNode *> *nodes=[PGElementNode nodesFromResult:@[@{@"elem_info":@{@"type":@"Image",@"ownership":bad},@"children":@[good]},good] integrity:&integrity];
            Require(nodes.count==1 && [nodes[0].type isEqual:@"Button"],@"malformed declared ownership must reject its subtree, retaining diagnostic siblings");
            NSDictionary *fields=[integrity valueForKey:@"fields"];
            Require([fields[@"status"] isEqual:@"invalid"] && [fields[@"rejected_subtrees"] isEqual:@1] && fields.count==5,@"parser rejection must retain a valid invalid-integrity report");
        });
    scenario(@"ownership_bounds_and_opaque_generation",^{
        NSMutableArray *parts=[NSMutableArray arrayWithObject:@"0"];
        for(NSUInteger i=1;i<64;i++) [parts addObject:@"1"];
        NSString *path=[parts componentsJoinedByString:@"/"],*generation=[@" \nopaque/世代" stringByPaddingToLength:256 withString:@"x" startingAtIndex:0];
        id value=TraceOwnershipInput(TraceOwnershipFields(generation,path,@"0"));
        Require([[value valueForKey:@"fields"] isEqual:TraceOwnershipFields(generation,path,@"0")],@"valid bounded paths and opaque generation must remain exact");
        Class cls=NSClassFromString(@"PGNodeOwnership"); Require(cls!=Nil,@"ownership model must exist");
        Require(TraceOwnershipInput(TraceOwnershipFields(@"g",[path stringByAppendingString:@"/1"],nil))==nil,@"over-depth ownership must fail");
        Require(TraceOwnershipInput(TraceOwnershipFields(@"g",[@"0/" stringByAppendingString:[@"1" stringByPaddingToLength:21 withString:@"1" startingAtIndex:0]],nil))==nil,@"overlong raw index must fail");
        NSString *longPath=[@"0/1" stringByPaddingToLength:1025 withString:@"/1" startingAtIndex:0];
        Require(TraceOwnershipInput(TraceOwnershipFields(@"g",longPath,nil))==nil,@"overlong path must fail");
    });
    scenario(@"ownership_v6_mixed_nested_tree",^{
        NSMutableDictionary *root=TraceWireNode(1),*child=TraceOwnershipNode(); child[@"children"]=NSNull.null; root[@"children"]=@[child];
        NSMutableDictionary *frame=TraceWireFrame(root); frame[@"nodes"]=@[root,TraceWireNode(2),TraceWireNode(3),TraceWireNode(4),TraceWireNode(5)]; frame[@"pixelNodes"]=@[TraceWireNode(2)];
        PGStepScreen *decoded=[PGObservationTrace screenFromFrame:frame error:NULL];
        Require(decoded && TraceOwnership(decoded.nodes[0])==nil && TraceOwnership(decoded.nodes[0].children[0])!=nil && TraceOwnership(decoded.pixelNodes[0])==nil,@"mixed tree must retain ownership only on declared v6 nodes");
        Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame],@"mixed v1-v6 semantic/pixel nodes and null children must remain exact");
    });
    for(NSString *key in TraceOwnershipNode())
    {
        if([@[@"geometry",@"hit_test",@"visibility"] containsObject:key]) continue;
        scenario([@"ownership_v6_required_" stringByAppendingString:key],^{
            NSMutableDictionary *node=TraceOwnershipNode(); [node removeObjectForKey:key];
            TraceRejectNode(node,@"v6 must enforce every inherited and ownership required field");
        });
    }
    NSDictionary *invalidOptional=@{@"geometry":@[@YES,@[],@{}],@"hit_test":@[@NO,@[],@{}],@"visibility":@[@YES,@[],@{}]};
    for(NSString *key in invalidOptional) for(NSUInteger i=0;i<[invalidOptional[key] count];i++)
        scenario([NSString stringWithFormat:@"ownership_v6_optional_invalid_%@_%lu",key,(unsigned long)i],^{
            NSMutableDictionary *node=TraceOwnershipNode(); node[key]=invalidOptional[key][i];
            TraceRejectNode(node,@"optional non-null evidence must still be validated");
        });

    scenario(@"ownership_writer_freezes_source_evidence",^{
        PGStepScreen *screen=Screen(Home(),@"Ownership",1); NSDictionary *fields=TraceOwnershipFields(@"g",@"0/1/2",@"0/1");
        TracePutOwnership(screen.nodes[0],TraceOwnershipInput(fields));
        WriterCheck(^(PGObservationTrace *trace) {
            [trace recordScreen:screen stage:@"capture_end" uptime:100]; TracePutOwnership(screen.nodes[0],nil);
        },^(NSArray *records,NSUInteger bytes) {
            Require([records[1][@"payload"][@"frame"][@"nodes"][0][@"ownership"] isEqual:fields],@"queued writer must freeze source identity before replacement");
            Require([records.lastObject[@"payload"][@"complete"] boolValue],@"valid ownership writer run must be complete");
        });
    });
}
static NSDictionary *NodeOwnershipTraceWhitebox(void)
{
    NSMutableArray *results=[NSMutableArray new];
    AddNodeOwnershipTraceScenarios(^(NSString *name,void (^body)(void)) {
        @try { body(); [results addObject:@{@"name":name,@"passed":@YES}]; }
        @catch(NSException *e) { [results addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason?:e.name}]; }
    });
    BOOL passed=YES; for(NSDictionary *row in results) if(![row[@"passed"] boolValue]) passed=NO;
    return @{@"passed":@(passed),@"scenarios":results,@"mode":@"node_ownership_codec",@"fixture_provenance":@"host constructed codec inputs; production trace codec; no device"};
}
