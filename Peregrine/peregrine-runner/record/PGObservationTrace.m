#import "PGObservationTrace.h"
#import "PGObservationTraceCodec.h"

@interface PGObservationTrace ()
@property (nonatomic, copy, readwrite) NSString *filePath;
@property (nonatomic, assign, readwrite) BOOL complete;
@property (nonatomic, copy, readwrite, nullable) NSString *lastGateCallID;
@end

@implementation PGObservationTrace
{
    int _descriptor;
    NSUInteger _bytes, _records, _sequence, _rejected;
    NSUInteger _segmentIndex, _segmentLimit, _segmentFirst;
    NSString *_directory;
    NSMutableArray<NSDictionary *> *_closedSegments;
    CC_SHA256_CTX _digest;
    BOOL _publishSegment;
    BOOL _finished, _exhausted;
    NSString *_gate, *_callID, *_taskID, *_runID;
    NSMutableDictionary<NSString *, NSDictionary *> *_payloadSources;
    NSDictionary *_structureSource;
    NSMapTable<PGStepSnapshot *, NSString *> *_snapshotIDs;
}

+ (NSDictionary *)frameForScreen:(PGStepScreen *)screen
{
    @try {
        if(![screen isKindOfClass:PGStepScreen.class]) return PGTraceRejected(@"invalid_screen");
        NSUInteger count = 0, remaining = PGTraceRecordLimit;
        NSString *reason = nil;
        NSMutableDictionary *frame = [NSMutableDictionary dictionary];
        NSArray *values = @[screen.observationID ?: NSNull.null, screen.source ?: NSNull.null, screen.activity ?: NSNull.null];
        NSArray *names = @[@"observationID", @"source", @"activity"];
        for(NSUInteger i = 0; i < names.count; i++)
        {
            id value = values[i] == NSNull.null ? NSNull.null : PGTraceStringField(values[i], &remaining, &reason);
            if(!value) return PGTraceRejected(reason);
            frame[names[i]] = value;
        }
        id nodes = PGTraceEncodeNodes(screen.nodes, 1, &count, &remaining, &reason);
        if(!nodes) return PGTraceRejected(reason);
        id pixelNodes = PGTraceEncodeNodes(screen.pixelNodes, 1, &count, &remaining, &reason);
        if(!pixelNodes) return PGTraceRejected(reason);
        if(screen.treeIntegrity != nil)
        {
            if(![screen.treeIntegrity isKindOfClass:PGTreeIntegrity.class])
                return PGTraceRejected(@"invalid_tree_integrity");
            NSDictionary *fields = screen.treeIntegrity.fields;
            if(![PGTreeIntegrity integrityFromFields:fields])
                return PGTraceRejected(@"invalid_tree_integrity");
            frame[@"treeIntegrity"] = fields;
        }
        if(screen.snapshotStructure != nil)
        {
            if(![screen.snapshotStructure isKindOfClass:PGSnapshotStructure.class]) return PGTraceRejected(@"invalid_snapshot_structure");
            frame[@"snapshotStructure"]=screen.snapshotStructure.fields;
        }
        frame[@"complete"] = @YES;
        frame[@"captureStartedAt"] = @(screen.captureStartedAt);
        frame[@"screenSize"] = @[@(screen.screenSize.width), @(screen.screenSize.height)];
        frame[@"pixelSize"] = @[@(screen.pixelSize.width), @(screen.pixelSize.height)];
        frame[@"nodes"] = nodes;
        frame[@"pixelNodes"] = pixelNodes;
        frame[@"fingerprint"] = [NSString stringWithFormat:@"%016llx", (unsigned long long)screen.fingerprint];
        frame[@"outside"] = @(screen.outside);
        frame[@"hierarchyInspected"] = @(screen.hierarchyInspected);
        frame[@"hierarchyUnread"] = @(screen.hierarchyUnread);
        frame[@"usePoints"] = @(screen.usePoints);
        frame[@"correctionDone"] = @(screen.correctionDone);
        NSDictionary *frozen = PGTraceFreeze(frame, &reason);
        // The encoder makes the same strict promise the decoder enforces.
        NSError *error = nil;
        if(!frozen || ![self screenFromFrame:frozen error:&error]) return PGTraceRejected(reason ?: error.localizedDescription);
        return frozen;
    } @catch(NSException *exception) {
        return PGTraceRejected(@"frame_encoding_exception");
    }
}

