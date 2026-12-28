#import "PGStepShots.h"
#import "PGScreenGrab.h"

static NSString * const PGShotsFolder = @"peregrine-shots";
static NSString * const PGShotsRawSubfolder = @"raw";
static NSString * const PGShotsArchive = @"peregrine-shots.zip";
static const CGFloat PGShotsQuality = 0.6;
static const CGFloat PGShotsRawQuality = 0.8;

@interface PGStepShots ()
@property (nonatomic, assign, readwrite) PGStepShotsMode mode;
@property (nonatomic, assign, readwrite) BOOL rawEnabled;
@property (nonatomic, copy) NSString *folder;
@property (nonatomic, copy) NSString *rawFolder;
@property (nonatomic, copy) NSString *archive;
@property (nonatomic, assign) NSInteger limit;
@property (nonatomic, assign) NSInteger step;
@property (nonatomic, assign) uint64_t lastFingerprint;
@property (nonatomic, strong) NSMutableArray<NSString *> *files;
@property (nonatomic, strong) NSFileHandle *index;
@property (nonatomic, assign) BOOL reportedLimit;
@property (nonatomic, strong) dispatch_queue_t writeQueue;
@property (nonatomic, strong) dispatch_semaphore_t inFlightSlots;
@end

@implementation PGStepShots

+ (PGStepShotsMode)modeFromText:(NSString *)text
{
    NSString *value = [text lowercaseString] ?: @"";
    if([value isEqualToString:@"all"])
    {
        return PGStepShotsModeAll;
    }
    if([value isEqualToString:@"change"])
    {
        return PGStepShotsModeChange;
    }
    return PGStepShotsModeOff;
}

- (instancetype)initWithMode:(PGStepShotsMode)mode directory:(NSString *)directory limit:(NSInteger)limit
{
    return [self initWithMode:mode directory:directory limit:limit rawEnabled:NO];
}

- (instancetype)initWithMode:(PGStepShotsMode)mode directory:(NSString *)directory limit:(NSInteger)limit rawEnabled:(BOOL)rawEnabled
{
    self = [super init];
    if(self != nil)
    {
        NSString *root = directory.length > 0 ? directory : NSTemporaryDirectory();
        _mode = mode;
        _rawEnabled = rawEnabled;
        _folder = [root stringByAppendingPathComponent:PGShotsFolder];
        _rawFolder = [_folder stringByAppendingPathComponent:PGShotsRawSubfolder];
        _archive = [root stringByAppendingPathComponent:PGShotsArchive];
        _limit = MAX(limit, 1);
        _files = [NSMutableArray array];
        _writeQueue = dispatch_queue_create("com.peregrine.stepshots.write", DISPATCH_QUEUE_SERIAL);
        _inFlightSlots = dispatch_semaphore_create(4);
        if(mode != PGStepShotsModeOff)
        {
            [self openFolder];
        }
    }
    return self;
}

- (void)openFolder
{
    NSError *error = nil;
    if(![[NSFileManager defaultManager] createDirectoryAtPath:self.folder withIntermediateDirectories:YES attributes:nil error:&error])
    {
        NSLog(@"shots folder failed %@", error.localizedDescription);
        self.mode = PGStepShotsModeOff;
        return;
    }
    if(self.rawEnabled)
    {
        NSError *rawError = nil;
        if(![[NSFileManager defaultManager] createDirectoryAtPath:self.rawFolder withIntermediateDirectories:YES attributes:nil error:&rawError])
        {
            NSLog(@"shots raw folder failed %@", rawError.localizedDescription);
            self.rawEnabled = NO;
        }
    }
    NSString *indexPath = [self.folder stringByAppendingPathComponent:@"index.jsonl"];
    [[NSFileManager defaultManager] createFileAtPath:indexPath contents:nil attributes:nil];
    self.index = [NSFileHandle fileHandleForWritingAtPath:indexPath];
    NSLog(@"shots %@ limit %ld raw %d", self.mode == PGStepShotsModeAll ? @"all" : @"change", (long)self.limit, self.rawEnabled ? 1 : 0);
}

