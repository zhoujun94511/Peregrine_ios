#import "PGEventLog.h"
#import "PGRecoveryLedger.h"
#import "PGObservationTrace.h"

@interface PGEventLog ()
@property (nonatomic, copy, readwrite) NSString *taskID;
@property (nonatomic, copy, readwrite) NSString *filePath;
@property (nonatomic, strong, readwrite) PGAnomalyTrail *anomalies;
@property (nonatomic, strong, readwrite) PGRecoveryLedger *recovery;
@property (atomic, strong, readwrite) PGObservationTrace *observationTrace;
@property (nonatomic, copy) NSString *directory;
@property (nonatomic, strong) NSDateFormatter *timestampFormatter;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, assign) NSInteger sequence;
@property (nonatomic, assign) BOOL reportedFailure;
@property (nonatomic, assign) NSInteger droppedEvents;
// Bounded async writer: events beyond the backlog cap are counted as dropped instead of queueing without limit.
@property (nonatomic, assign) NSUInteger pendingWrites;
// Set by -finish: a late event (pulse thread, gate) must not reopen the file handle and leak it.
@property (atomic, assign) BOOL finished;
@end

@implementation PGEventLog

- (instancetype)initWithDirectory:(NSString *)directory
{
    self = [super init];
    if(self != nil)
    {
        _directory = directory.length > 0 ? [directory copy] : [NSTemporaryDirectory() copy];
        _filePath = [_directory stringByAppendingPathComponent:@"peregrine-events.jsonl"];
        _queue = dispatch_queue_create("com.peregrine.eventlog", DISPATCH_QUEUE_SERIAL);
        _anomalies = [[PGAnomalyTrail alloc] init];
        _recovery = [[PGRecoveryLedger alloc] init];
        _timestampFormatter = [[NSDateFormatter alloc] init];
        _timestampFormatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        _timestampFormatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        _timestampFormatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
        NSDateFormatter *identifierFormatter = [[NSDateFormatter alloc] init];
        identifierFormatter.locale = _timestampFormatter.locale;
        identifierFormatter.timeZone = _timestampFormatter.timeZone;
        identifierFormatter.dateFormat = @"yyyyMMdd_HHmmss";
        _taskID = [NSString stringWithFormat:@"run_%@", [identifierFormatter stringFromDate:[NSDate date]]];
    }
    return self;
}

- (void)dealloc
{
    if(_handle != nil)
    {
        @try { [_handle closeFile]; }
        @catch(NSException *exception) {}
        _handle = nil;
    }
}

