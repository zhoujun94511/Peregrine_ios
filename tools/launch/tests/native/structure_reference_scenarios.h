// Storage-only fixtures. Opaque complete containers below are not UI frames.
#include <time.h>
static NSArray *PGStructureWireFixture, *PGStructureLogicalFixture;

static NSDictionary *TraceRawStructure(NSString *generation)
{
    NSMutableArray *nodes = [NSMutableArray array];
    for(NSUInteger index = 0; index <= 24; index++)
        [nodes addObject:@{@"path": index ? [NSString stringWithFormat:@"0/%lu", (unsigned long)index - 1] : @"0",
            @"parent": index ? @"0" : NSNull.null, @"elementType": @1, @"frame": @[@0,@0,@390,@844],
            @"enabled": @YES, @"childCount": index ? @0 : @24}];
    return @{@"version": @1, @"basis": @"public_snapshot", @"generation": generation,
        @"status": @"complete", @"reasons": @[], @"nodes": nodes};
}

static NSArray *TraceStructureDecode(NSArray *wire)
{
    id<PGTraceTransportDecoding> reader = TraceTransport();
    NSMutableArray *logical = [NSMutableArray array];
    for(NSDictionary *row in wire)
    {
        NSDictionary *decoded = [reader decodeRecord:row error:NULL];
        if(!decoded) return nil;
        [logical addObject:decoded];
    }
    return logical;
}

static NSArray *WriteStructureReferences(NSString *directory)
{
    PGObservationTrace *writer = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"structure-task"];
    NSDictionary *a = TraceRawStructure(@"a"), *b = TraceRawStructure(@"b");
    for(NSUInteger sequence = 2; sequence <= 7; sequence++)
    {
        NSString *field = (sequence == 4 || sequence == 7) ? @"snapshot" : @"frame";
        NSDictionary *container = @{@"complete": @YES, @"variant": @(sequence == 5 ? 3 : sequence),
            @"snapshotStructure": sequence < 6 ? a : b};
        [writer recordKind:@"fact" payload:@{field: container} uptime:100];
    }
    [writer finishAt:100];
    NSString *text = [NSString stringWithContentsOfFile:writer.filePath encoding:NSUTF8StringEncoding error:NULL];
    NSMutableArray *wire = [NSMutableArray array];
    for(NSString *line in [text componentsSeparatedByString:@"\n"])
        if(line.length) [wire addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
    Require(wire.count == 8, @"structure writer must keep original record count");
    return wire;
}

