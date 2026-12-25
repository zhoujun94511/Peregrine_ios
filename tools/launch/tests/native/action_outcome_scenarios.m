#import "action_outcome_scenarios.h"
#import "PGActionOutcomeMemory.h"
#import "PGOperate.h"

// Declared here first so the pre-fix executable demonstrates the missing
// production capability, instead of substituting a second implementation.
@interface PGActionOutcomeMemory (ProtectedOutcomeContract)
- (void)observeProtectedScene:(NSString *)scene;
@end

static void PGOutcomeRequire(BOOL condition, NSString *message)
{
    if(!condition) @throw [NSException exceptionWithName:@"ActionOutcomeScenarioFailure" reason:message userInfo:nil];
}

static PGElementNode *PGOutcomeNode(NSString *type, NSString *identifier, NSString *label, NSInteger x)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type;
    node.identifier = identifier;
    node.label = label;
    node.value = @"";
    node.path = @"root/control[0]";
    node.rect = (PGElementRect){x, 160, 80, 44};
    node.visible = YES;
    node.interactive = YES;
    node.clickable = YES;
    node.children = @[];
    return node;
}

static PGOperate *PGOutcomeOperate(PGElementNode *node)
{
    PGOperate *operate = [PGOperate clickOnNode:node];
    if([node.type.lowercaseString containsString:@"field"] || [node.type.lowercaseString containsString:@"textview"])
    {
        operate.act = @"TYPE";
        operate.text = @"payload";
    }
    return operate;
}

static void PGOutcomeObserve(PGActionOutcomeMemory *memory, NSArray *nodes)
{
    [memory observeNodes:nodes activity:@"Screen.Alpha" readable:YES];
}

static NSArray *PGOutcomeStage(NSArray<NSDictionary *> *events, NSString *stage)
{
    NSMutableArray *found = [NSMutableArray array];
    for(NSDictionary *event in events) if([event[@"stage"] isEqual:stage]) [found addObject:event];
    return found;
}

static void PGOutcomeRepeat(PGActionOutcomeMemory *memory, PGElementNode *node, NSArray *nodes, NSUInteger count)
{
    PGOutcomeObserve(memory, nodes);
    for(NSUInteger i = 0; i < count; i++)
    {
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Avoided before three confirmed outcomes");
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:nodes];
        PGOutcomeObserve(memory, nodes);
    }
}

