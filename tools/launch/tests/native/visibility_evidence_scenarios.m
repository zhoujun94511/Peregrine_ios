#import "visibility_evidence_scenarios.h"
#import "PGElementTree.h"
#import "PGActionFilter.h"
#import "PGExecutionPolicy.h"
#import "PGTargetBinding.h"
#import "PGOperateSelector.h"
#import "PGVisualControlEvidence.h"
#import "PGSourceDiagnostics.h"
#import "PGOverlayGate.h"
#import "PGOperatePlayer.h"

// Tests compile against the frozen old production: absence is an assertion
// failure, never an unresolved symbol or a skip.
static void VCheck(BOOL condition, NSString *reason)
{ if(!condition) @throw [NSException exceptionWithName:@"VisibilityScenario" reason:reason userInfo:nil]; }
static NSDictionary *VFields(NSString *basis, NSString *state)
{ return @{@"version":@1,@"basis":basis,@"state":state}; }
static NSDictionary *VItem(id visibility, BOOL visible)
{
    NSMutableDictionary *info=[@{@"type":@"Button",@"identifier":@"details",@"label":@"Open details",
        @"visible":@(visible),@"enabled":@YES,@"clickable":@YES,@"interactive":@YES,
        @"rect":@{@"left":@40,@"top":@100,@"width":@100,@"height":@40}} mutableCopy];
    if(visibility) info[@"visibility"]=visibility;
    return @{@"elem_info":info,@"children":@[]};
}
static PGElementNode *VNode(id visibility, BOOL visible)
{ return [PGElementNode nodesFromResult:@[VItem(visibility,visible)]].firstObject; }
static id VObject(PGElementNode *node)
{ return [node respondsToSelector:NSSelectorFromString(@"visibility")] ? [node valueForKey:@"visibility"] : nil; }
static NSString *VDenial(PGElementNode *node, PGOperate *operate)
{
    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    return [policy denialForOperate:operate nodes:@[node] foreground:YES resolveElement:NO];
}
NSArray<NSDictionary *> *PGVisibilityEvidenceScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    void (^scenario)(NSString *,void(^)(void))=^(NSString *name,void(^body)(void)) {
        NSMutableDictionary *row=[@{@"name":[@"visibility_" stringByAppendingString:name],@"passed":@NO} mutableCopy];
        @try { PGResetTestTransport(); body(); row[@"passed"]=@YES; }
        @catch(NSException *e) { row[@"reason"]=e.reason?:e.name; }
        [results addObject:row];
    };
    for(NSString *basis in @[@"public_snapshot",@"uikit_hierarchy",@"pixels"])
        scenario([basis stringByAppendingString:@"_unknown_retained"],^{
            PGElementNode *node=VNode(VFields(basis,@"unknown"),YES);
            VCheck(node!=nil && [VObject(node) respondsToSelector:@selector(fields)] &&
                [[[VObject(node) performSelector:@selector(fields)] objectForKey:@"state"] isEqual:@"unknown"],
                @"source must retain explicit unknown, never turn frame/enabled into visible proof");
            VCheck([PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0],@"unknown candidate must remain available");
            VCheck(VDenial(node,[PGOperate clickOnNode:node])==nil,@"unknown is not a blanket denial");
        });
    scenario(@"legacy_missing_stays_eligible_unknown",^{
        PGElementNode *node=VNode(nil,YES);
        VCheck(VObject(node)==nil && [PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0],@"legacy source remains unknown and eligible");
    });
    scenario(@"not_present_excluded_without_erasing_scene",^{
        PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
        VCheck(![PGActionFilter includeNode:node kind:PGActionFilterEnabled visits:0],@"known source absence must leave ordinary candidates");
        VCheck([PGActionFilter includeNode:node kind:PGActionFilterSceneEvidence visits:0] && node.visible,
            @"action negative must not erase compatibility scene evidence");
    });
    for(NSString *act in @[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"TYPE",@"LONG_PRESS",@"DOUBLE_TAP"])
        scenario([@"command_absence_" stringByAppendingString:act],^{
            PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
            PGOperate *op=[PGOperate clickOnNode:node]; op.act=act;
            if([act isEqual:@"CLICK_ID"]) op.queryIdentifier=node.identifier;
            if([act isEqual:@"CLICK_TEXT"]) op.queryText=node.label;
            VCheck([VDenial(node,op) isEqual:@"source_not_visible"],@"command/case path must not bypass source absence");
        });
    scenario(@"legacy_false_binding_without_geometry",^{
        PGElementNode *node=VNode(nil,NO);
        XCUIApplication *app=[XCUIApplication new]; app.state=XCUIApplicationStateRunningForeground;
        XCUIElement *live=[XCUIElement new]; live.identifier=node.identifier;live.label=node.label;
        live.elementType=XCUIElementTypeButton;live.frame=CGRectMake(40,100,100,40);live.enabled=YES;live.exists=YES;
        PGTestElements=@[live];
        PGTargetBinding *bound=[PGTargetBinding bindNode:node inApplication:app];
        VCheck(bound.element==nil && [bound.reason isEqual:@"source_not_visible"] && PGTestQueryCount==0,
            @"source false must reject before query even when geometry is missing");
    });
    scenario(@"source_absence_binding_without_geometry",^{
        PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
        XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
        PGTargetBinding *bound=[PGTargetBinding bindNode:node inApplication:app];
        VCheck(bound.element==nil && [bound.reason isEqual:@"source_not_visible"] && PGTestQueryCount==0,
            @"new source absence must reject before query independent of geometry");
    });
    scenario(@"negative_not_applied_to_nearby_point",^{
        PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
        PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK",@"pos":@[@10,@20,@1,@1]}];
        VCheck(VDenial(node,op)==nil,@"source absence is target scoped, never a whole screen veto");
    });
    scenario(@"duplicate_source_cannot_manufacture_unique_denial",^{
        PGElementNode *absent=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES),*unknown=VNode(nil,YES);
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        VCheck([policy denialForOperate:[PGOperate clickOnNode:absent] nodes:@[absent,unknown] foreground:YES resolveElement:NO]==nil,
            @"two matching sources cannot be reduced to one by dropping an unknown source");
    });
    for(NSString *act in @[@"CLICK_TEXT",@"CLICK"])
        scenario([@"real_player_substring_negative_" stringByAppendingString:act],^{
            PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
            PGOperate *op=[PGOperate operateFromDictionary:@{@"act":act,@"text":@"Open"}];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;app.frame=CGRectMake(0,0,390,844);
            PGCaseSchedule *cases=[[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]];PGTestSnapshotNodes=@[node];
            PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:@[node] inApp:app cases:cases log:nil timeoutMillis:8000
                resolveElement:YES screen:CGSizeMake(390,844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]];
            VCheck(result==PGOperateResultSkipped && PGTestTapCount==0 && PGTestTextCount==0 && PGTestQueryCount==0 && cases.failCount==0,
                @"real Player substring resolution must not bypass a source negative");
        });
    for(NSString *text in @[@"Button",@"extra value"])
        scenario([@"command_resolver_negative_" stringByAppendingString:text],^{
            PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);node.value=@"some extra value here";
            PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK_TEXT",@"text":text,@"name":@"IgnoredByQuery"}];
            VCheck([VDenial(node,op) isEqual:@"source_not_visible"],@"denial must use actual value/type substring semantics and not a name the resolver ignores");
        });
    scenario(@"ambiguous_query_negative_is_not_unique_visibility",^{
        PGElementNode *absent=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES),*unknown=VNode(nil,YES);
        PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK_TEXT",@"text":@"Open"}];
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        VCheck([[policy denialForOperate:op nodes:@[absent,unknown] foreground:YES resolveElement:YES] isEqual:@"ambiguous_source_visibility"],
            @"ambiguous text cannot choose a known absent firstMatch or pretend source identity was unique");
    });
    for(NSString *basis in @[@"public_snapshot",@"pixels"])
        scenario([@"real_player_unknown_query_" stringByAppendingString:basis],^{
            PGElementNode *node=VNode(VFields(basis,@"unknown"),YES);
            PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK_TEXT",@"text":@"Open"}];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;app.frame=CGRectMake(0,0,390,844);
            PGCaseSchedule *cases=[[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]];PGTestSnapshotNodes=@[node];
            PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:@[node] inApp:app cases:cases log:nil timeoutMillis:8000
                resolveElement:YES screen:CGSizeMake(390,844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]];
            VCheck(result==PGOperateResultSuccess && PGTestTapCount==1 && cases.failCount==0,@"unknown source must retain a limited ordinary coordinate attempt");
        });
    scenario(@"protected_sealed_control_keeps_dedicated_permission",^{
        PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),NO);
        PGOperate *op=[PGOperate clickOnNode:node];
        PGOverlayDecision *decision=[PGOverlayDecision new];decision.action=PGOverlayActionOperate;decision.operate=op;
        PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
        [policy observeDecision:decision scene:@"ad"];
        VCheck([policy denialForOperate:op nodes:@[node] foreground:YES resolveElement:NO]==nil,
            @"ordinary node admission must not replace dedicated gate coordinate permission");
        VCheck([[policy denialForOperate:[PGOperate clickOnNode:node] nodes:@[node] foreground:YES resolveElement:NO] isEqual:@"protected_scene"],
            @"a copied command cannot borrow the gate permit");
    });
    scenario(@"evidence_does_not_change_page_identity",^{
        PGElementNode *legacy=VNode(nil,YES),*unknown=VNode(VFields(@"public_snapshot",@"unknown"),YES);
        VCheck([PGElementNode fingerprintOfNodes:@[legacy]]==[PGElementNode fingerprintOfNodes:@[unknown]],
            @"source capability must not silently change page identity");
    });
    for(NSString *act in @[@"CLICK",@"TYPE",@"LONG_PRESS"])
        scenario([@"real_player_absence_" stringByAppendingString:act],^{
            PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
            PGOperate *op=[PGOperate clickOnNode:node];op.act=act;
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;app.frame=CGRectMake(0,0,390,844);
            PGCaseSchedule *cases=[[PGCaseSchedule alloc] initWithCases:@[@{@"timeout":@120}]];
            PGTestSnapshotNodes=@[node];
            PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:@[node] inApp:app cases:cases log:nil
                timeoutMillis:8000 resolveElement:YES screen:CGSizeMake(390,844) policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO]];
            VCheck(result==PGOperateResultSkipped && PGTestTapCount==0 && PGTestTextCount==0 && PGTestQueryCount==0 &&
                PGTestElementSnapshotCount==0 && cases.failCount==0,@"actual Player must stop before query/injection, without XCTest failure");
        });
    scenario(@"center_point_negative_is_scoped",^{
        PGElementNode *node=VNode(VFields(@"uikit_hierarchy",@"not_present"),YES);
        PGOperate *op=[PGOperate operateFromDictionary:@{@"act":@"CLICK",@"pos":@[@90,@120,@1,@1]}];
        VCheck([VDenial(node,op) isEqual:@"source_not_visible"],@"exact unique source center retains the negative");
    });
    scenario(@"classifier_full_semantics_retained",^{
        NSDictionary *raw=VItem(VFields(@"uikit_hierarchy",@"not_present"),YES);
        NSMutableDictionary *item=[raw mutableCopy],*info=[raw[@"elem_info"] mutableCopy];
        info[@"label"]=@"Subscribe premium $9.99 per month";item[@"elem_info"]=info;
        PGElementNode *node=[PGElementNode nodesFromResult:@[item]].firstObject;
        VCheck(node!=nil && [node.label containsString:@"Subscribe"] && [PGElementNode flattenedNodes:@[node]].count==1,
            @"paywall evidence cannot disappear with action exclusion");
    });
    scenario(@"parent_absence_does_not_poison_child",^{
        NSMutableDictionary *parent=[VItem(VFields(@"uikit_hierarchy",@"not_present"),YES) mutableCopy];
        parent[@"children"]=@[VItem(VFields(@"public_snapshot",@"unknown"),YES)];
        PGElementNode *root=[PGElementNode nodesFromResult:@[parent]].firstObject;
        VCheck(root.children.count==1 && [PGActionFilter includeNode:root.children.firstObject kind:PGActionFilterEnabled visits:0],
            @"non-clipping parent absence must not erase a child with its own unknown evidence");
    });
    for(id invalid in @[@{},NSNull.null,VFields(@"pixels",@"not_present"),VFields(@"public_snapshot",@"visible"),
        @{@"version":@YES,@"basis":@"uikit_hierarchy",@"state":@"unknown"},
        @{@"version":@1.0,@"basis":@"uikit_hierarchy",@"state":@"unknown"}])
        scenario([NSString stringWithFormat:@"invalid_declaration_%lu",(unsigned long)results.count],^{
            VCheck([PGElementNode nodesFromResult:@[VItem(invalid,YES)]].count==0,@"invalid declared evidence must not downgrade to legacy");
        });
    scenario(@"counts_separate_unknown_and_absence",^{
        NSArray *nodes=@[VNode(VFields(@"public_snapshot",@"unknown"),YES),VNode(VFields(@"uikit_hierarchy",@"not_present"),YES),VNode(nil,YES)];
        NSDictionary *fields=[PGSourceDiagnostics observationFieldsForSource:@"snapshot" rawTree:nil nodes:nodes failed:NO durationMillis:1];
        NSDictionary *counts=fields[@"visibility_nodes"];
        VCheck([counts[@"unknown"] isEqual:@2] && [counts[@"not_present"] isEqual:@1] && [counts[@"invalid"] isEqual:@0] &&
            [counts[@"basis"] isEqual:@{@"public_snapshot":@1,@"uikit_hierarchy":@1,@"pixels":@0,@"legacy":@1}],
            @"diagnostics must count source evidence without claiming unique coverage or positive visibility");
    });
    return results;
}
