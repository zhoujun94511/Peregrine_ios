#import "target_readiness_scenarios.h"
#import "PGTargetReadiness.h"
#import "PGOverlayGate.h"
#import "PGCommandPlayer.h"
#import "PGOperatePlayer.h"

static PGElementNode *Target(NSString *identifier, NSString *label, NSInteger y)
{
    PGElementNode *node = [PGElementNode new];
    node.type = @"Button"; node.identifier = identifier; node.label = label; node.value = @"";
    node.rect = (PGElementRect){40, y, 120, 44}; node.visible = YES; node.clickable = YES; node.interactive = YES; node.children = @[];
    return node;
}
static void Check(BOOL passed, NSString *reason)
{
    if(!passed) @throw [NSException exceptionWithName:@"ScenarioFailure" reason:reason userInfo:nil];
}
static PGTargetReadinessStatus Prepare(PGTargetReadiness *ready, PGOperate *operate, NSArray *source, NSArray *fresh, double now)
{
    return [ready prepareOperate:operate sourceNodes:source observedNodes:fresh activity:@"Example.Page" readable:YES now:now];
}
static NSMutableDictionary *PGReadinessIntentEvidence;
static PGTargetReadinessStatus ObserveIntent(PGTargetReadiness *ready, PGOperate *operate, PGElementNode *source, PGElementNode *fresh, double now)
{
    PGTargetReadinessStatus status = Prepare(ready, operate, @[source], @[fresh], now);
    [PGReadinessIntentEvidence[@"observations"] addObject:@{@"now": @(now), @"status": @(status),
        @"observed_label": fresh.label ?: @"", @"observed_value": fresh.value ?: @"",
        @"query_text_after": operate.queryText ?: @"", @"pending": @(ready.pendingOperate != nil)}];
    return status;
}
NSArray<NSDictionary *> *PGTargetReadinessScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        PGReadinessIntentEvidence = nil;
        NSMutableDictionary *result = [@{@"name": name} mutableCopy];
        @try { body(); result[@"passed"] = @YES; }
        @catch(NSException *exception) { result[@"passed"] = @NO; result[@"reason"] = exception.reason ?: @""; }
        if(PGReadinessIntentEvidence) result[@"evidence"] = PGReadinessIntentEvidence;
        [results addObject:result];
    };
    for(NSString *change in @[@"unique_id_label_reused", @"empty_label_becomes_named", @"value_changes_label_stays"])
        scenario([@"target_readiness_intent_" stringByAppendingString:change], ^{
            BOOL valueOnly = [change isEqual:@"value_changes_label_stays"];
            NSString *label = [change isEqual:@"empty_label_becomes_named"] ? @"" : @"打开A";
            PGElementNode *target = Target(@"primary", label, 100); target.value = @"old value";
            PGElementNode *fresh = Target(@"primary", valueOnly ? label : @"打开B", 100); fresh.value = @"new value";
            PGOperate *operate = [PGOperate clickOnNode:target];
            operate.queryIdentifier = target.identifier; operate.queryText = target.label;
            PGTargetReadiness *ready = [PGTargetReadiness new];
            NSMutableArray *events = [NSMutableArray array];
            ready.eventHandler = ^(NSDictionary *event) { [events addObject:event]; };
            PGReadinessIntentEvidence = [@{@"source": @{@"identifier": @"primary", @"label": label,
                @"value": target.value, @"type": @"Button", @"rect": @[@40, @100, @120, @44]},
                @"observations": [NSMutableArray array], @"events": events} mutableCopy];
            Check(ObserveIntent(ready, operate, target, target, 10) == PGTargetReadinessWait, @"original intent needs its first local observation");
            PGTargetReadinessStatus status = ObserveIntent(ready, operate, target, fresh, 10.1);
            if(valueOnly)
            {
                Check(status == PGTargetReadinessReady && [operate.queryText isEqual:label], @"value changes with the same primary label may become Ready without changing intent");
                return;
            }
            Check(status != PGTargetReadinessReady, @"a unique id at the old position cannot turn changed primary label into Ready");
            Check([operate.queryText isEqual:label], @"readiness must not overwrite the original label with reused content");
            if(status == PGTargetReadinessWait)
                Check(ObserveIntent(ready, operate, target, fresh, 10.2) != PGTargetReadinessReady,
                    @"two observations of replacement content cannot validate the original plan");
        });
    scenario(@"target_requires_two_local_observations_not_whole_screen_stability", ^{
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGElementNode *target = Target(@"play", @"Play", 100);
        PGOperate *operate = [PGOperate clickOnNode:target];
        Check(Prepare(ready, operate, @[target], @[target, Target(@"clock", @"00:01", 400)], 10) == PGTargetReadinessWait, @"a single frame is not enough");
        Check(Prepare(ready, operate, @[target], @[target, Target(@"clock", @"00:02", 480)], 10.1) == PGTargetReadinessReady, @"unrelated animation must not block a stable target");
        Check(ready.pendingOperate == nil && [operate.queryIdentifier isEqual:@"play"], @"ready must consume the plan once and preserve identity");
    });
    scenario(@"moving_target_relocates_by_identity_after_stabilizing", ^{
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGElementNode *target = Target(@"play", @"Play", 100);
        PGOperate *operate = [PGOperate clickOnNode:target];
        Prepare(ready, operate, @[target], @[target], 10);
        PGElementNode *moved = Target(@"play", @"Play", 240);
        Check(Prepare(ready, operate, @[target], @[moved, Target(@"other", @"Other", 100)], 10.1) == PGTargetReadinessWait, @"movement needs another observation");
        Check(Prepare(ready, operate, @[target], @[moved, Target(@"other", @"Other", 100)], 10.2) == PGTargetReadinessReady && operate.rect.top == 240, @"old-coordinate replacement must not be clicked");
    });
    scenario(@"continuously_moving_target_is_cancelled_in_three_observations", ^{
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGElementNode *target = Target(@"play", @"Play", 100);
        PGOperate *operate = [PGOperate clickOnNode:target]; Prepare(ready, operate, @[target], @[target], 10);
        Prepare(ready, operate, @[target], @[Target(@"play", @"Play", 200)], 10.1);
        Check(Prepare(ready, operate, @[target], @[Target(@"play", @"Play", 300)], 10.2) == PGTargetReadinessCancelled && ready.pendingOperate == nil, @"animation cannot wait indefinitely or inject a moving target");
    });
    scenario(@"missing_target_does_not_fall_back_to_the_old_point", ^{
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGElementNode *target = Target(@"play", @"Play", 100);
        PGOperate *operate = [PGOperate clickOnNode:target]; Prepare(ready, operate, @[target], @[target], 10);
        NSArray *replacement = @[Target(@"other", @"Other", 100)];
        Check(Prepare(ready, operate, @[target], replacement, 10.1) == PGTargetReadinessWait, @"a missing target may return once");
        Check(Prepare(ready, operate, @[target], replacement, 10.2) == PGTargetReadinessCancelled, @"old point is not target identity");
    });
    scenario(@"transiently_missing_target_needs_two_new_observations", ^{
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGElementNode *target = Target(@"play", @"Play", 100);
        PGOperate *operate = [PGOperate clickOnNode:target]; Prepare(ready, operate, @[target], @[Target(@"other", @"Other", 400)], 10);
        Check(Prepare(ready, operate, @[target], @[target], 10.1) == PGTargetReadinessWait, @"reappearance is only one stable observation");
        Check(Prepare(ready, operate, @[target], @[target], 10.2) == PGTargetReadinessReady, @"a recovered stable target may execute within budget");
    });
    scenario(@"reused_ids_with_distinct_labels_select_the_original_row", ^{
        PGElementNode *first = Target(@"row", @"First", 100), *second = Target(@"row", @"Second", 200);
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:first];
        Prepare(ready, operate, @[first, second], @[first, second], 10);
        PGElementNode *moved = Target(@"row", @"First", 200), *reordered = Target(@"row", @"Second", 100);
        Prepare(ready, operate, @[first, second], @[reordered, moved], 10.1);
        Check(Prepare(ready, operate, @[first, second], @[reordered, moved], 10.2) == PGTargetReadinessReady && operate.rect.top == 200, @"same-id cells need their original label");
    });
    scenario(@"duplicate_target_identity_is_rejected_even_at_the_old_point", ^{
        PGElementNode *target = Target(@"row", @"Same", 100);
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
        Check(Prepare(ready, operate, @[target], @[target, Target(@"row", @"Same", 200)], 10) == PGTargetReadinessCancelled, @"a first/nearest duplicate is not proof of identity");
    });
    scenario(@"readiness_deadline_cancels_instead_of_executing_a_stale_plan", ^{
        PGElementNode *target = Target(@"play", @"Play", 100);
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
        Prepare(ready, operate, @[target], @[target], 10);
        Check(Prepare(ready, operate, @[target], @[target], 13) == PGTargetReadinessCancelled, @"same target after deadline is still a stale plan");
    });
    scenario(@"unreadable_or_changed_activity_cancels_the_pending_target", ^{
        for(NSNumber *readable in @[@NO, @YES]) {
            PGElementNode *target = Target(@"play", @"Play", 100);
            PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
            Prepare(ready, operate, @[target], @[target], 10);
            Check([ready prepareOperate:operate sourceNodes:@[target] observedNodes:@[target] activity:readable.boolValue ? @"Other.Page" : @"Example.Page" readable:readable.boolValue now:10.1] == PGTargetReadinessCancelled, @"unknown or changed screen must never release an old plan");
        }
    });
    scenario(@"anonymous_target_uses_conservative_local_geometry", ^{
        PGElementNode *target = Target(@"", @"", 100);
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
        Prepare(ready, operate, @[target], @[target], 10);
        PGElementNode *jitter = Target(@"", @"", 102);
        Check(Prepare(ready, operate, @[target], @[jitter], 10.1) == PGTargetReadinessReady, @"tiny anonymous jitter can be tolerated locally");
        ready = [PGTargetReadiness new]; operate = [PGOperate clickOnNode:target]; Prepare(ready, operate, @[target], @[target], 10);
        Check(Prepare(ready, operate, @[target], @[Target(@"", @"", 240)], 10.1) == PGTargetReadinessWait, @"anonymous relocation cannot be inferred across the screen");
    });
    scenario(@"confirmed_target_does_not_fall_back_to_a_substring_row", ^{
        PGElementNode *first = Target(@"row", @"Open details", 100), *chosen = Target(@"row", @"Open", 240);
        first.type = chosen.type = @"UIView";
        PGOperate *operate = [PGOperate clickOnNode:chosen]; PGTargetReadiness *ready = [PGTargetReadiness new];
        Prepare(ready, operate, @[first, chosen], @[first, chosen], 10);
        Check(Prepare(ready, operate, @[first, chosen], @[first, chosen], 10.1) == PGTargetReadinessReady, @"unique exact row should be ready");
        PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[first, chosen] screen:CGSizeMake(390, 844)];
        Check(!gesture.unresolved && gesture.start.top >= 240 && gesture.start.top < 284, @"execution fallback must preserve the exact confirmed row, not the first substring label");
    });
    scenario(@"recycled_cell_context_cancels_its_old_child_plan", ^{
        PGElementNode *play = Target(@"play", @"Play", 100), *alice = Target(@"row", @"Alice", 80);
        alice.type = @"Cell"; alice.rect = (PGElementRect){0, 80, 390, 80}; alice.children = @[play];
        PGOperate *operate = [PGOperate clickOnNode:play]; PGTargetReadiness *ready = [PGTargetReadiness new];
        Prepare(ready, operate, @[alice], @[alice], 10);
        PGElementNode *bob = Target(@"row", @"Bob", 80); bob.type = @"Cell"; bob.rect = alice.rect;
        bob.children = @[Target(@"play", @"Play", 100)];
        Check(Prepare(ready, operate, @[alice], @[bob], 10.1) == PGTargetReadinessCancelled, @"a reused play id at the same position must not activate a different item");
    });
    scenario(@"flat_snapshot_cell_context_also_rejects_recycled_content", ^{
        PGElementNode *play = Target(@"play", @"Play", 100), *row = Target(@"row", @"Alice", 80);
        row.type = @"Cell"; row.rect = (PGElementRect){0, 80, 390, 80};
        PGOperate *operate = [PGOperate clickOnNode:play]; PGTargetReadiness *ready = [PGTargetReadiness new];
        Prepare(ready, operate, @[row, play], @[row, play], 10);
        row.label = @"Bob";
        Check(Prepare(ready, operate, @[row, play], @[row, play], 10.1) == PGTargetReadinessCancelled, @"flat public snapshots also need row context");
    });
    scenario(@"confirmed_anonymous_target_disappearing_is_unresolved_not_a_random_tap", ^{
        PGElementNode *target = Target(@"", @"", 100); PGOperate *operate = [PGOperate clickOnNode:target];
        PGTargetReadiness *ready = [PGTargetReadiness new];
        Prepare(ready, operate, @[target], @[target], 10); Prepare(ready, operate, @[target], @[target], 10.1);
        PGGesture *gesture = [PGCommandPlayer gestureForOperate:operate inNodes:@[] screen:CGSizeMake(390, 844)];
        Check(gesture.unresolved, @"an exact anonymous target must not fall back to stale coordinates");
    });
    scenario(@"target_identity_still_present_but_center_covered_is_not_ready", ^{
        PGElementNode *target = Target(@"play", @"Play", 100);
        PGElementNode *cover = Target(@"overlay", @"Subscribe $9.99", 100); cover.rect = (PGElementRect){60, 110, 80, 24};
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
        Prepare(ready, operate, @[target], @[target], 10);
        Check(Prepare(ready, operate, @[target], @[target, cover], 10.1) == PGTargetReadinessCancelled, @"a stable background target is not ready when another actionable control covers its center");
    });
    scenario(@"purchase_rebinding_is_not_accepted_as_a_stable_ordinary_target", ^{
        PGElementNode *target = Target(@"play", @"Play", 100);
        PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
        Prepare(ready, operate, @[target], @[target], 10);
        NSArray *purchase = @[Target(@"play", @"Subscribe $9.99", 100)];
        Prepare(ready, operate, @[target], purchase, 10.1);
        Check(Prepare(ready, operate, @[target], purchase, 10.2) == PGTargetReadinessCancelled, @"an id must not bypass the existing purchase filter");
    });
    scenario(@"protected_gate_interrupt_consumes_the_unexecuted_plan", ^{
            PGElementNode *target = Target(@"play", @"Play", 100);
            PGTargetReadiness *ready = [PGTargetReadiness new]; PGOperate *operate = [PGOperate clickOnNode:target];
            NSMutableArray *events = [NSMutableArray array]; ready.eventHandler = ^(NSDictionary *event) { [events addObject:event]; };
            Prepare(ready, operate, @[target], @[target], 10);
            PGStepScreen *screen = [PGStepScreen new]; screen.usePoints = YES;
            screen.screenSize = CGSizeMake(390, 844); screen.pixelSize = screen.screenSize;
            PGElementNode *skip = Target(@"skip", @"Skip ad", 60); skip.rect = (PGElementRect){300, 60, 70, 40};
            screen.nodes = @[Target(@"install", @"Install", 650), skip]; screen.fingerprint = 1;
            PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:screen application:(id)[NSObject new]];
            Check(decision.action != PGOverlayActionNone, @"production ad gate must take priority");
            [ready interrupt]; [ready interrupt];
            Check(ready.pendingOperate == nil && events.count == 2 && [events.lastObject[@"phase"] isEqual:@"interrupted"], @"ad gate must drop the pending plan once");
    });
    scenario(@"repeated_label_uses_unique_continuous_geometry_not_query_order", ^{
        PGElementNode *chosen=Target(@"",@"Shared icon",220), *other=Target(@"",@"Shared icon",600);
        NSArray *source=@[chosen,other],*fresh=@[other,chosen];
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        Check(Prepare(ready,op,source,fresh,10)==PGTargetReadinessWait,@"A nonunique display label still needs a first local observation");
        Check(Prepare(ready,op,source,fresh,10.1)==PGTargetReadinessReady && op.rect.top==220,
            @"One spatially continuous label candidate must survive unrelated copies and query reordering");
        PGGesture *gesture=[PGCommandPlayer gestureForOperate:op inNodes:fresh screen:CGSizeMake(393,852)];
        Check(!gesture.unresolved && gesture.start.top>=220 && gesture.start.top<264,@"Exact execution must retain the chosen region, not the first matching label");
    });
    scenario(@"overlapping_label_duplicates_still_cancel", ^{
        PGElementNode *chosen=Target(@"",@"Shared icon",220),*duplicate=Target(@"",@"Shared icon",222);
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        Check(Prepare(ready,op,@[chosen],@[chosen,duplicate],10)==PGTargetReadinessCancelled,
            @"Geometry cannot establish uniqueness when both label candidates overlap the old target");
    });
    scenario(@"repeated_image_labels_are_not_primary_control_identity", ^{
        PGElementNode *chosen=Target(@"",@"Shared icon",220),*other=Target(@"",@"Shared icon",600);
        chosen.type=other.type=@"Image";
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        Check(Prepare(ready,op,@[chosen],@[chosen,other],10)==PGTargetReadinessCancelled,
            @"Asset names on multiple images do not establish the frontmost actionable control");
    });
    scenario(@"foreground_panel_blocks_background_duplicate_but_allows_its_own_button", ^{
        PGElementNode *background=Target(@"",@"Continue",342),*foreground=Target(@"",@"Continue",490);
        background.rect=(PGElementRect){24,342,345,48};foreground.rect=(PGElementRect){61,490,271,48};
        PGElementNode *panel=Target(@"",@"Panel",265),*art=Target(@"",@"Artwork",275);
        panel.type=art.type=@"Image";panel.rect=(PGElementRect){34,265,323,298};art.rect=(PGElementRect){96,275,199,200};
        NSArray *nodes=@[background,foreground,panel,art];
        PGTargetReadiness *ready=[PGTargetReadiness new]; PGOperate *op=[PGOperate clickOnNode:background];
        Check(Prepare(ready,op,nodes,nodes,10)==PGTargetReadinessCancelled,
            @"Unique geometry is insufficient: the large partial panel/art covers the background button's center");
        ready=[PGTargetReadiness new];op=[PGOperate clickOnNode:foreground];
        Check(Prepare(ready,op,nodes,nodes,20)==PGTargetReadinessWait && Prepare(ready,op,nodes,nodes,20.1)==PGTargetReadinessReady,
            @"The foreground button remains eligible inside its complete enclosing panel, after two fresh observations");
    });
    scenario(@"repeated_identifier_is_not_resolved_by_label_geometry_fallback", ^{
        PGElementNode *chosen=Target(@"shared-id",@"Shared icon",220),*other=Target(@"shared-id",@"Shared icon",600);
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        Check(Prepare(ready,op,@[chosen],@[chosen,other],10)==PGTargetReadinessCancelled,
            @"Duplicated primary IDs retain the existing conservative ambiguity rule");
    });
    scenario(@"distant_repeated_labels_do_not_replace_a_missing_target", ^{
        PGElementNode *chosen=Target(@"",@"Shared icon",220),*first=Target(@"",@"Shared icon",500),*second=Target(@"",@"Shared icon",650);
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        Check(Prepare(ready,op,@[chosen],@[first,second],10)==PGTargetReadinessCancelled,
            @"No continuous candidate must cancel instead of selecting an unrelated repeated label");
    });
    for(NSString *kind in @[@"Button",@"UIView",@"anonymous"])
    scenario([@"corner_overlap_" stringByAppendingString:kind], ^{
        PGElementNode *chosen=Target(@"",[kind isEqual:@"anonymous"] ? @"" : @"Open",100);
        if([kind isEqual:@"UIView"]) chosen.type=kind;
        PGElementNode *corner=Target(@"decoration",@"Other",110); corner.rect=(PGElementRect){145,110,15,20};
        PGOperate *op=[PGOperate clickOnNode:chosen]; PGTargetReadiness *ready=[PGTargetReadiness new];
        PGTargetReadinessStatus first=Prepare(ready,op,@[chosen],@[chosen,corner],10);
        if([kind isEqual:@"Button"])
        {
            Check(first==PGTargetReadinessWait && Prepare(ready,op,@[chosen],@[chosen,corner],10.1)==PGTargetReadinessReady,
                @"A named Button executed at its verified center is not covered by an unrelated corner-only overlap");
            PGResetTestTransport(); PGTestSnapshotNodes=@[chosen,corner];
            XCUIElement *live=[XCUIElement new];live.elementType=XCUIElementTypeButton;
            live.frame=CGRectMake(40,100,120,44);live.identifier=@"";live.label=@"Open";live.enabled=YES;live.exists=YES;
            PGTestElements=@[live];XCUIApplication *app=[XCUIApplication new];app.state=XCUIApplicationStateRunningForeground;
            PGExecutionPolicy *policy=[[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
            PGExecutionReceipt *receipt=nil;
            PGOperateResult result=[PGOperatePlayer traceOperate:op nodes:@[chosen,corner] inApp:app cases:nil log:nil timeoutMillis:8000
                resolveElement:YES screen:CGSizeMake(393,852) policy:policy receipt:&receipt];
            Check(result==PGOperateResultSuccess && receipt.injectionAttempted && PGTestInjectionPoints.count==1 &&
                [PGTestInjectionPoints[0] isEqual:@[@100,@122]] && PGTestHittableReadCount==0,
                @"Production Readiness→live Binding→Player must inject only the verified center without isHittable");
            PGResetTestTransport();
        }
        else Check(first==PGTargetReadinessCancelled,@"Unbound or anonymous targets retain whole-frame uncertainty because fallback may choose another point");
    });
    return results;
}