+ (PGStepScreen *)screenFromFrame:(id)input error:(NSError **)error
{
    if(error) *error = nil;
    @try {
        NSString *reason = nil;
        NSDictionary *frame = PGTraceFreeze(input, &reason);
        NSArray *keys = @[@"complete", @"observationID", @"captureStartedAt", @"source",
            @"screenSize", @"pixelSize", @"nodes", @"pixelNodes", @"activity", @"fingerprint", @"outside",
            @"hierarchyInspected", @"hierarchyUnread", @"usePoints", @"correctionDone"];
        BOOL reported = frame[@"treeIntegrity"] != nil;
        if(reported) keys = [keys arrayByAddingObject:@"treeIntegrity"];
        PGTreeIntegrity *integrity = reported ? [PGTreeIntegrity integrityFromFields:frame[@"treeIntegrity"]] : nil;
        BOOL rawReported=frame[@"snapshotStructure"]!=nil;
        if(rawReported) keys=[keys arrayByAddingObject:@"snapshotStructure"];
        PGSnapshotStructure *rawStructure=rawReported ? [PGSnapshotStructure structureFromFields:frame[@"snapshotStructure"]] : nil;
        BOOL valid = frame && PGTraceKeys(frame, keys) && (!reported || integrity != nil) && (!rawReported || rawStructure!=nil);
        if(valid)
        {
            valid = PGTraceBoolean(frame[@"complete"]) && [frame[@"complete"] boolValue] &&
                PGTraceNumber(frame[@"captureStartedAt"]) && PGTraceTuple(frame[@"screenSize"], 2, NO) &&
                PGTraceTuple(frame[@"pixelSize"], 2, NO);
            for(NSString *key in @[@"observationID", @"source", @"activity"])
                valid = valid && PGTraceNullableString(frame[key]);
            for(NSString *key in @[@"outside", @"hierarchyInspected", @"hierarchyUnread", @"usePoints", @"correctionDone"])
                valid = valid && PGTraceBoolean(frame[key]);
        }
        NSString *fingerprint = frame[@"fingerprint"];
        uint64_t hash = 0;
        if(!PGTraceString(fingerprint) || fingerprint.length != 16) valid = NO;
        if(valid) for(NSUInteger i = 0; i < 16; i++)
        {
            unichar ch = [fingerprint characterAtIndex:i];
            if(ch >= 'A' && ch <= 'F') ch += 'a' - 'A';
            if(!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) { valid = NO; break; }
            hash = (hash << 4) | (uint64_t)(ch <= '9' ? ch - '0' : ch - 'a' + 10);
        }
        NSUInteger count = 0;
        NSArray *nodes = nil, *pixelNodes = nil;
        if(!valid || !PGTraceDecodeNodes(frame[@"nodes"], 1, &count, &nodes, &reason) ||
           !PGTraceDecodeNodes(frame[@"pixelNodes"], 1, &count, &pixelNodes, &reason))
        {
            PGTraceError(error, reason ?: @"invalid_or_incomplete_frame");
            return nil;
        }
        PGStepScreen *screen = [[PGStepScreen alloc] init];
        screen.observationID = frame[@"observationID"] == NSNull.null ? nil : frame[@"observationID"];
        screen.source = frame[@"source"] == NSNull.null ? nil : frame[@"source"];
        screen.activity = frame[@"activity"] == NSNull.null ? nil : frame[@"activity"];
        screen.captureStartedAt = [frame[@"captureStartedAt"] doubleValue];
        NSArray *size = frame[@"screenSize"], *pixels = frame[@"pixelSize"];
        screen.screenSize = CGSizeMake([size[0] doubleValue], [size[1] doubleValue]);
        screen.pixelSize = CGSizeMake([pixels[0] doubleValue], [pixels[1] doubleValue]);
        screen.nodes = nodes;
        screen.pixelNodes = pixelNodes;
        screen.fingerprint = hash;
        screen.outside = [frame[@"outside"] boolValue];
        screen.hierarchyInspected = [frame[@"hierarchyInspected"] boolValue];
        screen.hierarchyUnread = [frame[@"hierarchyUnread"] boolValue];
        screen.usePoints = [frame[@"usePoints"] boolValue];
        screen.correctionDone = [frame[@"correctionDone"] boolValue];
        screen.treeIntegrity = integrity;
        screen.snapshotStructure=rawStructure;
        return screen;
    } @catch(NSException *exception) {
        PGTraceError(error, @"frame_decoding_exception");
        return nil;
    }
}

