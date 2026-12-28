#import "PGFormRecovery.h"
#import "PGOverlayRules.h"

static NSString *PGFormStageName(PGFormStep step)
{
    switch(step)
    {
        case PGFormStepFill: return @"fill";
        case PGFormStepClose: return @"close";
        case PGFormStepBack: return @"back";
        case PGFormStepDismiss: return @"dismiss";
        case PGFormStepRestart: return @"restart";
        default: return @"wait";
    }
}

@implementation PGFormRecovery
{
    BOOL _active;
    BOOL _firstDecision;
    BOOL _closed;
    BOOL _backed;
    BOOL _dismissed;
    BOOL _restarted;
    BOOL _exhausted;
    BOOL _successfulExit;
    NSInteger _exhaustedObservations;
    NSString *_endReason;
    NSString *_lastExhaustedObservationID;
    NSInteger _ordinaryObservations;
    NSString *_departureBasis;
    NSInteger _episode;
    NSInteger _attempt;
    PGFormStep _pending;
    NSString *_scope;
    NSString *_key;
    NSSet<NSString *> *_entries;
    NSSet<NSString *> *_bank;
    NSSet<NSString *> *_submissions;
    BOOL _submissionAnchored;
    NSMutableSet<NSString *> *_seenDepartureObservationIDs;
}

- (BOOL)isActive
{
    return _active;
}

- (NSString *)endReason
{
    return _endReason;
}

