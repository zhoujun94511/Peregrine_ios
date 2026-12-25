#import "external_outcome_scenarios.h"
#import "PGActionOutcomeMemory.h"
#import "PGOperate.h"

// Declarations, not replacement implementations. Keep the frozen pre-fix
// production root compilable while exercising exactly the same scenario bodies.
@interface PGActionOutcomeMemory (PGExternalOutcomeContract)
- (instancetype)initWithCapacity:(NSUInteger)capacity clock:(NSTimeInterval (^)(void))clock;
- (void)noteExecution:(PGOperate *)operate succeeded:(BOOL)succeeded
         sourceNodes:(NSArray<PGElementNode *> *)nodes executionID:(NSString *)executionID;
- (BOOL)observeExternalProcess;
- (BOOL)holdExternalReturn;
@end

static void PGExternalRequire(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"ExternalOutcomeScenarioFailure" reason:reason userInfo:nil];
}

static PGActionOutcomeMemory *PGExternalMemory(NSTimeInterval (^clock)(void))
{
    PGActionOutcomeMemory *memory = [PGActionOutcomeMemory alloc];
    if([memory respondsToSelector:@selector(initWithCapacity:clock:)])
        return [memory initWithCapacity:128 clock:clock];
    return [memory initWithCapacity:128];
}

static PGElementNode *PGExternalNode(NSString *type, NSString *identifier, NSInteger left)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type; node.identifier = identifier; node.label = identifier;
    node.path = [@"root/" stringByAppendingString:identifier];
    node.value = @""; node.rect = (PGElementRect){left, 160, 80, 44};
    node.visible = YES; node.clickable = YES; node.interactive = YES; node.children = @[];
    return node;
}

static NSArray<PGElementNode *> *PGExternalPage(void)
{
    return @[PGExternalNode(@"Button", @"entry.a", 20),
             PGExternalNode(@"Button", @"entry.b", 140),
             PGExternalNode(@"TextField", @"query", 260)];
}

static void PGExternalObserve(PGActionOutcomeMemory *memory, NSArray *nodes)
{
    [memory observeNodes:nodes activity:@"Screen.Alpha" readable:YES];
}

static void PGExternalExecute(PGActionOutcomeMemory *memory, PGOperate *operate,
                              BOOL succeeded, NSArray *nodes, NSString *executionID)
{
    if([memory respondsToSelector:@selector(noteExecution:succeeded:sourceNodes:executionID:)])
        [memory noteExecution:operate succeeded:succeeded sourceNodes:nodes executionID:executionID];
    else [memory noteExecution:operate succeeded:succeeded sourceNodes:nodes];
}

static void PGExternalClick(PGActionOutcomeMemory *memory, PGElementNode *node,
                            NSArray *nodes, NSString *executionID)
{
    PGExternalExecute(memory, [PGOperate clickOnNode:node], YES, nodes, executionID);
}

static BOOL PGExternalEnter(PGActionOutcomeMemory *memory)
{
    if([memory respondsToSelector:@selector(observeExternalProcess)]) return [memory observeExternalProcess];
    [memory interrupt];
    return NO;
}

static BOOL PGExternalHold(PGActionOutcomeMemory *memory)
{
    if([memory respondsToSelector:@selector(holdExternalReturn)]) return [memory holdExternalReturn];
    return NO;
}

static NSArray<NSDictionary *> *PGExternalStage(NSArray<NSDictionary *> *events, NSString *stage)
{
    NSMutableArray *found = [NSMutableArray array];
    for(NSDictionary *event in events) if([event[@"stage"] isEqual:stage]) [found addObject:event];
    return found;
}

static void PGExternalNoProgressCredit(NSArray<NSDictionary *> *events)
{
    PGExternalRequire(PGExternalStage(events, @"observed_progress").count == 0,
                      @"external observation/activation must not be credited as ordinary progress");
}

static void PGExternalCheckOrigin(NSDictionary *event, NSString *executionID)
{
    PGExternalRequire([event[@"scene"] isEqual:@"external_process"], @"external event lost its generic scene");
    PGExternalRequire([event[@"execution_id"] isEqual:executionID], @"external event lost the actual ordinary execution ID");
}

static void PGExternalCool(PGActionOutcomeMemory *memory, NSArray *nodes, NSUInteger observations)
{
    for(NSUInteger index = 1; index <= observations; index++)
    {
        PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]] == (index < observations),
                          @"cooldown did not expire on the expected ordinary observation");
    }
}

