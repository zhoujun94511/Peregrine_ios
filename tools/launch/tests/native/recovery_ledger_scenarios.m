// Fixture/trace/assertion harness only. All decisions run in production .m files.
#import <Foundation/Foundation.h>
#import "PGRecoveryLedger.h"
#import "PGAnomalyTrail.h"

@interface PGLedgerScenario : NSObject
@property NSString *name;
@property PGRecoveryLedger *ledger;
@property PGAnomalyTrail *trail;
@property NSMutableArray *trace;
@property NSMutableArray *events;
@property NSMutableArray *checks;
+ (instancetype)named:(NSString *)name;
- (NSArray *)send:(NSDictionary *)event at:(NSTimeInterval)now;
- (void)equal:(id)actual to:(id)expected because:(NSString *)reason;
- (void)pending:(NSString *)reason;
- (void)finished:(NSString *)result reason:(NSString *)reason samples:(NSInteger)samples;
- (NSArray *)stage:(NSString *)stage;
- (NSDictionary *)report;
@end

@implementation PGLedgerScenario
+ (instancetype)named:(NSString *)name
{
    PGLedgerScenario *s = [self new];
    s.name = name; s.ledger = [PGRecoveryLedger new]; s.trail = [PGAnomalyTrail new];
    s.trace = [NSMutableArray array]; s.events = [NSMutableArray array]; s.checks = [NSMutableArray array];
    [s.trail noteEvent:@{@"event_type": @"task_start", @"recovery_outcome_version": @1}];
    return s;
}
- (NSArray *)send:(NSDictionary *)event at:(NSTimeInterval)now
{
    [self.trail noteEvent:event];
    NSArray *emitted = [self.ledger consumeEvent:event uptime:now];
    for(NSDictionary *derived in emitted) [self.trail noteEvent:derived];
    [self.events addObjectsFromArray:emitted];
    [self.trace addObject:@{@"uptime": @(now), @"input": event, @"emitted": emitted,
        @"active": @(self.ledger.active), @"awaiting_observation": @(self.ledger.awaitingObservation)}];
    return emitted;
}
- (void)equal:(id)actual to:(id)expected because:(NSString *)reason
{
    BOOL passed = actual == expected || [actual isEqual:expected];
    [self.checks addObject:@{@"assertion": reason, @"passed": @(passed),
        @"expected": expected ?: NSNull.null, @"actual": actual ?: NSNull.null}];
}
- (NSArray *)stage:(NSString *)stage
{
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(NSDictionary *event, NSDictionary *bindings) {
        return [event[@"stage"] isEqual:stage];
    }];
    return [self.events filteredArrayUsingPredicate:predicate];
}
- (void)pending:(NSString *)reason
{
    [self equal:@(self.ledger.active) to:@YES because:reason];
    [self equal:@(self.ledger.awaitingObservation) to:@YES because:@"command return only enables observation"];
    [self equal:@([self stage:@"finished"].count) to:@0 because:@"no premature final outcome"];
    [self equal:[self.trail fields][@"anomalies"][@"recovery_episodes_recovered"] to:@0 because:@"no hard success metric"];
}
- (void)finished:(NSString *)result reason:(NSString *)reason samples:(NSInteger)samples
{
    NSArray *finished = [self stage:@"finished"];
    [self equal:@(finished.count) to:@1 because:@"exactly one episode outcome"];
    NSDictionary *event = finished.lastObject;
    [self equal:event[@"result"] to:result because:@"observed outcome"];
    [self equal:event[@"reason"] to:reason because:@"outcome explanation"];
    [self equal:event[@"samples"] to:@(samples) because:@"consumed observation count"];
    [self equal:@(self.ledger.active) to:@NO because:@"finished episode is inactive"];
    [self equal:@(self.ledger.awaitingObservation) to:@NO because:@"finished episode does not block exploration"];
}
- (NSDictionary *)report
{
    BOOL passed = YES;
    for(NSDictionary *check in self.checks) if(![check[@"passed"] boolValue]) passed = NO;
    return @{@"name": self.name, @"passed": @(passed), @"checks": self.checks,
        @"trace": self.trace, @"derived_events": self.events, @"summary": [self.trail fields],
        @"summary_line": [self.trail line]};
}
@end

