#import "PGAnomalyTrail.h"
#import <math.h>

static const NSUInteger PGAnomalyRecentLimit = 8;

@interface PGAnomalyTrail ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *counts;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *recent;
@property (nonatomic, assign) BOOL crashPending;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *restartPhases;
@property (nonatomic, strong) NSMutableArray<NSString *> *restartOrder;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableSet *> *recoveryPhases;
@property (nonatomic, strong) NSMutableArray<NSString *> *recoveryOrder;
@property (nonatomic, assign) BOOL relaunchWindowActive;
@property (nonatomic, assign) BOOL relaunchWindowUsesUptime;
@property (nonatomic, assign) BOOL relaunchWindowHasClock;
@property (nonatomic, assign) NSTimeInterval relaunchWindowStart;
@property (nonatomic, assign) NSUInteger relaunchWindowPages;
@property (nonatomic, assign) NSUInteger relaunchWindowEdges;
@end

static BOOL PGAnomalyReadUptime(id value, NSTimeInterval *outUptime)
{
    if(![value isKindOfClass:[NSNumber class]] ||
       CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    double raw = [(NSNumber *)value doubleValue];
    if(!isfinite(raw) || raw < 0) return NO;
    if(outUptime != NULL) *outUptime = raw;
    return YES;
}

static NSTimeInterval PGAnomalyParseTimestamp(id value)
{
    if(![value isKindOfClass:[NSString class]]) return -1;
    NSString *text = (NSString *)value;
    if(text.length < 19) return -1;
    static NSISO8601DateFormatter *fracFormatter = nil;
    static NSISO8601DateFormatter *plainFormatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        fracFormatter = [[NSISO8601DateFormatter alloc] init];
        fracFormatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        plainFormatter = [[NSISO8601DateFormatter alloc] init];
        plainFormatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    });
    NSDate *date = [fracFormatter dateFromString:text] ?: [plainFormatter dateFromString:text];
    return date != nil ? date.timeIntervalSince1970 : -1;
}

@implementation PGAnomalyTrail

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _counts = [@{
            @"suspected_crash": @0,
            @"suspected_crash_restart": @0,
            @"action_timeout": @0,
            @"hang_detected": @0,
            @"repeated_action": @0
        } mutableCopy];
        _recent = [NSMutableArray array];
        _restartPhases = [NSMutableDictionary dictionary];
        _restartOrder = [NSMutableArray array];
        _recoveryPhases = [NSMutableDictionary dictionary];
        _recoveryOrder = [NSMutableArray array];
        for(NSString *key in @[@"restart_attempts", @"restart_commands_returned", @"restart_execution_failures", @"restart_unspecified"])
            _counts[key] = @0;
        for(NSString *key in @[@"blocked_actions", @"blocked_destructive", @"blocked_background", @"blocked_restart", @"blocked_protected", @"blocked_missing_policy"])
            _counts[key] = @0;
    }
    return self;
}

+ (NSArray<NSString *> *)reportedKinds
{
    return @[@"suspected_crash", @"suspected_crash_restart", @"action_timeout", @"hang_detected", @"repeated_action"];
}

- (void)closeRelaunchYieldWindow
{
    if(!self.relaunchWindowActive) return;
    self.relaunchWindowActive = NO;
    self.relaunchWindowHasClock = NO;
    self.counts[@"relaunch_yield_windows"] = @(self.counts[@"relaunch_yield_windows"].integerValue + 1);
    self.counts[@"relaunch_yield_novel_pages"] = @(self.counts[@"relaunch_yield_novel_pages"].integerValue + (NSInteger)self.relaunchWindowPages);
    self.counts[@"relaunch_yield_novel_edges"] = @(self.counts[@"relaunch_yield_novel_edges"].integerValue + (NSInteger)self.relaunchWindowEdges);
    if(self.relaunchWindowPages == 0 && self.relaunchWindowEdges == 0)
    {
        self.counts[@"relaunch_zero_yield_windows"] = @(self.counts[@"relaunch_zero_yield_windows"].integerValue + 1);
    }
    self.relaunchWindowPages = 0;
    self.relaunchWindowEdges = 0;
}

- (void)finish
{
    [self closeRelaunchYieldWindow];
}