+ (NSDictionary *)fieldsForSnapshot:(PGStepSnapshot *)snapshot
{
    @try {
        if(![snapshot isKindOfClass:PGStepSnapshot.class]) return PGTraceRejected(@"invalid_snapshot");
        if(snapshot.navigationOnly == nil && (snapshot.sourceObservationID != nil || snapshot.bodyAvailable))
            return PGTraceRejected(@"partial_snapshot_structure");
        NSString *reason = nil;
        NSUInteger count = 0, remaining = PGTraceRecordLimit;
        id nodes = PGTraceEncodeNodes(snapshot.nodes, 1, &count, &remaining, &reason);
        id page = PGTraceStringField(snapshot.pageName, &remaining, &reason);
        id failure = PGTraceStringField(snapshot.failure, &remaining, &reason);
        if(!nodes || !page || !failure) return PGTraceRejected(reason);
        NSMutableDictionary *contents = [@{@"complete": @YES, @"nodes": nodes, @"pageName": page,
            @"outside": @(snapshot.outside), @"failure": failure, @"elapsedMillis": @(snapshot.elapsedMillis)} mutableCopy];
        if(snapshot.navigationOnly != nil)
        {
            contents[@"structureVersion"] = @1;
            contents[@"navigationOnly"] = snapshot.navigationOnly;
            contents[@"bodyAvailable"] = @(snapshot.bodyAvailable);
            contents[@"sourceObservationID"] = snapshot.sourceObservationID ?: NSNull.null;
        }
        if(snapshot.bodyTextPaths != nil)
        {
            contents[@"bodyTextVersion"] = @1;
            contents[@"bodyTextPaths"] = snapshot.bodyTextPaths;
        }
        if(snapshot.structure!=nil)
        {
            if(![snapshot.structure isKindOfClass:PGSnapshotStructure.class]) return PGTraceRejected(@"invalid_snapshot_structure");
            contents[@"snapshotStructure"]=snapshot.structure.fields;
        }
        NSDictionary *fields = PGTraceFreeze(contents, &reason);
        if(!fields || ![self snapshotFromFields:fields error:NULL]) return PGTraceRejected(reason ?: @"invalid_snapshot");
        return fields;
    } @catch(NSException *exception) {
        return PGTraceRejected(@"snapshot_encoding_exception");
    }
}