static NSDictionary *PGObservation(NSString *identifier, NSTimeInterval capture, NSString *key,
                                   NSString *scene, BOOL readable, BOOL fresh, BOOL foreground)
{
    return @{@"event_type": @"recovery_observation", @"observation_id": identifier,
        @"capture_started_uptime": @(capture), @"key": key, @"scene": scene,
        @"readable": @(readable), @"fresh": @(fresh), @"foreground": @(foreground), @"source": @"stub"};
}
static NSDictionary *PGFrame(NSString *identifier, NSTimeInterval capture, NSString *key)
{
    return PGObservation(identifier, capture, key, @"ordinary", YES, YES, YES);
}
static NSDictionary *PGRestart(NSString *identifier, NSString *phase)
{
    return @{@"event_type": @"app_restart", @"restart_id": identifier, @"phase": phase, @"source": @"same_signature"};
}
static NSDictionary *PGActivate(NSString *phase)
{
    return @{@"event_type": @"recovery_attempt", @"source": @"outside", @"phase": phase};
}
static void PGOrigin(PGLedgerScenario *s)
{
    [s send:PGFrame(@"origin", 99, @"origin-key") at:100];
}
static void PGBeginRestart(PGLedgerScenario *s)
{
    [s send:PGRestart(@"restart-1", @"attempt") at:100];
    [s send:PGRestart(@"restart-1", @"commands_returned") at:101];
}
static PGLedgerScenario *PGStarted(NSString *name)
{
    PGLedgerScenario *s = [PGLedgerScenario named:name]; PGOrigin(s); PGBeginRestart(s); return s;
}
static void PGTwoOrdinary(PGLedgerScenario *s)
{
    [s send:PGFrame(@"post-1", 102, @"destination-key") at:102];
    [s send:PGFrame(@"post-2", 103, @"destination-key") at:103];
}

static NSDictionary *PGReplayFixture(void)
{
    PGLedgerScenario *s = [PGLedgerScenario named:@"ordered_real_run_events_without_ui_trees"];
    NSString *path = NSProcessInfo.processInfo.environment[@"PEREGRINE_RECOVERY_REPLAY_FIXTURE"];
    NSError *error = nil;
    NSData *data = path.length ? [NSData dataWithContentsOfFile:path options:0 error:&error] : nil;
    NSDictionary *fixture = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    [s equal:@([fixture isKindOfClass:NSDictionary.class]) to:@YES because:@"the supplied local fixture must load"];
    NSArray *events = [fixture[@"events"] isKindOfClass:NSArray.class] ? fixture[@"events"] : @[];
    [s equal:@(events.count) to:@356 because:@"all original ordered events are retained"];
    NSMutableSet *restartIDs = [NSMutableSet set];
    NSUInteger requests = 0, returns = 0, observations = 0;
    NSInteger lastSequence = -1;
    double lastTime = 0;
    for(NSDictionary *event in events)
    {
        double now = [event[@"uptime"] doubleValue];
        NSInteger sequence = [event[@"sequence"] integerValue];
        [s equal:@(now >= lastTime && sequence > lastSequence) to:@YES because:@"replay preserves the fixture time and event order"];
        lastTime = now; lastSequence = sequence;
        NSString *type = event[@"event_type"];
        if([type isEqual:@"hang_detected"]) requests += 1;
        if([type isEqual:@"recovery_observation"]) observations += 1;
        if([type isEqual:@"app_restart"])
        {
            if([event[@"phase"] isEqual:@"attempt"]) [restartIDs addObject:event[@"restart_id"]];
            if([event[@"phase"] isEqual:@"commands_returned"]) returns += 1;
        }
        [s send:event at:now];
    }
    [s equal:@(restartIDs.count) to:@8 because:@"eight actual lifecycle restart IDs"];
    [s equal:@(returns) to:@8 because:@"eight actual lifecycle command returns"];
    [s equal:@(requests) to:@19 because:@"nineteen recovery requests are requests, not successes"];
    [s equal:@(observations) to:@0 because:@"fixture contains no original semantic trees or fresh observations"];
    [s equal:events.lastObject[@"event_type"] to:@"task_end" because:@"the original final task_end closes remaining verification"];
    [s equal:@(s.ledger.active) to:@NO because:@"no episode remains open after task_end"];
    [s equal:@(s.ledger.awaitingObservation) to:@NO because:@"run end clears pending verification"];
    NSArray *started = [s stage:@"started"], *finished = [s stage:@"finished"];
    NSMutableSet *startedIDs = [NSMutableSet set], *finishedIDs = [NSMutableSet set];
    for(NSDictionary *event in started) [startedIDs addObject:event[@"episode_id"]];
    for(NSDictionary *event in finished)
    {
        [finishedIDs addObject:event[@"episode_id"]];
        [s equal:@([event[@"result"] isEqual:@"recovered"]) to:@NO because:@"absent UI evidence can never establish confirmed recovery"];
        [s equal:@([@[@"unknown", @"interrupted", @"failed", @"not_recovered"] containsObject:event[@"result"]]) to:@YES because:@"closed episodes retain an explicit non-success outcome"];
    }
    [s equal:[[finishedIDs allObjects] sortedArrayUsingSelector:@selector(compare:)]
          to:[[startedIDs allObjects] sortedArrayUsingSelector:@selector(compare:)]
          because:@"every derived episode eventually has its own finished event"];
    [s equal:@(finished.count) to:@(started.count) because:@"exactly one finish for each start"];
    [s equal:@(finishedIDs.count) to:@(finished.count) because:@"no duplicate episode finalization"];
    [s equal:finished.lastObject[@"reason"] to:@"run_ended" because:@"last task_end closes the remaining episode as unknown"];
    NSDictionary *summary = [s.trail fields][@"anomalies"];
    [s equal:summary[@"restart_attempts"] to:@8 because:@"production aggregator counts eight actual restarts"];
    [s equal:summary[@"restart_commands_returned"] to:@8 because:@"production aggregator counts eight command returns"];
    [s equal:summary[@"hang_detected"] to:@19 because:@"production aggregator counts nineteen requests"];
    [s equal:summary[@"recovery_episodes_recovered"] to:@0 because:@"confirmed recovered remains zero"];
    NSMutableDictionary *report = [[s report] mutableCopy];
    report[@"fixture_path"] = path ?: @"";
    report[@"origin_run"] = fixture[@"origin_run"] ?: @"";
    report[@"scope"] = @"Ordered real lifecycle/action/request events only. Original semantic trees and fresh observations are missing; this is not full UI replay.";
    report[@"actual_restarts"] = @(restartIDs.count); report[@"requests"] = @(requests);
    report[@"episodes_started"] = @(started.count); report[@"episodes_finished"] = @(finished.count);
    return report;
}