- (void)noteEvent:(NSDictionary *)event
{
    NSString *type = [event[@"event_type"] isKindOfClass:[NSString class]] ? event[@"event_type"] : @"";
    NSTimeInterval eventUptime = 0;
    BOOL hasUptime = PGAnomalyReadUptime(event[@"uptime"], &eventUptime);
    NSTimeInterval eventTs = hasUptime ? -1 : PGAnomalyParseTimestamp(event[@"timestamp"]);
    if(self.relaunchWindowActive && self.relaunchWindowHasClock)
    {
        if(self.relaunchWindowUsesUptime && hasUptime && (eventUptime - self.relaunchWindowStart) >= 30.0)
        {
            [self closeRelaunchYieldWindow];
        }
        else if(!self.relaunchWindowUsesUptime)
        {
            NSTimeInterval ts = eventTs > 0 ? eventTs : PGAnomalyParseTimestamp(event[@"timestamp"]);
            if(ts > 0 && (ts - self.relaunchWindowStart) >= 30.0)
            {
                [self closeRelaunchYieldWindow];
            }
        }
    }
    if([type isEqual:@"back_gesture"])
    {
        NSString *phase=[event[@"phase"] isKindOfClass:NSString.class] ? event[@"phase"] : @"";
        NSString *reason=[event[@"reason"] isKindOfClass:NSString.class] ? event[@"reason"] : @"";
        NSString *metric=[phase isEqual:@"prepared"] ? @"back_gesture_prepared" :
            ([phase isEqual:@"command_returned"] ? @"back_gesture_commands_returned" :
             ([phase isEqual:@"rejected"] ? @{@"invalid_window":@"back_gesture_invalid_windows",
                 @"window_changed":@"back_gesture_window_changes"}[reason] : nil));
        if(metric) self.counts[metric]=@(self.counts[metric].unsignedIntegerValue+1);
        return; // Transport diagnostics cannot establish page exit or an App hang.
    }
    if([type isEqual:@"visual_exploration"])
    {
        NSString *phase=[event[@"phase"] isKindOfClass:NSString.class] ? event[@"phase"] : @"";
        BOOL attempt=[phase isEqual:@"attempt"] &&
            CFGetTypeID((__bridge CFTypeRef)(event[@"new_region"] ?: NSNull.null))==CFBooleanGetTypeID();
        BOOL result=[phase isEqual:@"diversion_result"] &&
            CFGetTypeID((__bridge CFTypeRef)(event[@"attempted"] ?: NSNull.null))==CFBooleanGetTypeID();
        BOOL request=[phase isEqual:@"diversion_requested"];
        if(attempt || result || request)
        {
            for(NSString *key in @[@"visual_input_attempts",@"visual_repeated_input_attempts",@"visual_diversion_requests",
                @"visual_diversion_attempts",@"visual_diversion_not_injected"])
                if(self.counts[key]==nil) self.counts[key]=@0;
            NSString *key=attempt ? @"visual_input_attempts" : (request ? @"visual_diversion_requests" :
                ([event[@"attempted"] boolValue] ? @"visual_diversion_attempts" : @"visual_diversion_not_injected"));
            self.counts[key]=@(self.counts[key].unsignedIntegerValue+1);
            if(attempt && ![event[@"new_region"] boolValue])
                self.counts[@"visual_repeated_input_attempts"]=@(self.counts[@"visual_repeated_input_attempts"].unsignedIntegerValue+1);
        }
        return; // Unverified input regions are not coverage, recovery or App defects.
    }
    if([type isEqual:@"exploration_planning"] && [event[@"stage"] isEqual:@"choice"] &&
       [event[@"deferred_frontier_actions"] isKindOfClass:NSNumber.class])
    {
        NSNumber *number=event[@"deferred_frontier_actions"];
        double value=number.doubleValue;
        if(CFGetTypeID((__bridge CFTypeRef)number)!=CFBooleanGetTypeID() &&
           isfinite(value) && value>=0 && value<(double)NSIntegerMax && floor(value)==value)
        {
            NSInteger deferred=number.integerValue;
            NSString *choices=@"planning_deferred_frontier_choices", *maximum=@"planning_max_deferred_frontier_actions";
            self.counts[choices]=@(self.counts[choices].integerValue+(deferred>0 ? 1 : 0));
            self.counts[maximum]=@(MAX(self.counts[maximum].integerValue,deferred));
        }
    }
    if([type isEqual:@"image_preview_exhausted"])
        self.counts[@"image_preview_exhaustions"]=@(self.counts[@"image_preview_exhaustions"].integerValue+1);
    if([type isEqual:@"paywall_exit_exhausted"] || [type isEqual:@"paywall_exit_unverified"])
    {
        NSString *key=[type isEqual:@"paywall_exit_exhausted"] ? @"paywall_exit_exhaustions" : @"paywall_exit_unverified_ends";
        self.counts[key]=@(self.counts[key].integerValue+1);
    }
    NSDictionary *visualMetrics = @{@"visual_probe": @"ad_exit_visual_probes",
        @"visual_close_requested": @"ad_exit_visual_close_requests"};
    NSString *visualMetric = [type isEqual:@"ad_exit"] && [event[@"phase"] isKindOfClass:NSString.class] ?
        visualMetrics[event[@"phase"]] : nil;
    if(([type isEqual:@"task_start"] && [event[@"ad_visual_close_version"] isEqual:@1]) || visualMetric != nil)
    {
        for(NSString *key in visualMetrics.allValues)
            if(self.counts[key] == nil) self.counts[key] = @0;
        if(visualMetric != nil)
        {
            self.counts[visualMetric] = @(self.counts[visualMetric].integerValue + 1);
            return;
        }
    }
    NSDictionary<NSString *, NSString *> *adMetrics = @{
        @"close_requested": @"ad_exit_close_requests", @"loading_wait": @"ad_exit_loading_waits",
        @"disabled_observation": @"ad_exit_disabled_observations",
        @"effect_wait": @"ad_exit_effect_waits", @"back_requested": @"ad_exit_back_requests",
        @"restart_requested": @"ad_exit_restart_requests"
    };
    NSString *adPhase = [event[@"phase"] isKindOfClass:NSString.class] ? event[@"phase"] : @"";
    BOOL adResult = [adPhase isEqual:@"action_result"] &&
        (CFGetTypeID((__bridge CFTypeRef)(event[@"succeeded"] ?: NSNull.null)) == CFBooleanGetTypeID());
    NSString *adMetric = [type isEqual:@"ad_exit"] ? adMetrics[adPhase] : nil;
    if(([type isEqual:@"task_start"] && [event[@"ad_exit_version"] isEqual:@1]) || adMetric != nil ||
       ([type isEqual:@"ad_exit"] && adResult))
    {
        NSArray *keys = [adMetrics.allValues arrayByAddingObjectsFromArray:@[
            @"ad_exit_close_retries", @"ad_exit_successful_commands", @"ad_exit_unsuccessful_commands"]];
        for(NSString *key in keys) if(self.counts[key] == nil) self.counts[key] = @0;
        if(adMetric != nil)
        {
            self.counts[adMetric] = @(self.counts[adMetric].integerValue + 1);
            if([adPhase isEqual:@"close_requested"] && [event[@"retry"] isEqual:@YES])
                self.counts[@"ad_exit_close_retries"] = @(self.counts[@"ad_exit_close_retries"].integerValue + 1);
        }
        else if([type isEqual:@"ad_exit"] && adResult)
        {
            NSString *key = [event[@"succeeded"] boolValue] ? @"ad_exit_successful_commands" : @"ad_exit_unsuccessful_commands";
            self.counts[key] = @(self.counts[key].integerValue + 1);
        }
        if([type isEqual:@"ad_exit"]) return;
    }
    if([type isEqual:@"preparation_budget"] && [event[@"stage"] isEqual:@"cancelled"])
    {
        NSString *reason=[event[@"reason"] isKindOfClass:NSString.class] ? event[@"reason"] : @"";
        NSString *metric=@{@"candidate_scope_changed":@"preparation_scope_cancellations",
            @"execution_not_injected":@"preparation_delivery_failures"}[reason];
        if(metric) self.counts[metric]=@(self.counts[metric].unsignedIntegerValue+1);
    }
    NSDictionary<NSString *, NSString *> *preparationMetrics = @{
        @"cancelled": @"preparation_cancelled",
        @"waiting": @"preparation_waits",
        @"exhausted": @"preparation_budget_exits",
        @"retry_allowed": @"preparation_retry_releases",
        @"execution": @"preparation_execution_resets"
    };
    NSString *preparationMetric = [type isEqual:@"preparation_budget"] &&
        [event[@"stage"] isKindOfClass:NSString.class] ? preparationMetrics[event[@"stage"]] : nil;
    if(([type isEqual:@"task_start"] && [event[@"preparation_budget_version"] isEqual:@1]) || preparationMetric != nil)
    {
        for(NSString *key in preparationMetrics.allValues)
            if(self.counts[key] == nil) self.counts[key] = @0;
        if(preparationMetric != nil)
        {
            self.counts[preparationMetric] = @(self.counts[preparationMetric].integerValue + 1);
            return;
        }
    }
    if([type isEqual:@"exploration_planning"] && [event[@"stage"] isEqual:@"replay_work"])
    {
        NSString *outcome = [event[@"outcome"] isKindOfClass:NSString.class] ? event[@"outcome"] : @"";
        NSString *metric = @{@"planned": @"planning_replay_work_planned",
            @"new_frontier": @"planning_replay_work_new_frontier",
            @"repeated": @"planning_replay_work_repeated",
            @"interrupted": @"planning_replay_work_interrupted"}[outcome];
        if(metric != nil)
        {
            self.counts[metric] = @(self.counts[metric].integerValue + 1);
        }
        return;
    }
    if([type isEqual:@"exploration_planning"] && [event[@"stage"] isEqual:@"novelty"] && self.relaunchWindowActive)
    {
        NSString *kind = [event[@"kind"] isKindOfClass:NSString.class] ? event[@"kind"] : @"";
        if([kind isEqual:@"page"]) self.relaunchWindowPages += 1;
        else if([kind isEqual:@"edge"]) self.relaunchWindowEdges += 1;
    }
    if([type isEqual:@"exploration_planning"] && [event[@"stage"] isEqual:@"cycle"] && [event[@"phase"] isEqual:@"ineffective_back"])
        self.counts[@"planning_ineffective_fallback_backs"]=@(self.counts[@"planning_ineffective_fallback_backs"].unsignedIntegerValue+1);
    if([type isEqual:@"exploration_planning"] && [event[@"stage"] isEqual:@"cycle"] && [event[@"phase"] isEqual:@"back_preparation_refused"])
        self.counts[@"planning_back_preparation_refusals"]=@(self.counts[@"planning_back_preparation_refusals"].unsignedIntegerValue+1);
    NSDictionary *cycleMetrics=@{@"novelty/target":@"exploration_novel_targets",@"novelty/page":@"exploration_novel_pages",
        @"novelty/edge":@"exploration_novel_edges",@"cycle/escape":@"exploration_cycle_escapes",
        @"cycle/exhausted":@"exploration_cycle_exhausted",@"cycle/restart_cooldown":@"exploration_cycle_restart_cooldowns"};
    BOOL cycleEvent=[type isEqual:@"exploration_planning"] &&
        ([event[@"stage"] isEqual:@"cycle"] || [event[@"stage"] isEqual:@"novelty"] || event[@"stagnant_attempts"]!=nil);
    if(([@[@"task_start",@"task_capability"] containsObject:type] && [event[@"exploration_cycle_version"] isEqual:@1]) || cycleEvent)
    {
        for(NSString *key in cycleMetrics.allValues) if(self.counts[key]==nil) self.counts[key]=@0;
        NSString *stage=[event[@"stage"] isKindOfClass:NSString.class] ? event[@"stage"] : @"";
        NSString *phase=[event[[stage isEqual:@"novelty"] ? @"kind" : @"phase"] isKindOfClass:NSString.class] ?
            event[[stage isEqual:@"novelty"] ? @"kind" : @"phase"] : @"";
        NSString *metric=cycleMetrics[[NSString stringWithFormat:@"%@/%@",stage,phase]];
        if(cycleEvent && metric) self.counts[metric]=@(self.counts[metric].integerValue+1);
        self.counts[@"exploration_max_stagnant_attempts"]=@(MAX(self.counts[@"exploration_max_stagnant_attempts"].unsignedIntegerValue,
            [event[@"stagnant_attempts"] unsignedIntegerValue]));
    }
    NSDictionary *planningMetrics=@{
        @"choice/frontier":@"planning_frontier_choices", @"choice/route":@"planning_route_choices", @"choice/exhausted":@"planning_exhausted_choices",
        @"outcome/navigation":@"planning_navigation", @"outcome/value_changed":@"planning_value_changes",
        @"outcome/content_changed":@"planning_content_changes", @"outcome/unchanged":@"planning_unchanged", @"outcome/unknown":@"planning_unknown",
        @"execution/awaiting_observation":@"planning_executed", @"execution/not_injected":@"planning_not_injected", @"execution/failed":@"planning_execution_failed"};
    if(([type isEqual:@"task_start"] && [event[@"exploration_planning_version"] isEqual:@1]) || [type isEqual:@"exploration_planning"])
    {
        for(NSString *key in planningMetrics.allValues) if(self.counts[key]==nil) self.counts[key]=@0;
        if(self.counts[@"planning_route_mismatches"]==nil) self.counts[@"planning_route_mismatches"]=@0;
        if([type isEqual:@"exploration_planning"])
        {
            NSString *stage=[event[@"stage"] isKindOfClass:NSString.class] ? event[@"stage"] : @"";
            NSString *result=[event[[stage isEqual:@"choice"] ? @"mode" : @"result"] isKindOfClass:NSString.class] ? event[[stage isEqual:@"choice"] ? @"mode" : @"result"] : @"";
            NSString *metric=planningMetrics[[NSString stringWithFormat:@"%@/%@",stage,result]];
            if(metric) self.counts[metric]=@(self.counts[metric].integerValue+1);
            if([stage isEqual:@"outcome"] && [event[@"route_failed"] isEqual:@YES])
                self.counts[@"planning_route_mismatches"]=@(self.counts[@"planning_route_mismatches"].integerValue+1);
            return;
        }
    }
    NSDictionary *candidateMetrics = @{@"prioritized":@"candidate_preparation_prioritized", @"fallback":@"candidate_preparation_fallbacks"};
    NSString *candidateMetric = [type isEqual:@"candidate_preparation"] && [event[@"stage"] isKindOfClass:NSString.class] ? candidateMetrics[event[@"stage"]] : nil;
    if(([type isEqual:@"task_start"] && [event[@"candidate_preparation_version"] isEqual:@1]) || candidateMetric)
    {
        for(NSString *key in candidateMetrics.allValues) if(self.counts[key] == nil) self.counts[key] = @0;
        if(candidateMetric) { self.counts[candidateMetric] = @(self.counts[candidateMetric].integerValue + 1); return; }
    }
    NSDictionary *preparationRecoveryMetrics=@{@"recovery_retained":@"preparation_recovery_retained",
                                               @"escalation":@"preparation_recovery_escalations",
                                               @"progress":@"preparation_progress_resets"};
    NSString *retainedMetric=[type isEqual:@"preparation_budget"] && [event[@"stage"] isKindOfClass:NSString.class] ?
        preparationRecoveryMetrics[event[@"stage"]] : nil;
    if(([type isEqual:@"task_start"] && [event[@"preparation_recovery_version"] isEqual:@1]) || retainedMetric)
    {
        for(NSString *key in preparationRecoveryMetrics.allValues) if(self.counts[key]==nil) self.counts[key]=@0;
        if(retainedMetric) {self.counts[retainedMetric]=@(self.counts[retainedMetric].integerValue+1);return;}
    }
    if(([type isEqual:@"task_start"] && [event[@"recovery_outcome_version"] isEqual:@1]) || [type isEqual:@"recovery_episode"])
    {
        for(NSString *key in @[@"recovery_episodes_started", @"recovery_episodes_recovered", @"recovery_episodes_not_recovered",
            @"recovery_episodes_failed", @"recovery_episodes_unknown", @"recovery_episodes_interrupted", @"recovery_duration_ms", @"recovery_verification_waits"])
            if(self.counts[key] == nil) self.counts[key] = @0;
        if([type isEqual:@"recovery_episode"])
        {
            [self noteRecoveryEpisode:event];
            return;
        }
    }
    if([type isEqualToString:@"action_blocked"])
    {
        self.counts[@"blocked_actions"] = @(self.counts[@"blocked_actions"].integerValue + 1);
        NSString *key = @{@"destructive_target": @"blocked_destructive", @"target_not_foreground": @"blocked_background",
            @"restart_disabled": @"blocked_restart", @"protected_scene": @"blocked_protected",
            @"protected_element_resolution": @"blocked_protected", @"missing_execution_policy": @"blocked_missing_policy"}[event[@"reason"] ?: @""];
        if(key != nil) self.counts[key] = @(self.counts[key].integerValue + 1);
        return;
    }
    if([type isEqualToString:@"app_restart"])
    {
        NSString *identifier = [event[@"restart_id"] isKindOfClass:NSString.class] ? event[@"restart_id"] : @"";
        NSString *phase = [event[@"phase"] isKindOfClass:NSString.class] ? event[@"phase"] : @"";
        NSString *metric = @{@"attempt": @"restart_attempts", @"commands_returned": @"restart_commands_returned", @"execution_failed": @"restart_execution_failures"}[phase];
        if(identifier.length == 0 || metric == nil) return;
        NSMutableSet *phases = self.restartPhases[identifier];
        if([phase isEqual:@"attempt"] && phases == nil)
        {
            if(self.restartOrder.count >= 1024)
            {
                [self.restartPhases removeObjectForKey:self.restartOrder.firstObject];
                [self.restartOrder removeObjectAtIndex:0];
            }
            phases = [NSMutableSet set];
            self.restartPhases[identifier] = phases;
            [self.restartOrder addObject:identifier];
        }
        if(phases == nil || [phases containsObject:phase] ||
           (![phase isEqual:@"attempt"] && phases.count >= 2)) return;
        [phases addObject:phase];
        self.counts[metric] = @(self.counts[metric].integerValue + 1);
        if([phase isEqual:@"attempt"])
        {
            NSString *source = [event[@"source"] isKindOfClass:NSString.class] ? event[@"source"] : @"unspecified";
            if(source.length == 0) source = @"unspecified";
            NSString *sourceKey = [@"restart_source_" stringByAppendingString:source];
            if(self.counts[sourceKey] == nil && self.counts.count >= 256)
            {
                sourceKey = @"restart_source_other";
            }
            self.counts[sourceKey] = @(self.counts[sourceKey].integerValue + 1);
            if([source isEqual:@"unspecified"]) self.counts[@"restart_unspecified"] = @(self.counts[@"restart_unspecified"].integerValue + 1);
            if(self.relaunchWindowActive) [self closeRelaunchYieldWindow];
            self.relaunchWindowActive = YES;
            if(hasUptime)
            {
                self.relaunchWindowUsesUptime = YES;
                self.relaunchWindowHasClock = YES;
                self.relaunchWindowStart = eventUptime;
            }
            else
            {
                NSTimeInterval ts = eventTs > 0 ? eventTs : PGAnomalyParseTimestamp(event[@"timestamp"]);
                self.relaunchWindowUsesUptime = NO;
                self.relaunchWindowHasClock = ts > 0;
                self.relaunchWindowStart = ts > 0 ? ts : 0;
            }
            self.relaunchWindowPages = 0;
            self.relaunchWindowEdges = 0;
        }
        return;
    }
    if([type isEqualToString:@"exploration_outcome"] || [type isEqualToString:@"target_readiness"])
    {
        NSString *stage = [event[@"stage"] isKindOfClass:[NSString class]] ? event[@"stage"] : @"";
        NSString *phase = [event[@"phase"] isKindOfClass:[NSString class]] ? event[@"phase"] : @"";
        NSDictionary *outcomeMetrics = @{
            @"observed_progress": @"exploration_progress_observations",
            @"no_progress": @"exploration_no_progress",
            @"interrupted": @"exploration_outcome_interruptions",
            @"avoided": @"exploration_avoided_targets",
            @"protected_entered": @"exploration_protected_entries",
            @"protected_return": @"exploration_protected_returns",
            @"no_progress_reclassified": @"exploration_no_progress_reclassified",
            @"protected_transition": @"exploration_protected_transitions",
            @"protected_avoided": @"exploration_protected_avoided"
        };
        if([type isEqualToString:@"exploration_outcome"] && [stage isEqualToString:@"buffer_overflow"])
        {
            NSDictionary *dropped = [event[@"dropped_counts"] isKindOfClass:[NSDictionary class]] ? event[@"dropped_counts"] : @{};
            for(NSString *key in outcomeMetrics)
            {
                id value = dropped[key];
                if([value isKindOfClass:[NSNumber class]] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
                   [value integerValue] > 0 && [value doubleValue] == (double)[value integerValue])
                {
                    NSString *metric = outcomeMetrics[key];
                    self.counts[metric] = @(self.counts[metric].integerValue + [value integerValue]);
                    // Protected filtering is a subset of all avoided targets.
                    // Each dropped stage is counted once, just like a live event.
                    if([key isEqualToString:@"protected_avoided"])
                        self.counts[@"exploration_avoided_targets"] = @(self.counts[@"exploration_avoided_targets"].integerValue + [value integerValue]);
                }
            }
            return;
        }
        NSString *metric = [type isEqualToString:@"exploration_outcome"] ? outcomeMetrics[stage] : @{
            @"wait": @"target_readiness_waits", @"ready": @"target_readiness_ready",
            @"cancelled": @"target_readiness_cancelled", @"interrupted": @"target_readiness_interruptions"
        }[phase];
        if(metric != nil) self.counts[metric] = @(self.counts[metric].integerValue + 1);
        if([type isEqualToString:@"exploration_outcome"] && [stage isEqualToString:@"protected_avoided"])
            self.counts[@"exploration_avoided_targets"] = @(self.counts[@"exploration_avoided_targets"].integerValue + 1);
        return;
    }
    if([type isEqualToString:@"form_recovery"])
    {
        [self noteFormRecovery:event];
        return;
    }
    NSDictionary *action = [event[@"action"] isKindOfClass:[NSDictionary class]] ? event[@"action"] : @{};
    if([type isEqualToString:@"action_start"])
    {
        self.crashPending = NO;
        [self.recent addObject:@{
            @"time": event[@"timestamp"] ?: @"",
            @"act": action[@"type"] ?: @"",
            @"target": action[@"target"] ?: @"",
            @"activity": event[@"activity"] ?: @""
        }];
        if(self.recent.count > PGAnomalyRecentLimit)
        {
            [self.recent removeObjectAtIndex:0];
        }
        return;
    }
    NSString *kind = nil;
    if([type isEqualToString:@"action_timeout"] || [type isEqualToString:@"hang_detected"] || [type isEqualToString:@"repeated_action"])
    {
        kind = type;
    }
    else if([type isEqualToString:@"app_state_changed"] && [event[@"result"] isKindOfClass:[NSString class]])
    {
        kind = event[@"result"];
    }
    if(kind.length == 0)
    {
        return;
    }
    BOOL crash = [kind hasPrefix:@"suspected_crash"];
    // The app may still be down on the next step; that is the same exit, not another one.
    if(crash && self.crashPending)
    {
        return;
    }
    self.crashPending = crash || self.crashPending;
    NSInteger count = self.counts[kind].integerValue + 1;
    self.counts[kind] = @(count);
    if(![[PGAnomalyTrail reportedKinds] containsObject:kind])
    {
        return;
    }
    NSMutableDictionary *head = [@{
        @"kind": kind,
        @"time": event[@"timestamp"] ?: @"",
        @"count": @(count),
        @"steps": @(self.recent.count)
    } mutableCopy];
    if([type isEqualToString:@"action_timeout"])
    {
        for(NSString *key in @[@"action", @"result", @"app_state", @"timeout_ms", @"timing"])
        {
            if(event[key] != nil) head[key] = event[key];
        }
    }
    NSLog(@"peregrine anomaly %@", [self jsonLine:head]);
    for(NSDictionary *step in self.recent)
    {
        NSLog(@"peregrine anomaly step %@", [self jsonLine:step]);
    }
    if(crash)
    {
        [self.recent removeAllObjects];
    }
}