+ (PGStepSnapshot *)snapshotFromFields:(id)input error:(NSError **)error
{
    if(error) *error = nil;
    @try {
        NSString *reason = nil;
        NSDictionary *fields = PGTraceFreeze(input, &reason);
        NSArray *nodes = nil;
        NSUInteger count = 0;
        BOOL structured = fields[@"structureVersion"] != nil || fields[@"navigationOnly"] != nil || fields[@"sourceObservationID"] != nil || fields[@"bodyAvailable"] != nil;
        NSMutableArray *keys = [NSMutableArray arrayWithArray:structured ? @[@"complete", @"nodes", @"pageName", @"outside", @"failure", @"elapsedMillis", @"structureVersion", @"navigationOnly", @"sourceObservationID", @"bodyAvailable"] : @[@"complete", @"nodes", @"pageName", @"outside", @"failure", @"elapsedMillis"]];
        BOOL bodyText = fields[@"bodyTextVersion"] != nil || fields[@"bodyTextPaths"] != nil;
        if(bodyText) [keys addObjectsFromArray:@[@"bodyTextVersion", @"bodyTextPaths"]];
        BOOL validBodyTextVersion = !bodyText || (PGTraceInteger(fields[@"bodyTextVersion"]) &&
            [fields[@"bodyTextVersion"] integerValue] == 1);
        BOOL validStructure = !structured || (PGTraceInteger(fields[@"structureVersion"]) && [fields[@"structureVersion"] integerValue] == 1 && PGTraceBoolean(fields[@"navigationOnly"]) && PGTraceBoolean(fields[@"bodyAvailable"]) && PGTraceNullableString(fields[@"sourceObservationID"]));
        BOOL rawReported=fields[@"snapshotStructure"]!=nil;
        if(rawReported) [keys addObject:@"snapshotStructure"];
        PGSnapshotStructure *rawStructure=rawReported ? [PGSnapshotStructure structureFromFields:fields[@"snapshotStructure"]] : nil;
        if(!PGTraceKeys(fields, keys) || !validStructure || !validBodyTextVersion ||
           (rawReported && rawStructure==nil) ||
           !PGTraceBoolean(fields[@"complete"]) || ![fields[@"complete"] boolValue] ||
           !PGTraceNullableString(fields[@"pageName"]) || !PGTraceNullableString(fields[@"failure"]) ||
           !PGTraceBoolean(fields[@"outside"]) || !PGTraceInteger(fields[@"elapsedMillis"]) ||
           !PGTraceDecodeNodes(fields[@"nodes"], 1, &count, &nodes, &reason) ||
           (bodyText && !PGTraceBodyTextPaths(fields[@"bodyTextPaths"], nodes)) || !PGTraceStructureJoins(rawStructure,nodes))
        {
            PGTraceError(error, reason ?: @"invalid_or_incomplete_snapshot");
            return nil;
        }
        PGStepSnapshot *snapshot = [[PGStepSnapshot alloc] init];
        snapshot.nodes = nodes;
        snapshot.pageName = fields[@"pageName"] == NSNull.null ? nil : fields[@"pageName"];
        snapshot.failure = fields[@"failure"] == NSNull.null ? nil : fields[@"failure"];
        snapshot.outside = [fields[@"outside"] boolValue];
        snapshot.elapsedMillis = [fields[@"elapsedMillis"] integerValue];
        snapshot.structure=rawStructure;
        if(bodyText) snapshot.bodyTextPaths = fields[@"bodyTextPaths"];
        if(structured)
        {
            snapshot.navigationOnly = fields[@"navigationOnly"];
            snapshot.bodyAvailable = [fields[@"bodyAvailable"] boolValue];
            snapshot.sourceObservationID = fields[@"sourceObservationID"] == NSNull.null ? nil : fields[@"sourceObservationID"];
        }
        return snapshot;
    } @catch(NSException *exception) {
        PGTraceError(error, @"snapshot_decoding_exception");
        return nil;
    }
}

+ (NSDictionary *)fieldsForOperate:(PGOperate *)operate
{
    if(operate == nil) return @{@"present": @NO};
    @try {
        if(![operate isKindOfClass:PGOperate.class]) return PGTraceRejected(@"invalid_operate");
        NSMutableDictionary *fields = [[operate dictionary] mutableCopy];
        if(!fields) return PGTraceRejected(@"invalid_operate_dictionary");
        fields[@"present"] = @YES;
        fields[@"queryIdentifier"] = operate.queryIdentifier ?: NSNull.null;
        fields[@"queryText"] = operate.queryText ?: NSNull.null;
        fields[@"exactTarget"] = @(operate.exactTarget);
        if(operate.preparedTapOffset != nil) fields[@"preparedTapOffset"] = operate.preparedTapOffset;
        fields[@"path"] = operate.path ?: NSNull.null;
        // Diagnostic provenance only. No command decoding or authorization here.
        fields[@"restartSource"] = operate.restartSource ?: NSNull.null;
        fields[@"restartID"] = operate.restartID ?: NSNull.null;
        fields[@"recoverySource"] = operate.recoverySource ?: NSNull.null;
        NSString *reason = nil;
        return PGTraceFreeze(fields, &reason) ?: PGTraceRejected(reason);
    } @catch(NSException *exception) {
        return PGTraceRejected(@"operate_encoding_exception");
    }
}

+ (NSDictionary *)fieldsForDecision:(PGOverlayDecision *)decision
{
    @try {
        if(![decision isKindOfClass:PGOverlayDecision.class]) return PGTraceRejected(@"invalid_decision");
        NSDictionary *operate = [self fieldsForOperate:decision.operate];
        if(operate[@"complete"] && ![operate[@"complete"] boolValue]) return PGTraceRejected(@"invalid_decision_operate");
        NSString *reason = nil;
        return PGTraceFreeze(@{@"action": @(decision.action), @"outcomeScene": decision.outcomeScene ?: NSNull.null,
            @"operate": operate}, &reason) ?: PGTraceRejected(reason);
    } @catch(NSException *exception) {
        return PGTraceRejected(@"decision_encoding_exception");
    }
}

