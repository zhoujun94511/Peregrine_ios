#import "PGOperateChoice.h"
#import "PGScreenGrab.h"

@implementation PGOperateChoice

+ (NSString *)activityInNodes:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        NSString *name = [node contentController];
        if(name.length > 0)
        {
            return name;
        }
    }
    return @"";
}

static BOOL PGIsStubBusyError(NSError *error)
{
    return error != nil && [error.domain isEqualToString:@"PGStubClient"] &&
           (error.code == -32000 || error.code == -32001);
}

+ (NSArray *)treeFromClient:(PGStubClient *)client port:(NSInteger)port
{
    return [self treeFromClient:client port:port error:NULL];
}

+ (NSArray *)treeFromClient:(PGStubClient *)client port:(NSInteger)port error:(NSError * _Nullable * _Nullable)outError
{
    NSError *lastError = nil;
    for(NSInteger attempt = 0; attempt < 2; attempt++)
    {
        dispatch_semaphore_t gate = dispatch_semaphore_create(0);
        NSLock *lock = [NSLock new];
        __block NSArray *tree = nil;
        __block NSError *attemptError = nil;
        __block BOOL finished = NO;
        [client fetchTreeOnPort:port completion:^(NSArray *result, NSError *error) {
            [lock lock];
            if(!finished)
            {
                if(error == nil && [result isKindOfClass:NSArray.class]) tree = result;
                else attemptError = error;
            }
            [lock unlock];
            dispatch_semaphore_signal(gate);
        }];
        BOOL received = dispatch_semaphore_wait(gate, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) == 0;
        [lock lock];
        finished = YES;
        NSArray *receivedTree = received ? tree : nil;
        NSError *receivedError = received ? attemptError : nil;
        [lock unlock];
        if(receivedTree != nil)
        {
            if(outError != NULL) *outError = nil;
            return receivedTree;
        }
        lastError = receivedError;
        if(PGIsStubBusyError(receivedError))
        {
            NSLog(@"stub tree busy on port %ld (%ld: %@)%@", (long)port, (long)receivedError.code,
                  receivedError.localizedDescription ?: @"", attempt == 0 ? @", retrying once" : @"");
            if(attempt == 0)
            {
                [NSThread sleepForTimeInterval:0.15];
                continue;
            }
        }
        break;
    }
    if(outError != NULL) *outError = lastError;
    return nil;
}

+ (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes
                          tree:(NSString *)treeText
                         cycle:(PGActionCycle *)cycle
                         model:(PGModel *)model
                    preference:(PGPreference *)preference
                       session:(PGSession *)session
                      activity:(NSString *)activity
                  actionSource:(NSUInteger)actionSource
                        screen:(CGSize)screen
{
    model.selector.space = screen;
    PGPreferenceDecision *decision = [preference decisionForNodes:nodes activity:activity screenSize:screen];
    if(decision.kind == PGPreferenceDecisionSuppressModel)
    {
        [model discardLatestOperate];
        return [[PGOperate alloc] init];
    }
    if(decision.kind == PGPreferenceDecisionCommand)
    {
        [model discardLatestOperate];
        PGOperate *command = [PGOperate operateFromCommand:decision.command] ?: [[PGOperate alloc] init];
        command.restartSource = @"preference_command";
        return command;
    }
    if(treeText.length < 20)
    {
        PGActionCycleResult *result = [cycle evaluateStubTree:treeText
                                                customCommand:nil
                                                     activity:activity
                                                 actionSource:actionSource
                                                      context:@{
                                                          @"appid": session.bundleID ?: @"",
                                                          @"throttle": @(session.throttleMilliseconds)
                                                      }
                                                     selector:model.selector];
        [model discardLatestOperate];
        if(result.status == PGActionCycleStatusRetry)
        {
            return [[PGOperate alloc] init];
        }
        return result.operate ?: [[PGOperate alloc] init];
    }
    cycle.emptyTreeCount = 0;
    return [model operateForNodes:nodes activity:activity];
}

+ (PGOperate *)operateForScreenshotNodes:(NSArray<PGElementNode *> *)nodes
                                   model:(PGModel *)model
                              preference:(PGPreference *)preference
                                activity:(NSString *)activity
                                  pixels:(CGSize)pixels
                                  screen:(CGSize)screen
{
    model.selector.space = pixels;
    PGPreferenceDecision *decision = [preference decisionForNodes:nodes activity:activity screenSize:pixels];
    if(decision.kind == PGPreferenceDecisionSuppressModel)
    {
        [model discardLatestOperate];
        return [[PGOperate alloc] init];
    }
    if(decision.kind == PGPreferenceDecisionCommand)
    {
        [model discardLatestOperate];
        PGOperate *command = [PGOperate operateFromCommand:decision.command] ?: [[PGOperate alloc] init];
        command.restartSource = @"preference_command";
        return command;
    }
    PGOperate *operate = [model operateForNodes:nodes activity:activity];
    return [PGScreenGrab scaleOperate:operate fromPixels:pixels toScreen:screen];
}
@end
