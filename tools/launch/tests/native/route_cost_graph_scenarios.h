#ifndef PEREGRINE_ROUTE_COST_GRAPH_SCENARIOS_H
#define PEREGRINE_ROUTE_COST_GRAPH_SCENARIOS_H

#import <Foundation/Foundation.h>
#import <float.h>
#import <math.h>
#import "PGGraph.h"
#import "PGRouteAction.h"

// Include in a host and append PGRouteCostGraphScenarios() to its results.
// These are real PGGraph fixtures, not Model edge-acquisition tests: every
// routable edge is explicitly registered as an already-confirmed ordinary edge.
// Categories declare the agreed API without implementing a replacement. Frozen
// production can compile this header; missing sample APIs skip ONLY injection,
// so the route assertions still expose the old hop-count/FIFO counterexamples.
@interface PGGraph (PGRouteCostGraphScenarioAPI)
- (void)noteTraversalForTransition:(PGTransition *)edge
                       confirmed:(BOOL)confirmed
             elapsedMilliseconds:(double)elapsed;
@end

@interface PGTransition (PGRouteCostGraphScenarioAPI)
@property (nonatomic, readonly) double routeCostMilliseconds;
@property (nonatomic, readonly) NSUInteger routeCostSamples;
@property (nonatomic, readonly) NSUInteger confirmedArrivals;
@property (nonatomic, readonly) NSUInteger failedArrivals;
@end

static void PGRouteCostGraphRequire(BOOL passed, NSString *reason)
{
    if(!passed)
    {
        @throw [NSException exceptionWithName:@"PGRouteCostGraphScenario" reason:reason userInfo:nil];
    }
}

static NSDictionary *PGRouteCostGraphScenario(NSString *name, void (^scenario)(void))
{
    @try
    {
        scenario();
        return @{@"name": name, @"passed": @YES};
    }
    @catch(NSException *exception)
    {
        return @{@"name": name, @"passed": @NO, @"reason": exception.reason ?: exception.name};
    }
}

static void PGRouteCostGraphSample(PGGraph *graph, PGTransition *edge, BOOL confirmed, double elapsed)
{
    if([graph respondsToSelector:@selector(noteTraversalForTransition:confirmed:elapsedMilliseconds:)])
    {
        [graph noteTraversalForTransition:edge confirmed:confirmed elapsedMilliseconds:elapsed];
    }
}

static PGTransition *PGRouteCostGraphEdge(PGGraph *graph, PGState *from, NSString *actionID, PGState *to)
{
    PGTransition *edge = [graph addTransitionFrom:from actionID:actionID to:to];
    PGOperate *operate = [PGOperate new];
    operate.act = @"CLICK";
    edge.routeAction = [[PGRouteAction alloc] initWithOperate:operate];
    [graph noteAttemptedActionID:actionID inState:from];
    return edge;
}

static void PGRouteCostGraphFrontier(PGGraph *graph, PGState *state)
{
    [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:state];
}

static NSDictionary *PGRouteCostGraphStatistics(PGTransition *edge)
{
    NSMutableDictionary *statistics = [NSMutableDictionary dictionary];
    if([edge respondsToSelector:@selector(routeCostMilliseconds)])
        statistics[@"cost"] = @(edge.routeCostMilliseconds);
    if([edge respondsToSelector:@selector(routeCostSamples)])
        statistics[@"samples"] = @(edge.routeCostSamples);
    if([edge respondsToSelector:@selector(confirmedArrivals)])
        statistics[@"confirmed"] = @(edge.confirmedArrivals);
    if([edge respondsToSelector:@selector(failedArrivals)])
        statistics[@"failed"] = @(edge.failedArrivals);
    return [statistics copy];
}