- (NSSet<NSString *> *)anchorsIn:(NSArray<PGElementNode *> *)nodes entries:(BOOL)entries
{
    NSMutableSet *anchors = [NSMutableSet set];
    NSMutableArray<PGElementNode *> *bankNodes = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *identifierCounts = [NSMutableDictionary dictionary];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width<=0 || node.rect.height<=0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        BOOL entry = ([type containsString:@"field"] || [type containsString:@"textview"]) &&
            ![type containsString:@"search"] && ![type containsString:@"secure"];
        BOOL cell = [type containsString:@"cell"] || [type containsString:@"key"] || [type containsString:@"button"];
        if(entries ? !entry : !cell) continue;
        // Never use entered values or geometry as form identity. Anonymous
        // fields deliberately share a conservative identity within an activity.
        NSString *anchor = node.identifier;
        if(entries)
        {
            [anchors addObject:anchor.length > 0 ? [@"entry:" stringByAppendingString:anchor] : [@"anonymous:" stringByAppendingString:type]];
            continue;
        }
        NSString *label = [node.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(label.length == 0 || label.length > 16) continue;
        [bankNodes addObject:node];
        if(anchor.length > 0) identifierCounts[anchor] = @([identifierCounts[anchor] integerValue] + 1);
    }
    NSMutableDictionary<NSString *, NSNumber *> *occurrences = [NSMutableDictionary dictionary];
    for(PGElementNode *node in bankNodes)
    {
        NSString *identifier = node.identifier ?: @"";
        NSString *label = [[node.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
        // Unique IDs tolerate changing labels. Reused/absent IDs need the chip
        // text as a discriminator, and repeated identical chips keep multiplicity.
        NSString *descriptor = identifier.length > 0 && [identifierCounts[identifier] integerValue] == 1
            ? [@"bank:" stringByAppendingString:identifier]
            : [NSString stringWithFormat:@"bank:%@|%@", identifier, label];
        NSInteger seen = [occurrences[descriptor] integerValue];
        occurrences[descriptor] = @(seen + 1);
        [anchors addObject:[NSString stringWithFormat:@"%@#%ld", descriptor, (long)seen]];
    }
    return anchors;
}

- (NSSet<NSString *> *)submissionAnchorsIn:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray *submissions=[NSMutableArray new];
    for(PGElementNode *node in nodes)
    {
        NSString *type=node.type.lowercaseString;
        if(!node.visible || node.rect.width<=0 || node.rect.height<=0 ||
           !([type isEqual:@"button"] || [type isEqual:@"uibutton"])) continue;
        NSString *text=node.label.length ? node.label : (node.value ?: @"");
        if([PGOverlayRules textIsFormSubmission:text]) [submissions addObject:node];
    }
    return [self anchorsIn:submissions entries:NO];
}

- (BOOL)set:(NSSet *)left overlaps:(NSSet *)right
{
    return left.count > 0 && right.count > 0 && [left intersectsSet:right];
}

- (NSSet *)identifiedEntries:(NSSet<NSString *> *)entries
{
    return [entries filteredSetUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'entry:'"]];
}

- (void)emit:(NSString *)phase extra:(NSDictionary *)extra
{
    NSMutableDictionary *fields = [@{@"phase": phase, @"episode_id": @(_episode),
                                     @"form_key": _key ?: @"", @"attempt": @(_attempt),
                                     @"continuity_basis": _submissionAnchored ? @"entry_submission" : @"entry_or_word_bank"} mutableCopy];
    [fields addEntriesFromDictionary:extra ?: @{}];
    if(self.eventHandler != nil) self.eventHandler(fields);
}

- (NSString *)keyForEntries:(NSSet<NSString *> *)entries activity:(NSString *)activity
{
    NSString *identity = [NSString stringWithFormat:@"%@|%@", activity, [[entries.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"|"]];
    uint64_t hash = 14695981039346656037ULL;
    NSData *data = [identity dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *bytes = data.bytes;
    for(NSUInteger index = 0; index < data.length; index++) hash = (hash ^ bytes[index]) * 1099511628211ULL;
    return [NSString stringWithFormat:@"%llx", hash];
}

- (void)startEntries:(NSSet *)entries bank:(NSSet *)bank submissions:(NSSet *)submissions activity:(NSString *)activity
{
    _active = YES;
    _firstDecision = YES;
    _closed = _backed = _dismissed = _restarted = _exhausted = _successfulExit = NO;
    _exhaustedObservations = 0;
    _endReason = nil;
    _lastExhaustedObservationID = nil;
    _ordinaryObservations = _attempt = 0;
    _departureBasis=nil;
    _seenDepartureObservationIDs=[NSMutableSet new];
    _pending = PGFormStepNone;
    _entries = entries;
    // Submission roles supplement, never replace, known answer-bank anchors.
    // Only return to the saved pre-form context may disambiguate background
    // controls from a bank when both the entry and submission have disappeared.
    _submissionAnchored=entries.count>0 && submissions.count>0;
    _bank = bank;
    _submissions = submissions;
    _scope = [activity copy];
    _key = [self keyForEntries:entries activity:activity];
    _episode += 1;
    [self emit:@"detected" extra:nil];
}

- (PGFormStep)issue:(PGFormStep)step
{
    _attempt += 1;
    _pending = step;
    _successfulExit = NO;
    [self emit:@"attempt" extra:@{@"stage": PGFormStageName(step)}];
    return step;
}

- (PGFormStep)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity recognized:(BOOL)recognized readable:(BOOL)readable hasEmptyEntry:(BOOL)hasEmptyEntry hasClose:(BOOL)hasClose allowsRestart:(BOOL)allowsRestart
{
    return [self observeNodes:nodes activity:activity recognized:recognized readable:readable hasEmptyEntry:hasEmptyEntry
        hasClose:hasClose allowsRestart:allowsRestart observationID:nil preFormContextObserved:NO];
}

- (PGFormStep)observeNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity recognized:(BOOL)recognized readable:(BOOL)readable hasEmptyEntry:(BOOL)hasEmptyEntry hasClose:(BOOL)hasClose allowsRestart:(BOOL)allowsRestart observationID:(NSString *)observationID preFormContextObserved:(BOOL)preFormContextObserved
{
    NSSet *entries = [self anchorsIn:nodes entries:YES];
    NSSet *bank = [self anchorsIn:nodes entries:NO];
    NSSet *submissions = [self submissionAnchorsIn:nodes];
    NSString *scope = activity ?: @"";
    BOOL sameScope = _scope.length == 0 || scope.length == 0 || [_scope isEqualToString:scope];
    BOOL entryOverlap = sameScope && [self set:_entries overlaps:entries];
    NSMutableSet *sharedBank = [_bank mutableCopy];
    [sharedBank intersectSet:bank];
    // Reusable lists often share one cell ID. Require several anchors and at
    // least half the known bank before a missing field can remain a form.
    BOOL bankOverlap = sameScope && sharedBank.count >= MAX((NSUInteger)2, (_bank.count + 1) / 2);
    BOOL submissionOverlap = sameScope && [self set:_submissions overlaps:submissions];
    BOOL returnedToOrigin = _submissionAnchored && preFormContextObserved && observationID.length > 0;
    if(recognized)
    {
        // Missing fields are not evidence of a new form. Disjoint identified
        // entries, or a changed activity for an entry-free word bank, are.
        NSSet *oldIdentified = [self identifiedEntries:_entries];
        NSSet *newIdentified = [self identifiedEntries:entries];
        BOOL different = _active && (!sameScope || (oldIdentified.count > 0 && newIdentified.count > 0 && ![self set:oldIdentified overlaps:newIdentified]));
        if(different)
        {
            [self emit:@"unconfirmed_exit" extra:@{@"recovered": @NO, @"reason": @"form_changed"}];
            _active = NO;
        }
        if(!_active) [self startEntries:entries bank:bank submissions:submissions activity:scope];
        else
        {
            if(_scope.length == 0 && scope.length > 0) _scope = [scope copy];
            _entries = [_entries setByAddingObjectsFromSet:entries];
            // A fresh recognized form replaces old vocabulary; accumulating
            // obsolete labels would make the continuity threshold grow forever.
            if(bank.count >= 2) _bank = bank;
            _submissions = [_submissions setByAddingObjectsFromSet:submissions];
        }
    }
    else if(!_active)
    {
        return PGFormStepNone;
    }
    else if(!readable)
    {
        [self suspendObservation];
        return PGFormStepWait;
    }
    else if(!entryOverlap && !submissionOverlap && (!bankOverlap || returnedToOrigin))
    {
        if(observationID.length && [_seenDepartureObservationIDs containsObject:observationID]) return PGFormStepWait;
        if(observationID.length)
        {
            if(_seenDepartureObservationIDs.count >= 512) [_seenDepartureObservationIDs removeAllObjects];
            [_seenDepartureObservationIDs addObject:observationID];
        }
        NSString *basis=returnedToOrigin ? @"pre_form_context" : @"anchors_absent";
        if(![_departureBasis isEqual:basis]) _ordinaryObservations=0;
        _departureBasis=basis;
        _ordinaryObservations += 1;
        if(_ordinaryObservations < 2) return PGFormStepWait;
        [self emit:_successfulExit ? @"exited" : @"unconfirmed_exit"
             extra:@{@"recovered": @(_successfulExit), @"ordinary_observations": @(_ordinaryObservations),
                     @"pre_form_context_observed": @(returnedToOrigin), @"departure_basis":basis}];
        _active = NO;
        _pending = PGFormStepNone;
        return PGFormStepNone;
    }
    _ordinaryObservations = 0;
    _departureBasis=nil;
    // The form is still present: any earlier successful command did not leave it.
    _successfulExit = NO;
    BOOL first = _firstDecision;
    _firstDecision = NO;
    if(first && hasEmptyEntry) return [self issue:PGFormStepFill];
    if(hasClose && !_closed) { _closed = YES; return [self issue:PGFormStepClose]; }
    if(!_backed) { _backed = YES; return [self issue:PGFormStepBack]; }
    if(!_dismissed) { _dismissed = YES; return [self issue:PGFormStepDismiss]; }
    if(allowsRestart && !_restarted) { _restarted = YES; return [self issue:PGFormStepRestart]; }
    if(!_exhausted)
    {
        _exhausted = YES;
        _exhaustedObservations = 0;
        _lastExhaustedObservationID = [observationID copy];
        [self emit:@"exhausted" extra:@{@"recovered": @NO, @"restart_allowed": @(allowsRestart)}];
    }
    else
    {
        BOOL freshExhausted = observationID.length == 0 || ![_lastExhaustedObservationID isEqualToString:observationID];
        if(freshExhausted)
        {
            _lastExhaustedObservationID = [observationID copy];
            _exhaustedObservations += 1;
            if(_exhaustedObservations >= 6 && _endReason == nil)
            {
                _endReason = @"form_exit_exhausted";
                [self emit:@"exhausted_settled" extra:@{@"end_reason": _endReason, @"observations": @(_exhaustedObservations)}];
            }
        }
    }
    _pending = PGFormStepNone;
    return PGFormStepWait;
}

- (void)suspendObservation
{
    _ordinaryObservations = 0;
    _departureBasis=nil;
    _successfulExit = NO;
}

- (void)noteActionSucceeded:(BOOL)succeeded
{
    if(!_active || _pending == PGFormStepNone) return;
    _successfulExit = succeeded && _pending != PGFormStepFill;
    [self emit:@"action_result" extra:@{@"stage": PGFormStageName(_pending), @"result": succeeded ? @"success" : @"execution_failed"}];
    _pending = PGFormStepNone;
}
@end