- (NSTimeInterval)currentUptime { return NSProcessInfo.processInfo.systemUptime; }
- (NSTimeInterval)traceUptimeForSite:(NSString *)site
{
    NSTimeInterval now = [self currentUptime];
    [self.observationTrace recordKind:@"clock" payload:@{@"site": site} uptime:now];
    return now;
}
- (void)enableObservationTrace
{
    @synchronized(self)
    {
        if(!self.observationTrace)
            self.observationTrace = [[PGObservationTrace alloc] initWithDirectory:self.directory taskID:self.taskID];
    }
}
- (void)traceKind:(NSString *)kind payload:(NSDictionary *)payload
{
    [self.observationTrace recordKind:kind payload:payload uptime:[self currentUptime]];
}
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields
{
    NSString *line = nil;
    @synchronized(self)
    {
        NSTimeInterval uptime = [self currentUptime];
        self.sequence += 1;
        NSMutableDictionary *event = [@{
            @"schema_version": @1,
            @"task_id": self.taskID ?: @"",
            @"event_type": type ?: @"",
            @"timestamp": [self.timestampFormatter stringFromDate:[NSDate date]] ?: @"",
            @"sequence": @(self.sequence)
        } mutableCopy];
        if(self.activity.length > 0)
        {
            event[@"activity"] = self.activity;
        }
        [fields enumerateKeysAndObjectsUsingBlock:^(id key, id object, BOOL *stop) {
            if([key isKindOfClass:[NSString class]] && object != nil)
            {
                event[key] = object;
            }
        }];
        // Use the exact persisted clock for the ledger, before any serialization or
        // disk delay; caller fields cannot replace this diagnostic clock.
        event[@"uptime"] = @(uptime);
        if([type isEqual:@"hang_detected"])
        {
            // Legacy callers used recovered=YES for a request. Keep the event kind
            // and parser contract, but never publish that unsupported assertion.
            [event removeObjectForKey:@"recovered"];
            event[@"recovery_status"] = @"requested";
        }
        [self.anomalies noteEvent:event];
        if(![NSJSONSerialization isValidJSONObject:event])
        {
            NSLog(@"event log dropped non-serializable event type=%@ sequence=%ld", type ?: @"", (long)self.sequence);
            return;
        }
        NSError *jsonError = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:event options:0 error:&jsonError];
        if(data == nil)
        {
            NSLog(@"event log json encoding failed type=%@ sequence=%ld: %@", type ?: @"", (long)self.sequence, jsonError.localizedDescription ?: @"unknown");
            return;
        }
        line = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] stringByAppendingString:@"\n"];
        if(line.length == 0)
        {
            return;
        }
        // Enqueue onto the serial writer queue without blocking the hot path;
        // -finish uses dispatch_sync to flush and synchronize to disk.
        if(self.finished || self.pendingWrites >= 20000)
        {
            self.droppedEvents += 1;
            return;
        }
        self.pendingWrites += 1;
        dispatch_async(self.queue, ^{
            [self appendLine:line];
            @synchronized(self)
            {
                if(self.pendingWrites > 0) self.pendingWrites -= 1;
            }
        });
        [self.observationTrace recordKind:@"event" payload:event uptime:uptime];
        NSArray *derived = [self.recovery consumeEvent:event uptime:uptime];
        for(NSDictionary *recoveryEvent in derived)
            [self recordEventType:@"recovery_episode" fields:recoveryEvent];
    }
}

- (NSString *)anomaliesLine
{
    @synchronized(self)
    {
        return [self.anomalies line];
    }
}

- (NSDictionary *)anomaliesFields
{
    @synchronized(self)
    {
        return [self.anomalies fields];
    }
}

- (void)flush
{
    dispatch_sync(self.queue, ^{
        if(self.handle != nil)
        {
            @try
            {
                [self.handle synchronizeFile];
            }
            @catch(NSException *exception)
            {
                NSLog(@"event log flush failed: %@", exception.reason);
            }
        }
    });
}

- (void)finish
{
    @synchronized(self)
    {
        [self.anomalies finish];
    }
    dispatch_sync(self.queue, ^{
        self.finished = YES;
        if(self.handle != nil)
        {
            @try
            {
                [self.handle synchronizeFile];
                [self.handle closeFile];
            }
            @catch(NSException *exception)
            {
                NSLog(@"event log finish failed: %@", exception.reason);
            }
            self.handle = nil;
        }
        NSInteger dropped = 0;
        @synchronized(self) { dropped = self.droppedEvents; }
        if(dropped > 0)
        {
            NSLog(@"event log finished with %ld dropped events (%@)", (long)dropped, self.filePath);
        }
    });
}

- (void)appendLine:(NSString *)line
{
    if(self.finished && self.handle == nil) return;
    if(self.handle == nil)
    {
        NSError *error = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:self.directory
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:&error];
        if(![[NSFileManager defaultManager] fileExistsAtPath:self.filePath])
        {
            [[NSFileManager defaultManager] createFileAtPath:self.filePath contents:nil attributes:nil];
        }
        self.handle = [NSFileHandle fileHandleForWritingAtPath:self.filePath];
        [self.handle seekToEndOfFile];
        if(self.handle == nil)
        {
            @synchronized(self) { self.droppedEvents += 1; }
            if(!self.reportedFailure)
            {
                self.reportedFailure = YES;
                NSLog(@"event log write failed: %@", error.localizedDescription ?: self.filePath);
            }
            return;
        }
    }
    @try
    {
        [self.handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    }
    @catch(NSException *exception)
    {
        @synchronized(self) { self.droppedEvents += 1; }
        if(!self.reportedFailure)
        {
            self.reportedFailure = YES;
            NSLog(@"event log write failed: %@", exception.reason);
        }
    }
}

@end