- (void)noteRecoveryEpisode:(NSDictionary *)event
{
    NSString *identifier = [event[@"episode_id"] isKindOfClass:NSString.class] ? event[@"episode_id"] : @"";
    NSString *stage = [event[@"stage"] isKindOfClass:NSString.class] ? event[@"stage"] : @"";
    if(identifier.length == 0) return;
    NSMutableSet *phases = self.recoveryPhases[identifier];
    if([stage isEqual:@"started"] && phases == nil)
    {
        if(self.recoveryOrder.count >= 1024)
        {
            [self.recoveryPhases removeObjectForKey:self.recoveryOrder.firstObject]; [self.recoveryOrder removeObjectAtIndex:0];
        }
        phases = [NSMutableSet set]; self.recoveryPhases[identifier] = phases; [self.recoveryOrder addObject:identifier];
        self.counts[@"recovery_episodes_started"] = @(self.counts[@"recovery_episodes_started"].integerValue + 1);
    }
    if(phases == nil || [phases containsObject:@"finished"]) return;
    if([stage isEqual:@"verification_wait"])
        self.counts[@"recovery_verification_waits"] = @(self.counts[@"recovery_verification_waits"].integerValue + 1);
    if(![stage isEqual:@"finished"]) return;
    NSString *result = [event[@"result"] isKindOfClass:NSString.class] ? event[@"result"] : @"";
    if(![@[@"recovered", @"not_recovered", @"failed", @"unknown", @"interrupted"] containsObject:result]) return;
    [phases addObject:@"finished"];
    NSString *metric = [@"recovery_episodes_" stringByAppendingString:result];
    self.counts[metric] = @(self.counts[metric].integerValue + 1);
    id duration = event[@"duration_ms"];
    if([duration isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)duration) != CFBooleanGetTypeID() &&
       [duration doubleValue] >= 0 && [duration doubleValue] == (double)[duration integerValue])
        self.counts[@"recovery_duration_ms"] = @(self.counts[@"recovery_duration_ms"].integerValue + [duration integerValue]);
}