// Plain init is inert. There is no singleton, registration or default recorder.
- (instancetype)init
{
    if((self = [super init]))
    {
        _descriptor = -1; _filePath = @""; _taskID = @""; _complete = NO;
        _runID = NSUUID.UUID.UUIDString;
        _payloadSources = [NSMutableDictionary dictionary];
        _snapshotIDs = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
            valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID
{
    return [self initWithDirectory:directory taskID:taskID segmentLimit:PGTraceSegmentLimit];
}

- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID segmentLimit:(NSUInteger)segmentLimit
{
    if((self = [self init]))
    {
        @try {
            if(![directory isKindOfClass:NSString.class] || directory.length == 0 || segmentLimit == 0 || segmentLimit > PGTraceSegmentLimit) return self;
            _directory = [directory copy]; _segmentLimit = segmentLimit; _segmentIndex = 1; _segmentFirst = 1;
            _closedSegments = [NSMutableArray array]; CC_SHA256_Init(&_digest);
            BOOL validTask = PGTraceString(taskID);
            _taskID = validTask ? [taskID copy] : @"";
            _filePath = [[directory stringByAppendingPathComponent:@"peregrine-observations.jsonl"] copy];
            NSError *error = nil;
            if(![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error]) return self;
            _descriptor = open(_filePath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
            if(_descriptor < 0) return self;
            _complete = YES;
            [self appendKind:@"trace_header" payload:@{@"trace_version": @2, @"payload_codec": PGTracePayloadCodec,
                @"taskID": validTask ? _taskID : NSNull.null, @"scope": @"normalized_inputs",
                @"structure_payload_version": @1,
                @"paywall_exit_version": @1,
                @"ad_visual_close_version": @1, @"storage_version": @1, @"segment_manifest": PGTraceManifestName}
                uptime:NSProcessInfo.processInfo.systemUptime reserved:NO];
            if(!validTask) [self gap:@"invalid_task_id" uptime:NSProcessInfo.processInfo.systemUptime];
            if(![self writeManifestComplete:NO]) [self gap:@"manifest_write_failure" uptime:NSProcessInfo.processInfo.systemUptime];
        } @catch(NSException *exception) {
            [self gap:@"initialization_exception" uptime:0];
        }
    }
    return self;
}

- (NSDictionary *)currentSegment
{
    return @{@"name": PGTraceSegmentName(_segmentIndex), @"bytes": @(_bytes), @"records": @(_records),
        @"first_sequence": @(_segmentFirst), @"last_sequence": @(_sequence), @"sha256": PGTraceDigest(_digest)};
}

- (BOOL)writeManifestComplete:(BOOL)complete
{
    if(!_directory || !_closedSegments) return NO;
    NSArray *segments = [_closedSegments arrayByAddingObject:[self currentSegment]];
    NSDictionary *manifest = @{@"trace_storage_version": @1, @"task_id": _taskID, @"run_id": _runID,
        @"complete": @(complete), @"records": @(_sequence), @"segments": segments};
    NSData *data = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:NULL];
    if(!data || data.length > PGTraceManifestLimit) return NO;
    NSString *path = [_directory stringByAppendingPathComponent:PGTraceManifestName];
    NSString *temporary = [path stringByAppendingFormat:@".%@.tmp", NSUUID.UUID.UUIDString];
    int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if(descriptor < 0) return NO;
    NSUInteger offset = 0;
    while(offset < data.length)
    {
        ssize_t written = write(descriptor, (const char *)data.bytes + offset, data.length - offset);
        if(written < 0 && errno == EINTR) continue;
        if(written <= 0) break;
        offset += (NSUInteger)written;
    }
    BOOL synced = offset == data.length && fsync(descriptor) == 0;
    if(close(descriptor) != 0) synced = NO;
    BOOL published = synced && rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    if(!published) unlink(temporary.fileSystemRepresentation);
    return published;
}

- (BOOL)rotateSegment
{
    if(_descriptor < 0 || _segmentIndex >= _segmentLimit || _records == 0 || fsync(_descriptor) != 0) return NO;
    NSString *path = [_directory stringByAppendingPathComponent:PGTraceSegmentName(_segmentIndex + 1)];
    // A stale or conflicting part is evidence failure, never silently replaced.
    int next = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if(next < 0) return NO;
    [_closedSegments addObject:[self currentSegment]];
    if(close(_descriptor) != 0) _complete = NO;
    _descriptor = next; _segmentIndex++; _segmentFirst = _sequence + 1;
    _bytes = 0; _records = 0; CC_SHA256_Init(&_digest);
    _publishSegment = YES;
    return YES;
}

- (void)dealloc
{
    // Abandonment must remain distinguishable from an explicit finish.
    if(_descriptor >= 0) close(_descriptor);
}

// A failed partial line is rolled back before any gap/footer is attempted.
- (BOOL)writeLine:(NSData *)data reserved:(BOOL)reserved
{
    NSUInteger byteLimit = PGTraceFileLimit - (reserved ? 0 : PGTraceTailReserve);
    if(_descriptor < 0 || data.length > PGTraceRecordLimit) return NO;
    BOOL capacity = _records >= PGTraceCountLimit - (reserved ? 0 : 2) ||
        _bytes > byteLimit || data.length > byteLimit - _bytes;
    if(capacity && (reserved || ![self rotateSegment])) return NO;
    NSUInteger offset = 0;
    while(offset < data.length)
    {
        ssize_t written = write(_descriptor, (const char *)data.bytes + offset, data.length - offset);
        if(written < 0 && errno == EINTR) continue;
        if(written <= 0)
        {
            _complete = NO;
            if(ftruncate(_descriptor, (off_t)_bytes) != 0 || lseek(_descriptor, (off_t)_bytes, SEEK_SET) < 0)
            {
                close(_descriptor); _descriptor = -1;
            }
            return NO;
        }
        offset += (NSUInteger)written;
    }
    _bytes += data.length;
    _records += 1;
    _sequence += 1;
    CC_SHA256_Update(&_digest, data.bytes, (CC_LONG)data.length);
    if(_publishSegment)
    {
        _publishSegment = NO;
        if(![self writeManifestComplete:NO]) { _complete = NO; return NO; }
    }
    return YES;
}

- (NSData *)lineForKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime
{
    return [self lineForKind:kind payload:payload references:nil structureReferences:nil uptime:uptime];
}

- (NSData *)lineForKind:(NSString *)kind payload:(NSDictionary *)payload references:(NSDictionary *)references
    structureReferences:(NSDictionary *)structureReferences uptime:(NSTimeInterval)uptime
{
    NSMutableDictionary *envelope = [@{@"sequence": @(_sequence + 1),
        @"trace_version": @2, @"task_id": _taskID, @"run_id": _runID,
        @"kind": kind, @"uptime": @(uptime), @"payload": payload} mutableCopy];
    if(references.count) envelope[@"payload_references"] = references;
    if(structureReferences.count) envelope[@"structure_references"] = structureReferences;
    NSData *json = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:NULL];
    if(!json || json.length + 1 > PGTraceRecordLimit) return nil;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

- (void)gap:(NSString *)reason uptime:(NSTimeInterval)uptime
{
    if(_finished) return;
    _complete = NO;
    _rejected += 1;
    if(_descriptor < 0 || _exhausted) return;
    @try {
        NSData *line = [self lineForKind:@"gap" payload:@{@"complete": @NO, @"reason": reason ?: @"invalid_input"}
            uptime:isfinite(uptime) ? uptime : 0];
        if(line && [self writeLine:line reserved:NO]) return;
        // Keep one final gap and a footer possible even after normal capacity.
        _exhausted = YES;
        if(line) [self writeLine:line reserved:YES];
    } @catch(NSException *exception) {
        _exhausted = YES;
    }
}

- (BOOL)appendKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime reserved:(BOOL)reserved
{
    if(_finished) return NO;
    if(_exhausted && !reserved) { _complete = NO; _rejected += 1; return NO; }
    if([kind isEqual:@"gap"] || [kind isEqual:@"capture_failure"]) _complete = NO;
    @try {
        NSString *reason = nil;
        NSDictionary *frozen = PGTraceFreeze(payload, &reason);
        if(!PGTraceString(kind) || kind.length == 0 || !isfinite(uptime) || !frozen)
        {
            [self gap:reason ?: @"invalid_record" uptime:uptime]; return NO;
        }
        NSString *rejection = PGTraceCodecRejection(frozen);
        if(rejection) [self gap:rejection uptime:uptime];
        // Validate the FULL original record before compression, so references
        // cannot bypass the original per-record limit or codec rejection.
        NSData *fullLine = [self lineForKind:kind payload:frozen uptime:uptime];
        if(!fullLine)
        { [self gap:@"record_size_budget" uptime:uptime]; return NO; }
        NSMutableDictionary *wire = [frozen mutableCopy], *references = [NSMutableDictionary dictionary];
        NSMutableDictionary *pending = [NSMutableDictionary dictionary];
        BOOL reusable = ![kind isEqual:@"trace_header"] && ![kind isEqual:@"trace_end"];
        for(NSString *key in @[@"frame", @"snapshot"])
        {
            NSData *bytes = reusable ? PGTraceReusableBytes(frozen[key], YES) : nil;
            if(!bytes) continue;
            NSDictionary *source = _payloadSources[key];
            if(source && bytes.length >= PGTraceReuseMinimum && [bytes isEqualToData:source[@"bytes"]])
            {
                references[key] = @{@"run_id": _runID, @"sequence": source[@"sequence"]};
                [wire removeObjectForKey:key];
            }
            else pending[key] = @{@"bytes": bytes};
        }
        NSMutableDictionary *structureReferences = [NSMutableDictionary dictionary];
        NSDictionary *pendingStructure = nil;
        for(NSString *key in @[@"frame", @"snapshot"])
        {
            // Whole references were removed first. Both fields compare with
            // the previously committed slot, never a source in this record.
            id parent = wire[key];
            NSData *bytes = reusable ? PGTraceReusableStructureBytes(parent) : nil;
            if(!bytes) continue;
            if(_structureSource && [bytes isEqualToData:_structureSource[@"bytes"]])
            {
                structureReferences[key] = @{@"run_id": _runID, @"sequence": _structureSource[@"sequence"],
                    @"field": _structureSource[@"field"]};
                NSMutableDictionary *compact = [parent mutableCopy];
                [compact removeObjectForKey:@"snapshotStructure"];
                wire[key] = [compact copy];
            }
            else pendingStructure = @{@"bytes": bytes, @"value": parent[@"snapshotStructure"], @"field": key};
        }
        NSData *line = references.count || structureReferences.count ?
            [self lineForKind:[kind copy] payload:wire references:references structureReferences:structureReferences uptime:uptime] : fullLine;
        if(!line || ![self writeLine:line reserved:reserved])
        {
            [self gap:line ? @"file_record_budget_or_write_failure" : @"record_size_budget" uptime:uptime];
            return NO;
        }
        // Never publish an unwritten or partially written source. Sequence is
        // assigned AFTER writeLine commits, including any intervening gap.
        for(NSString *key in pending)
            _payloadSources[key] = @{@"bytes": pending[key][@"bytes"], @"sequence": @(_sequence)};
        if(pendingStructure) _structureSource = @{@"bytes": pendingStructure[@"bytes"], @"value": pendingStructure[@"value"],
            @"sequence": @(_sequence), @"field": pendingStructure[@"field"]};
        return YES;
    } @catch(NSException *exception) {
        [self gap:@"recording_exception" uptime:uptime];
        return NO;
    }
}

- (void)recordKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        // Only this writer owns its completion markers. Other kinds are opaque.
        if([kind isEqual:@"trace_header"] || [kind isEqual:@"trace_end"])
        {
            [self gap:@"reserved_record_kind" uptime:uptime]; return;
        }
        [self appendKind:kind payload:payload uptime:uptime reserved:NO];
    }
}

