#ifndef PEREGRINE_COMMON_STATE_SCENARIOS_H
#define PEREGRINE_COMMON_STATE_SCENARIOS_H

#import "PGExplorationState.h"

// Current-production API only. The parent host owns baseline compatibility and
// registration. No alternate identity implementation, device or execution grant.
static void PGCommonStateRequire(BOOL condition, NSString *reason)
{
    if(!condition) @throw [NSException exceptionWithName:@"CommonStateScenario" reason:reason userInfo:nil];
}

static PGElementNode *PGCommonStateNode(NSString *type, NSString *identifier, NSString *label, NSInteger x, NSInteger y)
{
    PGElementNode *node = [PGElementNode new];
    node.type = type; node.identifier = identifier; node.label = label; node.value = @"";
    node.controller = @""; node.path = @"transient/path"; node.children = @[];
    node.rect = (PGElementRect){x, y, 20, 20}; node.visible = YES;
    node.clickable = node.interactive = ![type isEqual:@"StaticText"] && ![type isEqual:@"Cell"];
    return node;
}

static NSArray<PGElementNode *> *PGCommonStateRow(NSString *cellID, NSString *title, BOOL nested, NSInteger y)
{
    PGElementNode *cell = PGCommonStateNode(@"Cell", cellID, @"", 0, y);
    cell.rect = (PGElementRect){0, y, 300, 60};
    PGElementNode *text = PGCommonStateNode(@"StaticText", @"title", title, 10, y + 10);
    PGElementNode *button = PGCommonStateNode(@"Button", @"accessory", @"Open", 240, y + 10);
    if(nested) { cell.children = @[text, button]; return @[cell]; }
    return @[cell, text, button];
}

static PGElementNode *PGCommonStateButton(NSArray *nodes)
{
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes]) if([node.type isEqual:@"Button"]) return node;
    return nil;
}

static NSUInteger PGCommonStateRectReads;
@interface PGCommonStateCountingNode : PGElementNode
@end
@implementation PGCommonStateCountingNode
- (PGElementRect)rect { PGCommonStateRectReads++; return [super rect]; }
@end