int main(void)
{
    @autoreleasepool
    {
        NSMutableArray *reports = [NSMutableArray array];
        PGLedgerScenario *s;

        s = PGStarted(@"commands_returned_is_not_recovery");
        [s pending:@"successful lifecycle commands do not prove recovery"];
        [s equal:@([s stage:@"attempt"].count) to:@1 because:@"one lifecycle attempt"];
        [s equal:[s stage:@"attempt"].lastObject[@"attempts"] to:@1 because:@"attempt counter"];
        [reports addObject:[s report]];

        s = PGStarted(@"same_origin_four_frames_at_least_one_second_not_recovered");
        for(NSUInteger i = 0; i < 4; i++)
        {
            double t = 102 + i * 0.25;
            [s send:PGFrame([NSString stringWithFormat:@"same-%lu", (unsigned long)i], t, @"origin-key") at:t];
            if(i < 3) [s pending:@"fewer than four same-origin observations stay undecided"];
        }
        [s finished:@"not_recovered" reason:@"original_state_persists" samples:4];
        [s equal:[s stage:@"finished"].lastObject[@"duration_ms"] to:@2750 because:@"duration starts at trigger, includes command execution"];
        [reports addObject:[s report]];

        s = PGStarted(@"same_origin_four_frames_under_one_second_wait");
        for(NSUInteger i = 0; i < 4; i++)
        {
            double t = 101.125 + i * 0.125;
            [s send:PGFrame([NSString stringWithFormat:@"fast-%lu", (unsigned long)i], t, @"origin-key") at:t];
        }
        [s pending:@"four frames cannot bypass the one-second minimum"];
        [s send:PGFrame(@"same-late", 102, @"origin-key") at:102];
        [s finished:@"not_recovered" reason:@"original_state_persists" samples:5];
        [reports addObject:[s report]];

        s = PGStarted(@"two_fresh_stable_different_key_frames_recover");
        [s send:PGFrame(@"post-1", 102, @"destination-key") at:102];
        [s pending:@"one new ordinary frame is only a candidate"];
        [s send:PGFrame(@"post-2", 103, @"destination-key") at:103];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:2];
        [s equal:[s stage:@"finished"].lastObject[@"duration_ms"] to:@3000 because:@"deterministic elapsed milliseconds"];
        [s equal:[s.trail fields][@"anomalies"][@"recovery_duration_ms"] to:@3000 because:@"aggregator records actual duration"];
        [reports addObject:[s report]];

        s = PGStarted(@"different_key_frames_require_half_second");
        [s send:PGFrame(@"candidate-1", 102, @"destination-key") at:102];
        [s send:PGFrame(@"candidate-2", 102.25, @"destination-key") at:102.25];
        [s pending:@"two too-close samples cannot confirm recovery"];
        [s send:PGFrame(@"candidate-3", 102.5, @"destination-key") at:102.5];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:3];
        [reports addObject:[s report]];

        s = PGStarted(@"changing_ordinary_keys_restart_candidate_window");
        [s send:PGFrame(@"b", 102, @"key-b") at:102];
        [s send:PGFrame(@"c", 103, @"key-c") at:103];
        [s pending:@"two different destinations do not establish stable exit"];
        [s send:PGFrame(@"c-again", 103.5, @"key-c") at:103.5];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:3];
        [reports addObject:[s report]];

        for(NSString *scene in @[@"image", @"overlay", @"outside", @"protected_unknown"])
        {
            s = PGStarted([@"protected_reappearance_resets_candidate_" stringByAppendingString:scene]);
            [s send:PGFrame(@"transient", 102, @"destination-key") at:102];
            [s send:PGObservation(@"protected", 102.5, @"protected-key", scene, YES, YES, YES) at:102.5];
            [s send:PGFrame(@"after-protected-1", 103, @"destination-key") at:103];
            [s pending:@"protected recurrence erases the previous ordinary candidate"];
            [s send:PGFrame(@"after-protected-2", 104, @"destination-key") at:104];
            [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:4];
            [reports addObject:[s report]];
        }

        for(NSNumber *capture in @[@100, @101])
        {
            s = PGStarted([NSString stringWithFormat:@"old_capture_%@_cannot_count_after_return_101", capture]);
            [s send:PGFrame(@"old-1", capture.doubleValue, @"destination-key") at:102];
            [s send:PGFrame(@"old-2", capture.doubleValue, @"destination-key") at:103];
            [s pending:@"capture must start strictly after command return"];
            [s send:PGFrame(@"new-1", 104, @"destination-key") at:104];
            [s pending:@"old frames cannot seed the candidate counter"];
            [s send:PGFrame(@"new-2", 105, @"destination-key") at:105];
            [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:4];
            [reports addObject:[s report]];
        }

        s = PGStarted(@"duplicate_observation_id_does_not_confirm");
        [s send:PGFrame(@"duplicate", 102, @"destination-key") at:102];
        [s send:PGFrame(@"duplicate", 103, @"destination-key") at:103];
        [s pending:@"replaying an observation ID cannot supply independent confirmation"];
        [reports addObject:[s report]];

        s = PGStarted(@"nonconsecutive_duplicate_id_does_not_seed_candidate");
        [s send:PGFrame(@"replayed", 102, @"destination-key") at:102];
        [s send:PGObservation(@"intervening", 102.5, @"", @"protected_unknown", NO, NO, YES) at:102.5];
        [s send:PGFrame(@"replayed", 103, @"destination-key") at:103];
        [s send:PGFrame(@"new-only", 104, @"destination-key") at:104];
        [s pending:@"an ID already consumed earlier in the episode is still a replay"];
        [reports addObject:[s report]];

        for(NSNumber *secondCapture in @[@102, @101.5])
        {
            s = PGStarted([NSString stringWithFormat:@"nonincreasing_capture_%@_cannot_confirm", secondCapture]);
            [s send:PGFrame(@"newer", 102, @"destination-key") at:102];
            [s send:PGFrame(@"out-of-order", secondCapture.doubleValue, @"destination-key") at:103];
            [s pending:@"capture must be strictly newer than the last consumed capture"];
            [reports addObject:[s report]];
        }

        s = PGStarted(@"unreadable_capture_still_advances_consumed_capture_floor");
        [s send:PGFrame(@"first", 102, @"destination-key") at:102];
        [s send:PGObservation(@"unreadable", 103, @"", @"ordinary", NO, NO, YES) at:103];
        [s send:PGFrame(@"behind-unreadable", 102.5, @"destination-key") at:104];
        [s send:PGFrame(@"one-real-candidate", 105, @"destination-key") at:105];
        [s pending:@"a capture behind the last consumed unreadable frame cannot seed a candidate"];
        [reports addObject:[s report]];

        s = PGStarted(@"future_capture_cannot_confirm_recovery");
        [s send:PGFrame(@"future-1", 102.25, @"destination-key") at:102];
        [s send:PGFrame(@"future-2", 103.25, @"destination-key") at:103];
        [s pending:@"capture_started_uptime must never exceed consumeEvent uptime"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"last_action_return_sets_strict_posterior_capture_floor"]; PGOrigin(s);
        [s send:@{@"event_type": @"hang_detected", @"reason": @"cycle_recovery"} at:100];
        [s send:@{@"event_type": @"action_start", @"scene": @"ordinary", @"action": @{@"type": @"RESTART", @"action_id": @"restart-action"}} at:100.125];
        [s send:PGRestart(@"nested", @"attempt") at:100.25];
        [s send:PGRestart(@"nested", @"commands_returned") at:101];
        [s send:@{@"event_type": @"action_end", @"result": @"intentional"} at:102];
        [s send:PGFrame(@"before-last-return", 101.5, @"destination-key") at:102.5];
        [s send:PGFrame(@"first-after-last-return", 103, @"destination-key") at:103];
        [s pending:@"captures between lifecycle return and enclosing action return cannot seed success"];
        [s send:PGFrame(@"second-after-last-return", 104, @"destination-key") at:104];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:3];
        [reports addObject:[s report]];

        for(NSString *invalid in @[@"unreadable", @"not_fresh", @"wrong_foreground", @"empty_key", @"empty_id"])
        {
            s = PGStarted([@"invalid_posterior_never_recovers_" stringByAppendingString:invalid]);
            for(NSUInteger i = 0; i < 2; i++)
            {
                double t = 102 + i;
                NSString *identifier = [invalid isEqual:@"empty_id"] ? @"" : [NSString stringWithFormat:@"bad-%lu", (unsigned long)i];
                NSDictionary *observation = PGObservation(identifier, t,
                    [invalid isEqual:@"empty_key"] ? @"" : @"destination-key", @"ordinary",
                    ![invalid isEqual:@"unreadable"], ![invalid isEqual:@"not_fresh"], ![invalid isEqual:@"wrong_foreground"]);
                [s send:observation at:t];
            }
            [s pending:@"invalid posterior evidence cannot hard-confirm success"];
            [reports addObject:[s report]];
        }

        for(NSString *invalid in @[@"absent", @"unreadable", @"not_fresh", @"wrong_foreground", @"empty_key", @"source_unknown", @"future_capture"])
        {
            s = [PGLedgerScenario named:[@"unknown_origin_never_hard_confirms_" stringByAppendingString:invalid]];
            if(![invalid isEqual:@"absent"])
            {
                NSMutableDictionary *origin = [PGObservation(@"origin", [invalid isEqual:@"future_capture"] ? 100.25 : 99,
                    [invalid isEqual:@"empty_key"] ? @"" : @"origin-key", @"ordinary",
                    ![invalid isEqual:@"unreadable"], ![invalid isEqual:@"not_fresh"] && ![invalid isEqual:@"source_unknown"],
                    ![invalid isEqual:@"wrong_foreground"]) mutableCopy];
                if([invalid isEqual:@"source_unknown"]) origin[@"source"] = @"unknown";
                [s send:origin at:100];
            }
            PGBeginRestart(s); PGTwoOrdinary(s);
            [s pending:@"ordinary frames cannot prove departure from an unknown origin"];
            if(![invalid isEqual:@"empty_key"])
                [s equal:[s stage:@"started"].firstObject[@"origin_readable"] to:@NO because:@"origin requires fresh readable foreground evidence within time bounds"];
            [s send:@{@"event_type": @"recovery_finish"} at:104];
            [s finished:@"unknown" reason:@"run_ended" samples:2];
            [reports addObject:[s report]];
        }

        // Capture stays >=99; move the trigger to test the five-second age gate.
        for(NSNumber *trigger in @[@104, @104.125])
        {
            BOOL valid = trigger.doubleValue == 104;
            s = [PGLedgerScenario named:valid ? @"origin_age_exactly_five_seconds_is_usable" : @"origin_older_than_five_seconds_is_unknown"];
            PGOrigin(s);
            [s send:PGRestart(@"aged-origin", @"attempt") at:trigger.doubleValue];
            [s send:PGRestart(@"aged-origin", @"commands_returned") at:105];
            [s send:PGFrame(@"aged-post-1", 106, @"destination-key") at:106];
            [s send:PGFrame(@"aged-post-2", 107, @"destination-key") at:107];
            [s equal:[s stage:@"started"].firstObject[@"origin_readable"] to:@(valid) because:@"origin age limit is inclusive at five seconds"];
            if(valid) [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:2];
            else [s pending:@"stale origin cannot support hard confirmation"];
            [reports addObject:[s report]];
        }

        s = PGStarted(@"new_restart_supersedes_old_episode_with_distinct_ids");
        [s send:PGRestart(@"restart-2", @"attempt") at:102];
        NSArray *started = [s stage:@"started"];
        [s equal:@(started.count) to:@2 because:@"new lifecycle restart owns a new episode"];
        NSString *firstID = started.firstObject[@"episode_id"], *secondID = started.lastObject[@"episode_id"];
        [s equal:@([[NSUUID alloc] initWithUUIDString:firstID] != nil) to:@YES because:@"old episode has a real UUID"];
        [s equal:@([[NSUUID alloc] initWithUUIDString:secondID] != nil) to:@YES because:@"new episode has a real UUID"];
        [s equal:@([firstID isEqual:secondID]) to:@NO because:@"episodes cannot share an identity"];
        NSDictionary *old = [s stage:@"finished"].firstObject;
        [s equal:old[@"result"] to:@"unknown" because:@"superseded is not recovered"];
        [s equal:old[@"reason"] to:@"superseded" because:@"old episode has explicit supersession reason"];
        [s equal:old[@"restart_id"] to:@"restart-1" because:@"old restart identity retained"];
        [s equal:old[@"duration_ms"] to:@2000 because:@"superseded elapsed time recorded"];
        [s send:PGRestart(@"restart-1", @"execution_failed") at:102.25];
        [s equal:@(s.ledger.active) to:@YES because:@"late old lifecycle phase cannot finish the replacement"];
        [s send:PGRestart(@"restart-2", @"commands_returned") at:103];
        [s send:PGFrame(@"replacement-1", 104, @"destination-key") at:104];
        [s send:PGFrame(@"replacement-2", 105, @"destination-key") at:105];
        [s equal:@([s stage:@"finished"].count) to:@2 because:@"one outcome for each episode"];
        [s equal:[s stage:@"finished"].lastObject[@"restart_id"] to:@"restart-2" because:@"new outcome belongs to replacement restart"];
        [s equal:[s stage:@"finished"].lastObject[@"result"] to:@"recovered" because:@"replacement can independently recover"];
        [reports addObject:[s report]];

        for(NSString *kind in @[@"restart", @"activation", @"protected_action"])
        {
            s = [PGLedgerScenario named:[@"execution_failed_" stringByAppendingString:kind]]; PGOrigin(s);
            NSString *reason;
            if([kind isEqual:@"restart"])
            {
                [s send:PGRestart(@"failed-restart", @"attempt") at:100];
                [s send:PGRestart(@"failed-restart", @"execution_failed") at:101]; reason = @"lifecycle_failed";
            }
            else if([kind isEqual:@"activation"])
            {
                [s send:PGActivate(@"attempt") at:100]; [s send:PGActivate(@"execution_failed") at:101]; reason = @"activation_failed";
            }
            else
            {
                [s send:@{@"event_type": @"action_start", @"scene": @"image", @"action": @{@"type": @"CLICK", @"action_id": @"exit"}} at:100];
                [s send:@{@"event_type": @"action_end", @"result": @"execution_failed"} at:101]; reason = @"execution_failed";
            }
            [s finished:@"failed" reason:reason samples:0];
            [s equal:[s stage:@"finished"].lastObject[@"duration_ms"] to:@1000 because:@"execution failure records elapsed time"];
            PGTwoOrdinary(s);
            [s equal:@([s stage:@"finished"].count) to:@1 because:@"observations cannot resurrect failed episodes"];
            [reports addObject:[s report]];
        }

        for(NSString *reason in @[@"remote_command", @"scheduled_case", @"scene_queue"])
        {
            s = PGStarted([@"explicit_interruption_" stringByAppendingString:reason]);
            [s send:PGFrame(@"candidate", 102, @"destination-key") at:102];
            [s send:@{@"event_type": @"recovery_interruption", @"reason": reason} at:102.5];
            [s finished:@"interrupted" reason:reason samples:1];
            [s send:PGFrame(@"too-late", 103, @"destination-key") at:103];
            [s equal:@([s stage:@"finished"].count) to:@1 because:@"late evidence cannot revive interrupted verification"];
            [reports addObject:[s report]];
        }

        for(NSString *source in @[@"remote_command", @"scheduled_case", @"scene_queue", @"preference_command"])
        {
            s = PGStarted([@"commanded_restart_keeps_identity_without_recovery_credit_" stringByAppendingString:source]);
            [s send:@{@"event_type": @"recovery_interruption", @"reason": source} at:102];
            NSMutableDictionary *attempt = [PGRestart(@"commanded-restart", @"attempt") mutableCopy]; attempt[@"source"] = source;
            [s send:attempt at:103];
            NSMutableDictionary *returned = [attempt mutableCopy]; returned[@"phase"] = @"commands_returned";
            [s send:returned at:104];
            NSDictionary *final = [s stage:@"finished"].lastObject;
            [s equal:final[@"result"] to:@"interrupted" because:@"manual lifecycle cannot earn automatic recovery credit"];
            [s equal:final[@"reason"] to:@"commanded_lifecycle" because:@"command source is explicit"];
            [s equal:final[@"restart_id"] to:@"commanded-restart" because:@"every actual restart remains linked"];
            [s equal:final[@"origin_readable"] to:@NO because:@"preemption clears old source evidence"];
            [s equal:@(s.ledger.active) to:@NO because:@"manual reset does not delay the ordinary loop for recovery proof"];
            [s equal:[s.trail fields][@"anomalies"][@"recovery_episodes_recovered"] to:@0 because:@"no false success metric"];
            [reports addObject:[s report]];
        }

        for(NSString *type in @[@"task_end", @"recovery_finish"])
        {
            s = PGStarted([@"run_finish_stays_unknown_" stringByAppendingString:type]);
            [s send:PGFrame(@"single-candidate", 102, @"destination-key") at:102];
            [s send:@{@"event_type": type} at:103];
            [s finished:@"unknown" reason:@"run_ended" samples:1];
            [s send:@{@"event_type": type} at:104];
            [s equal:@([s stage:@"finished"].count) to:@1 because:@"duplicate finalization cannot count again"];
            [reports addObject:[s report]];
        }

        s = PGStarted(@"observation_time_budget_is_fifteen_seconds_from_trigger");
        [s send:@{@"event_type": @"recovery_tick"} at:114.999];
        [s pending:@"time budget has not expired below fifteen seconds"];
        [s send:@{@"event_type": @"recovery_tick"} at:115];
        [s finished:@"unknown" reason:@"observation_time_budget" samples:0];
        [s equal:[s stage:@"finished"].lastObject[@"duration_ms"] to:@15000 because:@"bounded total episode time"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"time_budget_also_bounds_commands_that_never_return"]; PGOrigin(s);
        [s send:PGRestart(@"no-return", @"attempt") at:100];
        [s equal:@(s.ledger.awaitingObservation) to:@NO because:@"attempt alone does not authorize posterior verification"];
        [s send:@{@"event_type": @"recovery_tick"} at:115];
        [s finished:@"unknown" reason:@"observation_time_budget" samples:0];
        [reports addObject:[s report]];

        for(NSString *scene in @[@"ordinary", @"protected_unknown", @"image", @"overlay", @"outside"])
        {
            s = PGStarted([@"sample_budget_twelve_" stringByAppendingString:scene]);
            BOOL persists = [@[@"image", @"overlay", @"outside"] containsObject:scene];
            for(NSUInteger i = 0; i < 12; i++)
            {
                double t = 102 + i * 0.125;
                [s send:PGObservation([NSString stringWithFormat:@"budget-%lu", (unsigned long)i], t,
                    @"", scene, persists && ![scene isEqual:@"outside"], YES, ![scene isEqual:@"outside"]) at:t];
                if(i == 10) [s pending:@"eleven consumed samples do not exhaust the budget"];
            }
            [s finished:persists ? @"not_recovered" : @"unknown" reason:@"observation_sample_budget" samples:12];
            [reports addObject:[s report]];
        }

        s = [PGLedgerScenario named:@"skip_restart_external_condition_persists_without_app_restart"];
        [s send:PGObservation(@"outside-origin", 99, @"", @"outside", NO, NO, NO) at:100];
        [s send:PGActivate(@"attempt") at:100]; [s send:PGActivate(@"commands_returned") at:101];
        [s send:@{@"event_type": @"action_blocked", @"reason": @"restart_disabled", @"action": @{@"type": @"RESTART"}} at:101.5];
        for(NSUInteger i = 0; i < 12; i++)
        {
            double t = 102 + i * 0.125;
            [s send:PGObservation([NSString stringWithFormat:@"external-%lu", (unsigned long)i], t, @"", @"outside", NO, NO, NO) at:t];
        }
        [s finished:@"not_recovered" reason:@"observation_sample_budget" samples:12];
        [s equal:[s.trail fields][@"anomalies"][@"restart_attempts"] to:@0 because:@"external persistence is measurable without restarting"];
        [s equal:[s.trail fields][@"anomalies"][@"blocked_restart"] to:@1 because:@"disabled restart recorded separately"];
        [s equal:[s stage:@"attempt"].lastObject[@"action_type"] to:@"ACTIVATE" because:@"only a foreground-return attempt occurred"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"outside_origin_can_be_established_without_readable_tree"];
        [s send:PGObservation(@"outside-origin", 99, @"", @"outside", NO, NO, NO) at:100];
        [s send:PGActivate(@"attempt") at:100]; [s send:PGActivate(@"commands_returned") at:101];
        PGTwoOrdinary(s); [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:2];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"duplicate_restart_phases_never_repeat_attempt_or_return"]; PGOrigin(s);
        [s send:PGRestart(@"dedup", @"attempt") at:100];
        [s equal:@([s send:PGRestart(@"dedup", @"attempt") at:100.5].count) to:@0 because:@"replayed attempt emits nothing"];
        [s send:PGRestart(@"dedup", @"commands_returned") at:101];
        [s equal:@([s send:PGRestart(@"dedup", @"commands_returned") at:101.5].count) to:@0 because:@"replayed return emits nothing"];
        [s equal:@([s stage:@"started"].count) to:@1 because:@"one episode per restart ID"];
        [s equal:@([s stage:@"attempt"].count) to:@1 because:@"duplicate phase does not increment attempts"];
        [s equal:@([s stage:@"commands_returned"].count) to:@1 because:@"return counted once"];
        PGTwoOrdinary(s);
        [s equal:@([s send:PGRestart(@"dedup", @"attempt") at:104].count) to:@0 because:@"replay after finish cannot start another episode"];
        [s equal:[s.trail fields][@"anomalies"][@"restart_attempts"] to:@1 because:@"real aggregator deduplicates attempts"];
        [s equal:[s.trail fields][@"anomalies"][@"restart_commands_returned"] to:@1 because:@"real aggregator deduplicates returns"];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:2];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"orphan_and_missing_restart_ids_do_not_start_episode"];
        for(NSString *phase in @[@"commands_returned", @"execution_failed"])
            [s equal:@([s send:PGRestart(@"orphan", phase) at:100].count) to:@0 because:@"phase without its attempt is ignored"];
        [s send:PGRestart(@"", @"attempt") at:101];
        [s equal:@(s.ledger.active) to:@NO because:@"restart requires an identity"];
        [s equal:[s.trail fields][@"anomalies"][@"restart_attempts"] to:@0 because:@"no fabricated restart metric"];
        [reports addObject:[s report]];

        s = PGStarted(@"real_anomaly_trail_deduplicates_episode_start_finish_and_duration");
        [s send:@{@"event_type": @"recovery_verification_wait"} at:101.25];
        [s send:@{@"event_type": @"recovery_verification_wait"} at:101.5];
        PGTwoOrdinary(s);
        NSDictionary *summary = [s.trail fields][@"anomalies"];
        for(NSDictionary *event in s.events)
            if(![event[@"stage"] isEqual:@"verification_wait"])
                for(NSUInteger i = 0; i < 3; i++) [s.trail noteEvent:event];
        [s equal:[s.trail fields][@"anomalies"] to:summary because:@"replay cannot double-count start, finish, or elapsed time"];
        [s equal:summary[@"recovery_episodes_started"] to:@1 because:@"one recovery episode"];
        [s equal:summary[@"recovery_episodes_recovered"] to:@1 because:@"one confirmed recovery"];
        [s equal:summary[@"recovery_duration_ms"] to:@3000 because:@"duration summed exactly once"];
        [s equal:summary[@"recovery_verification_waits"] to:@2 because:@"verification waits count as observations of waiting"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"real_anomaly_trail_requires_episode_start_before_finish"];
        [s.trail noteEvent:@{@"event_type": @"recovery_episode", @"episode_id": @"orphan", @"stage": @"finished", @"result": @"recovered", @"duration_ms": @9000}];
        [s equal:[s.trail fields][@"anomalies"][@"recovery_episodes_recovered"] to:@0 because:@"orphan outcome does not become success"];
        [s equal:[s.trail fields][@"anomalies"][@"recovery_duration_ms"] to:@0 because:@"orphan duration is not aggregated"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"activation_return_after_budget_does_not_fabricate_another_attempt"];
        [s send:PGObservation(@"outside", 99, @"", @"outside", NO, NO, NO) at:100];
        [s send:PGActivate(@"attempt") at:100];
        [s send:PGActivate(@"commands_returned") at:116];
        [s equal:@([s stage:@"started"].count) to:@1 because:@"one activation attempt produces exactly one episode"];
        [s equal:@(s.ledger.active) to:@NO because:@"late return cannot restart the verification clock"];
        [s send:PGFrame(@"late-1", 117, @"home") at:117]; [s send:PGFrame(@"late-2", 118, @"home") at:118];
        [s equal:[s.trail fields][@"anomalies"][@"recovery_episodes_recovered"] to:@0 because:@"no second-attempt success manufactured by a return"];
        [reports addObject:[s report]];

        s = [PGLedgerScenario named:@"protected_scene_exit_with_unchanged_toolbar_is_not_original_state_persisting"];
        [s send:PGObservation(@"preview", 99, @"toolbar", @"image_preview", YES, YES, YES) at:100]; PGBeginRestart(s);
        [s send:PGFrame(@"ordinary-1", 102, @"toolbar") at:102];
        [s send:PGFrame(@"ordinary-2", 103, @"toolbar") at:103];
        [s equal:[s stage:@"finished"].lastObject[@"result"] to:@"recovered" because:@"verified dedicated scene release is distinct from toolbar identity"];
        [reports addObject:[s report]];

        s = PGStarted(@"capture_interval_cannot_be_supplied_by_delayed_event_consumption");
        [s send:PGFrame(@"fast-1", 102, @"home") at:102];
        [s send:PGFrame(@"fast-2", 102.3, @"home") at:103];
        [s pending:@"event delivery delay cannot fake a stable capture interval"];
        [s send:PGFrame(@"stable-3", 103.1, @"home") at:103.2];
        [s finished:@"recovered" reason:@"confirmed_observed_exit" samples:3];
        [reports addObject:[s report]];

        [reports addObject:PGReplayFixture()];

        NSUInteger failures = 0;
        for(NSDictionary *report in reports)
        {
            if(![report[@"passed"] boolValue]) failures += 1;
            fprintf(stderr, "%s %s\n", [report[@"passed"] boolValue] ? "PASS" : "FAIL", [report[@"name"] UTF8String]);
            for(NSDictionary *check in report[@"checks"])
                if(![check[@"passed"] boolValue]) fprintf(stderr, "  %s\n", [check.description UTF8String]);
        }
        NSError *error;
        NSData *data = [NSJSONSerialization dataWithJSONObject:reports options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:&error];
        if(data == nil) { fprintf(stderr, "JSON serialization failed: %s\n", error.description.UTF8String); return 2; }
        fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout);
        fprintf(stderr, "Recovery ledger scenarios: %lu/%lu passed\n", (unsigned long)(reports.count - failures), (unsigned long)reports.count);
        return failures == 0 ? 0 : 1;
    }
}
