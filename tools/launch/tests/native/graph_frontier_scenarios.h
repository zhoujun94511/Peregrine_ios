#ifndef PEREGRINE_GRAPH_FRONTIER_SCENARIOS_H
#define PEREGRINE_GRAPH_FRONTIER_SCENARIOS_H

#import <Foundation/Foundation.h>
#import "PGGraph.h"

// Include in the host and append PGGraphFrontierScenarios() to its results.
// All checks call production PGGraph directly; no device, main, or graph double.
static void PGGraphFrontierRequire(BOOL passed, NSString *reason)
{
    if(!passed)
    {
        @throw [NSException exceptionWithName:@"PGGraphFrontierScenario" reason:reason userInfo:nil];
    }
}

static NSDictionary *PGGraphFrontierScenario(NSString *name, void (^scenario)(void))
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

static NSArray *PGGraphFrontierScenarios(void)
{
    return @[
        PGGraphFrontierScenario(@"graph_frontier_shared_key_verbatim", ^{
            PGGraph *graph = [PGGraph new];
            NSMutableString *key = [NSMutableString stringWithString:@"shared/page:opaque-key"];
            BOOL created = NO;
            PGState *first = [graph stateForKey:key activity:@"First" created:&created];
            PGGraphFrontierRequire(created && [first.key isEqualToString:key] && first.visits == 1,
                @"A supplied page key must be stored verbatim, without node hashing");
            [key appendString:@"-changed-by-caller"];
            PGGraphFrontierRequire([first.key isEqualToString:@"shared/page:opaque-key"],
                @"The stored identity must not alias a mutable caller string");
            created = YES;
            PGState *again = [graph stateForKey:@"shared/page:opaque-key" activity:@"Later" created:&created];
            PGGraphFrontierRequire(!created && again == first && first.visits == 2 &&
                graph.observationCount == 2 && graph.states.count == 1 && [first.activity isEqualToString:@"First"],
                @"An existing key keeps its state and first activity, while counting each observation");
        }),
        PGGraphFrontierScenario(@"graph_frontier_exhausted_c_returns_to_a", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *c = [graph stateForKey:@"C" activity:nil created:NULL];
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[@"a-to-b", @"a-untried"]] forState:a];
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[@"b-to-c", @"b-to-a"]] forState:b];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"c-to-b"] forState:c];
            [graph noteAttemptedActionID:@"a-to-b" inState:a];
            [graph noteAttemptedActionID:@"b-to-c" inState:b];
            [graph noteAttemptedActionID:@"b-to-a" inState:b];
            [graph noteAttemptedActionID:@"c-to-b" inState:c];
            [graph addTransitionFrom:a actionID:@"a-to-b" to:b];
            [graph addTransitionFrom:b actionID:@"b-to-c" to:c];
            PGTransition *ba = [graph addTransitionFrom:b actionID:@"b-to-a" to:a];
            PGTransition *cb = [graph addTransitionFrom:c actionID:@"c-to-b" to:b];
            NSArray<PGTransition *> *route = [graph routeToUnexploredStateFrom:c];
            PGGraphFrontierRequire(route != nil && [route isEqualToArray:@[cb, ba]],
                @"Exhausted C must reach A's untried action through confirmed C-to-B-to-A edges");
            PGGraphFrontierRequire([graph unexploredActionIDsForState:c].count == 0 &&
                [[graph unexploredActionIDsForState:a] isEqualToSet:[NSSet setWithObject:@"a-untried"]],
                @"A route query must preserve the untried target action");
            NSArray *local = [graph routeToUnexploredStateFrom:a];
            PGGraphFrontierRequire(local != nil && local.count == 0,
                @"A frontier on the current page is an empty route, distinct from nil");
            PGGraphFrontierRequire(graph.observationCount == 3 && graph.transitions.count == 4 &&
                graph.states.count == 3 && a.visits == 1 && b.visits == 1 && c.visits == 1,
                @"Availability, attempts and route queries cannot fabricate observations, states or edges");
        }),
        PGGraphFrontierScenario(@"graph_frontier_unreachable_is_nil", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *c = [graph stateForKey:@"C" activity:nil created:NULL];
            PGState *isolated = [graph stateForKey:@"isolated" activity:nil created:NULL];
            [graph addTransitionFrom:a actionID:@"ab" to:b];
            [graph addTransitionFrom:b actionID:@"bc" to:c];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:isolated];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil &&
                [graph routeToUnexploredStateFrom:c] == nil,
                @"A disconnected frontier must not produce a route or a synthetic back edge");
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh-at-a"] forState:a];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:c] == nil,
                @"Recorded A-to-B-to-C edges do not imply a C-to-A route");
        }),
        PGGraphFrontierScenario(@"graph_frontier_visits_are_not_attempts", ^{
            PGGraph *graph = [PGGraph new];
            PGState *state = [graph stateForKey:@"same-page" activity:nil created:NULL];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"open"] forState:state];
            for(NSUInteger visit = 0; visit < 100; visit++)
            {
                [graph stateForKey:state.key activity:nil created:NULL];
            }
            // Even legacy edge insertion is independent of explicit attempt accounting.
            [graph addTransitionFrom:state actionID:@"open" to:state];
            PGGraphFrontierRequire(state.visits == 101 && graph.observationCount == 101 &&
                [[graph unexploredActionIDsForState:state] containsObject:@"open"],
                @"Repeated observations and recorded edges cannot consume an available action");
            [graph noteAttemptedActionID:@"open" inState:state];
            [graph noteAttemptedActionID:@"open" inState:state];
            PGGraphFrontierRequire([graph unexploredActionIDsForState:state].count == 0 &&
                [graph routeToUnexploredStateFrom:state] == nil && graph.observationCount == 101,
                @"Only explicit injection accounting consumes the action, and repeated accounting is idempotent");
        }),
        PGGraphFrontierScenario(@"graph_frontier_duplicate_edges_and_cycles_are_finite", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *c = [graph stateForKey:@"C" activity:nil created:NULL];
            PGTransition *loop = [graph addTransitionFrom:a actionID:@"aa" to:a];
            PGTransition *ab = [graph addTransitionFrom:a actionID:@"ab" to:b];
            [graph addTransitionFrom:b actionID:@"ba" to:a];
            [graph addTransitionFrom:b actionID:@"bc" to:c];
            [graph addTransitionFrom:c actionID:@"cb" to:b];
            for(NSUInteger repeat = 0; repeat < 100; repeat++)
            {
                PGGraphFrontierRequire([graph addTransitionFrom:a actionID:@"aa" to:a] == loop &&
                    [graph addTransitionFrom:a actionID:@"ab" to:b] == ab,
                    @"Duplicate edge insertion must return the original transition");
                PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil,
                    @"Self loops and directed cycles with no frontier must terminate with nil");
            }
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:b];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[ab]] &&
                graph.states.count == 3 && graph.transitions.count == 5 && graph.observationCount == 3,
                @"Cycles cannot obscure the reachable frontier or expand the stored graph during search");
        }),
        PGGraphFrontierScenario(@"graph_frontier_cancelled_plan_does_not_consume", ^{
            PGGraph *graph = [PGGraph new];
            PGState *state = [graph stateForKey:@"page" activity:nil created:NULL];
            NSSet *available = [NSSet setWithObject:@"prepared-but-cancelled"];
            [graph noteAvailableActionIDs:available forState:state];
            // The caller cancelled before injection: deliberately no noteAttemptedActionID:.
            for(NSUInteger cancellation = 0; cancellation < 20; cancellation++)
            {
                NSArray *plan = [graph routeToUnexploredStateFrom:state];
                PGGraphFrontierRequire(plan != nil && plan.count == 0,
                    @"Querying a plan cannot count it as an attempt");
                [graph noteAvailableActionIDs:available forState:state];
            }
            PGGraphFrontierRequire([[graph unexploredActionIDsForState:state] isEqualToSet:available] &&
                graph.transitions.count == 0 && graph.observationCount == 1 && state.visits == 1,
                @"Cancellation without an injection note must leave the action and graph untouched");
        }),
        PGGraphFrontierScenario(@"graph_frontier_same_page_new_business_value", ^{
            PGGraph *graph = [PGGraph new];
            PGState *state = [graph stateForKey:@"shared-list-page" activity:nil created:NULL];
            NSString *oldID = @"open-row|value=first";
            NSString *newID = @"open-row|value=second";
            [graph noteAvailableActionIDs:[NSSet setWithObject:oldID] forState:state];
            [graph noteAttemptedActionID:oldID inState:state];
            PGGraphFrontierRequire([graph unexploredActionIDsForState:state].count == 0,
                @"The first business value was actually attempted");
            BOOL created = YES;
            PGState *refreshed = [graph stateForKey:state.key activity:nil created:&created];
            [graph noteAvailableActionIDs:[NSSet setWithObject:newID] forState:refreshed];
            PGGraphFrontierRequire(!created && refreshed == state && graph.states.count == 1 &&
                [[graph unexploredActionIDsForState:state] isEqualToSet:[NSSet setWithObject:newID]],
                @"A new caller-supplied action ID on the same page must become unexplored");
            [graph noteAttemptedActionID:newID inState:state];
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[oldID, newID]] forState:state];
            PGGraphFrontierRequire([graph unexploredActionIDsForState:state].count == 0,
                @"Availability refresh must preserve attempts for both exact business-value identities");
        }),
        PGGraphFrontierScenario(@"graph_frontier_latest_availability_is_a_snapshot", ^{
            PGGraph *graph = [PGGraph new];
            PGState *state = [graph stateForKey:@"page" activity:nil created:NULL];
            NSMutableSet *input = [NSMutableSet setWithArray:@[@"old", @""]];
            [graph noteAvailableActionIDs:input forState:state];
            NSSet *snapshot = [graph unexploredActionIDsForState:state];
            [input removeAllObjects];
            [input addObject:@"new"];
            PGGraphFrontierRequire([snapshot isEqualToSet:[NSSet setWithObject:@"old"]] &&
                [[graph unexploredActionIDsForState:state] isEqualToSet:snapshot],
                @"Availability must copy the supplied set and exclude empty action IDs");
            [graph noteAvailableActionIDs:input forState:state];
            PGGraphFrontierRequire([[graph unexploredActionIDsForState:state] isEqualToSet:input] &&
                [snapshot isEqualToSet:[NSSet setWithObject:@"old"]],
                @"Latest availability replaces stale IDs, while returned snapshots remain stable");
            [graph noteAvailableActionIDs:[NSSet set] forState:state];
            PGGraphFrontierRequire([graph unexploredActionIDsForState:state].count == 0 &&
                [graph routeToUnexploredStateFrom:state] == nil,
                @"An empty latest set must remove a stale frontier rather than union it forever");
        }),
        PGGraphFrontierScenario(@"graph_frontier_unknown_endpoints_are_not_traversed", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *unknown = [PGState new];
            unknown.key = @"not-registered";
            unknown.activity = @"";
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:b];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"unknown-action"] forState:unknown];
            [graph noteAttemptedActionID:@"unknown-action" inState:unknown];
            [graph addTransitionFrom:a actionID:@"to-unknown" to:unknown];
            [graph addTransitionFrom:unknown actionID:@"from-unknown" to:b];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil &&
                [graph routeToUnexploredStateFrom:unknown] == nil &&
                [graph unexploredActionIDsForState:unknown].count == 0 && graph.states.count == 2,
                @"Queries and metadata notes cannot register an unknown state or route through it");
            PGState *later = [graph stateForKey:unknown.key activity:nil created:NULL];
            PGGraphFrontierRequire([graph unexploredActionIDsForState:later].count == 0,
                @"Ignored unknown-state availability must not leak into a later registered state");
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"unknown-action"] forState:later];
            PGGraphFrontierRequire([[graph unexploredActionIDsForState:later] containsObject:@"unknown-action"],
                @"Ignored unknown-state attempts must not consume a later registered action");
        }),
        PGGraphFrontierScenario(@"graph_frontier_bfs_uses_shortest_confirmed_route", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *c = [graph stateForKey:@"C" activity:nil created:NULL];
            [graph addTransitionFrom:a actionID:@"ab" to:b];
            [graph addTransitionFrom:b actionID:@"bc" to:c];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:c];
            NSArray *longer = [graph routeToUnexploredStateFrom:a];
            PGGraphFrontierRequire(longer != nil && longer.count == 2,
                @"The recorded two-edge route must initially reach C");
            PGTransition *direct = [graph addTransitionFrom:a actionID:@"ac" to:c];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[direct]],
                @"BFS must prefer a later recorded one-edge route over the earlier two-edge path");
            // A stored empty-action edge cannot be replayed as navigation.
            PGGraph *emptyEdgeGraph = [PGGraph new];
            PGState *start = [emptyEdgeGraph stateForKey:@"start" activity:nil created:NULL];
            PGState *target = [emptyEdgeGraph stateForKey:@"target" activity:nil created:NULL];
            [emptyEdgeGraph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:target];
            [emptyEdgeGraph addTransitionFrom:start actionID:@"" to:target];
            PGGraphFrontierRequire(emptyEdgeGraph.transitions.count == 1 &&
                [emptyEdgeGraph routeToUnexploredStateFrom:start] == nil,
                @"Legacy empty-action storage stays compatible but cannot authorize a navigation step");
        }),
        PGGraphFrontierScenario(@"graph_frontier_failed_edge_has_alternate_path", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *c = [graph stateForKey:@"C" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *ab = [graph addTransitionFrom:a actionID:@"ab" to:b];
            PGTransition *failed = [graph addTransitionFrom:b actionID:@"failed-b-target" to:target];
            PGTransition *ac = [graph addTransitionFrom:a actionID:@"ac" to:c];
            PGTransition *alternate = [graph addTransitionFrom:c actionID:@"c-target" to:target];
            [graph noteAvailableActionIDs:[NSSet setWithArray:@[@"ab", @"ac"]] forState:a];
            [graph noteAttemptedActionID:@"ab" inState:a];
            [graph noteAttemptedActionID:@"ac" inState:a];
            [graph noteAvailableActionIDs:[NSSet setWithObject:failed.actionID] forState:b];
            [graph noteAttemptedActionID:failed.actionID inState:b];
            [graph noteAvailableActionIDs:[NSSet setWithObject:alternate.actionID] forState:c];
            [graph noteAttemptedActionID:alternate.actionID inState:c];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:target];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[ab, failed]],
                @"Equal length paths must initially use the first recorded route in FIFO order");
            NSSet *avoiding = [NSSet setWithObject:failed.actionID];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a avoidingActionIDs:avoiding]
                    isEqualToArray:@[ac, alternate]],
                @"A failed edge beyond the first hop must permit another confirmed path to the same target");
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a avoidingActionIDs:[NSSet setWithObject:@"ab"]]
                    isEqualToArray:@[ac, alternate]],
                @"Avoidance must also exclude a failed first hop");
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a
                    avoidingActionIDs:[NSSet setWithArray:@[failed.actionID, alternate.actionID]]] == nil,
                @"When every route to a frontier contains an avoided edge there is no route");
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[ab, failed]] &&
                [[graph unexploredActionIDsForState:target] containsObject:@"fresh"] &&
                graph.transitions.count == 4 && graph.observationCount == 4,
                @"Query-local avoidance cannot delete confirmed edges, consume actions or add observations");
        }),
        PGGraphFrontierScenario(@"graph_frontier_disabled_or_missing_route_edge", ^{
            PGGraph *graph = [PGGraph new];
            PGState *a = [graph stateForKey:@"A" activity:nil created:NULL];
            PGState *b = [graph stateForKey:@"B" activity:nil created:NULL];
            PGState *target = [graph stateForKey:@"target" activity:nil created:NULL];
            PGTransition *ab = [graph addTransitionFrom:a actionID:@"ab" to:b];
            PGTransition *bt = [graph addTransitionFrom:b actionID:@"b-target" to:target];
            [graph noteAvailableActionIDs:[NSSet setWithObject:ab.actionID] forState:a];
            [graph noteAttemptedActionID:ab.actionID inState:a];
            [graph noteAvailableActionIDs:[NSSet setWithObject:bt.actionID] forState:b];
            [graph noteAttemptedActionID:bt.actionID inState:b];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:target];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[ab, bt]],
                @"The confirmed route must initially be available at every source");
            // A disabled control is absent from the caller's eligible set.
            [graph noteAvailableActionIDs:[NSSet set] forState:b];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil,
                @"A disabled intermediate exit must not be replayed from a stored edge");
            // The source still has another control, but the recorded route control disappeared.
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"other-control"] forState:b];
            [graph noteAttemptedActionID:@"other-control" inState:b];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil,
                @"A missing intermediate route action must not survive latest-availability replacement");
            [graph noteAvailableActionIDs:[NSSet setWithObject:bt.actionID] forState:b];
            [graph noteAvailableActionIDs:[NSSet set] forState:a];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:a] == nil,
                @"Latest empty availability must also disable the first route edge");
            [graph noteAvailableActionIDs:[NSSet setWithObject:ab.actionID] forState:a];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:a] isEqualToArray:@[ab, bt]] &&
                graph.transitions.count == 2 && graph.observationCount == 3,
                @"Reenabled controls can reuse confirmed edges without erasing historical attempts");
        }),
        PGGraphFrontierScenario(@"graph_frontier_fifo_state_budget", ^{
            PGGraph *graph = [PGGraph new];
            PGState *root = [graph stateForKey:@"root" activity:nil created:NULL];
            NSMutableArray<PGState *> *children = [NSMutableArray array];
            NSMutableArray<PGTransition *> *exits = [NSMutableArray array];
            for(NSUInteger index = 0; index < 1024; index++)
            {
                NSString *key = [NSString stringWithFormat:@"child-%lu", (unsigned long)index];
                PGState *child = [graph stateForKey:key activity:nil created:NULL];
                [children addObject:child];
                [exits addObject:[graph addTransitionFrom:root actionID:key to:child]];
            }
            PGState *deep = [graph stateForKey:@"deep" activity:nil created:NULL];
            [graph addTransitionFrom:children[0] actionID:@"deeper-exit" to:deep];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:deep];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:children[1022]];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:children[1023]];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:@[exits[1022]]],
                @"A full queue must still check its 1024th state, ahead of deeper or later unqueued frontiers");
            [graph noteAvailableActionIDs:[NSSet set] forState:children[1022]];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:root] == nil,
                @"The start consumes one of 1024 slots; neither the 1025th state nor deeper nodes may enter");
            NSSet *avoiding = [NSSet setWithObject:exits[0].actionID];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:root avoidingActionIDs:avoiding]
                    isEqualToArray:@[exits[1023]]] && graph.states.count == 1026 &&
                graph.transitions.count == 1025 && graph.observationCount == 1026,
                @"Rejected edges consume no state slot; FIFO budgets reset for each query without pruning storage");
        }),
        PGGraphFrontierScenario(@"graph_frontier_chain_budget_boundary", ^{
            PGGraph *graph = [PGGraph new];
            PGState *root = [graph stateForKey:@"chain-0" activity:nil created:NULL];
            PGState *previous = root;
            NSMutableArray<PGTransition *> *chain = [NSMutableArray array];
            for(NSUInteger index = 1; index < 1024; index++)
            {
                NSString *key = [NSString stringWithFormat:@"chain-%lu", (unsigned long)index];
                PGState *next = [graph stateForKey:key activity:nil created:NULL];
                [chain addObject:[graph addTransitionFrom:previous actionID:key to:next]];
                previous = next;
            }
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:previous];
            NSArray *route = [graph routeToUnexploredStateFrom:root];
            PGGraphFrontierRequire(route != nil && [route isEqualToArray:chain] && route.count == 1023,
                @"The full 1023-edge route within 1024 states must reconstruct without an off-by-one loss");
            PGState *beyond = [graph stateForKey:@"chain-1024" activity:nil created:NULL];
            [graph addTransitionFrom:previous actionID:@"beyond-budget" to:beyond];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"beyond-budget"] forState:previous];
            [graph noteAttemptedActionID:@"beyond-budget" inState:previous];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:beyond];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:root] == nil &&
                graph.states.count == 1025 && graph.transitions.count == 1024,
                @"Search budget exhaustion must return nil without evicting or exploring the 1025th state");
        }),
        PGGraphFrontierScenario(@"graph_frontier_edge_budget_drains_fifo", ^{
            PGGraph *graph = [PGGraph new];
            PGState *root = [graph stateForKey:@"root" activity:nil created:NULL];
            PGState *queued = [graph stateForKey:@"queued" activity:nil created:NULL];
            PGState *last = [graph stateForKey:@"last" activity:nil created:NULL];
            PGTransition *first = [graph addTransitionFrom:root actionID:@"queued" to:queued];
            // Rejected self loops count toward the edge-work budget, not the state queue.
            for(NSUInteger index = 0; index < 8190; index++)
            {
                NSString *action = [NSString stringWithFormat:@"loop-%lu", (unsigned long)index];
                [graph addTransitionFrom:root actionID:action to:root];
            }
            PGTransition *boundary = [graph addTransitionFrom:root actionID:@"last" to:last];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:queued];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:last];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:@[first]],
                @"Exhausting 8192 edge scans must still check the earlier queued frontier in FIFO order");
            [graph noteAvailableActionIDs:[NSSet set] forState:queued];
            PGGraphFrontierRequire([[graph routeToUnexploredStateFrom:root] isEqualToArray:@[boundary]],
                @"An edge examined exactly at the 8192nd slot must still be usable");
            [graph noteAvailableActionIDs:[NSSet set] forState:last];
            PGState *beyond = [graph stateForKey:@"beyond" activity:nil created:NULL];
            [graph addTransitionFrom:root actionID:@"8193rd-edge" to:beyond];
            [graph noteAvailableActionIDs:[NSSet setWithObject:@"fresh"] forState:beyond];
            PGGraphFrontierRequire([graph routeToUnexploredStateFrom:root] == nil &&
                graph.transitions.count == 8193 && graph.states.count == 4 && graph.observationCount == 4,
                @"Rejected edges must count toward the work limit; search cannot traverse edge 8193 or prune storage");
        }),
        PGGraphFrontierScenario(@"graph_frontier_legacy_graph_contract", ^{
            PGGraph *graph = [PGGraph new];
            PGElementNode *node = [PGElementNode new];
            node.type = @"Button";
            node.identifier = @"control";
            node.path = @"Button_0";
            node.label = @"Open";
            node.value = @"";
            node.children = @[];
            BOOL created = NO;
            PGState *a = [graph stateForNodes:@[node] activity:nil created:&created];
            PGGraphFrontierRequire(created && [a.activity isEqualToString:@""],
                @"Legacy nil activity must still resolve to empty activity metadata");
            created = YES;
            PGState *again = [graph stateForNodes:@[node] activity:nil created:&created];
            PGGraphFrontierRequire(!created && again == a && a.visits == 2 && graph.observationCount == 2,
                @"Legacy node resolution must still deduplicate and count observations");
            PGState *shared = [graph stateForKey:a.key activity:nil created:NULL];
            PGGraphFrontierRequire(shared == a && a.visits == 3 && graph.observationCount == 3,
                @"The explicit-key API must reuse the same legacy registry");
            PGState *b = [graph stateForNodes:@[node] activity:@"OtherActivity" created:&created];
            PGGraphFrontierRequire(created && b != a && graph.states.count == 2 && graph.observationCount == 4,
                @"Different legacy activities must still produce distinct states");
            PGTransition *ab = [graph addTransitionFrom:a actionID:@"open" to:b];
            PGTransition *loop = [graph addTransitionFrom:a actionID:@"stay" to:a];
            [graph addTransitionFrom:a actionID:@"" to:a];
            PGGraphFrontierRequire([graph addTransitionFrom:a actionID:@"open" to:b] == ab &&
                [graph transitionFrom:a actionID:@"open" to:b] == ab &&
                [graph transitionFrom:a actionID:@"stay" to:a] == loop &&
                [graph transitionFrom:b actionID:@"open" to:a] == nil && graph.transitions.count == 3,
                @"Legacy lookup, edge deduplication, self loops and direction must remain unchanged");
            PGGraphFrontierRequire([[graph actionIDsTouchingStateKeys:[NSSet setWithObject:a.key]]
                    isEqualToSet:[NSSet setWithObject:@"stay"]] &&
                [[graph actionIDsTouchingStateKeys:[NSSet setWithArray:@[a.key, b.key]]]
                    isEqualToSet:[NSSet setWithArray:@[@"open", @"stay"]]],
                @"Legacy internal-edge action lookup must still require both keys and ignore empty IDs");
            PGGraphFrontierRequire([graph unexploredActionIDsForState:a].count == 0 &&
                [graph routeToUnexploredStateFrom:a] == nil && graph.observationCount == 4,
                @"Existing graph users that never supply availability must not acquire invented frontiers");
        })
    ];
}

#endif
