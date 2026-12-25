#import "PGAppletSession.h"

@interface PGAppletSession ()
@property (nonatomic, copy) NSString *schema;
@property (nonatomic, assign) NSInteger attempts;
@property (nonatomic, assign, readwrite) BOOL entered;
@property (nonatomic, assign, readwrite) NSInteger failures;
@property (nonatomic, assign, readwrite) BOOL openAttempted;
@property (nonatomic, copy) NSArray<NSURL *> *seedURLs;
@property (nonatomic, assign) NSUInteger nextSeedIndex;
@property (nonatomic, assign) NSTimeInterval seedInterval;
@property (nonatomic, assign) NSTimeInterval lastSeedUptime;
@end

@implementation PGAppletSession

- (instancetype)initWithSchema:(NSString *)schema
{
    self = [super init];
    if(self != nil)
    {
        _schema = schema ?: @"";
    }
    return self;
}

+ (NSURL *)openableURLFromSchema:(NSString *)schema
{
    NSURL *url = [NSURL URLWithString:schema ?: @""];
    if(url.scheme.length == 0)
    {
        return nil;
    }
    return url;
}

+ (NSArray<NSURL *> *)parseSeedURLsFromString:(NSString *)raw
{
    if(raw.length == 0) return @[];
    static NSSet<NSString *> *sBlockedSchemes = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sBlockedSchemes = [NSSet setWithArray:@[
            @"tel", @"telprompt", @"sms", @"mailto", @"facetime", @"facetime-audio",
            @"itms", @"itms-apps", @"itms-appss", @"itms-services", @"prefs", @"app-settings"
        ]];
    });
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    NSCharacterSet *seps = [NSCharacterSet characterSetWithCharactersInString:@"\r\n,"];
    for(NSString *part in [raw componentsSeparatedByCharactersInSet:seps])
    {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trimmed.length == 0 || [trimmed hasPrefix:@"#"]) continue;
        NSURL *url = [self openableURLFromSchema:trimmed];
        if(url == nil) continue;
        NSString *scheme = url.scheme.lowercaseString;
        if([sBlockedSchemes containsObject:scheme]) continue;
        [urls addObject:url];
        if(urls.count >= 64) break;
    }
    return [urls copy];
}

- (void)configureSeedURLs:(NSArray<NSURL *> *)urls intervalSeconds:(NSTimeInterval)interval
{
    self.seedURLs = [urls copy] ?: @[];
    self.nextSeedIndex = 0;
    self.seedInterval = interval >= 15.0 ? interval : 90.0;
    self.lastSeedUptime = 0;
}

- (NSURL *)nextDueSeedURLAtUptime:(NSTimeInterval)uptime
{
    if(self.seedURLs.count == 0 || self.nextSeedIndex >= self.seedURLs.count)
    {
        return nil;
    }
    if(self.lastSeedUptime <= 0)
    {
        // Defer first seed until after initial launch warmup (half interval, min 20s).
        self.lastSeedUptime = uptime;
        return nil;
    }
    NSTimeInterval threshold = self.nextSeedIndex == 0 ? MAX(20.0, self.seedInterval * 0.5) : self.seedInterval;
    if(uptime - self.lastSeedUptime < threshold)
    {
        return nil;
    }
    NSURL *url = self.seedURLs[self.nextSeedIndex];
    self.nextSeedIndex += 1;
    self.lastSeedUptime = uptime;
    return url;
}

- (NSURL *)URLToOpenOnce
{
    if(self.openAttempted)
    {
        return nil;
    }
    self.openAttempted = YES;
    return [PGAppletSession openableURLFromSchema:self.schema];
}

- (void)observeActivity:(NSString *)activity
{
    if(self.schema.length == 0 || self.entered)
    {
        return;
    }
    if(activity.length > 0 && [activity containsString:self.schema])
    {
        self.entered = YES;
        return;
    }
    self.attempts += 1;
    if(self.attempts == 5)
    {
        self.failures += 1;
    }
}

- (NSString *)summary
{
    if(self.schema.length == 0)
    {
        return @"applet schema none";
    }
    return [NSString stringWithFormat:@"applet %@ entered %d failures %ld", self.schema, self.entered, (long)self.failures];
}

- (BOOL)writeSummaryToDirectory:(NSString *)directory error:(NSError **)error
{
    NSString *folder = directory.length > 0 ? directory : NSTemporaryDirectory();
    NSString *path = [folder stringByAppendingPathComponent:@"peregrine-applet.txt"];
    NSString *body = [NSString stringWithFormat:@"%@\n%@\n", [NSDate date].description, [self summary]];
    return [body writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:error];
}

@end