// Capture public state by value, including untried actions and all available
// counters. Reading a snapshot must never call stateForKey: (an observation).
static NSDictionary *PGRouteCostGraphSnapshot(PGGraph *graph)
{
    NSMutableDictionary *states = [NSMutableDictionary dictionary];
    for(PGState *state in graph.states)
    {
        states[state.key] = @{@"state": state, @"visits": @(state.visits),
            @"activity": state.activity, @"frontier": [graph unexploredActionIDsForState:state]};
    }
    NSMutableArray *edges = [NSMutableArray array];
    for(PGTransition *edge in graph.transitions)
    {
        [edges addObject:@{@"edge": edge, @"from": edge.from, @"to": edge.to,
            @"action": edge.actionID, @"recipe": edge.routeAction ?: [NSNull null],
            @"statistics": PGRouteCostGraphStatistics(edge)}];
    }
    return @{@"observations": @(graph.observationCount), @"states": states, @"edges": edges};
}

static NSArray<NSDictionary *> *PGRouteCostGraphScenarios(void)
{
    return @[
        PGRouteCostGraphScenario(@"route_cost_graph_fast_failure_cannot_make_route_cheaper", ^{
            PGGraph *graph=[PGGraph new];
            PGState *a=[graph stateForKey:@"a" activity:nil created:NULL],*b=[graph stateForKey:@"b" activity:nil created:NULL];
            PGTransition *first=PGRouteCostGraphEdge(graph,a,@"first",b),*backup=PGRouteCostGraphEdge(graph,a,@"backup",b);
            PGRouteCostGraphFrontier(graph,b);
            for(NSUInteger i=0;i<3;i++) PGRouteCostGraphSample(graph,first,YES,10000);
            PGRouteCostGraphSample(graph,backup,YES,10100);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[first]],@"Before failure the slightly faster confirmed route should win");
            double before=[PGRouteCostGraphStatistics(first)[@"cost"] doubleValue];
            PGRouteCostGraphSample(graph,first,NO,1000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[backup]],@"A quick failure must not look like faster arrival and outrank the reliable backup");
            PGRouteCostGraphRequire([PGRouteCostGraphStatistics(first)[@"cost"] doubleValue]>=before,@"An actual failed arrival cannot reduce its estimated route cost");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_long_fast_beats_short_slow", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *via = [graph stateForKey:@"via" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *slow = PGRouteCostGraphEdge(graph, start, @"short-slow", target);
            PGTransition *fast1 = PGRouteCostGraphEdge(graph, start, @"fast-first", via);
            PGTransition *fast2 = PGRouteCostGraphEdge(graph, via, @"fast-second", target);
            PGRouteCostGraphFrontier(graph, target);
            // Establish a stable slow history before the later outlier check.
            for(NSUInteger repeat = 0; repeat < 16; repeat++)
                PGRouteCostGraphSample(graph, slow, YES, 20000);
            PGRouteCostGraphSample(graph, fast1, YES, 1000);
            PGRouteCostGraphSample(graph, fast2, YES, 1000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[fast1, fast2]],
                @"Two fast confirmed steps must beat a twenty-second direct step to the same frontier");
            // Assert smoothing through route choices, without reproducing EWMA.
            PGRouteCostGraphSample(graph, fast1, YES, 60000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[fast1, fast2]],
                @"One outlier must not replace the history of the otherwise fast route");
            for(NSUInteger repeat = 0; repeat < 8; repeat++)
                PGRouteCostGraphSample(graph, fast1, YES, 60000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[slow]],
                @"Repeated slow arrivals must eventually change the preferred route");
            PGRouteCostGraphRequire(graph.states.count == 3 && graph.transitions.count == 3 &&
                [[graph unexploredActionIDsForState:target] containsObject:@"fresh"],
                @"Learning route cost cannot create topology or consume frontier work");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_first_failure_switches_equal_routes", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *first = PGRouteCostGraphEdge(graph, start, @"first", target);
            PGTransition *second = PGRouteCostGraphEdge(graph, start, @"second", target);
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, first, YES, 1000);
            PGRouteCostGraphSample(graph, second, YES, 1000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[first]],
                @"Equally reliable equal-cost routes initially retain insertion order");
            PGRouteCostGraphSample(graph, first, NO, 1000);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[second]],
                @"The first real mismatch must prefer the equally fast reliable alternative");
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start
                    avoidingActionIDs:[NSSet setWithObject:second.actionID]] isEqualToArray:@[first]],
                @"A failure is a relative penalty, not permanent removal of the registered edge");
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[second]] &&
                graph.transitions.count == 2 && graph.observationCount == 2,
                @"A query-local exclusion cannot erase reliability history or fabricate observations");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_late_cheaper_path_relaxes_same_state", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *merge = [graph stateForKey:@"merge" activity:nil created:NULL];
            PGState *via = [graph stateForKey:@"via" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *early = PGRouteCostGraphEdge(graph, start, @"early-expensive-merge", merge);
            PGTransition *later = PGRouteCostGraphEdge(graph, start, @"later-fast-via", via);
            PGTransition *improvement = PGRouteCostGraphEdge(graph, via, @"improve-merge", merge);
            PGTransition *finish = PGRouteCostGraphEdge(graph, merge, @"finish", target);
            PGTransition *cycle = PGRouteCostGraphEdge(graph, merge, @"return", start);
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, early, YES, 20000);
            for(PGTransition *edge in @[later, improvement, finish, cycle])
                PGRouteCostGraphSample(graph, edge, YES, 1000);
            for(NSUInteger query = 0; query < 4; query++)
            {
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start]
                        isEqualToArray:@[later, improvement, finish]],
                    @"A cheaper later arrival must replace the merge predecessor and propagate to the frontier");
            }
            PGRouteCostGraphRequire([graph transitionFrom:start actionID:early.actionID to:merge] == early &&
                graph.states.count == 4 && graph.transitions.count == 5,
                @"Relaxation and a positive-cost cycle must preserve all original graph evidence");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_unsampled_equal_routes_keep_fifo", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *first = [graph stateForKey:@"z-first" activity:nil created:NULL];
            PGState *second = [graph stateForKey:@"a-second" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *first1 = PGRouteCostGraphEdge(graph, start, @"z-first", first);
            PGTransition *second1 = PGRouteCostGraphEdge(graph, start, @"a-second", second);
            PGTransition *first2 = PGRouteCostGraphEdge(graph, first, @"z-finish", target);
            PGTransition *second2 = PGRouteCostGraphEdge(graph, second, @"a-finish", target);
            PGRouteCostGraphFrontier(graph, target);
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            for(NSUInteger query = 0; query < 12; query++)
            {
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start]
                        isEqualToArray:@[first1, first2]],
                    @"Equal unsampled routes must use FIFO, independent of lexical key/action ordering");
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start
                        avoidingActionIDs:[NSSet setWithObject:first1.actionID]] isEqualToArray:@[second1, second2]],
                    @"Query-local avoidance can select the equal alternative without changing the tie order");
            }
            PGRouteCostGraphRequire([before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"Unsampled queries must leave statistics, observations, attempts and recipes unchanged");
            PGTransition *direct = PGRouteCostGraphEdge(graph, start, @"later-direct", target);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[direct]],
                @"Without timing samples the shorter later route must still win over two equal default steps");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_first_step_availability_recovers", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *fast = PGRouteCostGraphEdge(graph, start, @"fast", target);
            PGTransition *slow = PGRouteCostGraphEdge(graph, start, @"slow", target);
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[@"fast", @"slow", @"cooling-local"]] forState:start];
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, fast, YES, 1000);
            PGRouteCostGraphSample(graph, slow, YES, 20000);
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                    availableFirstActionIDs:[NSSet setWithObject:slow.actionID]] isEqualToArray:@[slow]],
                @"A temporarily unavailable cheap first step and deferred local work cannot authorize execution");
            PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                    availableFirstActionIDs:[NSSet set]] == nil,
                @"An empty executable set must block all first steps, however cheap");
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                    availableFirstActionIDs:[NSSet setWithArray:@[fast.actionID, slow.actionID]]]
                    isEqualToArray:@[fast]],
                @"Restoring first-step availability must restore the preferred route without new samples");
            NSArray *local = [graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                availableFirstActionIDs:[NSSet setWithObject:@"cooling-local"]];
            PGRouteCostGraphRequire(local != nil && local.count == 0 &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"Availability filters cannot consume deferred work, record failures or mutate graph authority");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_remote_snapshot_and_avoidance_are_authoritative", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *fastPage = [graph stateForKey:@"fast-page" activity:nil created:NULL];
            PGState *backupPage = [graph stateForKey:@"backup-page" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *fast1 = PGRouteCostGraphEdge(graph, start, @"fast-first", fastPage);
            PGTransition *fast2 = PGRouteCostGraphEdge(graph, fastPage, @"fast-second", target);
            PGTransition *backup1 = PGRouteCostGraphEdge(graph, start, @"backup-first", backupPage);
            PGTransition *backup2 = PGRouteCostGraphEdge(graph, backupPage, @"backup-second", target);
            PGRouteCostGraphFrontier(graph, target);
            for(PGTransition *edge in @[fast1, fast2, backup2])
                PGRouteCostGraphSample(graph, edge, YES, 1000);
            PGRouteCostGraphSample(graph, backup1, YES, 20000);
            [graph noteAvailableActionIDs:[NSSet set] forState:fastPage];
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[backup1, backup2]],
                @"A cheap remote edge cannot bypass its latest empty availability snapshot");
            [graph noteAvailableActionIDs:[NSSet setWithObject:fast2.actionID] forState:fastPage];
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                    availableFirstActionIDs:[NSSet setWithArray:@[fast1.actionID, backup1.actionID]]]
                    isEqualToArray:@[fast1, fast2]],
                @"Current first-step availability must not be incorrectly applied to remote hop action IDs");
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start
                    avoidingActionIDs:[NSSet setWithObject:fast2.actionID]] isEqualToArray:@[backup1, backup2]],
                @"Avoidance must exclude a cheap edge at any hop");
            PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:start
                    avoidingActionIDs:[NSSet setWithArray:@[fast2.actionID, backup2.actionID]]] == nil &&
                [[graph routeToUnexploredStateFrom:start] isEqualToArray:@[fast1, fast2]] &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"Exclusions cannot grant alternate authority, erase edges or persist into the next query");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_recipe_semantics_and_replayability", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *via = [graph stateForKey:@"via" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *drag = PGRouteCostGraphEdge(graph, start, @"old-drag", target);
            PGOperate *operate = [PGOperate new];
            operate.act = @"DRAG";
            drag.routeAction = [[PGRouteAction alloc] initWithOperate:operate];
            PGTransition *first = PGRouteCostGraphEdge(graph, start, @"replayable-first", via);
            PGTransition *second = PGRouteCostGraphEdge(graph, via, @"replayable-second", target);
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, drag, YES, 1000);
            PGRouteCostGraphSample(graph, first, YES, 20000);
            PGRouteCostGraphSample(graph, second, YES, 20000);
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire(!drag.routeAction.replayable &&
                [[graph routeToUnexploredStateFrom:start] isEqualToArray:@[first, second]],
                @"A cheaper confirmed but unreconstructable recipe remains evidence and cannot supply a route");
            PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                    availableFirstActionIDs:[NSSet setWithObject:drag.actionID]] == nil &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"A cost estimate cannot make an unreplayable recipe executable or remove it from storage");

            // The registry key stays identical across recipe replacements.
            // Exercise both an act change and a TYPE-content-only change.
            for(NSArray<NSString *> *semantics in @[@[@"CLICK", @"", @"LONG_PRESS", @""],
                    @[@"TYPE", @"first query", @"TYPE", @"second query"]])
            {
                PGGraph *recipes = [PGGraph new];
                PGState *a = [recipes stateForKey:@"a" activity:nil created:NULL];
                PGState *b = [recipes stateForKey:@"b" activity:nil created:NULL];
                PGTransition *changing = PGRouteCostGraphEdge(recipes, a, @"same-control", b);
                PGTransition *backup = PGRouteCostGraphEdge(recipes, a, @"backup", b);
                PGRouteCostGraphFrontier(recipes, b);
                PGOperate *original = [PGOperate new];
                original.act = semantics[0];
                original.text = semantics[1];
                original.rect = (PGElementRect){10, 20, 30, 40};
                changing.routeAction = [[PGRouteAction alloc] initWithOperate:original];
                NSDictionary *pristine = PGRouteCostGraphStatistics(changing);
                PGRouteCostGraphSample(recipes, changing, YES, 60000);
                PGRouteCostGraphSample(recipes, changing, NO, 1000);
                PGRouteCostGraphSample(recipes, backup, YES, 5000);
                NSDictionary *learned = PGRouteCostGraphStatistics(changing);
                NSDictionary *backupBefore = PGRouteCostGraphStatistics(backup);
                if(learned[@"samples"] != nil)
                    PGRouteCostGraphRequire([learned[@"samples"] unsignedIntegerValue] > 0 &&
                        [learned[@"confirmed"] unsignedIntegerValue] > 0 &&
                        [learned[@"failed"] unsignedIntegerValue] > 0,
                        @"Recipe-reset checks must begin with real timing and reliability history");
                PGRouteCostGraphRequire([[recipes routeToUnexploredStateFrom:a] isEqualToArray:@[backup]],
                    @"The old slow, unreliable recipe must initially rank behind its alternative");

                PGRouteAction *oldRecipe = changing.routeAction;
                PGOperate *moved = [PGOperate new];
                moved.act = semantics[0];
                moved.text = semantics[1];
                moved.rect = (PGElementRect){210, 320, 80, 60};
                PGRouteAction *sameSemantics = [[PGRouteAction alloc] initWithOperate:moved];
                changing.routeAction = sameSemantics;
                PGRouteCostGraphRequire(sameSemantics != oldRecipe &&
                    [learned isEqualToDictionary:PGRouteCostGraphStatistics(changing)] &&
                    [[recipes routeToUnexploredStateFrom:a] isEqualToArray:@[backup]],
                    @"A new CLICK object or identical TYPE text at new geometry must preserve the old statistics");

                PGOperate *changed = [PGOperate new];
                changed.act = semantics[2];
                changed.text = semantics[3];
                changed.rect = moved.rect;
                changing.routeAction = [[PGRouteAction alloc] initWithOperate:changed];
                PGRouteCostGraphRequire([pristine isEqualToDictionary:PGRouteCostGraphStatistics(changing)] &&
                    [[recipes routeToUnexploredStateFrom:a] isEqualToArray:@[changing]],
                    @"CLICK-to-LONG_PRESS or changed TYPE text must clear samples and both arrival counts, restoring default ranking");
                // Arrival may be known while timing is unknown. That must not
                // resurrect the cost of the previous act/text under this key.
                PGRouteCostGraphSample(recipes, changing, YES, NAN);
                NSDictionary *unknownTiming = PGRouteCostGraphStatistics(changing);
                if(unknownTiming[@"samples"] != nil)
                    PGRouteCostGraphRequire([pristine[@"samples"] isEqual:unknownTiming[@"samples"]] &&
                        [pristine[@"cost"] isEqual:unknownTiming[@"cost"]],
                        @"An arrival with unknown timing after a recipe change cannot mix in the old estimator");
                PGRouteCostGraphRequire([[recipes routeToUnexploredStateFrom:a] isEqualToArray:@[changing]] &&
                    [backupBefore isEqualToDictionary:PGRouteCostGraphStatistics(backup)] &&
                    [recipes transitionFrom:a actionID:changing.actionID to:b] == changing &&
                    recipes.states.count == 2 && recipes.transitions.count == 2 && recipes.observationCount == 2 &&
                    a.visits == 1 && b.visits == 1 &&
                    [[recipes unexploredActionIDsForState:b] isEqualToSet:[NSSet setWithObject:@"fresh"]],
                    @"Recipe replacement must isolate old timing without creating edges, visits, attempts or frontier rewards");
            }
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_unknown_and_foreign_edges_are_ignored", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *first = PGRouteCostGraphEdge(graph, start, @"first", target);
            PGTransition *second = PGRouteCostGraphEdge(graph, start, @"second", target);
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, first, YES, 1000);
            PGRouteCostGraphSample(graph, second, YES, 1000);
            PGTransition *unregisteredTwin = [PGTransition new];
            unregisteredTwin.from = start;
            unregisteredTwin.to = target;
            unregisteredTwin.actionID = first.actionID;
            PGGraph *foreignGraph = [PGGraph new];
            PGState *foreignStart = [foreignGraph stateForKey:start.key activity:nil created:NULL];
            PGState *foreignTarget = [foreignGraph stateForKey:target.key activity:nil created:NULL];
            PGTransition *foreignTwin = PGRouteCostGraphEdge(foreignGraph, foreignStart, first.actionID, foreignTarget);
            PGState *unknown = [PGState new];
            unknown.key = @"not-registered";
            unknown.activity = @"";
            PGTransition *unknownEdge = [PGTransition new];
            unknownEdge.from = start;
            unknownEdge.to = unknown;
            unknownEdge.actionID = @"unknown-exit";
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            NSDictionary *foreignBefore = PGRouteCostGraphSnapshot(foreignGraph);
            for(PGTransition *candidate in @[unregisteredTwin, foreignTwin, unknownEdge])
            {
                NSDictionary *candidateBefore = PGRouteCostGraphStatistics(candidate);
                PGRouteCostGraphSample(graph, candidate, YES, 60000);
                PGRouteCostGraphSample(graph, candidate, NO, 1000);
                PGRouteCostGraphRequire([before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)] &&
                    [foreignBefore isEqualToDictionary:PGRouteCostGraphSnapshot(foreignGraph)] &&
                    [candidateBefore isEqualToDictionary:PGRouteCostGraphStatistics(candidate)] &&
                    [[graph routeToUnexploredStateFrom:start] isEqualToArray:@[first]],
                    @"An unknown edge or foreign same-key edge must not alias registered evidence or acquire samples");
            }
            PGRouteCostGraphRequire([graph transitionFrom:start actionID:unknownEdge.actionID to:unknown] == nil &&
                [graph transitionFrom:start actionID:first.actionID to:target] == first,
                @"Traversal notes cannot register an unknown transition or replace a registered edge");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_invalid_and_extreme_timing_preserves_order", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *fast = PGRouteCostGraphEdge(graph, start, @"fast", target);
            PGTransition *slow = PGRouteCostGraphEdge(graph, start, @"slow", target);
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, fast, YES, 1000);
            PGRouteCostGraphSample(graph, slow, YES, 2000);
            NSDictionary *before = PGRouteCostGraphStatistics(fast);
            const double invalid[] = {NAN, INFINITY, -INFINITY, -1.0, 0.0};
            for(NSUInteger index = 0; index < sizeof(invalid) / sizeof(invalid[0]); index++)
            {
                // Confirmation counts may grow; invalid elapsed time must not
                // enter the estimator or be counted as an accepted cost sample.
                PGRouteCostGraphSample(graph, fast, YES, invalid[index]);
                NSDictionary *after = PGRouteCostGraphStatistics(fast);
                if(after[@"cost"] != nil)
                    PGRouteCostGraphRequire(isfinite([after[@"cost"] doubleValue]) &&
                        [after[@"cost"] doubleValue] > 0 && [before[@"cost"] isEqual:after[@"cost"]],
                        @"Invalid elapsed time cannot introduce NaN/Infinity or change the learned cost");
                if(after[@"samples"] != nil)
                    PGRouteCostGraphRequire([before[@"samples"] isEqual:after[@"samples"]],
                        @"Invalid timing must not be counted as an accepted timing sample");
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[fast]],
                    @"Invalid timing must preserve the known faster route");
            }
            NSDictionary *slowBefore = PGRouteCostGraphStatistics(slow);
            for(NSUInteger index = 0; index < sizeof(invalid) / sizeof(invalid[0]); index++)
            {
                PGRouteCostGraphSample(graph, slow, NO, invalid[index]);
                NSDictionary *after = PGRouteCostGraphStatistics(slow);
                // A failed arrival may change the reliability penalty, but its
                // invalid elapsed time is still not an accepted timing sample.
                if(after[@"cost"] != nil)
                    PGRouteCostGraphRequire(isfinite([after[@"cost"] doubleValue]) &&
                        [after[@"cost"] doubleValue] > 0,
                        @"Failure accounting with invalid timing must retain a finite positive sorting cost");
                if(after[@"samples"] != nil)
                    PGRouteCostGraphRequire([slowBefore[@"samples"] isEqual:after[@"samples"]],
                        @"Invalid failure timing cannot enter the elapsed-time sample count");
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start] isEqualToArray:@[fast]],
                    @"Invalid failure timing cannot promote the already slower route");
            }
            // Check floor and cap by competing routes, never exact formula values.
            for(NSNumber *tiny in @[@YES, @NO])
            {
                PGGraph *bounded = [PGGraph new];
                PGState *a = [bounded stateForKey:@"a" activity:nil created:NULL];
                PGState *b = [bounded stateForKey:@"b" activity:nil created:NULL];
                PGState *c = [bounded stateForKey:@"c" activity:nil created:NULL];
                PGTransition *one = PGRouteCostGraphEdge(bounded, a, @"direct", c);
                PGTransition *two1 = PGRouteCostGraphEdge(bounded, a, @"via", b);
                PGTransition *two2 = PGRouteCostGraphEdge(bounded, b, @"finish", c);
                PGRouteCostGraphFrontier(bounded, c);
                PGRouteCostGraphSample(bounded, one, YES, tiny.boolValue ? 1500 : DBL_MAX);
                PGRouteCostGraphSample(bounded, two1, YES, tiny.boolValue ? 1 : 40000);
                PGRouteCostGraphSample(bounded, two2, YES, tiny.boolValue ? 1 : 40000);
                PGRouteCostGraphRequire([[bounded routeToUnexploredStateFrom:a] isEqualToArray:@[one]],
                    @"A tiny two-step route pays a positive floor; a huge finite direct sample is capped");
                if([one respondsToSelector:@selector(routeCostMilliseconds)])
                    PGRouteCostGraphRequire(isfinite(one.routeCostMilliseconds) && one.routeCostMilliseconds > 0,
                        @"Extreme finite input must still leave a finite positive sorting cost");
            }
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_queries_preserve_visits_attempts_and_samples", ^{
            PGGraph *graph = [PGGraph new];
            PGState *start = [graph stateForKey:@"start" activity:nil created:NULL];
            PGState *via = [graph stateForKey:@"via" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGState *isolated = [graph stateForKey:@"isolated" activity:nil created:NULL];
            PGTransition *first = PGRouteCostGraphEdge(graph, start, @"first", via);
            PGTransition *second = PGRouteCostGraphEdge(graph, via, @"second", target);
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[first.actionID, @"deferred"]] forState:start];
            [graph noteAvailableActionIDs:[NSSet setWithObject:second.actionID] forState:via];
            PGRouteCostGraphFrontier(graph, target);
            PGRouteCostGraphSample(graph, first, YES, 1000);
            PGRouteCostGraphSample(graph, second, YES, 2000);
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            for(NSUInteger query = 0; query < 20; query++)
            {
                NSArray *here = [graph routeToUnexploredStateFrom:start];
                NSArray *there = [graph routeToUnexploredStateFrom:target];
                PGRouteCostGraphRequire(here != nil && here.count == 0 && there != nil && there.count == 0,
                    @"Local untried work is still an empty route regardless of learned remote costs");
                PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:start avoidingActionIDs:nil
                        availableFirstActionIDs:[NSSet setWithObject:first.actionID]] isEqualToArray:@[first, second]],
                    @"Filtering local deferred work must leave the known remote route available");
                PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:start
                        avoidingActionIDs:[NSSet setWithObject:second.actionID]
                        availableFirstActionIDs:[NSSet setWithObject:first.actionID]] == nil &&
                    [graph routeToUnexploredStateFrom:isolated] == nil,
                    @"Excluded and disconnected routes stay nil rather than fabricating navigation");
            }
            PGRouteCostGraphRequire([before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)] &&
                graph.observationCount == 4 && start.visits == 1 && via.visits == 1 &&
                target.visits == 1 && isolated.visits == 1,
                @"Successful, empty and failed queries cannot record visits, attempts, samples or arrivals");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_state_budget_keeps_boundary_and_storage", ^{
            PGGraph *graph = [PGGraph new];
            PGState *root = [graph stateForKey:@"chain-0" activity:nil created:NULL];
            PGState *previous = root;
            NSMutableArray<PGTransition *> *chain = [NSMutableArray array];
            for(NSUInteger index = 1; index < 1024; index++)
            {
                NSString *key = [NSString stringWithFormat:@"chain-%lu", (unsigned long)index];
                PGState *next = [graph stateForKey:key activity:nil created:NULL];
                PGTransition *edge = PGRouteCostGraphEdge(graph, previous, key, next);
                PGRouteCostGraphSample(graph, edge, YES, 1000);
                [chain addObject:edge];
                previous = next;
            }
            PGRouteCostGraphFrontier(graph, previous);
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:chain] &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"The 1024th state and its full 1023-step predecessor chain must remain inspectable at the limit");
            PGState *beyond = [graph stateForKey:@"chain-1024" activity:nil created:NULL];
            PGTransition *last = PGRouteCostGraphEdge(graph, previous, @"beyond-budget", beyond);
            [graph noteAvailableActionIDs:[NSSet setWithObject:last.actionID] forState:previous];
            PGRouteCostGraphSample(graph, last, YES, 1000);
            PGRouteCostGraphFrontier(graph, beyond);
            before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:root] == nil &&
                graph.states.count == 1025 && graph.transitions.count == 1024 &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"Cost-aware search cannot exceed 1024 states or evict stored evidence to fit its search budget");
        }),
        PGRouteCostGraphScenario(@"route_cost_graph_edge_budget_drains_queued_frontiers", ^{
            PGGraph *graph = [PGGraph new];
            PGState *root = [graph stateForKey:@"root" activity:nil created:NULL];
            PGState *queued = [graph stateForKey:@"queued" activity:nil created:NULL];
            PGState *boundary = [graph stateForKey:@"boundary" activity:nil created:NULL];
            PGState *beyond = [graph stateForKey:@"beyond" activity:nil created:NULL];
            PGTransition *first = PGRouteCostGraphEdge(graph, root, @"queued", queued);
            PGRouteCostGraphSample(graph, first, YES, 20000);
            // Rejected self-loops consume edge-work budget, not state slots.
            for(NSUInteger index = 0; index < 8190; index++)
            {
                NSString *action = [NSString stringWithFormat:@"loop-%lu", (unsigned long)index];
                PGRouteCostGraphEdge(graph, root, action, root);
            }
            PGTransition *last = PGRouteCostGraphEdge(graph, root, @"8192nd", boundary);
            PGTransition *outside = PGRouteCostGraphEdge(graph, root, @"8193rd", beyond);
            PGRouteCostGraphSample(graph, last, YES, 1000);
            PGRouteCostGraphSample(graph, outside, YES, 1000);
            PGRouteCostGraphFrontier(graph, queued);
            PGRouteCostGraphFrontier(graph, boundary);
            PGRouteCostGraphFrontier(graph, beyond);
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:@[last]],
                @"After 8192 edge scans, queued frontiers must still be compared by cost, including the boundary edge");
            [graph noteAvailableActionIDs:[NSSet set] forState:boundary];
            PGRouteCostGraphRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:@[first]],
                @"A queued expensive frontier remains usable when the cheap boundary frontier disappears");
            [graph noteAvailableActionIDs:[NSSet set] forState:queued];
            NSDictionary *before = PGRouteCostGraphSnapshot(graph);
            PGRouteCostGraphRequire([graph routeToUnexploredStateFrom:root] == nil &&
                graph.states.count == 4 && graph.transitions.count == 8193 &&
                [before isEqualToDictionary:PGRouteCostGraphSnapshot(graph)],
                @"Rejected edges count toward the limit; a cheap 8193rd edge cannot bypass it or cause storage pruning");
        })
    ];
}

#endif