static void AddStructureReferenceScenarios(void (^scenario)(NSString *,void(^)(void)))
{
    scenario(@"structure_transport_actual_writer_reader_and_full_frame_source", ^{
        NSString *directory = TempDirectory();
        @try {
            NSArray *wire = WriteStructureReferences(directory);
            Require([wire[0][@"payload"][@"structure_payload_version"] isEqual:@1], @"writer missing structural capability");
            Require([wire[2][@"structure_references"][@"frame"] isEqual:@{@"run_id":wire[0][@"run_id"],@"sequence":@2,@"field":@"frame"}], @"same raw facts must reuse first inline structural source");
            Require([wire[3][@"structure_references"][@"snapshot"][@"sequence"] isEqual:@2], @"nested references cannot seed structure source");
            Require([wire[4][@"payload_references"][@"frame"][@"sequence"] isEqual:@3], @"reconstructed inline container must qualify as full frame source");
            Require(wire[5][@"payload"][@"frame"][@"snapshotStructure"] != nil && [wire[6][@"structure_references"][@"snapshot"][@"sequence"] isEqual:@6], @"new generation must inline and replace structural source");
            NSArray *logical = TraceStructureDecode(wire);
            Require(logical.count == 8 && logical[0][@"payload"][@"structure_payload_version"] == nil, @"logical legacy header must not retain transport declaration");
            for(NSUInteger sequence = 2; sequence <= 7; sequence++)
            {
                NSString *field = (sequence == 4 || sequence == 7) ? @"snapshot" : @"frame";
                Require([logical[sequence-1][@"payload"][field][@"snapshotStructure"] isEqual:TraceRawStructure(sequence < 6 ? @"a" : @"b")], @"raw facts changed during native expansion");
            }
            PGStructureWireFixture = wire; PGStructureLogicalFixture = logical;
        } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
    });
    for(NSString *variant in @[@"no_capability",@"boolean_capability",@"float_capability",@"future_capability",@"late_capability",
        @"wrong_run",@"forward",@"boolean_sequence",@"float_sequence",@"wrong_field",@"extra_reference_field",@"old_source",@"nested_seed",
        @"empty_refs",@"bad_refs",@"missing_parent",@"incomplete_parent",@"inline_conflict",@"whole_conflict",@"header_ref",@"footer_ref",@"expanded_size"])
        scenario([@"structure_transport_reject_" stringByAppendingString:variant], ^{
            Require(PGStructureWireFixture != nil && TraceStructureDecode(PGStructureWireFixture) != nil, @"positive control must succeed before corruption");
            NSMutableArray *wire = Clone(PGStructureWireFixture);
            NSMutableDictionary *row = wire[2], *reference = row[@"structure_references"][@"frame"];
            if([variant isEqual:@"no_capability"]) [wire[0][@"payload"] removeObjectForKey:@"structure_payload_version"];
            if([variant isEqual:@"boolean_capability"]) wire[0][@"payload"][@"structure_payload_version"] = @YES;
            if([variant isEqual:@"float_capability"]) wire[0][@"payload"][@"structure_payload_version"] = @1.0;
            if([variant isEqual:@"future_capability"]) wire[0][@"payload"][@"structure_payload_version"] = @2;
            if([variant isEqual:@"late_capability"]) row[@"payload"][@"structure_payload_version"] = @1;
            if([variant isEqual:@"wrong_run"]) reference[@"run_id"] = @"other";
            if([variant isEqual:@"forward"]) reference[@"sequence"] = @3;
            if([variant isEqual:@"boolean_sequence"]) reference[@"sequence"] = @YES;
            if([variant isEqual:@"float_sequence"]) reference[@"sequence"] = @2.0;
            if([variant isEqual:@"wrong_field"]) reference[@"field"] = @"snapshot";
            if([variant isEqual:@"extra_reference_field"]) reference[@"unknown"] = @1;
            if([variant isEqual:@"old_source"]) wire[6][@"structure_references"][@"snapshot"][@"sequence"] = @2;
            if([variant isEqual:@"nested_seed"]) wire[3][@"structure_references"][@"snapshot"][@"sequence"] = @3;
            if([variant isEqual:@"empty_refs"]) row[@"structure_references"] = @{};
            if([variant isEqual:@"bad_refs"]) row[@"structure_references"] = @[];
            if([variant isEqual:@"missing_parent"]) [row[@"payload"] removeObjectForKey:@"frame"];
            if([variant isEqual:@"incomplete_parent"]) row[@"payload"][@"frame"][@"complete"] = @NO;
            if([variant isEqual:@"inline_conflict"]) row[@"payload"][@"frame"][@"snapshotStructure"] = TraceRawStructure(@"a");
            if([variant isEqual:@"whole_conflict"]) row[@"payload_references"] = @{@"frame":@{@"run_id":wire[0][@"run_id"],@"sequence":@2}};
            if([variant isEqual:@"header_ref"]) wire[0][@"structure_references"] = row[@"structure_references"];
            if([variant isEqual:@"footer_ref"]) wire.lastObject[@"structure_references"] = row[@"structure_references"];
            if([variant isEqual:@"expanded_size"])
            {
                NSMutableArray *padding = [NSMutableArray array];
                for(NSUInteger index=0;index<127;index++) [padding addObject:[@"x" stringByPaddingToLength:16384 withString:@"x" startingAtIndex:0]];
                [padding addObject:[@"y" stringByPaddingToLength:14000 withString:@"y" startingAtIndex:0]];
                row[@"payload"][@"padding"] = padding;
                Require([NSJSONSerialization dataWithJSONObject:row options:0 error:NULL].length < 2*1024*1024, @"wire must fit before expansion");
            }
            Require(TraceStructureDecode(wire) == nil, @"corrupt structural reference accepted");
        });
}

