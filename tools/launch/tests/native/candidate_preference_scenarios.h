#import "PGObservationTrace.h"
#import "PGGestureMix.h"
@interface PGOperateSelector (PGCandidatePreferenceTest)
- (NSString *)keyForNode:(PGElementNode *)node;
@end
// Remove only random stall exploration; all production scoring, eligibility,
// Model/Choice, readiness and execution decisions still run unchanged.
@interface PGCandidateDeterministicSelector : PGOperateSelector
@end
@implementation PGCandidateDeterministicSelector
- (void)setStallExploration:(double)value { [super setStallExploration:0]; }
@end

// Only the observation/clock/XCTest transport is substituted. The production
// trace decoder, gates, Choice/Model/Selector, Readiness and Player are real.
static PGTargetReadinessStatus CPPrepare(PGElementNode *node, PGStepScreen *screen, NSString **reason)
{
    PGTargetReadiness *readiness=[PGTargetReadiness new];
    readiness.eventHandler=^(NSDictionary *row) { if([row[@"phase"] isEqual:@"cancelled"]) *reason=row[@"reason"]; };
    return [readiness prepareOperate:[PGOperate clickOnNode:node] sourceNodes:screen.nodes observedNodes:screen.nodes
        activity:screen.activity readable:YES now:1];
}
static void CPBias(PGModel *model, PGStepScreen *screen, PGElementNode *bad, PGElementNode *good)
{
    [model.selector setValue:screen.activity forKey:@"activity"];
    NSMutableDictionary *memory=[model.selector valueForKey:@"memory"];
    for(PGElementNode *node in [PGElementNode flattenedNodes:screen.nodes])
    {
        id entry=[NSClassFromString(@"PGActionMemory") new];
        [entry setValue:@1 forKey:@"visits"];
        [entry setValue:@(node==bad?1e8:(node==good?1e6:0)) forKey:@"value"];
        memory[[model.selector keyForNode:node]]=entry;
    }
}
static NSArray *CPCandidatePreferenceScenarios(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_CANDIDATE_PREFERENCE_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *results=[NSMutableArray new];
    for(NSString *mode in @[@"recorded_duplicate_image",@"recorded_independent_cover",@"recorded_after_cooldown",
        @"fresh_changed_geometry",@"pixel_boundary",@"protected_boundary",@"source_boundary",
        @"target_filter_respected",@"blacklist_respected",@"nonpoint_type",@"nonpoint_scroll",@"nonpoint_drag",@"geometry_before_exhaustion",
        @"unknown_boundary",@"unread_boundary",@"verification_boundary",@"final_binding_changed",@"same_objects_new_observation",@"bounded_large_tree",
        @"beyond_prefix_grace",@"point_context_released",@"nonpoint_with_failure"])
    {
        PGResetTestTransport(); NSString *directory=[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        PGPreparationLog *log=[[PGPreparationLog alloc] initWithDirectory:directory];
        @try {
            Check(fixture[@"cases"]!=nil,@"Exact real-device candidate fixtures must be configured");
            BOOL cover=[mode isEqual:@"recorded_independent_cover"];
            NSDictionary *record=fixture[@"cases"][cover?1:0]; NSError *error=nil;
            PGStepScreen *screen=[PGObservationTrace screenFromFrame:record[@"frame"] error:&error];
            Check(screen!=nil && error==nil,@"Real normalized frame must pass the production codec before selection");
            PGElementNode *bad=nil,*good=nil;NSArray *rect=record[@"preparation_failure"][@"target"];
            for(PGElementNode *node in screen.nodes)
                if(node.rect.left==[rect[0] integerValue] && node.rect.top==[rect[1] integerValue] &&
                   node.rect.width==[rect[2] integerValue] && node.rect.height==[rect[3] integerValue]) bad=node;
            Check(bad!=nil,@"Recorded failed candidate must still be in the exact source frame");
            NSString *why=nil;Check(CPPrepare(bad,screen,&why)==PGTargetReadinessCancelled &&
                [why isEqual:record[@"preparation_failure"][@"reason"]],@"Exact saved production rejection must reproduce before any bias or preference");
            for(PGElementNode *node in screen.nodes)
            {
                if(![@[@"Button",@"Image",@"Icon"] containsObject:node.type] || node.label.length==0) continue;
                why=nil;if(CPPrepare(node,screen,&why)==PGTargetReadinessWait) {good=node;break;}
            }
            Check(good!=nil && good!=bad,@"The exact failing frame must also offer a point candidate that passes existing first-observation checks");
            __block NSTimeInterval clock=NSProcessInfo.processInfo.systemUptime;log.clock=^NSTimeInterval{return clock;};
            PGModel *model=[PGModel new];model.skipRestart=YES;
            [model setValue:[PGCandidateDeterministicSelector new] forKey:@"selector"];
            PGExplorationFeedback *feedback=[[PGExplorationFeedback alloc] initWithModel:model log:log clock:^NSTimeInterval{return clock;}];
            XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGOverlayDecision *decision=[[PGOverlayGate new] decisionForScreen:screen application:app];
            Check(decision.action==PGOverlayActionNone,@"Saved reward list must be admitted by the actual gate, not assumed ordinary");
            if([mode isEqual:@"bounded_large_tree"] || [mode isEqual:@"beyond_prefix_grace"])
            {
                NSMutableArray *nodes=[NSMutableArray new];
                for(NSInteger i=0;i<65;i++)
                {
                    PGElementNode *image=Node(@"Repeated decorative image",(i%10)*35);
                    image.type=@"Image";image.rect=(PGElementRect){(i%10)*35,80+(i/10)*40,25,25};[nodes addObject:image];
                }
                PGElementNode *safe=Node(@"Continue ordinary flow",20);safe.rect=(PGElementRect){20,500,80,44};[nodes addObject:safe];
                PGElementNode *cover=nil;
                if([mode isEqual:@"beyond_prefix_grace"])
                {
                    cover=Node(@"Independent disabled cover",20);cover.enabled=@NO;cover.rect=safe.rect;[nodes addObject:cover];
                }
                [PGElementNode assignPaths:nodes parentPath:@""];screen.nodes=nodes;Observe(feedback,screen);CPBias(model,screen,nodes[0],safe);
                if(cover != nil)
                {
                    model.selector.target=safe.label;PGOperate *failed=Choice(model,screen);model.selector.target=nil;
                    Check([feedback prepareOperate:failed screen:screen]==PGTargetReadinessCancelled,@"The tail candidate must initially be covered");
                    [feedback finishStep];clock+=5;cover.rect=(PGElementRect){300,700,80,44};Observe(feedback,screen);CPBias(model,screen,nodes[0],safe);
                    Check([feedback recoveryForSignature:@"unchanged" guard:[PGBlockRecovery new] allowsRestart:NO]==nil,
                        @"An unchecked tail candidate must keep one bounded selection opportunity before old-budget recovery");
                }
                PGOperate *op=Choice(model,screen);
                Check([op.actionID isEqual:[model.selector keyForNode:safe]],@"Preview budget must not discard an eligible control beyond the checked prefix");
                Check([feedback prepareOperate:op screen:screen]==PGTargetReadinessWait && PGTestTapCount==0,
                    @"Unchecked candidates retain original eligibility, never an execution shortcut");
                BOOL measured=NO;for(NSDictionary *row in log.rows) if([row[@"event_type"] isEqual:@"candidate_preparation"])
                {measured=YES;Check([row[@"checked_count"] integerValue]<=64 && [row[@"observation_preview_count"] integerValue]<=64,@"Large-tree preference work must be bounded across query and selection together");}
                Check(measured,@"Large-tree decision needs measured preference evidence");
            }
            else if([mode isEqual:@"point_context_released"])
            {
                Observe(feedback,screen);PGOperateSelector *selector=model.selector;
                Check([selector hasPreparationOpportunityForNodes:screen.nodes activity:screen.activity],@"Current ordinary source should offer candidates");
                [feedback interrupt];
                Check(![selector hasPreparationOpportunityForNodes:screen.nodes activity:screen.activity],@"Unknown/cleared context cannot be mistaken for a checked safe opportunity");
                Observe(feedback,screen);feedback=nil;
                Check(![selector hasPreparationOpportunityForNodes:screen.nodes activity:screen.activity],@"A retained selector must not invent a preparation opportunity after Feedback is released");
            }
            else if([mode isEqual:@"nonpoint_with_failure"])
            {
                screen=Screen(NO);Observe(feedback,screen);PGOperate *failed=Choice(model,screen);
                Check([feedback prepareOperate:failed screen:screen]==PGTargetReadinessCancelled,@"Real covered target primes failure history");
                [feedback finishStep];clock+=.1;Observe(feedback,screen);
                model.selector.gestures=[[PGGestureMix alloc] initWithRatios:@{@"SWIPE":@0,@"PINCH":@0,@"LONG_PRESS":@0,@"DOUBLE_TAP":@0,@"DRAG":@1}];
                __block NSInteger calls=0;
                NSString *(^check)(PGElementNode *,NSString *)=[model.selector.nodePreparationRejection copy];
                model.selector.nodePreparationRejection=^NSString *(PGElementNode *node,NSString *act){calls++;return check(node,act);};
                Check(![model.selector hasPreparationOpportunityForNodes:screen.nodes activity:screen.activity],@"Pure nonpoint gesture mix has no CLICK preparation opportunity");
                model.selector.nodeEligibility=nil;PGOperate *drag=Choice(model,screen);
                Check([drag.act isEqual:@"DRAG"] && [feedback prepareOperate:drag screen:screen]==PGTargetReadinessReady,@"Failure history must not convert DRAG to point preparation");
                Check(calls==0,@"Nonpoint-only opportunity query and selection must not spend the preview budget");
            }
            else if([mode isEqual:@"geometry_before_exhaustion"])
            {
                screen=Screen(NO);Observe(feedback,screen);PGOperate *failed=Choice(model,screen);
                Check([feedback prepareOperate:failed screen:screen]==PGTargetReadinessCancelled,@"Prime a real covered-target failure");
                [feedback finishStep];clock+=5;
                // Same semantics and activity, only the independent cover moves.
                screen.nodes[1].rect=(PGElementRect){220,200,80,44};Observe(feedback,screen);
                PGBlockRecovery *guard=[PGBlockRecovery new];
                Check([feedback recoveryForSignature:@"unchanged" guard:guard allowsRestart:NO]==nil,
                    @"A newly preparable target gets one real attempt before the old budget returns BACK");
                PGOperate *fresh=Choice(model,screen);
                Check([feedback prepareOperate:fresh screen:screen]==PGTargetReadinessWait,@"Geometry opportunity still waits for stability");
                [feedback finishStep];clock+=.2;Observe(feedback,screen);
                Check([feedback prepareOperate:fresh screen:screen]==PGTargetReadinessReady,@"The one opportunity completes only after a second observation");
                // If it never executes, another changed rectangle cannot grant
                // a fresh grace or erase the original failed episode.
                [feedback finishStep];clock+=.2;screen.nodes[1].rect=(PGElementRect){230,200,80,44};Observe(feedback,screen);
                Check([[feedback recoveryForSignature:@"unchanged" guard:guard allowsRestart:NO].recoverySource isEqual:@"preparation_budget"],
                    @"Geometry churn must not renew the single failure-episode opportunity");
            }
            else if([mode hasPrefix:@"nonpoint_"])
            {
                PGElementNode *target=Node(@"Input",220);target.identifier=@"generic-input";
                if([mode isEqual:@"nonpoint_type"]) target.type=@"TextField";
                if([mode isEqual:@"nonpoint_scroll"]) {target.type=@"ScrollView";target.scrollable=YES;}
                if([mode isEqual:@"nonpoint_drag"])
                {
                    model.selector.gestures=[[PGGestureMix alloc] initWithRatios:@{@"SWIPE":@0,@"PINCH":@0,@"LONG_PRESS":@0,@"DOUBLE_TAP":@0,@"DRAG":@1}];
                    target=bad;
                }
                if(target!=bad) screen.nodes=[screen.nodes arrayByAddingObject:target];
                Observe(feedback,screen);CPBias(model,screen,bad,target);
                if(target!=bad) // Prefer the nonpoint target over other point candidates after the bad one is deferred.
                { id mem=[[model.selector valueForKey:@"memory"] objectForKey:[model.selector keyForNode:target]];[mem setValue:@2e8 forKey:@"value"]; }
                PGOperate *op=Choice(model,screen);
                NSString *expected=[mode isEqual:@"nonpoint_type"]?@"TYPE":([mode isEqual:@"nonpoint_scroll"]?@"SWIPE_UP":@"DRAG");
                Check([op.act isEqual:expected],[NSString stringWithFormat:@"Preparation preference must preserve TYPE, scroll and DRAG construction; got %@ %@ expected %@",op.act,op.actionID,expected]);
            }
            else
            {
                Observe(feedback,screen);CPBias(model,screen,bad,good);
                if([mode isEqual:@"fresh_changed_geometry"])
                {
                    // Remove the ambiguity/occlusion in a genuinely new semantic
                    // observation. Reusing node objects must not preserve old rejection.
                    screen.nodes=@[bad];bad.ownership=nil;clock+=5;Observe(feedback,screen);CPBias(model,screen,bad,nil);
                }
                if([mode isEqual:@"pixel_boundary"]) {screen.usePoints=NO;Observe(feedback,screen);}
                if([mode isEqual:@"unknown_boundary"]) {screen.source=@"unknown";Observe(feedback,screen);}
                if([mode isEqual:@"unread_boundary"]) {screen.hierarchyUnread=YES;Observe(feedback,screen);}
                if([mode isEqual:@"verification_boundary"]) [feedback holdForRecoveryVerification];
                if([mode isEqual:@"same_objects_new_observation"])
                {
                    // Populate the old rejection, then reuse the exact objects
                    // with fresh semantics. Cache may live for one capture only.
                    PGOperate *old=Choice(model,screen);[model discardLatestOperate];
                    Check(old!=nil,@"Old observation must reach selection before cache invalidation");
                    bad.label=@"Unique control after content update";bad.rect=(PGElementRect){5,5,10,10};bad.ownership=nil;
                    why=nil;Check(CPPrepare(bad,screen,&why)==PGTargetReadinessWait,@"Updated control must genuinely pass current preparation");
                    clock+=.2;Observe(feedback,screen);CPBias(model,screen,bad,good);
                }
                if([mode isEqual:@"source_boundary"]) {screen.source=@"stub";screen.nodes=@[bad];Observe(feedback,screen);CPBias(model,screen,bad,nil);}
                if([mode isEqual:@"protected_boundary"])
                {
                    PGOverlayDecision *protected=[PGOverlayDecision new];protected.action=PGOverlayActionOperate;protected.outcomeScene=@"paywall";
                    [feedback observeProtectedDecision:protected];
                }
                if([mode isEqual:@"target_filter_respected"]) model.selector.target=bad.label;
                if([mode isEqual:@"blacklist_respected"]) [model.selector blacklistActionID:[model.selector keyForNode:good]];
                if([mode isEqual:@"recorded_after_cooldown"]) {clock+=5;Observe(feedback,screen);}
                // A boundary drops shared ordinary identity together with its
                // preview. Bias the current identity, not the expired key.
                if([@[@"pixel_boundary",@"protected_boundary",@"unknown_boundary",@"unread_boundary",@"verification_boundary"] containsObject:mode])
                    CPBias(model,screen,bad,good);
                PGOperate *op=Choice(model,screen);
                if([@[@"fresh_changed_geometry",@"pixel_boundary",@"protected_boundary",@"source_boundary",@"target_filter_respected",
                    @"unknown_boundary",@"unread_boundary",@"verification_boundary",@"same_objects_new_observation"] containsObject:mode])
                    Check([op.actionID isEqual:[model.selector keyForNode:bad]],@"New observation/boundary or explicit target filtering must not inherit old preference or bypass hard constraints");
                else if([mode isEqual:@"blacklist_respected"])
                    Check(![op.actionID isEqual:[model.selector keyForNode:good]],@"Preparation preference cannot resurrect a blacklisted safe target");
                else
                {
                    Check([op.actionID isEqual:[model.selector keyForNode:good]],@"Existing preparation constraints must outrank an impossible image/control even when its learned score is much higher");
                    for(NSDictionary *row in log.rows) Check(![row[@"event_type"] isEqual:@"target_readiness"] &&
                        ![row[@"event_type"] isEqual:@"preparation_budget"],@"Preview cannot emit a formal wait/cancel or consume preparation budget");
                    Check([feedback prepareOperate:op screen:screen]==PGTargetReadinessWait && !op.exactTarget && PGTestTapCount==0,
                        @"Preference does not authorize injection or skip first-observation waiting");
                    [feedback finishStep];clock+=.2;Observe(feedback,screen);
                    Check(feedback.pendingOperate==op && [feedback prepareOperate:op screen:screen]==PGTargetReadinessReady,
                        @"The actual retained ordinary plan must still pass the second observation");
                    XCUIElement *live=[XCUIElement new];live.exists=YES;live.enabled=YES;
                    live.elementType=[good.type isEqual:@"Image"]?XCUIElementTypeImage:([good.type isEqual:@"Icon"]?XCUIElementTypeIcon:XCUIElementTypeButton);
                    live.identifier=good.identifier ?: @"";live.label=good.label ?: @"";live.value=good.value ?: @"";
                    BOOL changed=[mode isEqual:@"final_binding_changed"];
                    live.frame=CGRectMake(good.rect.left+(changed?1000:0),good.rect.top,good.rect.width,good.rect.height);
                    PGTestElements=@[live];PGTestSnapshotNodes=screen.nodes;
                    PGExecutionReceipt *receipt=nil;
                    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:1000
                        resolveElement:YES screen:screen.screenSize policy:[[PGExecutionPolicy alloc] initWithAllowsRestart:NO] receipt:&receipt];
                    Check(changed ? (result==PGOperateResultTargetNotFound && !receipt.injectionAttempted && PGTestTapCount==0) :
                        (result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestTapCount==1),
                        @"Only a stable selected target that survives fresh public binding may reach Player injection");
                    [feedback noteExecution:op result:result screen:screen receipt:receipt];
                }
                if([mode isEqual:@"protected_boundary"])
                {
                    PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];[policy holdForScene:@"paywall"];
                    PGExecutionReceipt *receipt=nil;
                    PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:screen.nodes inApp:app cases:nil log:log timeoutMillis:1000
                        resolveElement:YES screen:screen.screenSize policy:policy receipt:&receipt];
                    Check(result==PGOperateResultSkipped && !receipt.injectionAttempted && PGTestTapCount==0,@"Protected policy must reject any stale/direct ordinary plan");
                }
            }
            Check(model.selector.storedStepCount<=([mode isEqual:@"same_objects_new_observation"]?2:1),@"Preview must not consume model visits or create extra choices");
            [results addObject:@{@"name":[@"candidate_preference_" stringByAppendingString:mode],@"passed":@YES,@"events":log.rows?:@[]}];
        } @catch(NSException *e) { [results addObject:@{@"name":[@"candidate_preference_" stringByAppendingString:mode],@"passed":@NO,@"reason":e.reason?:e.name}]; }
        [log finish];[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    }
    return results;
}