- (void)recordScreen:(PGStepScreen *)screen stage:(NSString *)stage uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            [self appendKind:@"frame" payload:@{@"stage": stage ?: NSNull.null, @"frame": frame} uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"screen_recording_exception" uptime:uptime]; }
    }
}

- (void)beginGate:(NSString *)gate screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            if(_callID) [self gap:@"unclosed_gate_input" uptime:uptime];
            _callID = NSUUID.UUID.UUIDString;
            _lastGateCallID = [_callID copy];
            _gate = PGTraceString(gate) ? [gate copy] : @"";
            if(!PGTraceString(gate)) [self gap:@"invalid_gate" uptime:uptime];
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            [self appendKind:@"gate_input" payload:@{@"gate": _gate, @"call_id": _callID, @"frame": frame}
                uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"gate_input_exception" uptime:uptime]; }
    }
}

- (void)endGate:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            if(!_callID) [self gap:@"gate_result_without_input" uptime:uptime];
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            NSDictionary *fields = [PGObservationTrace fieldsForDecision:decision];
            [self appendKind:@"gate_result" payload:@{@"gate": _gate ?: @"", @"call_id": _callID ?: @"",
                @"decision": fields, @"outside_after": @(screen.outside), @"frame": frame} uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"gate_result_exception" uptime:uptime]; }
        @finally { _gate = nil; _callID = nil; }
    }
}