static NSDictionary *RepackStructureTrace(NSString *input, NSString *output)
{
    NSMutableArray *errors = [NSMutableArray array];
    NSArray *records = ReadRecords(input, errors);
    Require(errors.count == 0 && records.count > 2 && [records.lastObject[@"payload"][@"complete"] boolValue], @"repack requires an already complete original trace");
    Require(![[NSFileManager defaultManager] fileExistsAtPath:output], @"repack output must be a new directory");
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    clock_t cpu = clock();
    PGObservationTrace *writer = [[PGObservationTrace alloc] initWithDirectory:output taskID:records[0][@"task_id"]];
    for(NSUInteger index=1;index+1<records.count;index++) @autoreleasepool {
        NSDictionary *row = records[index];
        [writer recordKind:row[@"kind"] payload:row[@"payload"] uptime:[row[@"uptime"] doubleValue]];
    }
    [writer finishAt:[records.lastObject[@"uptime"] doubleValue]];
    double cpuMS = 1000.0 * (clock() - cpu) / CLOCKS_PER_SEC;
    double elapsedMS = 1000.0 * (NSProcessInfo.processInfo.systemUptime - started);
    NSArray *restored = ReadRecords(writer.filePath, errors);
    Require(errors.count == 0 && writer.complete && restored.count == records.count, @"native repack must retain complete record sequence");
    for(NSUInteger index=0;index<records.count;index++) @autoreleasepool {
        NSMutableDictionary *expected = [records[index] mutableCopy], *actual = [restored[index] mutableCopy];
        // Constructor timestamps describe the new writer. Everything else is
        // canonical JSON identical, including boolean/number types and payloads.
        if(index == 0) { [expected removeObjectForKey:@"uptime"]; [actual removeObjectForKey:@"uptime"]; }
        NSData *left = [NSJSONSerialization dataWithJSONObject:expected options:NSJSONWritingSortedKeys error:NULL];
        NSData *right = [NSJSONSerialization dataWithJSONObject:actual options:NSJSONWritingSortedKeys error:NULL];
        Require([left isEqual:right], [NSString stringWithFormat:@"repack changed logical record %lu",(unsigned long)index]);
    }
    NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[output stringByAppendingPathComponent:@"peregrine-observations.manifest.json"]] options:0 error:NULL];
    NSUInteger bytes=0;
    for(NSDictionary *part in manifest[@"segments"]) bytes += [part[@"bytes"] unsignedIntegerValue];
    return @{@"passed":@YES,@"complete":@YES,@"records":@(records.count),@"wire_bytes":@(bytes),
        @"segments":@([manifest[@"segments"] count]),@"writer_wall_ms":@(elapsedMS),@"writer_cpu_ms":@(cpuMS),
        @"scope":@"Actual native writer on fixed historical logical inputs, not device execution or an exploration speed benchmark; only header creation uptime excluded from exact JSON equality."};
}

// Disjoint boundary exports for the cross-language report adapter. No existing
// scenario registration or report fields are changed by these helpers.
static NSDictionary *TraceStructureBoundaryRaw(NSNumber *number, NSUInteger cost, NSString *unit, NSUInteger unitCost)
{
    // {"n": number, "p": [eight strings]} costs exactly 100 before string
    // contents: object punctuation/keys 11, number 64, array punctuation 9,
    // and sixteen string quotes. All strings remain below the 32768-unit cap.
    Require(cost >= 100 && unit.length == 1 && unitCost > 0, @"invalid boundary construction");
    NSUInteger units = (cost - 100) / unitCost, remainder = (cost - 100) % unitCost;
    NSMutableArray *parts = [NSMutableArray array];
    for(NSUInteger index = 0; index < 8; index++)
    {
        NSUInteger count = units / 8 + (index < units % 8 ? 1 : 0);
        NSString *part = [@"" stringByPaddingToLength:count withString:unit startingAtIndex:0];
        if(index == 0 && remainder)
            part = [part stringByAppendingString:[@"" stringByPaddingToLength:remainder withString:@"x" startingAtIndex:0]];
        Require(part.length <= 32768, @"boundary string exceeds original transport limit");
        [parts addObject:part];
    }
    return @{@"n": number, @"p": parts};
}