static NSArray<NSDictionary *> *PGCommonStateScenarios(void)
{
    NSMutableArray *results = [NSMutableArray new];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *e) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": e.reason ?: e.name}]; }
    };

    scenario(@"common_state_nil_activity_is_admitted_without_inference", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *a = PGCommonStateNode(@"Button", @"", @"", 100, 100);
        PGExplorationState *first = [memory observeNodes:@[a] activity:nil];
        PGElementNode *b = PGCommonStateNode(@"Button", @"", @"", 103, 103);
        PGExplorationState *next = [memory observeNodes:@[b] activity:nil];
        PGCommonStateRequire(first && next && [first.activity isEqual:@""] && [first.pageKey isEqual:next.pageKey],
            @"A public snapshot with nil activity must keep an anonymous anchored family");
        PGCommonStateRequire([first actionKeyForNode:a] && [[first actionKeyForNode:a] isEqual:[next actionKeyForNode:b]],
            @"Missing activity must not discard stable action identity");
        PGCommonStateRequire([next actionKeyForNode:a] == nil, @"A previous observation's object is not a current locator");
    });

    scenario(@"common_state_adjacent_anonymous_controls_stay_distinct_across_jitter", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *a = PGCommonStateNode(@"Button", @"", @"", 31, 100);
        PGElementNode *b = PGCommonStateNode(@"Button", @"", @"", 55, 100);
        PGExplorationState *first = [memory observeNodes:@[a, b] activity:@"P"];
        PGElementNode *aa = PGCommonStateNode(@"Button", @"", @"", 34, 103);
        PGElementNode *bb = PGCommonStateNode(@"Button", @"", @"", 58, 103);
        aa.rect = (PGElementRect){34, 103, 23, 23}; bb.rect = (PGElementRect){58, 103, 23, 23};
        aa.path = @"new/9"; bb.path = @"new/0";
        PGExplorationState *next = [memory observeNodes:@[bb, aa] activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:next.pageKey] && [first actionKeyForNode:a] && [first actionKeyForNode:b] &&
            ![[first actionKeyForNode:a] isEqual:[first actionKeyForNode:b]], @"Adjacent anonymous controls need separate action identities");
        PGCommonStateRequire([[first actionKeyForNode:a] isEqual:[next actionKeyForNode:aa]] &&
            [[first actionKeyForNode:b] isEqual:[next actionKeyForNode:bb]], @"3pt rectangle changes and ordering/path churn cannot renew attempts");
    });

    scenario(@"common_state_geometry_anchors_do_not_chain_or_alias_mutated_nodes", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *a = PGCommonStateNode(@"Button", @"", @"", 100, 100);
        PGExplorationState *first = [memory observeNodes:@[a] activity:@"P"];
        NSString *key = [first actionKeyForNode:a];
        a.rect = (PGElementRect){103, 100, 20, 20};
        PGExplorationState *near = [memory observeNodes:@[a] activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:near.pageKey] && [key isEqual:[near actionKeyForNode:a]], @"Exactly 3pt is inside the immutable anchor");
        a.rect = (PGElementRect){104, 100, 20, 20};
        PGExplorationState *drift = [memory observeNodes:@[a] activity:@"P"];
        PGCommonStateRequire(![first.pageKey isEqual:drift.pageKey] && ![key isEqual:[drift actionKeyForNode:a]],
            @"4pt from the original cannot inherit identity via the preceding 3pt observation");
        a.rect = (PGElementRect){100, 100, 20, 20};
        PGExplorationState *back = [memory observeNodes:@[a] activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:back.pageKey] && [key isEqual:[back actionKeyForNode:a]] && [key isEqual:[first actionKeyForNode:a]],
            @"Returning to the exact first anchor restores its identity without rewriting old states");
    });

    scenario(@"common_state_all_rectangle_components_use_the_same_three_point_bound", ^{
        for(NSUInteger component = 0; component < 4; component++) for(NSNumber *direction in @[@(-1), @1])
        {
            PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
            PGElementNode *node = PGCommonStateNode(@"Button", @"", @"", 100, 100);
            PGExplorationState *first = [memory observeNodes:@[node] activity:nil];
            NSInteger rect[] = {100, 100, 20, 20};
            rect[component] += 3 * direction.integerValue;
            node.rect = (PGElementRect){rect[0], rect[1], rect[2], rect[3]};
            PGExplorationState *near = [memory observeNodes:@[node] activity:nil];
            PGCommonStateRequire([first.pageKey isEqual:near.pageKey] && [[first actionKeyForNode:node] isEqual:[near actionKeyForNode:node]],
                @"Both signs of exactly 3pt in x/y/width/height must retain the original anchor");
            rect[component] += direction.integerValue;
            node.rect = (PGElementRect){rect[0], rect[1], rect[2], rect[3]};
            PGCommonStateRequire(![first.pageKey isEqual:[memory observeNodes:@[node] activity:nil].pageKey], @"No rectangle component may migrate through its preceding frame");
        }
    });

    scenario(@"common_state_multiple_compatible_families_remain_unknown", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *node = PGCommonStateNode(@"Button", @"", @"", 100, 100);
        PGExplorationState *first = [memory observeNodes:@[node] activity:nil];
        node.rect = (PGElementRect){106, 100, 20, 20};
        PGExplorationState *second = [memory observeNodes:@[node] activity:nil];
        PGCommonStateRequire(first && second && ![first.pageKey isEqual:second.pageKey], @"Separated anchors must remain distinct families");
        node.rect = (PGElementRect){103, 100, 20, 20};
        PGCommonStateRequire([memory observeNodes:@[node] activity:nil] == nil, @"An ambiguous family match cannot fabricate a third fresh action budget");
        node.rect = (PGElementRect){100, 100, 20, 20};
        PGCommonStateRequire([first.pageKey isEqual:[memory observeNodes:@[node] activity:nil].pageKey], @"A later exact anchor still resolves without rewriting history");
    });

    scenario(@"common_state_ambiguous_anonymous_and_duplicate_id_controls_have_no_action", ^{
        for(NSString *identifier in @[@"", @"duplicate"])
        {
            PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
            PGElementNode *a = PGCommonStateNode(@"Button", identifier, @"", 100, 100);
            PGElementNode *b = PGCommonStateNode(@"Button", identifier, @"", 102, 100);
            PGExplorationState *state = [memory observeNodes:@[a, b] activity:@"P"];
            PGCommonStateRequire(state && [state actionKeyForNode:a] == nil && [state actionKeyForNode:b] == nil,
                @"Two candidates within tolerance must not share or guess target identities");
            b.rect = a.rect;
            state = [memory observeNodes:@[b, a] activity:@"P"];
            PGCommonStateRequire([state actionKeyForNode:a] == nil && [state actionKeyForNode:b] == nil, @"Exact overlapping copies remain unknown");
        }
    });

    scenario(@"common_state_many_to_one_jitter_does_not_transfer_attempts", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *a = PGCommonStateNode(@"Button", @"", @"", 100, 100);
        PGElementNode *b = PGCommonStateNode(@"Button", @"", @"", 106, 100);
        PGExplorationState *first = [memory observeNodes:@[a, b] activity:@"P"];
        PGCommonStateRequire([first actionKeyForNode:a] && [first actionKeyForNode:b], @"Original separated anchors must be distinguishable");
        a.rect = b.rect = (PGElementRect){103, 100, 20, 20};
        PGExplorationState *ambiguous = [memory observeNodes:@[a, b] activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:ambiguous.pageKey] && ![ambiguous actionKeyForNode:a] && ![ambiguous actionKeyForNode:b],
            @"A family match is not proof of one-to-one target correspondence");
        a.rect = (PGElementRect){100, 100, 20, 20}; b.rect = (PGElementRect){106, 100, 20, 20};
        PGExplorationState *back = [memory observeNodes:@[b, a] activity:@"P"];
        PGCommonStateRequire([[first actionKeyForNode:a] isEqual:[back actionKeyForNode:a]] && [[first actionKeyForNode:b] isEqual:[back actionKeyForNode:b]],
            @"Ambiguous frames cannot rewrite the original anchors");
    });

    scenario(@"common_state_activities_control_ids_and_labels_anchor_different_pages", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *a = PGCommonStateNode(@"Button", @"open", @"First", 20, 100);
        PGExplorationState *first = [memory observeNodes:@[a] activity:@"P"];
        PGExplorationState *other = [memory observeNodes:@[a] activity:@"Q"];
        PGCommonStateRequire(![first.pageKey isEqual:other.pageKey] && ![[first actionKeyForNode:a] isEqual:[other actionKeyForNode:a]], @"Different activities cannot share family/action budgets");
        a.label = @"Second";
        other = [memory observeNodes:@[a] activity:@"P"];
        PGCommonStateRequire(![first.pageKey isEqual:other.pageKey], @"Same-layout non-row control labels distinguish semantic pages");
        a.label = @"First"; a.identifier = @"other-open";
        other = [memory observeNodes:@[a] activity:@"P"];
        PGCommonStateRequire(![first.pageKey isEqual:other.pageKey], @"Stable IDs also distinguish different controls");
    });

    scenario(@"common_state_cell_content_changes_actions_not_pages_in_flat_and_nested_inputs", ^{
        for(NSNumber *nested in @[@NO, @YES])
        {
            PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
            NSArray *row = PGCommonStateRow(@"item-1", @"First item", nested.boolValue, 100);
            PGElementNode *button = PGCommonStateButton(row);
            PGExplorationState *first = [memory observeNodes:row activity:nil];
            NSArray *changed = PGCommonStateRow(@"item-1", @"Second item", nested.boolValue, 100);
            PGExplorationState *next = [memory observeNodes:changed activity:nil];
            PGCommonStateRequire([first.pageKey isEqual:next.pageKey] && ![first.contentKey isEqual:next.contentKey] &&
                [first actionKeyForNode:button] && ![[first actionKeyForNode:button] isEqual:[next actionKeyForNode:PGCommonStateButton(changed)]],
                @"Reused row geometry/accessory IDs cannot hide changed item labels");
            NSArray *newID = PGCommonStateRow(@"item-2", @"First item", nested.boolValue, 100);
            next = [memory observeNodes:newID activity:nil];
            PGCommonStateRequire([first.pageKey isEqual:next.pageKey] && ![[first actionKeyForNode:button] isEqual:[next actionKeyForNode:PGCommonStateButton(newID)]],
                @"An item ID change also creates a new row action without a new page");
        }
    });

    scenario(@"common_state_row_normalization_agrees_between_flat_and_nested_trees", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        NSArray *flat = PGCommonStateRow(@"item", @"Title", NO, 100);
        NSArray *nested = PGCommonStateRow(@"item", @"Title", YES, 100);
        PGExplorationState *a = [memory observeNodes:flat activity:@"P"];
        PGExplorationState *b = [memory observeNodes:nested activity:@"P"];
        PGCommonStateRequire([a.pageKey isEqual:b.pageKey] && [[a actionKeyForNode:PGCommonStateButton(flat)] isEqual:[b actionKeyForNode:PGCommonStateButton(nested)]],
            @"Equivalent admitted flat/nested inputs need the same row identities");
    });

    scenario(@"common_state_changed_row_does_not_rearm_an_unrelated_row", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        NSArray *a = PGCommonStateRow(@"first", @"First", NO, 100), *b = PGCommonStateRow(@"second", @"Second", NO, 200);
        PGExplorationState *first = [memory observeNodes:[a arrayByAddingObjectsFromArray:b] activity:@"P"];
        NSArray *changed = PGCommonStateRow(@"third", @"Replacement", NO, 100);
        PGExplorationState *next = [memory observeNodes:[b arrayByAddingObjectsFromArray:changed] activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:next.pageKey] && [[first actionKeyForNode:PGCommonStateButton(b)] isEqual:[next actionKeyForNode:PGCommonStateButton(b)]] &&
            ![[first actionKeyForNode:PGCommonStateButton(a)] isEqual:[next actionKeyForNode:PGCommonStateButton(changed)]], @"Only the changed item's action is renewed");
    });

    scenario(@"common_state_competing_row_containers_do_not_guess_business_identity", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        NSArray *row = PGCommonStateRow(@"first", @"Title", NO, 100);
        PGElementNode *duplicate = PGCommonStateNode(@"Cell", @"other", @"", 0, 100);
        duplicate.rect = ((PGElementNode *)row[0]).rect;
        PGExplorationState *state = [memory observeNodes:[row arrayByAddingObject:duplicate] activity:@"P"];
        PGCommonStateRequire(state && ![state actionKeyForNode:PGCommonStateButton(row)], @"Equal-area containing cells cannot establish row ownership");
    });

    scenario(@"common_state_type_stays_stable_while_submit_tracks_known_values", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *field = PGCommonStateNode(@"TextField", @"query", @"Query", 10, 100);
        PGElementNode *submit = PGCommonStateNode(@"Button", @"submit", @"Search", 100, 100);
        PGExplorationState *empty = [memory observeNodes:@[field, submit] activity:@"P"];
        NSString *typeKey = [empty actionKeyForNode:field], *emptySubmit = [empty actionKeyForNode:submit];
        for(NSUInteger i = 0; i < 20; i++)
        {
            field.value = [NSString stringWithFormat:@"typed-%lu", (unsigned long)i];
            PGExplorationState *typed = [memory observeNodes:@[submit, field] activity:@"P"];
            PGCommonStateRequire(typed.valuesKnown && [empty.pageKey isEqual:typed.pageKey] && [typeKey isEqual:[typed actionKeyForNode:field]] &&
                ![emptySubmit isEqual:[typed actionKeyForNode:submit]] && ![empty.valueKey isEqual:typed.valueKey],
                @"Own typing must not create another TYPE action, but changed form values must unlock Search");
        }
        field.value = @"";
        PGExplorationState *back = [memory observeNodes:@[field, submit] activity:@"P"];
        PGCommonStateRequire([emptySubmit isEqual:[back actionKeyForNode:submit]] && [typeKey isEqual:[empty actionKeyForNode:field]],
            @"Returning to an old form state restores its old budget and old snapshots stay immutable");
    });

    scenario(@"common_state_unknown_values_do_not_rearm_submit_or_retype", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *field = PGCommonStateNode(@"TextField", @"query", @"Query", 10, 100);
        PGElementNode *submit = PGCommonStateNode(@"Button", @"submit", @"Search", 100, 100);
        field.value = @"known";
        PGExplorationState *known = [memory observeNodes:@[field, submit] activity:@"P"];
        [field setValue:nil forKey:@"value"];
        PGExplorationState *unknown = [memory observeNodes:@[field, submit] activity:@"P"];
        PGCommonStateRequire(!unknown.valuesKnown && ![unknown.valueKey isEqual:known.valueKey] &&
            [[known actionKeyForNode:submit] isEqual:[unknown actionKeyForNode:submit]] &&
            [[known actionKeyForNode:field] isEqual:[unknown actionKeyForNode:field]], @"Missing transport values must remain unknown without new action budgets");
        field.value = @"#unknown";
        PGExplorationState *literal = [memory observeNodes:@[field, submit] activity:@"P"];
        PGCommonStateRequire(literal.valuesKnown && ![literal.valueKey isEqual:unknown.valueKey], @"A real string cannot collide with missing-value representation");
    });

    scenario(@"common_state_type_inside_cell_ignores_own_value_changes", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        NSArray *row = PGCommonStateRow(@"form-row", @"Question", YES, 100);
        PGElementNode *cell = row[0], *field = PGCommonStateNode(@"TextField", @"answer", @"Answer", 80, 110);
        cell.children = [cell.children arrayByAddingObject:field];
        PGExplorationState *before = [memory observeNodes:row activity:@"P"];
        field.value = @"new answer";
        PGExplorationState *after = [memory observeNodes:row activity:@"P"];
        PGCommonStateRequire([before.pageKey isEqual:after.pageKey] && [[before actionKeyForNode:field] isEqual:[after actionKeyForNode:field]],
            @"Row context must not smuggle the input's current value into TYPE identity");
    });

    scenario(@"common_state_caption_and_optional_control_changes_preserve_anchor", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        NSMutableArray *nodes = [NSMutableArray new];
        for(NSUInteger i = 0; i < 10; i++) [nodes addObject:PGCommonStateNode(@"Button", [NSString stringWithFormat:@"c%lu", (unsigned long)i], @"Control", i * 24, 100)];
        PGElementNode *caption = PGCommonStateNode(@"StaticText", @"caption", @"First caption", 10, 200);
        [nodes addObject:caption];
        PGExplorationState *first = [memory observeNodes:nodes activity:@"P"];
        PGElementNode *optional = PGCommonStateNode(@"Button", @"", @"", 300, 100);
        [nodes addObject:optional]; caption.label = @"Changed caption";
        PGExplorationState *added = [memory observeNodes:nodes activity:@"P"];
        NSString *optionalKey = [added actionKeyForNode:optional];
        optional.rect = (PGElementRect){303, 100, 20, 20};
        PGExplorationState *jitter = [memory observeNodes:nodes activity:@"P"];
        PGCommonStateRequire([first.pageKey isEqual:added.pageKey] && [first.pageKey isEqual:jitter.pageKey] &&
            [[first actionKeyForNode:nodes[0]] isEqual:[jitter actionKeyForNode:nodes[0]]] && optionalKey && [optionalKey isEqual:[jitter actionKeyForNode:optional]],
            @"Caption churn and one optional control must preserve existing and first-seen optional anchors");
        optional.rect = (PGElementRect){304, 100, 20, 20};
        PGExplorationState *drift = [memory observeNodes:nodes activity:@"P"];
        PGCommonStateRequire(![drift actionKeyForNode:optional], @"A family tolerance cannot migrate the optional target's immutable geometry");
    });

    scenario(@"common_state_family_memory_is_lru_bounded_at_512", ^{
        PGExplorationStateMemory *memory = [PGExplorationStateMemory new];
        PGElementNode *node = PGCommonStateNode(@"Button", @"", @"", 100, 100);
        PGExplorationState *hot = [memory observeNodes:@[node] activity:@"hot"];
        PGExplorationState *oldest = nil;
        for(NSUInteger i = 0; i < 511; i++)
        {
            PGExplorationState *state = [memory observeNodes:@[node] activity:[NSString stringWithFormat:@"page-%lu", (unsigned long)i]];
            if(i == 0) oldest = state;
        }
        node.rect = (PGElementRect){103, 100, 20, 20};
        PGCommonStateRequire([[memory observeNodes:@[node] activity:@"hot"].pageKey isEqual:hot.pageKey], @"A recently reused family retains its original geometry");
        node.rect = (PGElementRect){100, 100, 20, 20};
        [memory observeNodes:@[node] activity:@"overflow"];
        node.rect = (PGElementRect){103, 100, 20, 20};
        PGCommonStateRequire(![[memory observeNodes:@[node] activity:@"page-0"].pageKey isEqual:oldest.pageKey], @"The 513th family evicts the least recently used anchor");
        PGCommonStateRequire([[memory observeNodes:@[node] activity:@"hot"].pageKey isEqual:hot.pageKey], @"FIFO eviction must not discard a refreshed hot family");
        [memory clear];
        PGCommonStateRequire(![[memory observeNodes:@[node] activity:@"hot"].pageKey isEqual:hot.pageKey], @"Clear discards geometric anchors too");
    });

    scenario(@"common_state_row_containment_is_not_repeated_for_every_action", ^{
        NSMutableArray *nodes = [NSMutableArray new];
        const NSUInteger rows = 24;
        for(NSUInteger i = 0; i < rows; i++)
        {
            for(PGElementNode *part in PGCommonStateRow([NSString stringWithFormat:@"item-%lu", (unsigned long)i], @"Row", NO, i * 70))
            {
                PGCommonStateCountingNode *node = [PGCommonStateCountingNode new];
                node.type = part.type; node.identifier = part.identifier; node.label = part.label; node.value = part.value;
                node.controller = @""; node.children = @[]; node.rect = part.rect; node.visible = part.visible;
                node.clickable = part.clickable; node.interactive = part.interactive; [nodes addObject:node];
            }
        }
        PGCommonStateRectReads = 0;
        PGExplorationState *state = [[PGExplorationStateMemory new] observeNodes:nodes activity:@"list"];
        NSUInteger reads = PGCommonStateRectReads;
        PGCommonStateRequire(state && reads < 12 * nodes.count * rows + 200 * nodes.count,
            [NSString stringWithFormat:@"Row ownership must be prepared once, not scanned per action (%lu geometry reads)", (unsigned long)reads]);
        for(PGElementNode *node in nodes) if(node.clickable) PGCommonStateRequire([state actionKeyForNode:node] != nil, @"Containment optimization must preserve every distinct row action");
    });

    scenario(@"common_state_does_not_modify_source_or_grant_execution_evidence", ^{
        PGElementNode *node = PGCommonStateNode(@"Button", @"button", @"Open", 20, 100);
        node.enabled = @NO;
        PGElementRect rect = node.rect; NSString *path = node.path;
        PGExplorationState *state = [[PGExplorationStateMemory new] observeNodes:@[node] activity:nil];
        PGCommonStateRequire(state && node.rect.left == rect.left && node.rect.top == rect.top && node.rect.width == rect.width && node.rect.height == rect.height &&
            [node.path isEqual:path] && !node.enabled.boolValue && node.geometry == nil && node.hitTest == nil && node.ownership == nil,
            @"Identity construction must never normalize execution coordinates, enable a control or fabricate provenance");
        PGCommonStateRequire([[PGExplorationStateMemory new] observeNodes:@[] activity:nil] == nil, @"An empty observation is not a fabricated state");
    });
    return results;
}
#endif