- (void)noteFormRecovery:(NSDictionary *)event
{
    NSString *phase = [event[@"phase"] isKindOfClass:[NSString class]] ? event[@"phase"] : @"";
    NSString *kind = nil;
    if([phase isEqualToString:@"detected"])
    {
        kind = @"form_episodes";
    }
    else if([phase isEqualToString:@"attempt"])
    {
        NSString *stage = [event[@"stage"] isKindOfClass:[NSString class]] ? event[@"stage"] : @"";
        kind = @{
            @"fill": @"form_fill_attempts",
            @"close": @"form_close_attempts",
            @"back": @"form_back_attempts",
            @"dismiss": @"form_dismiss_attempts",
            @"restart": @"form_restart_attempts"
        }[stage];
    }
    else if([phase isEqualToString:@"action_result"])
    {
        NSString *result = [event[@"result"] isKindOfClass:[NSString class]] ? event[@"result"] : @"";
        if(result.length > 0 && ![result isEqualToString:@"success"])
        {
            kind = @"form_action_failures";
        }
    }
    else if([phase isEqualToString:@"exited"] && [event[@"recovered"] isEqual:@YES])
    {
        kind = @"form_confirmed_exits";
    }
    else if([phase isEqualToString:@"unconfirmed_exit"])
    {
        kind = @"form_unconfirmed_exits";
    }
    else if([phase isEqualToString:@"exhausted"])
    {
        kind = @"form_exhausted";
    }
    // These are observed counters only: no anomaly heads, inferred exits, or absent-field zeros.
    if(kind != nil)
    {
        self.counts[kind] = @(self.counts[kind].integerValue + 1);
    }
}

- (NSString *)jsonLine:(NSDictionary *)object
{
    NSData *data = [NSJSONSerialization isValidJSONObject:object] ? [NSJSONSerialization dataWithJSONObject:object options:0 error:nil] : nil;
    return data == nil ? @"{}" : [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (NSDictionary *)fields
{
    if(self.relaunchWindowActive) [self closeRelaunchYieldWindow];
    return @{@"anomalies": [self.counts copy]};
}

- (NSString *)line
{
    if(self.relaunchWindowActive) [self closeRelaunchYieldWindow];
    NSMutableArray<NSString *> *kinds = [[PGAnomalyTrail reportedKinds] mutableCopy];
    for(NSString *kind in [self.counts.allKeys sortedArrayUsingSelector:@selector(compare:)])
    {
        if(![kinds containsObject:kind])
        {
            [kinds addObject:kind];
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for(NSString *kind in kinds)
    {
        [parts addObject:[NSString stringWithFormat:@"%@ %@", kind, self.counts[kind] ?: @0]];
    }
    return [NSString stringWithFormat:@"anomaly summary %@", [parts componentsJoinedByString:@" "]];
}

@end
