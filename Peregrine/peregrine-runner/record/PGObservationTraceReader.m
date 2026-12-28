#import "PGObservationTraceReader.h"
#import "PGObservationTraceCodec.h"

@implementation PGObservationTraceReader
{
    NSUInteger _sequence;
    NSUInteger _recordLimit;
    NSInteger _version;
    NSString *_taskID, *_runID;
    BOOL _ended, _failed;
    BOOL _structurePayload;
    NSMutableDictionary<NSString *, NSDictionary *> *_sources;
    NSDictionary *_structureSource;
}

+ (NSArray<NSDictionary *> *)recordsFromFile:(NSString *)path error:(NSError **)error
{
    NSError *failure = nil;
    @try {
        NSString *directory = path.stringByDeletingLastPathComponent;
        NSString *manifestPath = [directory stringByAppendingPathComponent:PGTraceManifestName];
        struct stat status;
        BOOL multipart = [path.lastPathComponent isEqual:PGTraceSegmentName(1)] &&
            lstat(manifestPath.fileSystemRepresentation, &status) == 0;
        NSDictionary *manifest = nil;
        if(multipart)
        {
            NSData *bytes = PGTraceReadFile(manifestPath, PGTraceManifestLimit, &failure);
            manifest = bytes ? PGTraceReadJSON(bytes, &failure) : nil;
            if(!PGTraceValidManifest(manifest) || ![path.lastPathComponent isEqual:PGTraceSegmentName(1)])
            { PGTraceError(&failure, @"invalid_segment_manifest"); return nil; }
        }
        NSArray *segments = multipart ? manifest[@"segments"] : @[@{@"name": path.lastPathComponent}];
        PGObservationTraceReader *decoder = [self new];
        decoder->_recordLimit = multipart ? PGTraceCountLimit * PGTraceSegmentLimit : PGTraceCountLimit;
        NSMutableArray *records = [NSMutableArray array];
        NSDictionary *footer = nil;
        for(NSDictionary *segment in segments)
        {
            @autoreleasepool {
            NSData *data = PGTraceReadFile([directory stringByAppendingPathComponent:segment[@"name"]], PGTraceFileLimit, &failure);
            if(!data) return nil;
            if(multipart)
            {
                CC_SHA256_CTX digest; CC_SHA256_Init(&digest); CC_SHA256_Update(&digest, data.bytes, (CC_LONG)data.length);
                if(data.length != [segment[@"bytes"] unsignedIntegerValue] || ![PGTraceDigest(digest) isEqual:segment[@"sha256"]])
                { PGTraceError(&failure, @"segment_size_or_digest_mismatch"); return nil; }
            }
            const unsigned char *bytes = data.bytes;
            NSUInteger start = 0, count = 0;
            for(NSUInteger cursor = 0; cursor < data.length; cursor++)
            {
                if(bytes[cursor] != '\n') continue;
                @autoreleasepool {
                NSUInteger length = cursor - start;
                if(length == 0 || length + 1 > PGTraceRecordLimit || ++count > PGTraceCountLimit)
                { PGTraceError(&failure, @"empty_record_or_segment_record_budget"); return nil; }
                NSData *line = [NSData dataWithBytes:bytes + start length:length]; start = cursor + 1;
                NSDictionary *wire = PGTraceReadJSON(line, &failure);
                NSDictionary *logical = [decoder decodeRecord:wire error:&failure];
                if(!logical) return nil;
                if(records.count == 0)
                {
                    NSDictionary *payload = wire[@"payload"];
                    BOOL declaration = payload[@"storage_version"] != nil || payload[@"segment_manifest"] != nil;
                    if(declaration != multipart || (multipart &&
                       (![wire[@"trace_version"] isEqual:@2] || !PGTraceInteger(payload[@"storage_version"]) ||
                        [payload[@"storage_version"] integerValue] != 1 || ![payload[@"segment_manifest"] isEqual:PGTraceManifestName])))
                    { PGTraceError(&failure, @"missing_manifest_or_storage_declaration"); return nil; }
                }
                if(multipart && (![wire[@"task_id"] isEqual:manifest[@"task_id"]] || ![wire[@"run_id"] isEqual:manifest[@"run_id"]] ||
                    [wire[@"sequence"] unsignedIntegerValue] != [segment[@"first_sequence"] unsignedIntegerValue] + count - 1))
                { PGTraceError(&failure, @"segment_run_task_or_sequence_mismatch"); return nil; }
                if([logical[@"kind"] isEqual:@"trace_end"]) footer = logical[@"payload"];
                [records addObject:logical];
                }
            }
            if(start != data.length || (multipart && count != [segment[@"records"] unsignedIntegerValue]))
            { PGTraceError(&failure, @"partial_record_or_segment_count_mismatch"); return nil; }
            }
        }
        if(!decoder->_ended) { PGTraceError(&failure, @"missing_footer"); return nil; }
        if(multipart && (!PGTraceBoolean(footer[@"complete"]) || ![footer[@"complete"] isEqual:manifest[@"complete"]] ||
            records.count != [manifest[@"records"] unsignedIntegerValue]))
        { PGTraceError(&failure, @"storage_completion_or_record_count_mismatch"); return nil; }
        return [records copy];
    } @catch(NSException *exception) { PGTraceError(&failure, @"trace_file_decoding_exception"); return nil; }
    @finally { if(error) *error = failure; }
}

