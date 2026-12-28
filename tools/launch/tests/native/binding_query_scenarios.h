// Source frames/errors below are recorded. Live AX objects are explicitly
// synthetic: the device recording did not contain their snapshots.
#import "PGObservationTrace.h"
#import "PGElementQuery.h"

#import "binding_transport_fixtures.h"

static NSArray *PGBindingQueryScenarios(void)
{
    NSMutableArray *results = [NSMutableArray new];
    NSString *path = NSProcessInfo.processInfo.environment[@"PEREGRINE_BINDING_QUERY_FIXTURE"];
    NSDictionary *fixture = path ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:path] options:0 error:NULL] : nil;
    NSMutableArray *cases = [NSMutableArray new];
    for(NSDictionary *sample in fixture[@"samples"])
        [cases addObject:@{@"mode": @"recorded_source_synthetic_unrelated", @"sample": sample}];
    for(NSString *mode in @[@"short_id_other_label", @"short_id_empty_label", @"short_id_wrong_id",
        @"empty_id_other_id", @"unrelated_exceeds_budget", @"same_identity_unreadable",
        @"same_identity_ambiguous", @"retained_identity_changes", @"retained_geometry_changes",
        @"long_id_unreadable_same_label", @"long_id_unique", @"background_after_query",
        @"single_final_unavailable", @"single_final_snapshot_and_error", @"excluded_becomes_duplicate"])
        [cases addObject:@{@"mode": mode}];
    if([fixture[@"samples"] count] != 7)
        return @[@{@"name": @"binding_query_fixture", @"passed": @NO, @"reason": @"Seven unmodified recorded failures required"}];
    NSUInteger index = 0;
    for(NSDictionary *entry in cases)
    {
        PGResetTestTransport();
        NSString *mode = entry[@"mode"];
        NSMutableDictionary *row = [@{@"name": [NSString stringWithFormat:@"binding_query_%lu_%@", (unsigned long)index++, mode],
            @"live_objects": @"synthetic; recorded AX snapshots unavailable"} mutableCopy];
        @try
        {
            PGElementNode *source = Node(@"Button", @"shared", @"Open", (PGElementRect){40,100,120,60});
            PGOperate *op = nil;
            NSDictionary *saved = entry[@"sample"];
            if(saved)
            {
                NSError *error = nil;
                PGStepScreen *screen = [PGObservationTrace screenFromFrame:saved[@"execution_input"][@"payload"][@"frame"] error:&error];
                NSDictionary *fields = saved[@"execution_input"][@"payload"][@"operate"];
                op = [PGOperate operateFromDictionary:fields];
                op.queryIdentifier = [fields[@"queryIdentifier"] isKindOfClass:NSString.class] ? fields[@"queryIdentifier"] : nil;
                op.queryText = [fields[@"queryText"] isKindOfClass:NSString.class] ? fields[@"queryText"] : nil;
                op.text = [fields[@"text"] isKindOfClass:NSString.class] ? fields[@"text"] : @"";
                op.stateID = fields[@"sid"]; op.actionID = fields[@"aid"];
                op.exactTarget = [fields[@"exactTarget"] boolValue];
                op.waitTime = [fields[@"waitTime"] integerValue];
                Require(screen != nil && op != nil && error == nil, @"Actual execution frame/operate must decode without reconstruction");
                source = [PGElementQuery nodeForOperate:op inNodes:screen.nodes];
                Require(source != nil && source.identifier.length == 0, @"Recorded source is a unique label-only button");
                row[@"original_execution_id"] = saved[@"binding_event"][@"execution_id"];
                row[@"original_error_code"] = saved[@"binding_event"][@"error_code"];
            }
            if([mode hasPrefix:@"empty_id"] || [mode isEqual:@"unrelated_exceeds_budget"]) source.identifier = @"";
            if([mode isEqual:@"short_id_empty_label"]) source.label = @"";
            if([mode hasPrefix:@"long_id"])
                source.identifier = [@"long." stringByPaddingToLength:180 withString:@"abcdef" startingAtIndex:0];
            op = op ?: [PGOperate clickOnNode:source];
            PGErrorBindingFixture *target = BQElement(source, source.identifier ?: @"", source.label ?: @"");
            PGErrorBindingFixture *other = BQElement(source, source.identifier ?: @"", source.label ?: @"");
            if(saved || [mode isEqual:@"empty_id_other_id"] || [mode isEqual:@"short_id_wrong_id"] ||
               [mode isEqual:@"unrelated_exceeds_budget"]) other.identifier = @"unrelated.control";
            if([mode isEqual:@"short_id_other_label"] || [mode isEqual:@"short_id_empty_label"]) other.label = @"Different action";
            other.failAfterRead = 1;
            PGIdentityApplicationFixture *app = [PGIdentityApplicationFixture new];
            app.state = XCUIApplicationStateRunningForeground; app.queryFixture = [PGIdentityQueryFixture new];
            NSMutableArray *elements = [NSMutableArray arrayWithObjects:target, other, nil];
            if(saved || [mode isEqual:@"unrelated_exceeds_budget"])
                while(elements.count < (saved ? 5 : 25))
                {
                    PGErrorBindingFixture *extra = BQElement(source, @"unrelated.control", source.label ?: @"");
                    extra.failAfterRead = 1; [elements addObject:extra];
                }
            if([mode isEqual:@"same_identity_ambiguous"]) other.failAfterRead = 0;
            if([mode isEqual:@"long_id_unique"])
            { other.failAfterRead = 0; other.frame = CGRectMake(40,400,120,60); }
            if([mode isEqual:@"retained_identity_changes"])
            { other.label = @"Different action"; app.queryFixture.afterEnumeration = ^{ target.label = @"Delete"; }; }
            if([mode isEqual:@"retained_geometry_changes"])
            { other.label = @"Different action"; app.queryFixture.afterEnumeration = ^{ target.frame = CGRectMake(240,500,120,60); }; }
            if([mode isEqual:@"background_after_query"])
                app.queryFixture.afterEnumeration = ^{ app.state = XCUIApplicationStateRunningBackground; };
            if([mode hasPrefix:@"single_final_"])
            {
                [elements removeObject:other]; target.failAfterRead = 2;
                target.includeSnapshotOnError = [mode hasSuffix:@"snapshot_and_error"];
            }
            if([mode isEqual:@"excluded_becomes_duplicate"])
            {
                other.label = @"Different action"; other.failAfterRead = 0;
                app.queryFixture.afterEnumeration = ^{ other.label = target.label; };
            }
            app.queryFixture.elements = elements;
            NSDictionary *trace = IdentityTrace(op, @[source], app, [[PGExecutionPolicy alloc] initWithAllowsRestart:NO]);
            row[@"evidence"] = trace;
            BOOL reject = [@[@"same_identity_unreadable", @"same_identity_ambiguous", @"retained_identity_changes",
                @"retained_geometry_changes", @"long_id_unreadable_same_label", @"background_after_query",
                @"single_final_unavailable", @"single_final_snapshot_and_error", @"excluded_becomes_duplicate"] containsObject:mode];
            if(reject) BindingReject(trace); else BindingAccept(trace, target.frame);
            Require([trace[@"queries"] integerValue] == 1, @"Query failure cannot cause an internal retry");
            if(!reject && ![mode isEqual:@"long_id_unique"])
                Require(other.snapshotReads == 0 && [trace[@"snapshots"] integerValue] == 2,
                    @"Wrong identities require no snapshot; the selected target retains a final independent recheck");
            if([mode isEqual:@"same_identity_unreadable"] || [mode isEqual:@"long_id_unreadable_same_label"])
                Require([Event(trace,@"target_binding")[@"reason"] isEqual:@"snapshot_unavailable"] && ![trace[@"injection_attempted"] boolValue],
                    @"An unreadable same-identity candidate remains unknown and rejects the whole attempt");
            if([mode isEqual:@"same_identity_ambiguous"])
                Require([Event(trace,@"target_binding")[@"reason"] isEqual:@"ambiguous_target"], @"Exact semantic duplicates remain ambiguous");
            NSDictionary *binding = Event(trace, @"target_binding");
            if([mode isEqual:@"excluded_becomes_duplicate"])
                Require([binding[@"reason"] isEqual:@"query_membership_changed"] && [binding[@"binding_stage"] isEqual:@"final_query"] &&
                    [binding[@"candidates"] integerValue] == 1 && [binding[@"final_candidates"] integerValue] == 2,
                    @"A newly qualifying object must cancel on the real final-query count check");
            if([mode hasPrefix:@"single_final_"])
                Require([binding[@"reason"] isEqual:@"snapshot_unavailable"] && [binding[@"binding_stage"] isEqual:@"final_snapshot"] &&
                    [binding[@"snapshot_reads"] integerValue] == 2,
                    @"Single-candidate final transport failures must remain final-snapshot denials");
            row[@"passed"] = @YES;
        }
        @catch(NSException *exception) { row[@"passed"] = @NO; row[@"reason"] = exception.reason ?: exception.name; }
        [results addObject:row];
    }
    return results;
}
