#import "PGReuseModel.h"

static const NSUInteger PGReuseModelMaxActions = 4096;
static const NSUInteger PGReuseModelMaxDestinationsPerAction = 48;

@interface PGReuseModel ()
@property (nonatomic, copy, nullable) NSString *bundleID;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, copy, nullable) NSString *localeIdentifier;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *actions;
@property (nonatomic, strong) NSMutableOrderedSet<NSString *> *actionOrder;
@property (nonatomic, strong) dispatch_queue_t ioQueue;
@property (nonatomic) BOOL dirty;
@property (nonatomic) NSUInteger mutationVersion;
@end

@implementation PGReuseModel
{
    NSString *_filePath;
    NSString *_lastSaveError;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _actions = [NSMutableDictionary dictionary];
        _actionOrder = [NSMutableOrderedSet orderedSet];
        _ioQueue = dispatch_queue_create("com.peregrine.reuse.io", DISPATCH_QUEUE_SERIAL);
        _localeIdentifier = NSLocale.preferredLanguages.firstObject ?: NSLocale.currentLocale.localeIdentifier ?: @"";
    }
    return self;
}

- (NSString *)filePath
{
    @synchronized(self)
    {
        return [_filePath copy];
    }
}

- (void)setInternalFilePath:(NSString *)filePath
{
    _filePath = [filePath copy];
}

- (NSString *)lastSaveError
{
    @synchronized(self)
    {
        return [_lastSaveError copy];
    }
}

- (void)setInternalLastSaveError:(NSString *)err
{
    _lastSaveError = [err copy];
}

- (NSUInteger)schemaVersion
{
    return 3;
}

- (void)loadFromDirectory:(NSString *)directory bundleID:(NSString *)bundleID
{
    [self loadFromDirectory:directory bundleID:bundleID buildVersion:nil];
}