- (void)recordScreen:(PGStepScreen *)screen operate:(PGOperate *)operate application:(XCUIApplication *)application
{
    if(self.mode == PGStepShotsModeOff)
    {
        return;
    }
    self.step += 1;
    if(self.mode == PGStepShotsModeChange && screen.fingerprint != 0 && screen.fingerprint == self.lastFingerprint)
    {
        return;
    }
    // Take the in-flight slot first: a dropped frame must not have paid for a Retina screenshot already.
    if(dispatch_semaphore_wait(self.inFlightSlots, DISPATCH_TIME_NOW) != 0)
    {
        return; // queue saturated: skip this non-critical frame (and keep its fingerprint eligible for the next step)
    }
    UIImage *image = screen.image ?: [screen ensureScreenshot] ?: [PGScreenGrab uprightScreenshotOfApplication:application];
    if(image == nil)
    {
        dispatch_semaphore_signal(self.inFlightSlots);
        return;
    }
    self.lastFingerprint = screen.fingerprint;
    NSString *act = operate.act.length > 0 ? operate.act.uppercaseString : @"NONE";
    NSInteger stepNum = self.step;
    NSString *name = [NSString stringWithFormat:@"%04ld-%@.jpg", (long)stepNum, act];
    // Snapshot immutable screen/operate metadata on the caller thread, then offload
    // rendering, JPEG compression, and disk I/O to a bounded serial background queue.
    CGSize screenSize = screen.screenSize;
    CGSize pixelSize = screen.pixelSize;
    BOOL usePoints = screen.usePoints;
    NSString *source = [screen.source copy] ?: @"";
    NSString *activity = [screen.activity copy] ?: @"";
    uint64_t fingerprint = screen.fingerprint;
    NSArray<PGElementNode *> *flatNodes = [PGElementNode flattenedNodes:screen.nodes];
    PGElementRect targetRect = operate.rect;
    NSString *operateText = [operate.text copy] ?: @"";
    NSArray<NSDictionary *> *operatePath = [operate.path copy];
    long long timestampMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000);
    dispatch_async(self.writeQueue, ^{
        @autoreleasepool {
            UIImage *marked = [self markedImage:image
                                     screenSize:screenSize
                                      pixelSize:pixelSize
                                      usePoints:usePoints
                                         source:source
                                      flatNodes:flatNodes
                                     targetRect:targetRect
                                    operateText:operateText
                                    operatePath:operatePath
                                           step:stepNum
                                            act:act];
            NSData *jpeg = UIImageJPEGRepresentation(marked, PGShotsQuality);
            if(jpeg != nil && [jpeg writeToFile:[self.folder stringByAppendingPathComponent:name] atomically:NO])
            {
                BOOL rawWritten = NO;
                if(self.rawEnabled)
                {
                    NSData *rawJpeg = UIImageJPEGRepresentation([self rawImage:image screenSize:screenSize], PGShotsRawQuality);
                    if(rawJpeg != nil)
                    {
                        rawWritten = [rawJpeg writeToFile:[self.rawFolder stringByAppendingPathComponent:name] atomically:NO];
                    }
                }
                [self.files addObject:name];
                [self appendIndexForName:name
                                    step:stepNum
                             timestampMs:timestampMs
                              screenSize:screenSize
                                  source:source
                                activity:activity
                               nodeCount:flatNodes.count
                             fingerprint:fingerprint
                              targetRect:targetRect
                             operateText:operateText
                                     act:act
                              rawWritten:rawWritten];
                [self dropOldest];
            }
            dispatch_semaphore_signal(self.inFlightSlots);
        }
    });
}

- (void)dropOldest
{
    while((NSInteger)self.files.count > self.limit)
    {
        NSString *oldest = self.files.firstObject;
        [[NSFileManager defaultManager] removeItemAtPath:[self.folder stringByAppendingPathComponent:oldest] error:nil];
        if(self.rawEnabled)
        {
            [[NSFileManager defaultManager] removeItemAtPath:[self.rawFolder stringByAppendingPathComponent:oldest] error:nil];
        }
        [self.files removeObjectAtIndex:0];
        if(!self.reportedLimit)
        {
            self.reportedLimit = YES;
            NSLog(@"shots limit %ld reached, oldest dropped", (long)self.limit);
        }
    }
}

- (void)appendIndexForName:(NSString *)name
                      step:(NSInteger)stepNum
               timestampMs:(long long)timestampMs
                screenSize:(CGSize)screenSize
                    source:(NSString *)source
                  activity:(NSString *)activity
                 nodeCount:(NSUInteger)nodeCount
               fingerprint:(uint64_t)fingerprint
                targetRect:(PGElementRect)rect
               operateText:(NSString *)operateText
                       act:(NSString *)act
                rawWritten:(BOOL)rawWritten
{
    NSMutableDictionary *entry = [@{
        @"step": @(stepNum),
        @"file": name,
        @"time": @(timestampMs),
        @"act": act,
        @"target": @[@(rect.left), @(rect.top), @(rect.width), @(rect.height)],
        @"text": operateText ?: @"",
        @"source": source ?: @"",
        @"activity": activity ?: @"",
        @"nodes": @(nodeCount),
        @"fingerprint": [NSString stringWithFormat:@"%016llx", fingerprint]
    } mutableCopy];
    if(rawWritten)
    {
        entry[@"raw_file"] = [PGShotsRawSubfolder stringByAppendingPathComponent:name];
    }
    if(screenSize.width > 0 && screenSize.height > 0)
    {
        // Point-space size that `target` is expressed in; offline tools use it to normalize boxes.
        entry[@"screen_size"] = @[@(screenSize.width), @(screenSize.height)];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:entry options:0 error:nil];
    if(data == nil)
    {
        return;
    }
    NSMutableData *line = [data mutableCopy];
    [line appendBytes:"\n" length:1];
    @try
    {
        [self.index writeData:line];
    }
    @catch(NSException *exception)
    {
        NSLog(@"shots index failed %@", exception.reason);
        self.index = nil;
    }
}