- (NSDictionary *)decodeRecord:(id)record error:(NSError **)error
{
    @try {
        NSString *reason = nil;
        NSDictionary *frozen = PGTraceFreeze(record, &reason);
        if(_failed || _ended || !frozen || _sequence >= (_recordLimit ?: PGTraceCountLimit) ||
           !PGTraceInteger(frozen[@"sequence"]) || [frozen[@"sequence"] unsignedIntegerValue] != _sequence + 1 ||
           !PGTraceInteger(frozen[@"trace_version"]) ||
           !PGTraceString(frozen[@"task_id"]) || ![frozen[@"task_id"] length] ||
           !PGTraceString(frozen[@"kind"]) || ![frozen[@"kind"] length] ||
           !PGTraceNumber(frozen[@"uptime"]) || [frozen[@"uptime"] doubleValue] < 0 ||
           ![frozen[@"payload"] isKindOfClass:NSDictionary.class])
        { PGTraceError(error, @"invalid_transport_envelope_or_sequence"); _failed = YES; return nil; }
        NSInteger version = [frozen[@"trace_version"] integerValue];
        BOOL first = _sequence == 0;
        NSString *kind = frozen[@"kind"];
        NSDictionary *payload = frozen[@"payload"];
        if((payload[@"storage_version"] || payload[@"segment_manifest"]) &&
           (!first || version != 2 || !PGTraceInteger(payload[@"storage_version"]) ||
            [payload[@"storage_version"] integerValue] != 1 || ![payload[@"segment_manifest"] isEqual:PGTraceManifestName]))
        { PGTraceError(error, @"invalid_storage_declaration"); _failed = YES; return nil; }
        if(payload[@"structure_payload_version"] &&
           (!first || version != 2 || !PGTraceInteger(payload[@"structure_payload_version"]) ||
            [payload[@"structure_payload_version"] integerValue] != 1))
        { PGTraceError(error, @"invalid_structure_payload_declaration"); _failed = YES; return nil; }
        if((version != 1 && version != 2) || (!first && version != _version) ||
           (first ? ![kind isEqual:@"trace_header"] : [kind isEqual:@"trace_header"]) ||
           (!first && ![frozen[@"task_id"] isEqual:_taskID]))
        { PGTraceError(error, @"mixed_transport_version_task_or_header"); _failed = YES; return nil; }
        if(first && (!PGTraceInteger(payload[@"trace_version"]) || [payload[@"trace_version"] integerValue] != version ||
                     ![payload[@"taskID"] isEqual:frozen[@"task_id"]]))
        { PGTraceError(error, @"invalid_transport_header"); _failed = YES; return nil; }
        if([kind isEqual:@"trace_end"] && (!PGTraceBoolean(payload[@"complete"]) ||
           (payload[@"rejected_records"] && (!PGTraceInteger(payload[@"rejected_records"]) ||
            [payload[@"rejected_records"] integerValue] < 0))))
        { PGTraceError(error, @"invalid_transport_footer"); _failed = YES; return nil; }
        if(version == 1)
        {
            if(frozen[@"run_id"] || frozen[@"payload_references"] || frozen[@"structure_references"] || payload[@"payload_codec"])
            { PGTraceError(error, @"references_require_v2"); _failed = YES; return nil; }
        }
        else
        {
            NSArray *keys = @[@"sequence", @"trace_version", @"task_id", @"run_id", @"kind", @"uptime", @"payload"];
            if(frozen[@"payload_references"]) keys = [keys arrayByAddingObject:@"payload_references"];
            if(frozen[@"structure_references"]) keys = [keys arrayByAddingObject:@"structure_references"];
            if(!PGTraceKeys(frozen, keys) || !PGTraceString(frozen[@"run_id"]) ||
               ![frozen[@"run_id"] length] || [frozen[@"run_id"] length] > 128 ||
               (!first && ![frozen[@"run_id"] isEqual:_runID]) ||
               (first && ![payload[@"payload_codec"] isEqual:PGTracePayloadCodec]))
            { PGTraceError(error, @"invalid_transport_run_or_codec"); _failed = YES; return nil; }
            if([kind isEqual:@"trace_end"] && (!PGTraceInteger(payload[@"trace_version"]) ||
                [payload[@"trace_version"] integerValue] != 2))
            { PGTraceError(error, @"invalid_transport_footer_version"); _failed = YES; return nil; }
        }
        NSMutableDictionary *logicalPayload = [payload mutableCopy];
        id references = frozen[@"payload_references"];
        if(references && (![references isKindOfClass:NSDictionary.class] || [references count] == 0 ||
                          [references count] > 2 || first || [kind isEqual:@"trace_end"]))
        { PGTraceError(error, @"invalid_payload_references"); _failed = YES; return nil; }
        for(NSString *key in references)
        {
            NSDictionary *reference = references[key], *source = _sources[key];
            if(![@[@"frame", @"snapshot"] containsObject:key] || payload[key] ||
               !PGTraceKeys(reference, @[@"run_id", @"sequence"]) ||
               ![reference[@"run_id"] isEqual:frozen[@"run_id"]] ||
               !PGTraceInteger(reference[@"sequence"]) || [reference[@"sequence"] integerValue] <= 0 ||
               [reference[@"sequence"] unsignedIntegerValue] > _sequence || !source ||
               ![reference[@"sequence"] isEqual:source[@"sequence"]])
            { PGTraceError(error, @"missing_cross_run_or_stale_payload_source"); _failed = YES; return nil; }
            // Share immutable source graphs; materializing every reference in
            // ReadRecords would multiply a 32MiB file into tens of GiB.
            logicalPayload[key] = source[@"value"];
        }
        id structureReferences = frozen[@"structure_references"];
        if(structureReferences && (!_structurePayload || first || [kind isEqual:@"trace_end"] ||
           ![structureReferences isKindOfClass:NSDictionary.class] || [structureReferences count] == 0 ||
           [structureReferences count] > 2))
        { PGTraceError(error, @"invalid_structure_references_or_capability"); _failed = YES; return nil; }
        for(NSString *key in structureReferences)
        {
            NSDictionary *reference = structureReferences[key];
            id parent = payload[key];
            if(![@[@"frame", @"snapshot"] containsObject:key] || references[key] ||
               ![parent isKindOfClass:NSDictionary.class] || !PGTraceBoolean(parent[@"complete"]) ||
               ![parent[@"complete"] boolValue] || parent[@"snapshotStructure"] ||
               !PGTraceKeys(reference, @[@"run_id", @"sequence", @"field"]) ||
               ![reference[@"run_id"] isEqual:frozen[@"run_id"]] ||
               !PGTraceInteger(reference[@"sequence"]) || [reference[@"sequence"] integerValue] <= 0 ||
               [reference[@"sequence"] unsignedIntegerValue] > _sequence ||
               ![@[@"frame", @"snapshot"] containsObject:reference[@"field"]] || !_structureSource ||
               ![reference[@"sequence"] isEqual:_structureSource[@"sequence"]] ||
               ![reference[@"field"] isEqual:_structureSource[@"field"]])
            { PGTraceError(error, @"missing_cross_run_stale_or_invalid_structure_source"); _failed = YES; return nil; }
            NSMutableDictionary *restored = [parent mutableCopy];
            restored[@"snapshotStructure"] = _structureSource[@"value"];
            logicalPayload[key] = [restored copy];
        }
        // Even a tiny reference must not reconstruct an oversized original
        // record. Use the full v2 envelope for exactly the writer's bound.
        NSMutableDictionary *expanded = [frozen mutableCopy];
        expanded[@"payload"] = logicalPayload;
        [expanded removeObjectForKey:@"payload_references"];
        [expanded removeObjectForKey:@"structure_references"];
        if(!PGTraceFreeze(expanded, &reason))
        { PGTraceError(error, @"expanded_record_size_budget"); _failed = YES; return nil; }
        if(first)
        {
            _version = version; _taskID = frozen[@"task_id"]; _runID = frozen[@"run_id"];
            _structurePayload = payload[@"structure_payload_version"] != nil;
            _sources = [NSMutableDictionary dictionary];
        }
        // Inline containers may use a nested structure reference, but retain a
        // bounded, fully expanded value. Whole-payload references never seed.
        if(version == 2)
            for(NSString *key in @[@"frame", @"snapshot"])
            {
                NSData *bytes = payload[key] ? PGTraceReusableBytes(logicalPayload[key], _structurePayload) : nil;
                if(bytes) _sources[key] = @{@"bytes": bytes, @"value": logicalPayload[key], @"sequence": frozen[@"sequence"]};
                // Read only original inline structure, never either kind of
                // reference. Fixed frame/snapshot order selects the last one.
                NSData *structureBytes = _structurePayload ?
                    PGTraceReusableStructureBytes(payload[key]) : nil;
                if(structureBytes) _structureSource = @{@"bytes": structureBytes, @"value": payload[key][@"snapshotStructure"],
                    @"sequence": frozen[@"sequence"], @"field": key};
            }
        _sequence++;
        _ended = [kind isEqual:@"trace_end"];
        if(version == 2)
        {
            expanded[@"trace_version"] = @1;
            [expanded removeObjectForKey:@"run_id"];
            if(first || _ended) logicalPayload[@"trace_version"] = @1;
            if(first) [logicalPayload removeObjectsForKeys:@[@"payload_codec", @"storage_version", @"segment_manifest", @"structure_payload_version"]];
        }
        return [expanded copy];
    } @catch(NSException *exception) {
        _failed = YES; PGTraceError(error, @"transport_decoding_exception"); return nil;
    }
}
@end