static NSDictionary *WriteStructureBoundaryCase(NSString *name, NSNumber *number, NSUInteger cost,
    NSString *unit, NSUInteger unitCost)
{
    NSString *directory = TempDirectory();
    @try {
        NSDictionary *raw = TraceStructureBoundaryRaw(number, cost, unit, unitCost);
        NSDictionary *parent = @{@"complete": @YES, @"snapshotStructure": raw};
        NSData *rawBytes = [NSJSONSerialization dataWithJSONObject:raw options:NSJSONWritingSortedKeys error:NULL];
        NSData *parentBytes = [NSJSONSerialization dataWithJSONObject:parent options:NSJSONWritingSortedKeys error:NULL];
        BOOL eligible = cost >= 1024 && cost <= 262144;
        Require(rawBytes != nil && rawBytes.length <= cost, @"logical cost must bound the actual native rendering");
        // These accepted min-boundary cases deliberately have no eligible
        // whole source. Raw eligibility must therefore be independent of it.
        if(cost == 1024 || cost == 1025)
            Require(parentBytes.length < 1024, @"minimum case must exercise a sub-1KiB inline parent");
        PGObservationTrace *writer = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"structure-boundary"];
        [writer recordKind:@"fact" payload:@{@"frame": parent} uptime:100];
        [writer recordKind:@"fact" payload:@{@"snapshot": parent} uptime:101];
        [writer finishAt:102];
        Require(writer.complete, @"boundary fixture writer must finish without gaps");
        NSString *text = [NSString stringWithContentsOfFile:writer.filePath encoding:NSUTF8StringEncoding error:NULL];
        NSMutableArray *wire = [NSMutableArray array];
        for(NSString *line in [text componentsSeparatedByString:@"\n"])
            if(line.length) [wire addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
        Require(wire.count == 4, @"boundary writer changed the original record count");
        Require(wire[2][@"payload_references"] == nil, @"cross-field target must not use a whole-payload reference");
        NSDictionary *reference = wire[2][@"structure_references"][@"snapshot"];
        if(eligible)
            Require([reference isEqual:@{@"run_id": wire[0][@"run_id"], @"sequence": @2, @"field": @"frame"}] &&
                wire[2][@"payload"][@"snapshot"][@"snapshotStructure"] == nil, @"eligible boundary must reference the actual inline source");
        else
            Require(wire[2][@"structure_references"] == nil &&
                wire[2][@"payload"][@"snapshot"][@"snapshotStructure"] != nil, @"ineligible boundary must remain inline");
        NSArray *logical = TraceStructureDecode(wire);
        Require(logical.count == 4 && [logical[1][@"payload"][@"frame"] isEqual:parent] &&
            [logical[2][@"payload"][@"snapshot"] isEqual:parent], @"native boundary expansion changed the original facts");
        return @{@"name": name, @"logical_cost": @(cost), @"expected_eligible": @(eligible),
            @"input_number_objc_type": [NSString stringWithUTF8String:number.objCType],
            @"source_structure_bytes": @(rawBytes.length), @"source_parent_bytes": @(parentBytes.length),
            @"source_parent_below_whole_minimum": @(parentBytes.length < 1024), @"wire": wire, @"logical": logical};
    } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}