- (void)recordSnapshot:(PGStepSnapshot *)snapshot screen:(PGStepScreen *)screen reused:(BOOL)reused uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            BOOL valid = [fields[@"complete"] boolValue];
            NSString *identifier = snapshot ? [_snapshotIDs objectForKey:snapshot] : nil;
            if(reused && !identifier) [self gap:@"unrecorded_snapshot_reference" uptime:uptime];
            if(!reused && !identifier && valid) identifier = NSUUID.UUID.UUIDString;
            BOOL written = [self appendKind:@"snapshot" payload:@{@"snapshot": fields,
                @"snapshot_id": identifier ?: NSNull.null, @"observation_id": screen.observationID ?: NSNull.null,
                @"reused": @(reused), @"gate": _gate ?: @"", @"call_id": _callID ?: @""} uptime:uptime reserved:NO];
            // Only an actual, complete first-read record establishes a source.
            if(written && valid && !reused && identifier) [_snapshotIDs setObject:identifier forKey:snapshot];
        } @catch(NSException *exception) { [self gap:@"snapshot_recording_exception" uptime:uptime]; }
    }
}

- (void)finishAt:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        BOOL ended = NO;
        @try {
            if(_callID) [self gap:@"unfinished_gate" uptime:uptime];
            _gate = nil; _callID = nil;
            if(!isfinite(uptime)) { [self gap:@"invalid_finish_uptime" uptime:uptime]; uptime = 0; }
            // Synchronize before and after the completion marker. A failed final
            // synchronize removes that marker rather than leaving complete=true.
            if(_descriptor < 0 || fsync(_descriptor) != 0) [self gap:@"synchronize_failure" uptime:uptime];
            for(NSUInteger attempt = 0; attempt < 2 && _descriptor >= 0; attempt++)
            {
                NSUInteger before = _bytes, records = _records, sequence = _sequence;
                CC_SHA256_CTX beforeDigest = _digest;
                NSData *footer = [self lineForKind:@"trace_end" payload:@{@"trace_version": @2,
                    @"complete": @(_complete), @"rejected_records": @(_rejected)} uptime:uptime];
                if(!footer || ![self writeLine:footer reserved:YES])
                {
                    [self gap:@"footer_write_failure" uptime:uptime];
                    continue;
                }
                if(fsync(_descriptor) == 0) { ended = YES; break; }
                _complete = NO;
                if(ftruncate(_descriptor, (off_t)before) != 0 || lseek(_descriptor, (off_t)before, SEEK_SET) < 0) break;
                _bytes = before; _records = records; _sequence = sequence;
                _digest = beforeDigest;
                [self gap:@"final_synchronize_failure" uptime:uptime];
            }
            if(!ended) _complete = NO;
        } @catch(NSException *exception) { _complete = NO; }
        @finally {
            _finished = YES;
            if(_descriptor >= 0)
            {
                int descriptor = _descriptor; _descriptor = -1;
                if(close(descriptor) != 0)
                {
                    _complete = NO;
                    NSLog(@"observation trace final close failed errno %d", errno);
                }
            }
            // close() can report a delayed I/O failure even after fsync. Only
            // publish complete after closing the final data descriptor. If it
            // failed, a false manifest overrides any optimistic on-disk footer.
            @try { if(![self writeManifestComplete:ended && _complete]) _complete = NO; }
            @catch(NSException *exception) { _complete = NO; }
        }
    }
}
@end