// Clean unannotated screenshot at 2x point resolution for offline vision model training (no debug boxes or caption bar).
- (UIImage *)rawImage:(UIImage *)image screenSize:(CGSize)screenSize
{
    CGSize size = screenSize.width > 0 && screenSize.height > 0 ? screenSize : CGSizeMake(image.size.width / 3, image.size.height / 3);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 2;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
    }];
}

// Drawn in points: node rects come in pixels when the nodes were cut from the screenshot.
- (UIImage *)markedImage:(UIImage *)image
              screenSize:(CGSize)screenSize
               pixelSize:(CGSize)pixelSize
               usePoints:(BOOL)usePoints
                  source:(NSString *)source
               flatNodes:(NSArray<PGElementNode *> *)flatNodes
              targetRect:(PGElementRect)target
             operateText:(NSString *)operateText
             operatePath:(NSArray<NSDictionary *> *)operatePath
                    step:(NSInteger)stepNum
                     act:(NSString *)act
{
    CGSize size = screenSize.width > 0 && screenSize.height > 0 ? screenSize : CGSizeMake(image.size.width / 3, image.size.height / 3);
    CGFloat nodeScaleX = 1;
    CGFloat nodeScaleY = 1;
    if(!usePoints && pixelSize.width > 0 && pixelSize.height > 0)
    {
        nodeScaleX = size.width / pixelSize.width;
        nodeScaleY = size.height / pixelSize.height;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [image drawInRect:CGRectMake(0, 0, size.width, size.height)];
        CGContextRef cg = context.CGContext;
        CGContextSetLineWidth(cg, 1);
        for(PGElementNode *node in flatNodes)
        {
            if(!node.clickable || node.rect.width <= 0 || node.rect.height <= 0)
            {
                continue;
            }
            CGContextSetStrokeColorWithColor(cg, [UIColor colorWithRed:0 green:0.85 blue:0.3 alpha:0.9].CGColor);
            CGContextStrokeRect(cg, CGRectMake(node.rect.left * nodeScaleX, node.rect.top * nodeScaleY, node.rect.width * nodeScaleX, node.rect.height * nodeScaleY));
        }
        CGContextSetStrokeColorWithColor(cg, [UIColor redColor].CGColor);
        CGContextSetLineWidth(cg, 3);
        if(target.width > 0 && target.height > 0)
        {
            CGContextStrokeRect(cg, CGRectMake(target.left, target.top, target.width, target.height));
        }
        if(operatePath.count >= 2)
        {
            for(NSUInteger i = 0; i < operatePath.count; i++)
            {
                CGPoint point = CGPointMake([operatePath[i][@"x"] doubleValue], [operatePath[i][@"y"] doubleValue]);
                if(i == 0)
                {
                    CGContextMoveToPoint(cg, point.x, point.y);
                }
                else
                {
                    CGContextAddLineToPoint(cg, point.x, point.y);
                }
            }
            CGContextStrokePath(cg);
        }
        NSString *caption = [NSString stringWithFormat:@"#%ld %@ %@ %@", (long)stepNum, act, source ?: @"", operateText ?: @""];
        NSDictionary *attributes = @{
            NSFontAttributeName: [UIFont systemFontOfSize:11 weight:UIFontWeightMedium],
            NSForegroundColorAttributeName: [UIColor whiteColor]
        };
        CGRect band = CGRectMake(0, size.height - 18, size.width, 18);
        [[UIColor colorWithWhite:0 alpha:0.65] setFill];
        UIRectFill(band);
        [caption drawInRect:CGRectInset(band, 4, 2) withAttributes:attributes];
    }];
}

- (void)finish
{
    if(self.mode == PGStepShotsModeOff)
    {
        return;
    }
    // Drain all pending background JPEG/index writes before closing & zipping.
    if(self.writeQueue != nil)
    {
        dispatch_sync(self.writeQueue, ^{});
    }
    [self.index closeFile];
    self.index = nil;
    NSURL *folderURL = [NSURL fileURLWithPath:self.folder isDirectory:YES];
    NSURL *archiveURL = [NSURL fileURLWithPath:self.archive];
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    __block NSError *copyError = nil;
    __block BOOL copied = NO;
    NSError *readError = nil;
    // Reading a folder for uploading hands back a zip of it; Foundation has no other public zip API.
    [coordinator coordinateReadingItemAtURL:folderURL options:NSFileCoordinatorReadingForUploading error:&readError byAccessor:^(NSURL *zipURL) {
        copied = [[NSFileManager defaultManager] copyItemAtURL:zipURL toURL:archiveURL error:&copyError];
    }];
    if(!copied)
    {
        NSLog(@"shots archive failed %@", (readError ?: copyError).localizedDescription ?: @"");
        return;
    }
    [[NSFileManager defaultManager] removeItemAtPath:self.folder error:nil];
    NSLog(@"shots archive success %lu", (unsigned long)self.files.count);
}

@end