static NSDictionary *StructureWholeBoundaryWriterReport(void)
{
    NSString *directory = TempDirectory();
    @try {
        NSMutableDictionary *raw = [TraceRawStructure(@"g") mutableCopy];
        NSMutableDictionary *root = [raw[@"nodes"][0] mutableCopy];root[@"childCount"] = @1;
        raw[@"nodes"] = @[root,raw[@"nodes"][1]];
        NSDictionary *first = @{@"complete":@YES,@"nodes":@[],@"pageName":[@"/" stringByPaddingToLength:321 withString:@"/" startingAtIndex:0],
            @"outside":@NO,@"failure":NSNull.null,@"elapsedMillis":@1,@"snapshotStructure":raw};
        NSMutableDictionary *second = [first mutableCopy];second[@"elapsedMillis"] = @2;
        Require([PGObservationTrace snapshotFromFields:first error:NULL] &&
            [PGObservationTrace snapshotFromFields:second error:NULL], @"whole source boundary needs semantically valid snapshots");
        PGObservationTrace *writer = [[PGObservationTrace alloc] initWithDirectory:directory taskID:@"whole-boundary"];
        for(NSDictionary *snapshot in @[first,second,second])
            [writer recordKind:@"fact" payload:@{@"snapshot":snapshot} uptime:100];
        [writer finishAt:101];
        NSString *text=[NSString stringWithContentsOfFile:writer.filePath encoding:NSUTF8StringEncoding error:NULL];
        NSMutableArray *wire=[NSMutableArray array];
        for(NSString *line in [text componentsSeparatedByString:@"\n"])
            if(line.length) [wire addObject:[NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:NULL]];
        Require(writer.complete && wire.count==5 && wire[2][@"structure_references"] &&
            [wire[3][@"payload_references"][@"snapshot"][@"sequence"] isEqual:@3], @"actual writer must exercise nested then whole reference");
        NSArray *logical=TraceStructureDecode(wire);
        Require(logical.count==5 && [logical[3][@"payload"][@"snapshot"] isEqual:second], @"whole reference changed snapshot facts");
        return @{@"wire":wire,@"logical":logical};
    } @finally { [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL]; }
}

static NSDictionary *StructureReferenceBoundaryWriterReport(void)
{
    NSMutableArray *cases = [NSMutableArray array];
    for(NSDictionary *numeric in @[@{@"name": @"integer", @"value": @1}, @{@"name": @"float", @"value": @1.0}])
    {
        for(NSNumber *cost in @[@1023, @1024, @1025])
            [cases addObject:WriteStructureBoundaryCase([NSString stringWithFormat:@"ascii_%@_%@", numeric[@"name"], cost],
                numeric[@"value"], cost.unsignedIntegerValue, @"x", 1)];
        for(NSNumber *cost in @[@262143, @262144, @262145])
            [cases addObject:WriteStructureBoundaryCase([NSString stringWithFormat:@"slash_%@_%@", numeric[@"name"], cost],
                numeric[@"value"], cost.unsignedIntegerValue, @"/", 2)];
    }
    unichar nul = 0;
    NSArray *escapes = @[@{@"name": @"quote", @"unit": @"\"", @"cost": @2},
        @{@"name": @"backslash", @"unit": @"\\", @"cost": @2},
        @{@"name": @"control_newline", @"unit": @"\n", @"cost": @6},
        @{@"name": @"control_nul", @"unit": [NSString stringWithCharacters:&nul length:1], @"cost": @6},
        @{@"name": @"u2028", @"unit": @"\u2028", @"cost": @6},
        @{@"name": @"u2029", @"unit": @"\u2029", @"cost": @6}];
    for(NSDictionary *escape in escapes)
        for(NSNumber *cost in @[@262144, @262145])
            [cases addObject:WriteStructureBoundaryCase([NSString stringWithFormat:@"%@_%@", escape[@"name"], cost],
                @1.0, cost.unsignedIntegerValue, escape[@"unit"], [escape[@"cost"] unsignedIntegerValue])];
    return @{@"passed": @YES, @"fixture_provenance": @"Actual native writer on host-constructed opaque JSON; transport-only, not UI or device execution.",
        @"scope": @"1/1.0 at min-1/min/min+1; slash at cap-1/cap/cap+1; quote, backslash, controls and U2028/U2029 at cap/cap+1. Number input kinds are named because JSON rendering may normalize 1.0 to 1.",
        @"cases": cases, @"whole_boundary":StructureWholeBoundaryWriterReport()};
}