static void PGExternalTrain(PGActionOutcomeMemory *memory, PGElementNode *node,
                            NSArray *nodes, NSUInteger count, NSString *prefix)
{
    PGExternalObserve(memory, nodes);
    for(NSUInteger index = 0; index < count; index++)
    {
        PGExternalClick(memory, node, nodes, [NSString stringWithFormat:@"%@.%lu", prefix, (unsigned long)index]);
        PGExternalObserve(memory, nodes);
    }
}

NSArray<NSDictionary *> *PGExternalOutcomeScenarios(void)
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
            [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name}];
        }
    };

    scenario(@"external_pending_success_enters_and_cools_only_its_origin", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"pending.1");
        now += 0.2;
        PGExternalRequire(PGExternalEnter(memory), @"completed pending ordinary action cannot enter external correlation");
        PGExternalRequire(PGExternalHold(memory), @"activation verification hold lost the external origin");
        PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]] && ![memory shouldAvoidNode:nodes[1]],
                          @"external return must cool only the executed entrance");
        NSArray *events = [memory drainEvents];
        for(NSString *stage in @[@"protected_entered", @"protected_return", @"protected_avoided"])
        {
            NSArray *matches = PGExternalStage(events, stage);
            PGExternalRequire(matches.count == 1, [@"expected one external event: " stringByAppendingString:stage]);
            PGExternalCheckOrigin(matches.firstObject, @"pending.1");
        }
        PGExternalRequire(PGExternalStage(events, @"no_progress").count == 0 &&
                          PGExternalStage(events, @"no_progress_reclassified").count == 0,
                          @"a pending direct return has no settled no-progress contribution to reclassify");
        PGExternalNoProgressCredit(events);
    });

    scenario(@"external_delayed_background_preserves_single_frame_fact_and_execution_id", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"delayed.1");
        now = 100.47; PGExternalObserve(memory, nodes);
        NSArray *early = [memory drainEvents];
        NSArray *facts = PGExternalStage(early, @"no_progress");
        PGExternalRequire(facts.count == 1 && [facts.firstObject[@"execution_id"] isEqual:@"delayed.1"],
                          @"the first unchanged frame must remain an identifiable observation fact");
        now = 101.2;
        PGExternalRequire(PGExternalEnter(memory), @"same-page settlement discarded the recent completed origin/before snapshot");
        PGExternalRequire(PGExternalHold(memory), @"ACTIVATE verification must retain correlation only");
        PGExternalRequire(PGExternalStage([memory drainEvents], @"no_progress_reclassified").count == 0,
                          @"budget was reclassified before a matching ordinary return");
        PGExternalObserve(memory, nodes); [memory shouldAvoidNode:nodes[0]];
        NSArray *returned = [memory drainEvents];
        NSArray *corrections = PGExternalStage(returned, @"no_progress_reclassified");
        PGExternalRequire(corrections.count == 1, @"matching return must correct exactly one ordinary budget contribution");
        PGExternalCheckOrigin(corrections.firstObject, @"delayed.1");
        PGExternalCheckOrigin(PGExternalStage(returned, @"protected_return").firstObject, @"delayed.1");
        PGExternalObserve(memory, nodes);
        PGExternalRequire(PGExternalStage([memory drainEvents], @"no_progress_reclassified").count == 0,
                          @"one execution was reclassified more than once");
        PGExternalNoProgressCredit(returned);
    });

    scenario(@"external_four_delayed_round_trips_remain_finite_8_16_32_32", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        for(NSUInteger round = 0; round < 4; round++)
        {
            PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"ordinary count permanently poisoned a retried external entry");
            NSString *executionID = [NSString stringWithFormat:@"repeat.%lu", (unsigned long)round];
            PGExternalClick(memory, nodes[0], nodes, executionID);
            now += 0.47; PGExternalObserve(memory, nodes);
            now += 0.73; PGExternalRequire(PGExternalEnter(memory), @"recent source lost during repeated round trips");
            PGExternalObserve(memory, nodes);
            PGExternalRequire([memory shouldAvoidNode:nodes[0]] && ![memory shouldAvoidNode:nodes[1]], @"return cooled the wrong entrance");
            NSArray *events = [memory drainEvents];
            NSArray *returns = PGExternalStage(events, @"protected_return");
            NSUInteger cooldown = round == 0 ? 8 : (round == 1 ? 16 : 32);
            PGExternalRequire(returns.count == 1 && [returns.firstObject[@"cooldown_observations"] unsignedIntegerValue] == cooldown,
                              @"external return lost the bounded increasing retry budget");
            PGExternalCheckOrigin(returns.firstObject, executionID);
            PGExternalRequire(PGExternalStage(events, @"no_progress").count == 1 &&
                              PGExternalStage(events, @"no_progress_reclassified").count == 1,
                              @"each delayed execution needs one unchanged-frame fact and one budget correction");
            PGExternalNoProgressCredit(events);
            PGExternalCool(memory, nodes, cooldown);
            [memory drainEvents]; now += 0.1;
        }
    });

    scenario(@"external_reclassification_preserves_two_prior_confirmations_for_same_entry", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage();
        PGExternalTrain(memory, nodes[0], nodes, 2, @"prior"); [memory drainEvents];
        PGExternalClick(memory, nodes[0], nodes, @"third.external");
        now += 0.47; PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"fixture must reach three ordinary confirmations before correction");
        now += 0.73; PGExternalRequire(PGExternalEnter(memory), @"third settled execution lost its recent source");
        PGExternalObserve(memory, nodes); PGExternalCool(memory, nodes, 8);
        PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"the matched execution's own contribution was not withdrawn");
        PGExternalClick(memory, nodes[0], nodes, @"later.ordinary"); PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"correction erased the other two confirmed ordinary executions");
    });

    scenario(@"external_saturated_ordinary_count_has_zero_delta_and_is_not_decremented", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage();
        PGExternalTrain(memory, nodes[0], nodes, 3, @"saturated");
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"fixture did not saturate ordinary history");
        // Deliberately exercise the public recorder despite selector avoidance:
        // an already-capped confirmation contributes zero, not another count.
        PGExternalClick(memory, nodes[0], nodes, @"saturated.extra");
        now += 0.47; PGExternalObserve(memory, nodes);
        now += 0.73; PGExternalRequire(PGExternalEnter(memory), @"saturated fixture lost recent execution");
        PGExternalObserve(memory, nodes);
        for(NSUInteger index = 0; index < 8; index++) PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"zero-delta correction subtracted an older confirmed execution");
        PGExternalRequire(![memory shouldAvoidNode:nodes[1]], @"saturated history affected another entrance");
    });

    scenario(@"external_return_preserves_two_confirmations_of_another_entry", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalTrain(memory, nodes[1], nodes, 2, @"other.prior");
        PGExternalClick(memory, nodes[0], nodes, @"origin.external");
        now += 0.47; PGExternalObserve(memory, nodes);
        now += 0.73; PGExternalRequire(PGExternalEnter(memory), @"origin did not enter external correlation");
        PGExternalObserve(memory, nodes);
        PGExternalRequire(![memory shouldAvoidNode:nodes[1]], @"other entrance inherited external cooldown");
        PGExternalClick(memory, nodes[1], nodes, @"other.third"); PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[1]], @"external correction erased the other entrance's two prior confirmations");
    });

    scenario(@"external_queries_do_not_spend_cooldown_and_events_are_deduplicated", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"queries.1");
        PGExternalRequire(PGExternalEnter(memory), @"pending origin was not admitted"); PGExternalObserve(memory, nodes);
        for(NSUInteger index = 0; index < 100; index++)
        {
            PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"selection query consumed cooldown");
            PGExternalRequire(![memory shouldAvoidNode:nodes[1]], @"another entrance was suppressed");
        }
        NSArray *events = [memory drainEvents];
        PGExternalRequire(PGExternalStage(events, @"protected_avoided").count == 1, @"one observation counted filtering repeatedly");
        PGExternalCheckOrigin(PGExternalStage(events, @"protected_avoided").firstObject, @"queries.1");
        PGExternalCool(memory, nodes, 8);
    });

    scenario(@"external_value_states_isolate_cooldown_and_restore_known_state_history", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGElementNode *field = nodes[2]; field.value = @"first";
        PGExternalObserve(memory, nodes); PGExternalClick(memory, nodes[0], nodes, @"values.1");
        PGExternalRequire(PGExternalEnter(memory), @"known-value origin was not admitted"); PGExternalObserve(memory, nodes);
        field.value = @"second"; PGExternalObserve(memory, nodes);
        PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"changed value inherited old cooldown");
        field.value = @"first"; PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"known-state revisit lost its recent cooldown");
    });

    for(NSString *change in @[@"value", @"page", @"unknown_value", @"geometry"])
        scenario([@"external_changed_or_unknown_recent_source_is_not_reused_" stringByAppendingString:change], ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage();
            if([change isEqual:@"geometry"])
            {
                PGElementNode *anonymous = nodes[0]; anonymous.identifier = @""; anonymous.label = @"";
            }
            PGExternalObserve(memory, nodes); PGExternalClick(memory, nodes[0], nodes, @"changed.1");
            now += 0.47; PGExternalObserve(memory, nodes);
            if([change isEqual:@"value"]) ((PGElementNode *)nodes[2]).value = @"new value";
            if([change isEqual:@"unknown_value"]) [nodes[2] setValue:nil forKey:@"value"];
            if([change isEqual:@"geometry"]) ((PGElementNode *)nodes[0]).rect = (PGElementRect){80, 160, 80, 44};
            if([change isEqual:@"page"]) [memory observeNodes:nodes activity:@"Screen.Beta" readable:YES];
            else PGExternalObserve(memory, nodes);
            now += 0.1;
            PGExternalRequire(!PGExternalEnter(memory), @"changed/unknown ordinary observation retained an old recent origin");
            PGExternalRequire(!PGExternalHold(memory), @"rejected origin was resurrected by an activation hold");
            PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_return").count == 0, @"unmatched recent source created a return");
        });

    for(NSString *change in @[@"value", @"page", @"unknown_value"])
        scenario([@"external_return_requires_same_page_and_known_value_" stringByAppendingString:change], ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
            PGExternalClick(memory, nodes[0], nodes, @"return.changed");
            PGExternalRequire(PGExternalEnter(memory), @"pending source was not admitted");
            if([change isEqual:@"value"]) ((PGElementNode *)nodes[2]).value = @"new value";
            if([change isEqual:@"unknown_value"]) [nodes[2] setValue:nil forKey:@"value"];
            if([change isEqual:@"page"]) [memory observeNodes:nodes activity:@"Screen.Beta" readable:YES];
            else PGExternalObserve(memory, nodes);
            NSArray *events = [memory drainEvents];
            PGExternalRequire(PGExternalStage(events, @"protected_return").count == 0 && ![memory shouldAvoidNode:nodes[0]],
                              @"unmatched return created an origin cooldown");
            PGExternalRequire(PGExternalStage(events, @"no_progress_reclassified").count == 0, @"unmatched return corrected ordinary history");
            PGExternalNoProgressCredit(events);
            ((PGElementNode *)nodes[2]).value = @""; PGExternalObserve(memory, nodes);
            PGExternalRequire(![memory shouldAvoidNode:nodes[0]] && !PGExternalHold(memory), @"later original frame resurrected a consumed unmatched token");
        });

    scenario(@"external_recent_two_second_window_is_anchored_to_execution_not_queries", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"expired.1");
        now = 100.47; PGExternalObserve(memory, nodes);
        for(NSUInteger index = 0; index < 10; index++)
        {
            now = 100.5 + index * 0.15;
            PGExternalObserve(memory, nodes); [memory shouldAvoidNode:nodes[0]];
        }
        now = 102.01;
        PGExternalRequire(!PGExternalEnter(memory), @"ordinary observations or eligibility queries extended the two-second admission window");
        PGExternalRequire(!PGExternalHold(memory), @"expired recent source was resurrected by hold");
        NSArray *events = [memory drainEvents];
        PGExternalRequire(PGExternalStage(events, @"no_progress").count == 1 &&
                          PGExternalStage(events, @"no_progress_reclassified").count == 0,
                          @"expired candidate changed the original settled observation budget");
    });

    scenario(@"external_recent_just_inside_two_seconds_still_correlates", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"inside.1"); now += 0.47; PGExternalObserve(memory, nodes);
        now = 101.999;
        PGExternalRequire(PGExternalEnter(memory), @"recent admission window expired before two seconds");
        PGExternalObserve(memory, nodes); PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"accepted recent source did not cool on return");
    });

    scenario(@"external_later_success_replaces_origin_instead_of_punishing_previous_entry", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"old.a"); now += 0.1; PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[1], nodes, @"latest.b"); now += 0.1;
        PGExternalRequire(PGExternalEnter(memory), @"latest successful ordinary source was not retained"); PGExternalObserve(memory, nodes);
        PGExternalRequire(![memory shouldAvoidNode:nodes[0]] && [memory shouldAvoidNode:nodes[1]], @"later execution was attributed to the previous entrance");
        NSArray *returns = PGExternalStage([memory drainEvents], @"protected_return");
        PGExternalRequire(returns.count == 1, @"expected exactly one latest-source return");
        PGExternalCheckOrigin(returns.firstObject, @"latest.b");
    });

    for(NSString *act in @[@"SWIPE_UP", @"BACK", @"WAIT", @"RESTART", @"HOME", @"SCHEMA", @"FAILED_CLICK"])
        scenario([@"external_intervening_execution_clears_recent_" stringByAppendingString:act], ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
            PGExternalClick(memory, nodes[0], nodes, @"before.intervention"); now += 0.47; PGExternalObserve(memory, nodes);
            PGOperate *intervening = [PGOperate clickOnNode:nodes[1]];
            BOOL failed = [act isEqual:@"FAILED_CLICK"]; intervening.act = failed ? @"CLICK" : act;
            // Runner must not call this recorder for a proven zero-injection
            // skip. Here an execution was delivered to Memory deliberately.
            PGExternalExecute(memory, intervening, !failed, nodes, @"intervening.1");
            now += 0.1;
            PGExternalRequire(!PGExternalEnter(memory) && !PGExternalHold(memory), @"failed or nonordinary intervening execution preserved the previous origin");
            PGExternalObserve(memory, nodes);
            PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_return").count == 0, @"intervening execution produced an external return");
        });

    for(NSString *boundary in @[@"interrupt", @"restart", @"unknown_scene", @"switched_scene", @"unreadable", @"empty", @"unknown_activity"])
        scenario([@"external_active_token_is_cut_by_" stringByAppendingString:boundary], ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
            PGExternalClick(memory, nodes[0], nodes, @"boundary.1");
            PGExternalRequire(PGExternalEnter(memory), @"fixture could not establish an external token");
            if([boundary isEqual:@"interrupt"]) [memory interrupt];
            else if([boundary isEqual:@"restart"])
            {
                // Tests the lifecycle recorder boundary, not AppWatch/runner wiring.
                PGOperate *restart = [PGOperate new]; restart.act = @"RESTART";
                PGExternalExecute(memory, restart, YES, @[], @"lifecycle.1");
            }
            else if([boundary isEqual:@"unknown_scene"]) [memory observeProtectedScene:nil];
            else if([boundary isEqual:@"switched_scene"]) [memory observeProtectedScene:@"image_preview"];
            else if([boundary isEqual:@"unreadable"]) [memory observeNodes:nodes activity:@"Screen.Alpha" readable:NO];
            else if([boundary isEqual:@"empty"]) PGExternalObserve(memory, @[]);
            else [memory observeNodes:nodes activity:nil readable:YES];
            PGExternalRequire(!PGExternalHold(memory) && !PGExternalEnter(memory), @"hard boundary resurrected an external or recent origin");
            PGExternalObserve(memory, nodes);
            PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"interrupted excursion poisoned origin eligibility");
            NSArray *events = [memory drainEvents];
            PGExternalRequire(PGExternalStage(events, @"protected_return").count == 0 &&
                              PGExternalStage(events, @"no_progress_reclassified").count == 0,
                              @"interrupted excursion settled a return or corrected ordinary budget");
            PGExternalNoProgressCredit(events);
        });

    scenario(@"external_holds_do_not_settle_or_refresh_twelve_second_deadline", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"timeout.1");
        PGExternalRequire(PGExternalEnter(memory), @"fixture could not establish an external token");
        for(NSUInteger index = 1; index <= 11; index++)
        {
            now = 100 + index;
            PGExternalRequire(PGExternalHold(memory), @"external verification expired before its time budget");
        }
        NSArray *held = [memory drainEvents];
        PGExternalRequire(PGExternalStage(held, @"protected_entered").count == 1 &&
                          PGExternalStage(held, @"protected_return").count == 0 && PGExternalStage(held, @"no_progress").count == 0,
                          @"verification waits must not settle or repeatedly enter an excursion");
        now = 112.01;
        PGExternalRequire(!PGExternalHold(memory) && !PGExternalEnter(memory), @"verification waits refreshed an expired twelve-second token");
        PGExternalObserve(memory, nodes);
        PGExternalRequire(![memory shouldAvoidNode:nodes[0]] && PGExternalStage([memory drainEvents], @"protected_return").count == 0,
                          @"expired external token created cooldown");
    });

    scenario(@"external_return_observation_itself_checks_twelve_second_deadline", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"return.expired");
        PGExternalRequire(PGExternalEnter(memory), @"fixture could not establish an external token");
        now = 112.01; PGExternalObserve(memory, nodes);
        PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"ordinary return bypassed token deadline without another hold call");
        PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_return").count == 0, @"expired origin was settled on ordinary return");
    });

    scenario(@"external_return_can_finish_inside_twelve_seconds_after_recent_window_expires", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"long.return");
        PGExternalRequire(PGExternalEnter(memory), @"fixture could not establish an external token");
        now = 111.9; PGExternalRequire(PGExternalHold(memory), @"active token incorrectly reused the two-second recent admission deadline");
        PGExternalObserve(memory, nodes);
        PGExternalRequire([memory shouldAvoidNode:nodes[0]], @"bounded activation wait lost a valid same-state return");
    });

    for(NSNumber *overflow in @[@NO, @YES])
        scenario(overflow.boolValue ? @"external_33rd_observation_clears_without_resurrection" : @"external_32nd_observation_can_still_return", ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
            PGExternalClick(memory, nodes[0], nodes, @"budget.1");
            PGExternalRequire(PGExternalEnter(memory), @"first known-background observation was not admitted");
            for(NSUInteger index = 1; index < 32; index++)
                PGExternalRequire(PGExternalHold(memory), @"recognized external observation expired before the 32nd");
            if(overflow.boolValue)
            {
                PGExternalRequire(!PGExternalHold(memory), @"33rd external observation exceeded the bounded correlation budget");
                PGExternalRequire(!PGExternalEnter(memory), @"exhausted external token restarted itself from a stale recent source");
            }
            PGExternalObserve(memory, nodes);
            PGExternalRequire([memory shouldAvoidNode:nodes[0]] == !overflow.boolValue, @"external observation budget has an incorrect return boundary");
            PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_return").count == (overflow.boolValue ? 0 : 1),
                              @"external budget produced a missing or fabricated return");
        });

    scenario(@"external_repeated_background_observations_share_the_same_budget", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"background.budget");
        for(NSUInteger index = 0; index < 32; index++)
            PGExternalRequire(PGExternalEnter(memory), @"continuous known-background evidence expired before observation 32");
        PGExternalRequire(!PGExternalEnter(memory), @"repeated background observations restarted the token budget");
        PGExternalObserve(memory, nodes);
        NSArray *events = [memory drainEvents];
        PGExternalRequire(PGExternalStage(events, @"protected_entered").count == 1 &&
                          PGExternalStage(events, @"protected_return").count == 0 && ![memory shouldAvoidNode:nodes[0]],
                          @"exhausted repeated background evidence created another origin or cooldown");
    });

    for(NSString *origin in @[@"none", @"observed_only", @"failed"])
        scenario([@"external_requires_an_executed_successful_origin_" stringByAppendingString:origin], ^{
            __block NSTimeInterval now = 100;
            PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
            NSArray *nodes = PGExternalPage();
            if(![origin isEqual:@"none"]) PGExternalObserve(memory, nodes);
            if([origin isEqual:@"failed"])
                PGExternalExecute(memory, [PGOperate clickOnNode:nodes[0]], NO, nodes, @"failed.1");
            PGExternalRequire(!PGExternalEnter(memory) && !PGExternalHold(memory), @"missing/unexecuted/failed source became an external origin");
            PGExternalObserve(memory, nodes);
            PGExternalRequire(![memory shouldAvoidNode:nodes[0]], @"missing origin created an entrance cooldown");
            PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_return").count == 0, @"missing origin produced a return event");
        });

    scenario(@"external_verification_hold_never_promotes_a_recent_source_by_itself", ^{
        __block NSTimeInterval now = 100;
        PGActionOutcomeMemory *memory = PGExternalMemory(^{ return now; });
        NSArray *nodes = PGExternalPage(); PGExternalObserve(memory, nodes);
        PGExternalClick(memory, nodes[0], nodes, @"hold.only"); now += 0.47; PGExternalObserve(memory, nodes);
        PGExternalRequire(!PGExternalHold(memory), @"verification wait invented known-background evidence");
        PGExternalRequire(PGExternalStage([memory drainEvents], @"protected_entered").count == 0, @"hold promoted recent source to external token");
    });

    return results;
}