NSArray<NSDictionary *> *PGActionOutcomeScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        @try
        {
            body();
            [results addObject:@{@"name": name, @"passed": @YES}];
        }
        @catch(NSException *exception)
        {
            [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @"unknown"}];
        }
    };

    scenario(@"protected_return_temporarily_avoids_entrance_without_crediting_progress", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *entrance = PGOutcomeNode(@"Button", @"open-content", @"Open", 20);
        PGElementNode *other = PGOutcomeNode(@"Button", @"next-content", @"Next", 140);
        PGOutcomeObserve(memory, @[entrance, other]);
        [memory noteExecution:PGOutcomeOperate(entrance) succeeded:YES sourceNodes:@[entrance, other]];
        [memory observeProtectedScene:@"image_preview"];
        [memory observeProtectedScene:@"image_preview"]; // safe exit verification wait
        PGOutcomeObserve(memory, @[entrance, other]);
        PGOutcomeRequire([memory shouldAvoidNode:entrance], @"Confirmed protected round trip immediately selected its entrance again");
        PGOutcomeRequire(![memory shouldAvoidNode:other], @"An unrelated business entrance was suppressed");
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"protected_return").count == 1, @"Round trip was lost");
        PGOutcomeRequire(PGOutcomeStage(events, @"observed_progress").count == 0, @"Dedicated close was credited as business progress");
    });

    scenario(@"protected_cooldown_expires_by_observation_not_scoring_queries", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory observeProtectedScene:@"paywall"];
        PGOutcomeObserve(memory, @[node]);
        for(NSInteger i = 0; i < 100; i++) PGOutcomeRequire([memory shouldAvoidNode:node], @"Scoring queries consumed cooldown");
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"protected_avoided").count == 1, @"Filtering was double-counted");
        for(NSInteger i = 1; i <= 8; i++)
        {
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire([memory shouldAvoidNode:node] == (i < 8), @"Finite cooldown has wrong boundary");
        }
    });

    scenario(@"protected_repeated_round_trips_back_off_8_16_32_then_cap", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        for(NSUInteger round = 0; round < 4; round++)
        {
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Retry stayed permanently forbidden");
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            [memory observeProtectedScene:@"image_preview"];
            PGOutcomeObserve(memory, @[node]);
            NSUInteger cooldown = round == 0 ? 8 : (round == 1 ? 16 : 32);
            NSArray *returns = PGOutcomeStage([memory drainEvents], @"protected_return");
            PGOutcomeRequire(returns.count == 1 && [returns.firstObject[@"cooldown_observations"] unsignedIntegerValue] == cooldown, @"Wrong increasing retry budget");
            for(NSUInteger i = 0; i < cooldown; i++) PGOutcomeObserve(memory, @[node]);
        }
    });

    for(NSString *boundary in @[@"explicit", @"unknown_scene", @"switched_scene", @"budget", @"unreadable"])
        scenario([@"protected_unknown_boundaries_never_create_cooldown_" stringByAppendingString:boundary], ^{
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
            PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
            PGOutcomeObserve(memory, @[node]);
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            [memory observeProtectedScene:@"image_preview"];
            if([boundary isEqual:@"explicit"]) [memory interrupt];
            if([boundary isEqual:@"unknown_scene"]) [memory observeProtectedScene:nil];
            if([boundary isEqual:@"switched_scene"]) [memory observeProtectedScene:@"ad"];
            if([boundary isEqual:@"budget"]) for(NSInteger i = 0; i < 32; i++) [memory observeProtectedScene:@"image_preview"];
            if([boundary isEqual:@"unreadable"]) [memory observeNodes:@[] activity:@"Screen.Alpha" readable:NO];
            [memory observeProtectedScene:@"image_preview"]; // Never resurrect the lost origin.
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Unknown boundary poisoned entrance history");
            NSArray *events = [memory drainEvents];
            PGOutcomeRequire(PGOutcomeStage(events, @"protected_return").count == 0 && PGOutcomeStage(events, @"interrupted").count == 1, @"Unknown boundary was credited or repeatedly interrupted");
        });

    scenario(@"protected_32nd_observation_can_still_confirm_a_return", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        for(NSInteger i = 0; i < 32; i++) [memory observeProtectedScene:@"form"];
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire([memory shouldAvoidNode:node], @"32nd recognized observation expired early");
    });

    for(NSNumber *executed in @[@NO, @YES])
        scenario([NSString stringWithFormat:@"protected_needs_completed_ordinary_origin_%@", executed], ^{
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
            PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
            PGOutcomeObserve(memory, @[node]);
            if(executed.boolValue) [memory noteExecution:PGOutcomeOperate(node) succeeded:NO sourceNodes:@[node]];
            [memory observeProtectedScene:@"review"];
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node] && PGOutcomeStage([memory drainEvents], @"protected_return").count == 0, @"Unexecuted/failed plan became a round trip");
        });

    scenario(@"protected_changed_business_page_is_separate_from_ordinary_progress", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory observeProtectedScene:@"ad"];
        PGElementNode *next = PGOutcomeNode(@"Button", @"different", @"Content", 20);
        PGOutcomeObserve(memory, @[next]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"protected_transition").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0, @"Protected outcome inflated ordinary coverage credit");
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Different ordinary destination created a return cooldown");
    });

    scenario(@"protected_value_state_and_page_isolate_budget_and_keep_prior_state", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *field = PGOutcomeNode(@"TextField", @"query", @"Query", 140);
        PGElementNode *node = PGOutcomeNode(@"Button", @"entrance", @"Open", 20);
        field.value = @"first";
        PGOutcomeObserve(memory, @[node, field]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node, field]];
        [memory observeProtectedScene:@"image_preview"]; PGOutcomeObserve(memory, @[node, field]);
        field.value = @"second"; PGOutcomeObserve(memory, @[node, field]);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Changed value state inherited cooldown");
        field.value = @"first"; PGOutcomeObserve(memory, @[node, field]);
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Revisited known value state forgot recent return");
        [memory observeNodes:@[node, field] activity:@"Screen.Other" readable:YES];
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Other activity inherited cooldown");
    });

    scenario(@"protected_anonymous_return_geometry_ambiguity_remains_unknown", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Image", @"", @"", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory observeProtectedScene:@"image_preview"];
        node.rect = (PGElementRect){120, 160, 80, 44};
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Moved anonymous source was guessed");
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"protected_return").count == 0 && PGOutcomeStage(events, @"interrupted").count == 1, @"Ambiguous return credited");
    });

    scenario(@"protected_unknown_values_never_create_confirmed_return", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"TextField", @"query", @"Query", 20);
        node.value = nil;
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory observeProtectedScene:@"form"]; PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(![memory shouldAvoidNode:node] && PGOutcomeStage([memory drainEvents], @"protected_return").count == 0, @"Unknown field value treated as known empty");
    });

    scenario(@"protected_history_stays_bounded_by_the_existing_lru", ^{
        PGActionOutcomeMemory *memory = [[PGActionOutcomeMemory alloc] initWithCapacity:1];
        PGElementNode *a = PGOutcomeNode(@"Button", @"a", @"A", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"b", @"B", 140);
        PGOutcomeObserve(memory, @[a, b]);
        for(PGElementNode *node in @[a, b])
        {
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[a, b]];
            [memory observeProtectedScene:@"image_preview"]; PGOutcomeObserve(memory, @[a, b]);
        }
        PGOutcomeRequire(![memory shouldAvoidNode:a] && [memory shouldAvoidNode:b], @"Protected histories bypassed the LRU capacity");
    });

    scenario(@"protected_overflow_preserves_real_counts_without_content", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"private.entrance", @"private content", 20);
        PGOutcomeObserve(memory, @[node]);
        for(NSInteger i = 0; i < 40; i++)
        {
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            [memory observeProtectedScene:@"image_preview"]; PGOutcomeObserve(memory, @[node]);
            [memory shouldAvoidNode:node]; [memory shouldAvoidNode:node];
        }
        NSArray *events = [memory drainEvents];
        for(NSString *stage in @[@"protected_entered", @"protected_return", @"protected_avoided"])
        {
            NSUInteger count = PGOutcomeStage(events, stage).count;
            for(NSDictionary *event in PGOutcomeStage(events, @"buffer_overflow")) count += [event[@"dropped_counts"][stage] unsignedIntegerValue];
            PGOutcomeRequire(count == 40, @"Protected overflow lost or inflated real events");
        }
        NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:events options:0 error:NULL] encoding:NSUTF8StringEncoding];
        PGOutcomeRequire(![json containsString:@"private"] && ![json containsString:@"Screen.Alpha"], @"Outcome audit leaked raw identity");
    });

    scenario(@"outcome_three_confirmed_then_fourth_avoided", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        for(NSInteger i = 1; i <= 3; i++)
        {
            PGOutcomeRequire(![memory shouldAvoidOperate:PGOutcomeOperate(node)], @"Execution blocked before threshold");
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            NSArray *unsettled = [memory drainEvents];
            PGOutcomeRequire(PGOutcomeStage(unsettled, @"no_progress").count == 0, @"Success alone counted as no-progress");
            PGOutcomeObserve(memory, @[node]);
            NSDictionary *event = [memory drainEvents].lastObject;
            PGOutcomeRequire([event[@"stage"] isEqual:@"no_progress"] && [event[@"count"] integerValue] == i, @"Wrong confirmation count");
        }
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Fourth execution was allowed");
        PGOutcomeRequire([memory shouldAvoidOperate:PGOutcomeOperate(node)], @"Operate query disagrees with node query");
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"avoided").count == 1, @"Avoided event was absent or double-counted");
        PGOutcomeObserve(memory, @[node]);
        [memory shouldAvoidNode:node];
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"avoided").count == 1, @"New observation did not reset audit deduplication");
    });

    scenario(@"outcome_snapshot_and_switch_progress_clear_history", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Switch", @"toggle", @"Mode", 20);
        node.value = @"0";
        PGOutcomeRepeat(memory, node, @[node], 2);
        [memory drainEvents];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        node.value = @"1"; // Same production object mutates AFTER noteExecution.
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"observed_progress").count == 1, @"Switch value not recognized as progress");
        PGOutcomeRepeat(memory, node, @[node], 2);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Old count survived real progress");
        for(NSInteger i = 0; i < 6; i++)
        {
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            node.value = i % 2 ? @"1" : @"0";
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Useful switch was avoided");
        }
    });

    scenario(@"outcome_failed_skipped_or_unexecuted_do_not_count", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        for(NSInteger i = 0; i < 8; i++)
        {
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Selection alone counted");
            if(i % 2 == 0) [memory noteExecution:PGOutcomeOperate(node) succeeded:NO sourceNodes:@[node]];
        }
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"no_progress").count == 0, @"Failure or unexecuted candidate counted");
        for(NSDictionary *event in events) PGOutcomeRequire(event[@"count"] == nil, @"Unknown fabricated zero history");
        PGOutcomeRepeat(memory, node, @[node], 2);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Failures consumed success budget");
    });

    scenario(@"outcome_pixel_path_actionid_jitter_and_gestures", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        for(NSInteger i = 0; i < 3; i++)
        {
            PGOperate *operate = PGOutcomeOperate(node);
            operate.act = @[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS"][i];
            operate.actionID = [NSString stringWithFormat:@"volatile.%ld", (long)i];
            operate.stateID = [NSString stringWithFormat:@"pixels.%ld", (long)i];
            [memory noteExecution:operate succeeded:YES sourceNodes:@[node]];
            node.path = [node.path stringByAppendingString:@"/wrapper"];
            node.rect = (PGElementRect){21 + i, 161 + i, 80, 44};
            PGOutcomeObserve(memory, @[node]);
        }
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Geometry/path/model identity reset named target memory");
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"no_progress").count == 3, @"Gesture family split");
    });

    scenario(@"outcome_page_revisit_and_activity_isolation", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"other", @"Other", 20);
        PGOutcomeRepeat(memory, a, @[a], 3);
        PGOutcomeObserve(memory, @[b]);
        PGOutcomeRequire(![memory shouldAvoidNode:b], @"Different semantic page mixed");
        [memory observeNodes:@[a] activity:@"Screen.Beta" readable:YES];
        PGOutcomeRequire(![memory shouldAvoidNode:a], @"Different activity mixed");
        PGOutcomeObserve(memory, @[a]);
        PGOutcomeRequire([memory shouldAvoidNode:a], @"Return to original page forgot memory");
    });

    scenario(@"outcome_same_label_different_ids_remain_available", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"left", @"Open", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"right", @"Open", 140);
        PGOutcomeRepeat(memory, a, @[a, b], 3);
        PGOutcomeRequire([memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b], @"Shared label merged distinct IDs");
    });

    scenario(@"outcome_reused_id_different_direct_labels", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"reused", @"First", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"reused", @"Second", 140);
        PGOutcomeRepeat(memory, a, @[a, b], 3);
        PGOutcomeRequire([memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b], @"Reused ID merged differing labels");
    });

    scenario(@"outcome_reused_accessory_id_different_cell_subtree_labels", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"accessory", @"+", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"accessory", @"+", 140);
        PGElementNode *ca = PGOutcomeNode(@"Cell", @"row", @"", 20);
        PGElementNode *cb = PGOutcomeNode(@"Cell", @"row", @"", 140);
        PGElementNode *ta = PGOutcomeNode(@"StaticText", @"title", @"First entry", 20);
        PGElementNode *tb = PGOutcomeNode(@"StaticText", @"title", @"Second entry", 140);
        ta.interactive = tb.interactive = ta.clickable = tb.clickable = NO;
        ca.children = @[ta, a]; cb.children = @[tb, b];
        [PGElementNode assignPaths:@[ca, cb] parentPath:@""];
        PGOutcomeRepeat(memory, a, @[ca, cb], 3);
        PGOutcomeRequire([memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b], @"Cell context ignored");
        [memory noteExecution:PGOutcomeOperate(b) succeeded:YES sourceNodes:@[ca, cb]];
        PGOutcomeObserve(memory, @[cb, ca]);
        PGOutcomeRequire(![memory shouldAvoidNode:b] && [memory shouldAvoidNode:a], @"Tree reorder merged cell targets");
    });

    scenario(@"outcome_empty_unreadable_and_unknown_activity_interrupt", ^{
        for(NSInteger kind = 0; kind < 4; kind++)
        {
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
            PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
            PGOutcomeRepeat(memory, node, @[node], 2);
            [memory drainEvents];
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            PGElementNode *empty = [PGElementNode new];
            [memory observeNodes:kind == 0 ? @[] : (kind == 3 ? @[empty] : @[node])
                        activity:kind == 2 ? nil : @"Screen.Alpha" readable:kind != 1];
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Unreliable observation counted toward third");
            NSArray *events = [memory drainEvents];
            PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"no_progress").count == 0, @"Unknown observation misclassified");
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire([memory shouldAvoidNode:node], @"Unreliable observation erased confirmed history");
        }
    });

    scenario(@"outcome_gate_wait_interrupt_breaks_pending_and_current", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeRepeat(memory, node, @[node], 2);
        [memory drainEvents];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory interrupt]; // Even a gate that only waits must cut the edge.
        node.value = @"gate changed this";
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Gate observation settled interrupted ordinary action");
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0, @"Gate fabricated progress");
        [memory interrupt];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Gate execution reused stale observation");
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Gate erased previously confirmed count");
    });

    scenario(@"outcome_nonordinary_recovery_cannot_be_pending", ^{
        for(NSString *act in @[@"BACK", @"RESTART", @"WAIT", @"SWIPE_UP", @"", @"HOME"])
        {
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
            PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
            PGOutcomeObserve(memory, @[node]);
            PGOperate *operate = PGOutcomeOperate(node); operate.act = act;
            [memory noteExecution:operate succeeded:YES sourceNodes:@[node]];
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"no_progress").count == 0, @"Nonordinary action counted");
        }
    });

    scenario(@"outcome_lru_total_capacity_and_read_recency", ^{
        PGActionOutcomeMemory *memory = [[PGActionOutcomeMemory alloc] initWithCapacity:2];
        PGElementNode *a = PGOutcomeNode(@"Button", @"a", @"A", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"b", @"B", 140);
        PGElementNode *c = PGOutcomeNode(@"Button", @"c", @"C", 260);
        NSArray *page = @[a, b, c];
        PGOutcomeRepeat(memory, a, page, 3);
        PGOutcomeRepeat(memory, b, page, 3);
        PGOutcomeRequire([memory shouldAvoidNode:a], @"Missing initial entry"); // Touch A.
        PGOutcomeRepeat(memory, c, page, 3);
        PGOutcomeRequire([memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b] && [memory shouldAvoidNode:c], @"Capacity is not an LRU over page/action pairs");
        PGElementNode *other = PGOutcomeNode(@"Button", @"other", @"Other", 20);
        PGOutcomeRepeat(memory, other, @[other], 3);
        PGOutcomeObserve(memory, page);
        PGOutcomeRequire(![memory shouldAvoidNode:a], @"Cross-page records exceeded total capacity");
        PGOutcomeRequire([[memory valueForKey:@"entries"] count] == 2, @"Retained entries exceeded capacity");
    });

    scenario(@"outcome_capacity_clamp_and_bounded_audit_queue", ^{
        PGActionOutcomeMemory *zero = [[PGActionOutcomeMemory alloc] initWithCapacity:0];
        PGActionOutcomeMemory *huge = [[PGActionOutcomeMemory alloc] initWithCapacity:NSUIntegerMax];
        PGOutcomeRequire([[zero valueForKey:@"capacity"] unsignedIntegerValue] == 1 && [[huge valueForKey:@"capacity"] unsignedIntegerValue] == 512, @"Invalid capacities were not bounded");
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeRepeat(zero, node, @[node], 3);
        [zero drainEvents];
        for(NSInteger i = 0; i < 100; i++) PGOutcomeRequire([zero shouldAvoidNode:node], @"Avoidance disappeared");
        PGOutcomeRequire([zero drainEvents].count == 1, @"Repeated scoring inflated avoided metrics");
        for(NSInteger i = 0; i < 100; i++)
        {
            PGOutcomeObserve(zero, @[node]);
            [zero shouldAvoidNode:node];
        }
        NSArray *buffered = [zero drainEvents];
        PGOutcomeRequire(PGOutcomeStage(buffered, @"avoided").count == 64 && buffered.count <= 65 && [zero drainEvents].count == 0, @"Audit buffer/drain not bounded");
    });

    scenario(@"outcome_anonymous_geometry_is_conservative_and_jitter_tolerant", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"", @"", 31);
        PGElementNode *b = PGOutcomeNode(@"Button", @"", @"", 140);
        PGOutcomeRepeat(memory, a, @[a, b], 3);
        a.rect = (PGElementRect){33, 162, 80, 44}; // Crosses a typical coordinate bucket edge.
        PGOutcomeObserve(memory, @[a, b]);
        PGOutcomeRequire([memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b], @"Anonymous jitter or unrelated target mixed");
        a.rect = (PGElementRect){65, 162, 80, 44};
        PGOutcomeObserve(memory, @[a, b]);
        PGOutcomeRequire(![memory shouldAvoidNode:a], @"Large anonymous displacement reused a stale target");
    });

    scenario(@"outcome_anonymous_motion_is_unknown_not_progress", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"", @"", 31);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        node.rect = (PGElementRect){90, 160, 80, 44};
        PGOutcomeObserve(memory, @[node]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0 && PGOutcomeStage(events, @"no_progress").count == 0, @"Anonymous motion guessed as a known outcome");
    });

    scenario(@"outcome_type_value_progress_not_payload_or_actionid", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"TextField", @"field", @"Query", 20);
        PGOutcomeRepeat(memory, node, @[node], 2);
        [memory drainEvents];
        PGOperate *type = PGOutcomeOperate(node); type.text = @"private input";
        [memory noteExecution:type succeeded:YES sourceNodes:@[node]];
        node.value = @"private input";
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"observed_progress").count == 1, @"TYPE value change ignored");
        for(NSInteger i = 0; i < 3; i++)
        {
            PGOperate *attempt = PGOutcomeOperate(node);
            attempt.text = [NSString stringWithFormat:@"different payload %ld", (long)i];
            attempt.actionID = [NSString stringWithFormat:@"different action %ld", (long)i];
            [memory noteExecution:attempt succeeded:YES sourceNodes:@[node]];
            PGOutcomeObserve(memory, @[node]);
        }
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Changed TYPE payload reset an unchanged field");
        PGOutcomeRequire([memory shouldAvoidOperate:[PGOperate clickOnNode:node]], @"Node selector CLICK did not address TYPE family");
    });

    scenario(@"outcome_unknown_field_value_is_not_zero_or_empty", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"TextField", @"field", @"Query", 20);
        [node setValue:nil forKey:@"value"]; // Inject missing transport data despite the public nonnull contract.
        for(NSInteger i = 0; i < 4; i++)
        {
            PGOutcomeObserve(memory, @[node]);
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire(![memory shouldAvoidNode:node], @"Unknown value treated as known stable value");
        }
        node.value = @"0";
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"no_progress").count == 0, @"Unknown coerced to zero");
    });

    scenario(@"outcome_clear_structure_progress_resets_only_executed_action", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"a", @"A", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"b", @"B", 140);
        PGElementNode *newNode = PGOutcomeNode(@"StaticText", @"new", @"New panel", 20);
        PGOutcomeRepeat(memory, a, @[a, b], 2);
        PGOutcomeRepeat(memory, b, @[a, b], 3);
        [memory drainEvents];
        [memory noteExecution:PGOutcomeOperate(a) succeeded:YES sourceNodes:@[a, b]];
        PGOutcomeObserve(memory, @[a, b, newNode]);
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"observed_progress").count == 1, @"Added structure was not progress");
        PGOutcomeObserve(memory, @[a, b]);
        PGOutcomeRequire(![memory shouldAvoidNode:a] && [memory shouldAvoidNode:b], @"Progress erased unrelated action or retained executed count");
        PGOutcomeRepeat(memory, a, @[a, b], 2);
        PGOutcomeRequire(![memory shouldAvoidNode:a], @"Progress failed to clear prior action history");
    });

    scenario(@"outcome_scaled_operate_uses_query_or_selector_locator", ^{
        for(NSInteger kind = 0; kind < 3; kind++)
        {
            PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
            PGElementNode *node = PGOutcomeNode(@"Button", @"target", @"Open", 120);
            node.controller = @"Controller";
            PGElementNode *other = PGOutcomeNode(@"Button", @"other", @"Open", 300);
            PGOutcomeObserve(memory, @[node, other]);
            for(NSInteger i = 0; i < 3; i++)
            {
                PGOperate *operate = PGOutcomeOperate(node);
                operate.rect = (PGElementRect){40, 53, 26, 14}; // points vs source pixels
                if(kind == 0) operate.queryIdentifier = @"target";
                if(kind == 1) operate.actionID = [NSString stringWithFormat:@"Screen.Alpha|%@|%@|%@|%@", node.controller, node.path, node.type, node.identifier];
                if(kind == 2) operate.queryText = @"Open"; // Ambiguous label cannot bridge scaling.
                [memory noteExecution:operate succeeded:YES sourceNodes:@[node, other]];
                PGOutcomeObserve(memory, @[node, other]);
            }
            PGOutcomeRequire([memory shouldAvoidNode:node] == (kind < 2), @"Scaled identity mapping guessed or lost an exact identity");
            PGOutcomeRequire(![memory shouldAvoidNode:other], @"Scaled source selected wrong node");
        }
    });

    scenario(@"outcome_query_text_can_bridge_unique_scaled_target", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"", @"Unique", 120);
        PGOutcomeObserve(memory, @[node]);
        for(NSInteger i = 0; i < 3; i++)
        {
            PGOperate *operate = PGOutcomeOperate(node); operate.rect = (PGElementRect){40, 53, 26, 14};
            operate.queryText = @"Unique";
            [memory noteExecution:operate succeeded:YES sourceNodes:@[node]];
            PGOutcomeObserve(memory, @[node]);
        }
        PGOutcomeRequire([memory shouldAvoidNode:node], @"Unique query text did not bridge coordinates");
    });

    scenario(@"outcome_source_mismatch_or_double_execution_drops_edge", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGElementNode *other = PGOutcomeNode(@"Button", @"other", @"Other", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(other) succeeded:YES sourceNodes:@[other]];
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        PGOutcomeObserve(memory, @[node]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"no_progress").count == 0 && PGOutcomeStage(events, @"interrupted").count == 2, @"Unmatched source or intervening execution made a false edge");
    });

    scenario(@"outcome_each_success_is_settled_at_most_once", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        for(NSInteger i = 0; i < 8; i++) PGOutcomeObserve(memory, @[node]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"no_progress").count == 1 && ![memory shouldAvoidNode:node], @"Repeated observations counted one execution more than once");
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:NO sourceNodes:@[node]];
        PGOutcomeObserve(memory, @[node]);
        events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"no_progress").count == 0 && PGOutcomeStage(events, @"interrupted").count == 1, @"Failed intervening execution left a pending edge");
    });

    scenario(@"outcome_overlapping_anonymous_controls_stay_unknown", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"", @"", 31);
        PGElementNode *b = PGOutcomeNode(@"Button", @"", @"", 33);
        for(NSInteger i = 0; i < 5; i++)
        {
            PGOutcomeObserve(memory, @[a, b]);
            [memory noteExecution:PGOutcomeOperate(a) succeeded:YES sourceNodes:@[a, b]];
            PGOutcomeObserve(memory, @[a, b]);
            PGOutcomeRequire(![memory shouldAvoidNode:a] && ![memory shouldAvoidNode:b], @"Overlapping unnamed controls were conflated");
        }
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"no_progress").count == 0, @"Ambiguous geometry counted as a known outcome");
    });

    scenario(@"outcome_unknown_to_known_field_value_does_not_invent_progress", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Switch", @"toggle", @"Mode", 20);
        [node setValue:nil forKey:@"value"];
        PGOutcomeObserve(memory, @[node]);
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        node.value = @"0";
        PGOutcomeObserve(memory, @[node]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0 && PGOutcomeStage(events, @"no_progress").count == 0, @"Unknown value was coerced into a state");
    });

    scenario(@"outcome_activity_transition_is_progress_for_executed_action_only", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"tap", @"Open", 20);
        PGOutcomeRepeat(memory, node, @[node], 2);
        [memory drainEvents];
        [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
        [memory observeNodes:@[node] activity:@"Screen.Beta" readable:YES];
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"observed_progress").count == 1, @"Activity change was not progress");
        PGOutcomeObserve(memory, @[node]);
        PGOutcomeRepeat(memory, node, @[node], 2);
        PGOutcomeRequire(![memory shouldAvoidNode:node], @"Original page retained executed action's old count");
    });

    scenario(@"outcome_audit_contains_no_raw_content_and_hashes_are_salted", ^{
        PGElementNode *node = PGOutcomeNode(@"Button", @"private.identifier", @"private label content", 20);
        node.value = @"secret value";
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGOutcomeRepeat(memory, node, @[node], 3);
        [memory shouldAvoidNode:node];
        NSArray *events = [memory drainEvents];
        NSData *data = [NSJSONSerialization dataWithJSONObject:events options:0 error:NULL];
        NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        PGOutcomeRequire(![json containsString:@"private"] && ![json containsString:@"secret"] && ![json containsString:@"Screen.Alpha"], @"Audit leaked raw content");
        for(NSDictionary *event in events)
            PGOutcomeRequire([event[@"page_key"] hasPrefix:@"h:"] && [event[@"action_key"] hasPrefix:@"h:"], @"Audit lacks hashed keys");
        PGActionOutcomeMemory *other = [PGActionOutcomeMemory new];
        PGOutcomeRepeat(other, node, @[node], 1);
        PGOutcomeRequire(![[other drainEvents].firstObject[@"action_key"] isEqual:events.firstObject[@"action_key"]], @"Hash was not salted per run");
    });

    scenario(@"outcome_search_retries_after_type_changes_value_state", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *field = PGOutcomeNode(@"TextField", @"query", @"Query", 20);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 140);
        NSArray *page = @[field, search];
        PGOutcomeRepeat(memory, search, page, 3);
        PGOutcomeRequire([memory shouldAvoidNode:search], @"Empty-form Search did not reach budget");
        [memory drainEvents];
        [memory noteExecution:PGOutcomeOperate(field) succeeded:YES sourceNodes:page];
        field.value = @"private query";
        PGOutcomeObserve(memory, page);
        PGOutcomeRequire(PGOutcomeStage([memory drainEvents], @"observed_progress").count == 1, @"TYPE was not observed as progress");
        PGOutcomeRequire(![memory shouldAvoidNode:search] && ![memory shouldAvoidOperate:PGOutcomeOperate(search)], @"Search retained empty-form budget after TYPE");
        for(NSInteger i = 1; i <= 3; i++)
        {
            [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:page];
            PGOutcomeObserve(memory, page);
            NSDictionary *event = PGOutcomeStage([memory drainEvents], @"no_progress").lastObject;
            PGOutcomeRequire([event[@"count"] integerValue] == i, @"New value state inherited old confirmations");
        }
        PGOutcomeRequire([memory shouldAvoidNode:search], @"New value state never exhausted its own budget");
        field.value = @"";
        PGOutcomeObserve(memory, page);
        PGOutcomeRequire([memory shouldAvoidNode:search], @"Returning to known empty form lost its original budget");
        field.value = @"private query";
        PGOutcomeObserve(memory, page);
        PGOutcomeRequire([memory shouldAvoidNode:search], @"Returning to filled form lost its separate budget");
    });

    scenario(@"outcome_unknown_value_neither_avoids_nor_erases_known_budget", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *field = PGOutcomeNode(@"TextField", @"query", @"Query", 20);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 140);
        NSArray *page = @[field, search];
        PGOutcomeRepeat(memory, search, page, 3);
        [memory drainEvents];
        [field setValue:nil forKey:@"value"];
        PGOutcomeObserve(memory, page);
        PGOutcomeRequire(![memory shouldAvoidNode:search], @"Unknown form value reused known empty-form budget");
        [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:page];
        field.value = @"";
        PGOutcomeObserve(memory, page);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0 && PGOutcomeStage(events, @"no_progress").count == 0, @"Unknown value invented a known outcome");
        for(NSDictionary *event in events) PGOutcomeRequire(event[@"count"] == nil, @"Unknown state exposed confirmed or fabricated zero count");
        PGOutcomeRequire([memory shouldAvoidNode:search], @"Unknown observation erased confirmed known-state budget");
    });

    scenario(@"outcome_duplicate_fields_swap_values_at_unique_positions", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"TextField", @"reused", @"Query", 20);
        PGElementNode *b = PGOutcomeNode(@"TextField", @"reused", @"Query", 140);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 260);
        a.value = @"private a"; b.value = @"private b";
        PGOutcomeObserve(memory, @[a, b, search]);
        [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:@[a, b, search]];
        a.value = @"private b"; b.value = @"private a";
        PGOutcomeObserve(memory, @[b, search, a]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"observed_progress").count == 1 && PGOutcomeStage(events, @"no_progress").count == 0, @"Sorted duplicate values hid positional swap");
    });

    scenario(@"outcome_duplicate_value_change_without_pairing_is_unknown", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"TextField", @"reused", @"Query", 20);
        PGElementNode *b = PGOutcomeNode(@"TextField", @"reused", @"Query", 140);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 260);
        a.value = @"a"; b.value = @"b";
        PGOutcomeObserve(memory, @[a, b, search]);
        [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:@[a, b, search]];
        a.rect = (PGElementRect){400, 160, 80, 44};
        a.value = @"changed";
        PGOutcomeObserve(memory, @[a, b, search]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"observed_progress").count == 0 && PGOutcomeStage(events, @"no_progress").count == 0, @"Unpaired duplicate value guessed as progress");
        for(NSDictionary *event in events) PGOutcomeRequire(event[@"count"] == nil, @"Unpaired value manufactured a count");
    });

    scenario(@"outcome_geometry_pairing_must_be_one_to_one", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"Button", @"", @"", 20);
        PGElementNode *b = PGOutcomeNode(@"Button", @"", @"", 23);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 260);
        PGOutcomeObserve(memory, @[a, b, search]);
        [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:@[a, b, search]];
        a.rect = (PGElementRect){21, 160, 80, 44};
        b.rect = (PGElementRect){140, 160, 80, 44};
        PGOutcomeObserve(memory, @[a, b, search]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"no_progress").count == 0, @"Two old nodes matched the same new geometry");
    });

    scenario(@"outcome_current_to_source_anonymous_motion_interrupts", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *observed = PGOutcomeNode(@"Button", @"", @"", 20);
        PGElementNode *source = PGOutcomeNode(@"Button", @"", @"", 120);
        PGOutcomeObserve(memory, @[observed]);
        [memory noteExecution:PGOutcomeOperate(source) succeeded:YES sourceNodes:@[source]];
        PGOutcomeObserve(memory, @[observed]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"no_progress").count == 0 && PGOutcomeStage(events, @"observed_progress").count == 0, @"Stale anonymous source was attributed to old observation");
        for(NSDictionary *event in events) PGOutcomeRequire(event[@"count"] == nil, @"Unresolved source invented a count");
    });

    scenario(@"outcome_current_to_source_duplicate_value_swap_interrupts", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *a = PGOutcomeNode(@"TextField", @"reused", @"Query", 20);
        PGElementNode *b = PGOutcomeNode(@"TextField", @"reused", @"Query", 140);
        PGElementNode *search = PGOutcomeNode(@"Button", @"search", @"Search", 260);
        a.value = @"a"; b.value = @"b";
        PGOutcomeObserve(memory, @[a, b, search]);
        a.value = @"b"; b.value = @"a";
        [memory noteExecution:PGOutcomeOperate(search) succeeded:YES sourceNodes:@[a, b, search]];
        a.value = @"a"; b.value = @"b";
        PGOutcomeObserve(memory, @[a, b, search]);
        NSArray *events = [memory drainEvents];
        PGOutcomeRequire(PGOutcomeStage(events, @"interrupted").count == 1 && PGOutcomeStage(events, @"no_progress").count == 0, @"Changed duplicate source bypassed source validation");
    });

    scenario(@"outcome_overflow_preserves_100_avoided_counts_and_drains", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Button", @"private.id", @"private label", 20);
        PGOutcomeRepeat(memory, node, @[node], 3);
        [memory drainEvents];
        for(NSUInteger i = 0; i < 100; i++)
        {
            PGOutcomeObserve(memory, @[node]);
            PGOutcomeRequire([memory shouldAvoidNode:node], @"Lost trained avoidance");
            [memory shouldAvoidNode:node]; // Repeated scoring still deduplicates.
        }
        NSArray *events = [memory drainEvents];
        NSArray *overflow = PGOutcomeStage(events, @"buffer_overflow");
        PGOutcomeRequire(events.count == 65 && PGOutcomeStage(events, @"avoided").count == 64 && overflow.count == 1, @"Expected 64 details plus one overflow summary");
        PGOutcomeRequire([overflow.firstObject[@"dropped_counts"] isEqual:@{@"observed_progress": @0, @"no_progress": @0, @"interrupted": @0, @"avoided": @36}], @"Dropped avoided count was lost or inflated");
        NSString *json = [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:events options:0 error:NULL] encoding:NSUTF8StringEncoding];
        PGOutcomeRequire(![json containsString:@"private"] && ![json containsString:@"Screen.Alpha"], @"Overflow audit leaked raw content");
        PGOutcomeRequire([memory drainEvents].count == 0, @"Overflow summary survived drain");
        PGOutcomeObserve(memory, @[node]); [memory shouldAvoidNode:node];
        PGOutcomeRequire([memory drainEvents].count == 1, @"New drain inherited old overflow");
    });

    scenario(@"outcome_overflow_counts_all_real_stages_exactly", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        PGElementNode *node = PGOutcomeNode(@"Switch", @"switch", @"Mode", 20);
        NSMutableDictionary *expected = [@{@"observed_progress": @0, @"no_progress": @0, @"interrupted": @0, @"avoided": @0} mutableCopy];
        for(NSUInteger i = 0; i < 30; i++)
        {
            node.value = @"0";
            PGOutcomeRepeat(memory, node, @[node], 3);
            [memory shouldAvoidNode:node];
            [memory noteExecution:PGOutcomeOperate(node) succeeded:YES sourceNodes:@[node]];
            node.value = @"1"; PGOutcomeObserve(memory, @[node]);
            [memory noteExecution:PGOutcomeOperate(node) succeeded:NO sourceNodes:@[node]];
        }
        NSArray *events = [memory drainEvents];
        NSArray *overflow = PGOutcomeStage(events, @"buffer_overflow");
        PGOutcomeRequire(events.count == 65 && overflow.count == 1, @"Mixed overflow did not remain bounded");
        for(NSDictionary *event in events)
        {
            if([event[@"stage"] isEqual:@"buffer_overflow"])
                for(NSString *stage in expected.allKeys) expected[stage] = @([expected[stage] integerValue] + [event[@"dropped_counts"][stage] integerValue]);
            else expected[event[@"stage"]] = @([expected[event[@"stage"]] integerValue] + 1);
        }
        PGOutcomeRequire([expected isEqual:@{@"observed_progress": @30, @"no_progress": @90, @"interrupted": @30, @"avoided": @30}], @"Overflow failed to conserve real stage totals");
        PGOutcomeRequire([memory drainEvents].count == 0, @"Mixed overflow not cleared");
    });

    scenario(@"outcome_many_unique_named_nodes_ignore_geometry_and_order", ^{
        PGActionOutcomeMemory *memory = [PGActionOutcomeMemory new];
        NSMutableArray *nodes = [NSMutableArray array];
        for(NSUInteger i = 0; i < 512; i++)
            [nodes addObject:PGOutcomeNode(@"Button", [NSString stringWithFormat:@"unique.%lu", (unsigned long)i], [NSString stringWithFormat:@"Open %lu", (unsigned long)i], 20)];
        PGElementNode *target = nodes.firstObject;
        PGOutcomeRepeat(memory, target, nodes, 2);
        [memory noteExecution:PGOutcomeOperate(target) succeeded:YES sourceNodes:nodes];
        for(PGElementNode *node in nodes) node.rect = (PGElementRect){900, 160, 0, 0};
        PGOutcomeObserve(memory, nodes.reverseObjectEnumerator.allObjects);
        PGOutcomeRequire([memory shouldAvoidNode:target], @"Unique semantic identities required geometry pairing");
        for(PGElementNode *node in nodes)
            PGOutcomeRequire([memory shouldAvoidNode:node] == (node == target), @"Unique identity lookup conflated unrelated controls");
    });

    return results;
}
