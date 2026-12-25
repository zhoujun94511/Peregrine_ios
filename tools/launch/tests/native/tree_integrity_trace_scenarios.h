// Actual production codec checks, also compilable against frozen pre-API code.
// The fallback carries input only; it does not validate or impersonate the API.
@interface PGTraceOldIntegrityInput : NSObject
@property NSDictionary *fields;
@end
@implementation PGTraceOldIntegrityInput
@end
static char PGTraceIntegrityInputKey;
static id TraceIntegrityGet(id object, SEL selector) { return objc_getAssociatedObject(object, &PGTraceIntegrityInputKey); }
static void TraceIntegritySet(id object, SEL selector, id value) { objc_setAssociatedObject(object, &PGTraceIntegrityInputKey, value, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
static id TraceIntegrity(id object)
{
    return [object respondsToSelector:NSSelectorFromString(@"treeIntegrity")] ? [object valueForKey:@"treeIntegrity"] : nil;
}
static void TracePutIntegrity(PGStepScreen *screen, id value)
{
    if(![screen respondsToSelector:NSSelectorFromString(@"setTreeIntegrity:")])
    {
        Class carrier = NSClassFromString(@"PGTraceLegacyIntegrityScreen");
        if(!carrier)
        {
            carrier = objc_allocateClassPair(PGStepScreen.class, "PGTraceLegacyIntegrityScreen", 0);
            class_addMethod(carrier, NSSelectorFromString(@"treeIntegrity"), (IMP)TraceIntegrityGet, "@@:");
            class_addMethod(carrier, NSSelectorFromString(@"setTreeIntegrity:"), (IMP)TraceIntegritySet, "v@:@");
            objc_registerClassPair(carrier);
        }
        object_setClass(screen, carrier);
    }
    [screen setValue:value forKey:@"treeIntegrity"];
}
static id TraceIntegrityInput(NSDictionary *fields)
{
    Class cls = NSClassFromString(@"PGTreeIntegrity"); SEL factory = NSSelectorFromString(@"integrityFromFields:");
    if([cls respondsToSelector:factory]) return ((id (*)(id, SEL, id))[cls methodForSelector:factory])(cls, factory, fields);
    PGTraceOldIntegrityInput *input = [PGTraceOldIntegrityInput new]; input.fields = fields; return input;
}
static NSDictionary *TraceIntegrityFields(BOOL valid)
{
    return @{@"version": @1, @"scope": @"parsed_tree", @"status": valid ? @"valid" : @"invalid",
        @"rejected_subtrees": valid ? @0 : @2, @"reasons": valid ? @{} : @{@"visibility": @1, @"children": @1}};
}
static NSMutableDictionary *TraceIntegrityFrame(void)
{
    return [[PGObservationTrace frameForScreen:Screen(Home(), @"Trace.Integrity", 23)] mutableCopy];
}
static void TraceRejectIntegrity(id fields)
{
    NSMutableDictionary *frame = TraceIntegrityFrame(); frame[@"treeIntegrity"] = fields;
    NSError *error = nil;
    Require([PGObservationTrace screenFromFrame:frame error:&error] == nil && error != nil,
        @"malformed explicit treeIntegrity must reject whole frame with error");
}
static void AddTreeIntegrityTraceScenarios(void (^scenario)(NSString *, void (^)(void)))
{
    for(NSNumber *valid in @[@YES, @NO])
    {
        scenario([NSString stringWithFormat:@"tree_integrity_wire_roundtrip_%@", valid], ^{
            NSMutableDictionary *frame = TraceIntegrityFrame(); NSDictionary *fields = TraceIntegrityFields(valid.boolValue);
            frame[@"treeIntegrity"] = fields; NSError *error = nil;
            PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:&error];
            Require(decoded != nil && error == nil, @"valid integrity wire rejected by actual codec");
            id integrity = TraceIntegrity(decoded);
            Require(integrity != nil && [[integrity valueForKey:@"fields"] isEqual:fields], @"decoded screen lost typed integrity");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"explicit valid/invalid integrity must roundtrip exactly");
        });
        scenario([NSString stringWithFormat:@"tree_integrity_encoder_preserves_%@", valid], ^{
            PGStepScreen *screen = Screen(Home(), @"Trace.Integrity", 23); NSDictionary *fields = TraceIntegrityFields(valid.boolValue);
            TracePutIntegrity(screen, TraceIntegrityInput(fields));
            NSDictionary *encoded = [PGObservationTrace frameForScreen:screen];
            Require([encoded[@"complete"] isEqual:@YES] && [encoded[@"treeIntegrity"] isEqual:fields],
                @"actual encoder silently dropped supplied integrity");
        });
    }
    for(NSInteger version = 1; version <= 5; version++)
        scenario([NSString stringWithFormat:@"tree_integrity_absent_exact_node_v%ld", (long)version], ^{
            NSDictionary *frame = TraceWireFrame(TraceWireNode(version));
            PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:NULL];
            Require(decoded != nil && TraceIntegrity(decoded) == nil, @"old frame missing integrity must remain unreported");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"old frame keys must roundtrip exactly without synthesizing valid");
        });
    for(NSString *reason in @[@"node_object", @"elem_info", @"rect", @"visibility", @"geometry", @"hit_test", @"children"])
        scenario([@"tree_integrity_reason_boundary_" stringByAppendingString:reason], ^{
            NSMutableDictionary *frame = TraceIntegrityFrame(), *fields = [TraceIntegrityFields(NO) mutableCopy];
            fields[@"rejected_subtrees"] = @1000000000; fields[@"reasons"] = @{reason: @1000000000}; frame[@"treeIntegrity"] = fields;
            PGStepScreen *screen = [PGObservationTrace screenFromFrame:frame error:NULL];
            Require(screen && [[PGObservationTrace frameForScreen:screen] isEqual:frame], @"fixed reasons and maximum count must roundtrip");
        });
    for(id bad in @[NSNull.null, @[], @"valid", @YES, @1, @{}])
        scenario([@"tree_integrity_reject_shape_" stringByAppendingString:[bad description]], ^{ TraceRejectIntegrity(bad); });
    for(NSString *key in TraceIntegrityFields(NO))
        scenario([@"tree_integrity_missing_" stringByAppendingString:key], ^{
            NSMutableDictionary *fields = [TraceIntegrityFields(NO) mutableCopy]; [fields removeObjectForKey:key]; TraceRejectIntegrity(fields);
        });
    NSDictionary *badValues = @{
        @"version": @[@YES, @NO, @1.0, @0, @2, @"1", NSNull.null],
        @"scope": @[@"raw_tree", @"", @1, NSNull.null],
        @"status": @[@"unknown", @"VALID", @YES, NSNull.null],
        @"rejected_subtrees": @[@YES, @NO, @2.0, @-1, @1000000001, @"2", NSNull.null],
        @"reasons": @[NSNull.null, @[], @"visibility", @{@"other": @2}, @{@"visibility": @YES},
            @{@"visibility": @2.0}, @{@"visibility": @0}, @{@"visibility": @-1},
            @{@"visibility": @1000000001}, @{@"visibility": @1}, @{}, @{@"visibility": @"2"},
            @{@"visibility": @1, @"children": @2}]};
    for(NSString *key in badValues) for(NSUInteger i = 0; i < [badValues[key] count]; i++)
        scenario([NSString stringWithFormat:@"tree_integrity_bad_%@_%lu", key, (unsigned long)i], ^{
            NSMutableDictionary *fields = [TraceIntegrityFields(NO) mutableCopy]; fields[key] = badValues[key][i]; TraceRejectIntegrity(fields);
        });
    scenario(@"tree_integrity_extra_key", ^{
        NSMutableDictionary *fields = [TraceIntegrityFields(NO) mutableCopy]; fields[@"future"] = @1; TraceRejectIntegrity(fields);
    });
    scenario(@"tree_integrity_valid_nonzero_rejected", ^{
        NSMutableDictionary *fields = [TraceIntegrityFields(NO) mutableCopy]; fields[@"status"] = @"valid"; TraceRejectIntegrity(fields);
    });
    scenario(@"tree_integrity_invalid_zero_rejected", ^{
        NSMutableDictionary *fields = [TraceIntegrityFields(YES) mutableCopy]; fields[@"status"] = @"invalid"; TraceRejectIntegrity(fields);
    });
    scenario(@"tree_integrity_valid_nonempty_reasons_rejected", ^{
        NSMutableDictionary *fields = [TraceIntegrityFields(YES) mutableCopy]; fields[@"reasons"] = @{@"rect": @1}; TraceRejectIntegrity(fields);
    });
    for(id bad in @[NSNull.null, @{}, @"valid", TraceIntegrityFields(YES)])
        scenario([@"tree_integrity_encoder_untyped_" stringByAppendingString:[bad description]], ^{
            PGStepScreen *screen = Screen(Home(), @"Trace.Integrity", 23); TracePutIntegrity(screen, bad);
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            Require([frame[@"complete"] isEqual:@NO], @"actual encoder must reject untyped integrity rather than omit it");
        });
    scenario(@"tree_integrity_encoder_invalid_instance", ^{
        PGStepScreen *screen = Screen(Home(), @"Trace.Integrity", 23);
        Class cls = NSClassFromString(@"PGTreeIntegrity"); TracePutIntegrity(screen, cls ? [cls new] : [PGTraceOldIntegrityInput new]);
        Require([[PGObservationTrace frameForScreen:screen][@"complete"] isEqual:@NO], @"uninitialized integrity must not be laundered");
    });
    scenario(@"tree_integrity_writer_freezes_and_retains_invalid", ^{
        PGStepScreen *screen = Screen(Home(), @"Trace.Integrity", 23); TracePutIntegrity(screen, TraceIntegrityInput(TraceIntegrityFields(NO)));
        WriterCheck(^(PGObservationTrace *trace) {
            [trace recordScreen:screen stage:@"capture_end" uptime:100]; TracePutIntegrity(screen, nil);
        }, ^(NSArray *records, NSUInteger bytes) {
            Require([records[1][@"payload"][@"frame"][@"treeIntegrity"] isEqual:TraceIntegrityFields(NO)], @"writer must freeze invalid evidence before model changes");
            Require([records.lastObject[@"payload"][@"complete"] boolValue], @"a correctly recorded invalid tree is a complete diagnostic trace");
        });
    });
}
static void AddTreeIntegrityReplayScenarios(void (^scenario)(NSString *, void (^)(void)), NSDictionary *fixtures)
{
    for(NSString *name in @[@"cover_return", @"share_swipe", @"share_close", @"transition_elapsed"])
    {
        for(NSNumber *valid in @[@YES, @NO])
            scenario([NSString stringWithFormat:@"tree_integrity_replay_%@_%@", name, valid], ^{
                NSMutableArray *records = Clone(fixtures[name]);
                for(NSMutableDictionary *row in records) if([row[@"kind"] isEqual:@"execution_input"])
                    row[@"payload"][@"frame"][@"treeIntegrity"] = TraceIntegrityFields(valid.boolValue);
                NSDictionary *report = Replay(records, @[]);
                Require([report[@"passed"] boolValue] == valid.boolValue,
                    [NSString stringWithFormat:@"execution frame integrity must affect real policy replay: %@", report[@"errors"]]);
                if(!valid.boolValue)
                    Require([report[@"errors"][0][@"reason"] isEqual:@"source_tree_invalid_execution_not_skipped"],
                        @"red must be semantic execution denial, not codec/schema rejection");
            });
        scenario([@"tree_integrity_replay_skipped_" stringByAppendingString:name], ^{
            NSMutableArray *records = Clone(fixtures[name]);
            for(NSMutableDictionary *row in records)
            {
                if([row[@"kind"] isEqual:@"execution_input"]) row[@"payload"][@"frame"][@"treeIntegrity"] = TraceIntegrityFields(NO);
                if([row[@"kind"] isEqual:@"execution_result"] && ![row[@"payload"][@"operate"][@"act"] isEqual:@"WAIT"])
                { row[@"payload"][@"result"] = @3; row[@"payload"][@"result_name"] = @"skipped"; }
            }
            NSDictionary *report = Replay(records, @[]);
            Require([report[@"passed"] boolValue], [NSString stringWithFormat:@"diagnostic replay must accept policy-skipped invalid input, preserving dedicated denial: %@", report[@"errors"]]);
        });
    }
    for(NSString *next in @[@"absent", @"valid", @"invalid"])
        scenario([@"tree_integrity_replay_next_step_" stringByAppendingString:next], ^{
            NSArray *base = fixtures[@"cover_return"]; NSMutableDictionary *input = nil, *output = nil;
            for(NSDictionary *row in base)
            {
                if([row[@"kind"] isEqual:@"execution_input"]) input = Clone(row);
                if([row[@"kind"] isEqual:@"execution_result"]) output = Clone(row);
            }
            input[@"payload"][@"scene"] = @"ordinary"; input[@"payload"][@"protected"] = @NO;
            input[@"payload"][@"frame"][@"treeIntegrity"] = TraceIntegrityFields(NO);
            output[@"payload"][@"result"] = @3; output[@"payload"][@"result_name"] = @"skipped";
            NSMutableArray *records = [NSMutableArray arrayWithObjects:Clone(base[0]), Clone(base[1]), input, output, nil];
            NSMutableDictionary *second = Clone(input), *result = Clone(output);
            second[@"payload"][@"execution_id"] = @"integrity-next"; result[@"payload"][@"execution_id"] = @"integrity-next";
            if([next isEqual:@"absent"]) [second[@"payload"][@"frame"] removeObjectForKey:@"treeIntegrity"];
            else second[@"payload"][@"frame"][@"treeIntegrity"] = TraceIntegrityFields([next isEqual:@"valid"]);
            result[@"payload"][@"result"] = @0; result[@"payload"][@"result_name"] = @"success";
            [records addObject:Clone(base[1])]; [records addObject:second]; [records addObject:result]; [records addObject:Clone(base.lastObject)]; Renumber(records);
            NSDictionary *report = Replay(records, @[]);
            Require([report[@"passed"] boolValue] == [next isEqual:@"valid"],
                [NSString stringWithFormat:@"beginStep or absent report cannot clear invalid; explicit valid restores: %@", report[@"errors"]]);
        });
}
