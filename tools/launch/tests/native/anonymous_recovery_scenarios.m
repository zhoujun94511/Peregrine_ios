#import "anonymous_recovery_scenarios.h"
#import "PGRecoveryProbe.h"
#import "PGRecoveryLedger.h"
#import "PGEventLog.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"
#import "PGObservationTrace.h"
#import "PGTreeIntegrity.h"
#import "PGVisibilityEvidence.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"

// Only the clock/device transport is replaced. Production Probe, Ledger,
// decoding and anomaly aggregation run unchanged, including on frozen sources.
@interface PGAnonymousClockLog : PGEventLog
@property NSTimeInterval clock;
@property NSMutableArray<NSDictionary *> *recorded;
@property NSDictionary *metrics;
@end
@implementation PGAnonymousClockLog
- (NSTimeInterval)currentUptime { return self.clock; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    [super recordEventType:type fields:fields];
    if(!self.recorded) self.recorded = [NSMutableArray array];
    NSMutableDictionary *row = [fields mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"event_type"] = type; row[@"uptime"] = @(self.clock); [self.recorded addObject:row];
}
@end
@interface PGAnonymousScreen : PGStepScreen
@property PGStepSnapshot *fixtureSnapshot;
@end
@implementation PGAnonymousScreen
- (PGStepSnapshot *)capturedSnapshot { return self.fixtureSnapshot; }
@end
static void Require(BOOL ok, NSString *reason)
{ if(!ok) @throw [NSException exceptionWithName:@"AnonymousRecovery" reason:reason userInfo:nil]; }
static PGElementNode *Node(NSString *type, NSString *label, BOOL interactive)
{
    PGElementNode *node=[PGElementNode new]; node.type=type; node.label=label; node.identifier=@""; node.value=@"";
    node.children=@[]; node.visible=YES; node.enabled=@YES; node.clickable=interactive; node.interactive=interactive;
    node.rect=(PGElementRect){30,220,160,50}; return node;
}
static PGAnonymousScreen *Screen(void)
{
    PGAnonymousScreen *s=[PGAnonymousScreen new]; s.nodes=@[Node(@"StaticText",@"A general article heading",NO),
        Node(@"StaticText",@"Independent article content, without an accessible button name.",NO),Node(@"Image",@"",YES)];
    s.source=@"snapshot"; s.usePoints=YES; s.hierarchyInspected=YES; s.screenSize=CGSizeMake(390,844);
    s.fixtureSnapshot=[PGStepSnapshot new]; s.fixtureSnapshot.nodes=s.nodes; s.fixtureSnapshot.navigationOnly=@NO;
    s.fixtureSnapshot.bodyAvailable=YES; [PGElementNode assignPaths:s.nodes parentPath:@""];
    if([s.fixtureSnapshot respondsToSelector:NSSelectorFromString(@"bodyTextPaths")])
        [s.fixtureSnapshot setValue:@[s.nodes[0].path,s.nodes[1].path] forKey:@"bodyTextPaths"];
    return s;
}
static PGOverlayDecision *Decision(NSString *scene)
{
    PGOverlayDecision *d=[PGOverlayDecision new];
    if(![scene isEqual:@"ordinary"]) { d.action=PGOverlayActionOperate; d.outcomeScene=scene; }
    return d;
}
static void Observe(PGRecoveryProbe *p, PGAnonymousClockLog *log, PGAnonymousScreen *s, NSString *scene, NSTimeInterval at)
{
    log.clock=at+0.001; s.captureStartedAt=at; s.observationID=NSUUID.UUID.UUIDString;
    s.fixtureSnapshot.nodes=s.nodes;
    s.fixtureSnapshot.sourceObservationID=s.observationID; [p observeScreen:s decision:Decision(scene) foreground:YES];
}
static void Begin(PGRecoveryProbe *p, PGAnonymousClockLog *log, NSString *scene)
{
    PGAnonymousScreen *s=Screen(); s.nodes=@[Node(@"Button",@"Close",YES)]; s.outside=[scene isEqual:@"outside"];
    Observe(p,log,s,scene,100); log.clock=100.1;
    [log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"CLICK",@"action_id":@"close"}}];
    log.clock=100.2; [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
}
static NSDictionary *Finished(PGAnonymousClockLog *log)
{
    for(NSDictionary *row in log.recorded.reverseObjectEnumerator)
        if([row[@"event_type"] isEqual:@"recovery_episode"] && [row[@"stage"] isEqual:@"finished"]) return row;
    return @{};
}
static NSDictionary *Observation(PGAnonymousClockLog *log)
{
    for(NSDictionary *row in log.recorded.reverseObjectEnumerator)
        if([row[@"event_type"] isEqual:@"recovery_observation"]) return row;
    return @{};
}
static PGAnonymousScreen *Decoded(NSDictionary *frame, NSDictionary *snapshot)
{
    NSError *error=nil; PGStepScreen *d=[PGObservationTrace screenFromFrame:frame error:&error]; Require(d!=nil,error.description);
    PGAnonymousScreen *s=[PGAnonymousScreen new]; s.nodes=d.nodes; s.source=d.source; s.usePoints=d.usePoints;
    s.hierarchyInspected=d.hierarchyInspected; s.hierarchyUnread=d.hierarchyUnread; s.outside=d.outside;
    s.observationID=d.observationID; s.captureStartedAt=d.captureStartedAt; s.screenSize=d.screenSize; s.treeIntegrity=d.treeIntegrity;
    s.fixtureSnapshot=[PGObservationTrace snapshotFromFields:snapshot error:&error]; Require(s.fixtureSnapshot!=nil,error.description); return s;
}
NSArray<NSDictionary *> *PGAnonymousRecoveryScenarios(void)
{
    NSMutableArray *results=[NSMutableArray array];
    void (^test)(NSString *,void (^)(PGAnonymousClockLog *,PGRecoveryProbe *))=^(NSString *name,void (^body)(PGAnonymousClockLog *,PGRecoveryProbe *)) {
        PGAnonymousClockLog *log=[[PGAnonymousClockLog alloc] initWithDirectory:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        PGRecoveryProbe *probe=[[PGRecoveryProbe alloc] initWithLog:log];
        @try { body(log,probe); NSMutableDictionary *result=[@{@"name":name,@"passed":@YES} mutableCopy]; if(log.metrics) result[@"metrics"]=log.metrics; [results addObject:result]; }
        @catch(NSException *e) { [results addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason ?: @""}]; }
        @finally { [log finish]; [[NSFileManager defaultManager] removeItemAtPath:log.filePath.stringByDeletingLastPathComponent error:NULL]; }
    };
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_ANONYMOUS_FIXTURE"];
    NSDictionary *fixture=path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    test(@"anonymous_historical_fixture_has_six_unmodified_windows",^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
        Require([fixture[@"cases"] count]==6,@"missing six original event/frame/snapshot windows");
    });
    for(NSNumber *annotated in @[@NO,@YES]) for(NSDictionary *c in fixture[@"cases"])
    {
        NSString *prefix=annotated.boolValue ? @"anonymous_annotated_historical_contract_" : @"anonymous_original_historical_missing_roles_";
        test([prefix stringByAppendingString:c[@"episode_id"]],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            NSMutableDictionary *frames=[NSMutableDictionary dictionary], *snapshots=[NSMutableDictionary dictionary];
            for(NSDictionary *row in c[@"capture_frames"]) frames[row[@"payload"][@"frame"][@"observationID"]]=row[@"payload"][@"frame"];
            for(NSDictionary *row in c[@"snapshot_records"]) snapshots[row[@"payload"][@"observation_id"]]=row[@"payload"][@"snapshot"];
            NSDictionary *start=c[@"events"][0]; NSString *origin=start[@"origin_observation_id"];
            PGAnonymousScreen *s=Decoded(frames[origin],snapshots[origin]); log.clock=[start[@"uptime"] doubleValue]-0.001;
            [probe observeScreen:s decision:Decision(@"image_preview") foreground:YES];
            log.clock=[start[@"uptime"] doubleValue];
            [log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"CLICK",@"action_id":@"historical.close"}}];
            NSUInteger observations=0;
            for(NSDictionary *row in c[@"events"])
            {
                log.clock=[row[@"uptime"] doubleValue];
                if([row[@"event_type"] isEqual:@"action_end"]) [log recordEventType:@"action_end" fields:row];
                if(![row[@"event_type"] isEqual:@"recovery_observation"]) continue;
                NSString *identifier=row[@"observation_id"]; s=Decoded(frames[identifier],snapshots[identifier]);
                // Explicit manual role annotation for a counterfactual contract,
                // NOT evidence that old captures acquired original ancestry.
                if(annotated.boolValue && [row[@"scene"] isEqual:@"ordinary"] && [s.fixtureSnapshot respondsToSelector:NSSelectorFromString(@"bodyTextPaths")])
                {
                    NSMutableArray *roles=[NSMutableArray array];
                    for(PGElementNode *node in s.fixtureSnapshot.nodes) if([node.type isEqual:@"StaticText"]) [roles addObject:node.path];
                    [s.fixtureSnapshot setValue:roles forKey:@"bodyTextPaths"];
                }
                [probe observeScreen:s decision:Decision(row[@"scene"]) foreground:[row[@"foreground"] boolValue]];
                observations++; if(Finished(log).count) break;
            }
            NSDictionary *end=Finished(log);
            log.metrics=@{@"historical_duration_ms":c[@"duration_ms"],@"duration_ms":end[@"duration_ms"] ?: @0,
                @"observations":@(observations),@"result":end[@"result"] ?: @"unfinished",@"manually_annotated":annotated};
            if(annotated.boolValue)
            {
                Require([end[@"result"] isEqual:@"recovered"] && observations>=3 && observations<=4,@"the explicitly annotated contract must confirm with stable fresh reads spanning 0.5s; annotations are not historical ancestry evidence");
                Require([end[@"duration_ms"] integerValue]<3000,@"original timestamps must establish bounded counterfactual confirmation cost");
            }
            else Require([end[@"result"] isEqual:@"unknown"] && observations==12,@"unmodified historical captures lack source body roles and must remain unknown");
        });
    }
    for(NSString *origin in @[@"image_preview",@"ad",@"paywall",@"form",@"review",@"outside"])
        test([@"anonymous_explicit_exit_" stringByAppendingString:origin],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            Begin(probe,log,origin); PGAnonymousScreen *s=Screen(); Observe(probe,log,s,@"ordinary",100.5); Observe(probe,log,s,@"ordinary",101.1);
            Require([Finished(log)[@"result"] isEqual:@"recovered"],@"qualified content should establish an explicit protected/outside exit");
            Require([Observation(log)[@"identity"][@"basis"] isEqual:@"anchored_content"],@"the diagnostic basis must be explicit without logging raw anchors");
            Require(![[Observation(log) description] containsString:@"Independent article"],@"normal events must not expose content anchors");
        });
    NSArray *negative=@[@"no_text",@"one_text",@"duplicate_text",@"no_control",@"input_as_text",@"no_body",@"navigation_shell",@"missing_structure",@"wrong_generation",@"unread",@"cached",@"invalid_tree",@"absent_anchor",@"disabled_anchor",@"unknown_enabled",@"chrome_ancestor",@"flat_chrome_unproven",@"pixels",@"stub",@"blocked_control",@"empty_geometry",@"oversize_content"];
    for(NSString *mode in negative)
        test([@"anonymous_reject_" stringByAppendingString:mode],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            Begin(probe,log,@"image_preview"); PGAnonymousScreen *s=Screen();
            if([mode isEqual:@"no_text"]) s.nodes=@[s.nodes[2]];
            if([mode isEqual:@"one_text"]) s.nodes=@[s.nodes[0],s.nodes[2]];
            if([mode isEqual:@"duplicate_text"]) s.nodes[1].label=s.nodes[0].label;
            if([mode isEqual:@"no_control"]) s.nodes=@[s.nodes[0],s.nodes[1]];
            if([mode isEqual:@"input_as_text"]) s.nodes[1].type=@"TextField";
            if([mode isEqual:@"no_body"]) s.fixtureSnapshot.bodyAvailable=NO;
            if([mode isEqual:@"navigation_shell"]) s.fixtureSnapshot.navigationOnly=@YES;
            if([mode isEqual:@"missing_structure"]) s.fixtureSnapshot.navigationOnly=nil;
            if([mode isEqual:@"unread"]) s.hierarchyUnread=YES;
            if([mode isEqual:@"cached"]) s.hierarchyInspected=NO;
            if([mode isEqual:@"invalid_tree"]) s.treeIntegrity=[PGTreeIntegrity integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"invalid",@"rejected_subtrees":@1,@"reasons":@{@"visibility":@1}}];
            if([mode isEqual:@"absent_anchor"]) s.nodes[1].visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"uikit_hierarchy",@"state":@"not_present"}];
            if([mode isEqual:@"disabled_anchor"]) s.nodes[1].enabled=@NO;
            if([mode isEqual:@"unknown_enabled"]) s.nodes[1].enabled=nil;
            if([mode isEqual:@"oversize_content"]) s.nodes[1].label=[@"body" stringByPaddingToLength:100000 withString:@"x" startingAtIndex:0];
            if([mode isEqual:@"empty_geometry"]) s.nodes[2].rect=(PGElementRect){30,220,0,50};
            if([mode isEqual:@"blocked_control"])
            {
                s.nodes[2].geometry=[PGElementGeometry geometryFromFields:@{@"frame":@[@30,@220,@160,@50],@"clip":@[@30,@220,@160,@50]}];
                s.nodes[2].hitTest=[PGHitTestEvidence evidenceFromFields:@{@"basis":@"uikit_hit_test",@"reachable":@NO,@"point":@[@110,@245]} geometry:s.nodes[2].geometry];
                Require(s.nodes[2].hitTest!=nil,@"construct actual known blocked evidence");
            }
            if([mode isEqual:@"flat_chrome_unproven"] && [s.fixtureSnapshot respondsToSelector:NSSelectorFromString(@"bodyTextPaths")]) [s.fixtureSnapshot setValue:@[] forKey:@"bodyTextPaths"];
            if([mode isEqual:@"chrome_ancestor"]) { PGElementNode *bar=Node(@"NavigationBar",@"",NO); bar.children=@[s.nodes[0],s.nodes[1]]; s.nodes=@[bar,s.nodes[2]]; }
            if([mode isEqual:@"pixels"]) s.source=@"screenshot";
            if([mode isEqual:@"stub"]) s.source=@"stub";
            for(NSNumber *at in @[@100.5,@101.1]) {
                log.clock=at.doubleValue+0.001; s.observationID=NSUUID.UUID.UUIDString; s.captureStartedAt=at.doubleValue;
                s.fixtureSnapshot.nodes=s.nodes;
                s.fixtureSnapshot.sourceObservationID=[mode isEqual:@"wrong_generation"] ? @"old" : s.observationID;
                [probe observeScreen:s decision:Decision(@"ordinary") foreground:YES];
            }
            Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"incomplete, stale, negative or chrome-only evidence cannot establish an exit");
        });
    test(@"anonymous_ordinary_text_change_is_not_recovery",^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
        PGAnonymousScreen *s=Screen(); Observe(probe,log,s,@"ordinary",100);
        log.clock=100.1; [log recordEventType:@"hang_detected" fields:@{@"reason":@"cycle"}];
        [log recordEventType:@"action_start" fields:@{@"recovery_source":@"cycle",@"action":@{@"type":@"BACK"}}];
        log.clock=100.2; [log recordEventType:@"action_end" fields:@{@"result":@"success"}];
        s.nodes[1].label=@"Same layout but changed article, timer or dynamic value";
        Observe(probe,log,s,@"ordinary",100.5); Observe(probe,log,s,@"ordinary",101.1);
        Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"anchored content is not ordinary-page progress or a globally unique page identity");
    });
    test(@"anonymous_coordinate_order_activity_pixel_changes_do_not_change_key",^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
        PGAnonymousScreen *s=Screen(); Observe(probe,log,s,@"ordinary",100); NSString *key=Observation(log)[@"key"];
        Require(key.length>0,@"a qualified anonymous screen must have a comparison key");
        s.nodes=@[s.nodes[2],s.nodes[1],s.nodes[0]]; s.nodes[0].rect=(PGElementRect){100,400,50,80};
        s.activity=@"Another title"; s.fingerprint=999; Observe(probe,log,s,@"ordinary",101);
        Require([key isEqual:Observation(log)[@"key"]],@"coordinate, order, path, activity or pixels cannot manufacture semantic change");
        s.nodes[1].label=@"A different content body"; Observe(probe,log,s,@"ordinary",102);
        Require(![key isEqual:Observation(log)[@"key"]],@"same anonymous layout with different content cannot share the comparison key");
    });
    for(NSString *mode in @[@"same_frame",@"too_soon",@"changed_content",@"protected_still",@"background"])
        test([@"anonymous_confirmation_reject_" stringByAppendingString:mode],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            Begin(probe,log,@"image_preview"); PGAnonymousScreen *s=Screen(); NSString *scene=[mode isEqual:@"protected_still"]?@"image_preview":@"ordinary";
            Observe(probe,log,s,scene,100.5); NSString *old=s.observationID;
            if([mode isEqual:@"changed_content"]) s.nodes[1].label=@"A different second read, not a stable exit";
            if([mode isEqual:@"same_frame"]) { log.clock=101.1; [probe observeScreen:s decision:Decision(scene) foreground:YES]; Require([old isEqual:s.observationID],@"reuse actual old generation"); }
            else if([mode isEqual:@"background"]) { log.clock=101.1; s.captureStartedAt=101; s.observationID=NSUUID.UUID.UUIDString; s.fixtureSnapshot.sourceObservationID=s.observationID; [probe observeScreen:s decision:Decision(scene) foreground:NO]; }
            else Observe(probe,log,s,scene,[mode isEqual:@"too_soon"]?100.8:101.1);
            Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"two independent, stable, fresh, foreground ordinary reads at least 0.5s apart are required");
        });
    for(NSString *mode in @[@"null",@"bool_version",@"bool_count",@"one_anchor",@"unknown",@"extra",@"stub",@"numeric_qualification",@"anchor_claimed_origin"])
        test([@"anonymous_wire_reject_" stringByAppendingString:mode],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            Begin(probe,log,@"image_preview");
            NSMutableDictionary *identity=[@{@"version":@1,@"basis":@"anchored_content",@"anchors":@2,@"controls":@1,@"origin_qualified":@NO} mutableCopy];
            if([mode isEqual:@"bool_version"]) identity[@"version"]=@YES;
            if([mode isEqual:@"bool_count"]) identity[@"controls"]=@YES;
            if([mode isEqual:@"one_anchor"]) identity[@"anchors"]=@1;
            if([mode isEqual:@"unknown"]) identity[@"basis"]=@"unknown";
            if([mode isEqual:@"extra"]) identity[@"extra"]=@1;
            if([mode isEqual:@"numeric_qualification"]) identity[@"origin_qualified"]=@1;
            if([mode isEqual:@"anchor_claimed_origin"]) identity[@"origin_qualified"]=@YES;
            for(NSNumber *at in @[@100.5,@101.1]) {
                log.clock=at.doubleValue+0.001;
                [log recordEventType:@"recovery_observation" fields:@{@"scene":@"ordinary",@"foreground":@YES,@"fresh":@YES,@"readable":@YES,
                    @"key":@"claimed.nonempty",@"identity":[mode isEqual:@"null"]?(id)NSNull.null:identity,@"source":[mode isEqual:@"stub"]?@"stub":@"snapshot",
                    @"observation_id":NSUUID.UUID.UUIDString,@"capture_started_uptime":at}];
            }
            Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"explicit malformed or unsupported metadata must not fall back to the legacy nonempty-key contract");
        });
    test(@"anonymous_mixed_pixel_holes_do_not_supply_semantic_control",^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
        Begin(probe,log,@"image_preview"); PGAnonymousScreen *s=Screen();
        s.fixtureSnapshot.nodes=@[s.nodes[0],s.nodes[1]];
        for(NSNumber *at in @[@100.5,@101.1]) {
            log.clock=at.doubleValue+0.001;s.captureStartedAt=at.doubleValue;s.observationID=NSUUID.UUID.UUIDString;
            s.fixtureSnapshot.sourceObservationID=s.observationID;
            [probe observeScreen:s decision:Decision(@"ordinary") foreground:YES];
        }
        Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"a pixel-only interactive hole must not act as a captured public semantic control");
    });
    for(NSString *mode in @[@"named_ordinary_to_content",@"content_protected_to_named"])
        test([@"anonymous_cross_basis_reject_" stringByAppendingString:mode],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            PGAnonymousScreen *s=Screen();BOOL named=[mode isEqual:@"named_ordinary_to_content"];
            if(named) s.nodes=@[Node(@"Button",@"Before",YES)];
            Observe(probe,log,s,named?@"ordinary":@"image_preview",100);
            log.clock=100.1;[log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"CLICK"}}];
            log.clock=100.2;[log recordEventType:@"action_end" fields:@{@"result":@"success"}];
            s=Screen();if(!named) s.nodes=@[Node(@"Button",@"After",YES)];
            Observe(probe,log,s,@"ordinary",100.5);Observe(probe,log,s,@"ordinary",101.1);
            Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"different identity bases do not establish ordinary progress or upgrade an anonymous protected origin");
        });
    for(NSString *mode in @[@"not_present",@"disabled",@"unknown_source",@"unknown_enabled",@"wrong_generation",@"negative_ancestor"])
        test([@"anonymous_auxiliary_origin_reject_" stringByAppendingString:mode],^(PGAnonymousClockLog *log,PGRecoveryProbe *probe) {
            PGAnonymousScreen *s=Screen();PGElementNode *close=Node(@"Button",@"Close",YES);s.nodes=@[close];
            if([mode isEqual:@"not_present"]) close.visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"uikit_hierarchy",@"state":@"not_present"}];
            if([mode isEqual:@"disabled"]) close.enabled=@NO;
            if([mode isEqual:@"unknown_enabled"]) close.enabled=nil;
            if([mode isEqual:@"unknown_source"]) s.source=@"unknown";
            if([mode isEqual:@"negative_ancestor"]) { PGElementNode *parent=Node(@"Other",@"",NO);parent.visible=NO;parent.children=@[close];s.nodes=@[parent]; }
            Observe(probe,log,s,@"image_preview",100);
            if([mode isEqual:@"wrong_generation"])
            {
                s.fixtureSnapshot.sourceObservationID=@"old";log.clock=100.01;
                [probe observeScreen:s decision:Decision(@"image_preview") foreground:YES];
            }
            Require([Observation(log)[@"key"] length]>0,@"retain legacy named digest even when it cannot qualify a new auxiliary origin");
            log.clock=100.1;[log recordEventType:@"action_start" fields:@{@"scene":@"image",@"action":@{@"type":@"CLICK"}}];
            log.clock=100.2;[log recordEventType:@"action_end" fields:@{@"result":@"success"}];
            s=Screen();Observe(probe,log,s,@"ordinary",100.5);Observe(probe,log,s,@"ordinary",101.1);
            Require(![Finished(log)[@"result"] isEqual:@"recovered"],@"a new anonymous confirmation requires independently qualified named-origin evidence, not just the compatible legacy digest");
        });
    return results;
}