- (void)loadFromDirectory:(NSString *)directory bundleID:(NSString *)bundleID buildVersion:(NSString *)buildVersion
{
    @synchronized(self)
    {
        [self.actions removeAllObjects];
        [self.actionOrder removeAllObjects];
        self.dirty = NO;
        self.mutationVersion += 1;
        [self setInternalLastSaveError:nil];
        self.bundleID = bundleID;
        self.buildVersion = buildVersion;
        if(bundleID.length == 0)
        {
            [self setInternalFilePath:nil];
            return;
        }
        NSString *folder = directory.length > 0 ? directory : NSTemporaryDirectory();
        NSString *safe = [bundleID stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
        [self setInternalFilePath:[folder stringByAppendingPathComponent:[NSString stringWithFormat:@"peregrine-%@.reuse.json", safe]]];
        NSData *data = [NSData dataWithContentsOfFile:_filePath];
        id json = data == nil ? nil : [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if(![json isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *root = (NSDictionary *)json;
        NSInteger version = [root[@"version"] respondsToSelector:@selector(integerValue)] ? [root[@"version"] integerValue] : 0;
        if(version != 1 && version != 2 && version != 3) return;
        NSString *storedBundle = [root[@"bundle_id"] isKindOfClass:[NSString class]] ? root[@"bundle_id"] : nil;
        NSString *storedBuild = [root[@"build_version"] isKindOfClass:[NSString class]] ? root[@"build_version"] : nil;
        NSString *storedLocale = [root[@"locale"] isKindOfClass:[NSString class]] ? root[@"locale"] : nil;
        if(storedBundle.length > 0 && ![storedBundle isEqualToString:bundleID]) return;
        if(buildVersion.length > 0 && storedBuild.length > 0 && ![storedBuild isEqualToString:buildVersion]) return;
        if(storedLocale.length > 0 && self.localeIdentifier.length > 0 && ![storedLocale isEqualToString:self.localeIdentifier]) return;
        NSDictionary *stored = [root[@"actions"] isKindOfClass:[NSDictionary class]] ? root[@"actions"] : nil;
        if(stored == nil) return;
        [stored enumerateKeysAndObjectsUsingBlock:^(id key, id object, BOOL *stop) {
            if(self.actions.count >= PGReuseModelMaxActions) { *stop = YES; return; }
            if(![key isKindOfClass:[NSString class]] || [(NSString *)key length] == 0 || ![object isKindOfClass:[NSDictionary class]])
            {
                return;
            }
            NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
            [(NSDictionary *)object enumerateKeysAndObjectsUsingBlock:^(id activity, id times, BOOL *innerStop) {
                if(counts.count >= PGReuseModelMaxDestinationsPerAction) { *innerStop = YES; return; }
                if([activity isKindOfClass:[NSString class]] && [(NSString *)activity length] > 0 && [times respondsToSelector:@selector(integerValue)])
                {
                    NSInteger value = [times integerValue];
                    if(value > 0) counts[activity] = @(MIN(value, 1000000));
                }
            }];
            if(counts.count > 0)
            {
                self.actions[key] = counts;
                [self.actionOrder addObject:key];
            }
        }];
    }
}

- (void)save
{
    dispatch_sync(self.ioQueue, ^{
        NSString *targetPath = nil;
        NSDictionary *body = nil;
        NSUInteger savedVersion = 0;
        @synchronized(self)
        {
            if(_filePath.length == 0 || !self.dirty)
            {
                return;
            }
            savedVersion = self.mutationVersion;
            targetPath = [_filePath copy];
            NSMutableDictionary *actionsCopy = [NSMutableDictionary dictionaryWithCapacity:self.actions.count];
            [self.actions enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSMutableDictionary<NSString *, NSNumber *> *obj, BOOL *stop) {
                actionsCopy[key] = [obj copy];
            }];
            body = @{
                @"version": @(self.schemaVersion),
                @"bundle_id": self.bundleID ?: @"",
                @"build_version": self.buildVersion ?: @"",
                @"locale": self.localeIdentifier ?: @"",
                @"actions": actionsCopy,
            };
        }
        NSString *directory = [targetPath stringByDeletingLastPathComponent];
        NSError *error = nil;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error];
        if(![NSJSONSerialization isValidJSONObject:body])
        {
            @synchronized(self) { [self setInternalLastSaveError:@"invalid_reuse_json"]; }
            return;
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:&error];
        if(data == nil)
        {
            @synchronized(self) { [self setInternalLastSaveError:error.localizedDescription ?: @"serialization_failed"]; }
            return;
        }
        if(![data writeToFile:targetPath options:NSDataWritingAtomic error:&error])
        {
            @synchronized(self) { [self setInternalLastSaveError:error.localizedDescription ?: @"write_failed"]; }
            return;
        }
        @synchronized(self)
        {
            [self setInternalLastSaveError:nil];
            if(self.mutationVersion == savedVersion)
            {
                self.dirty = NO;
            }
        }
    });
}

- (void)noteAction:(NSString *)actionID reachedActivity:(NSString *)activity
{
    if(actionID.length == 0 || activity.length == 0 ||
       [actionID isEqualToString:@"BACK"] || [actionID isEqualToString:@"backtrack"])
    {
        return;
    }
    @synchronized(self)
    {
        NSMutableDictionary<NSString *, NSNumber *> *counts = self.actions[actionID];
        if(counts == nil)
        {
            while(self.actions.count >= PGReuseModelMaxActions && self.actionOrder.count > 0)
            {
                NSString *oldest = self.actionOrder.firstObject;
                [self.actionOrder removeObjectAtIndex:0];
                if(oldest != nil) [self.actions removeObjectForKey:oldest];
            }
            counts = [NSMutableDictionary dictionary];
            self.actions[actionID] = counts;
        }
        else
        {
            [self.actionOrder removeObject:actionID];
        }
        [self.actionOrder addObject:actionID];
        if(counts[activity] == nil && counts.count >= PGReuseModelMaxDestinationsPerAction) return;
        counts[activity] = @(counts[activity].integerValue + 1);
        self.mutationVersion += 1;
        self.dirty = YES;
    }
}

- (BOOL)containsAction:(NSString *)actionID
{
    if(actionID.length == 0) return NO;
    @synchronized(self)
    {
        return self.actions[actionID] != nil;
    }
}

- (double)fractionOfUnseenActivitiesForAction:(NSString *)actionID seen:(NSSet<NSString *> *)seen
{
    if(actionID.length == 0) return 0;
    NSDictionary<NSString *, NSNumber *> *counts = nil;
    @synchronized(self)
    {
        counts = [self.actions[actionID] copy];
    }
    if(counts.count == 0)
    {
        return 0;
    }
    NSInteger total = 0;
    NSInteger unseen = 0;
    for(NSString *activity in counts)
    {
        NSInteger times = counts[activity].integerValue;
        total += times;
        if(seen == nil || ![seen containsObject:activity])
        {
            unseen += times;
        }
    }
    if(total <= 0 || unseen <= 0)
    {
        return 0;
    }
    return (double)unseen / (double)total;
}

@end
