#import "PGClickCorrector.h"
#import "PGSnapshotTree.h"
#import "PGActionTiming.h"
#import "PGEventLog.h"

static const NSInteger PGSnapshotCorrectBudgetMillis = 1500;
static const NSInteger PGSnapshotCorrectCooldownSteps = 5;

@implementation PGClickCorrection
@end

@implementation PGClickCorrector
{
    NSInteger _cooldown;
}

- (PGActionTiming *)correctionTiming
{
    return [[PGActionTiming alloc] init];
}

- (PGClickCorrection *)traceCorrectOperate:(PGOperate *)operate application:(XCUIApplication *)application screen:(PGStepScreen *)screen pixelNodes:(NSArray<PGElementNode *> *)pixelNodes pixelSize:(CGSize)pixelSize log:(PGEventLog *)log
{
    PGElementRect rect = operate.rect;
    NSString *target = [NSString stringWithFormat:@"%@ (%ld,%ld %ldx%ld)", operate.name ?: @"",
                        (long)rect.left, (long)rect.top, (long)rect.width, (long)rect.height];
    NSDictionary *identity = @{@"type": operate.act ?: @"", @"target": target, @"action_id": operate.actionID ?: @"",
                               @"state_id": operate.stateID ?: @""};
    [log recordEventType:@"action_prepare_start" fields:@{@"action": identity, @"phase": @"click_correction"}];
    PGActionTiming *timing = [self correctionTiming];
    [timing beginPhase:@"click_correction"];
    PGClickCorrection *result = nil;
    @try
    {
        result = [self correctOperate:operate application:application screen:screen pixelNodes:pixelNodes pixelSize:pixelSize];
        return result;
    }
    @finally
    {
        if(result == nil || result.failure != nil) timing.failurePhase = @"click_correction";
        [timing finish];
        NSMutableDictionary *action = [identity mutableCopy];
        action[@"duration_ms"] = @(timing.durationMillis);
        NSString *status = @"miss";
        if(result == nil || result.failure != nil) status = @"failed";
        else if(result.outside) status = @"outside";
        else if(result.slow) status = @"slow";
        else if(result.operate.act.length == 0) status = @"rejected";
        else if(result.corrected) status = @"corrected";
        [log recordEventType:@"action_prepare_end" fields:@{@"action": action, @"timing": [timing fields], @"result": status}];
    }
}

- (BOOL)allowsCorrectionForOperate:(PGOperate *)operate modelClick:(BOOL)modelClick usePoints:(BOOL)usePoints correctionDone:(BOOL)correctionDone
{
    if(!modelClick || usePoints || correctionDone || ![self clickNeedsCorrection:operate])
    {
        return NO;
    }
    if(_cooldown > 0)
    {
        _cooldown -= 1;
        NSLog(@"snapshot correct cooldown %ld", (long)_cooldown);
        return NO;
    }
    return YES;
}

- (PGClickCorrection *)correctOperate:(PGOperate *)operate
                         application:(XCUIApplication *)application
                              screen:(PGStepScreen *)screen
                          pixelNodes:(NSArray<PGElementNode *> *)pixelNodes
                           pixelSize:(CGSize)pixelSize
{
    PGClickCorrection *result = [[PGClickCorrection alloc] init];
    result.operate = operate;
    PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
    if(snapshot.failure != nil)
    {
        result.failure = snapshot.failure;
        NSLog(@"snapshot correct failed %@", snapshot.failure);
        result.slow = YES;
        _cooldown = PGSnapshotCorrectCooldownSteps;
        return result;
    }
    result.inspected = YES;
    NSString *pageName = snapshot.pageName;
    BOOL outside = snapshot.outside;
    NSArray<PGElementNode *> *snapshotNodes = snapshot.nodes;
    NSInteger elapsed = snapshot.elapsedMillis;
    result.pageName = pageName;
    result.outside = outside;
    if(outside)
    {
        NSLog(@"snapshot correct outside page %@ elapsed %ld", pageName, (long)elapsed);
        return result;
    }
    if(elapsed > PGSnapshotCorrectBudgetMillis)
    {
        result.slow = YES;
        _cooldown = PGSnapshotCorrectCooldownSteps;
        NSLog(@"snapshot correct slow %ld", (long)elapsed);
        return result;
    }
    if(snapshotNodes.count == 0)
    {
        NSLog(@"snapshot correct miss empty elapsed %ld", (long)elapsed);
        result.operate = [[PGOperate alloc] init];
        return result;
    }
    PGElementNode *control = [PGSnapshotTree controlCoveringRect:operate.rect inNodes:snapshotNodes];
    // A refreshed screen may place another control at the old point. Preserve
    // an already known identity; the next model step can locate it afresh.
    if(control != nil && ((operate.queryIdentifier.length > 0 && ![operate.queryIdentifier isEqual:control.identifier]) ||
                          (operate.queryIdentifier.length == 0 && operate.queryText.length > 0 && ![operate.queryText isEqual:control.label])))
    {
        control = nil;
    }
    if(control != nil)
    {
        operate.name = control.type ?: @"";
        operate.text = control.label.length > 0 ? control.label : control.value;
        operate.rect = control.rect;
        operate.queryIdentifier = control.identifier.length > 0 ? control.identifier : nil;
        operate.queryText = control.label.length > 0 ? control.label : nil;
        NSLog(@"snapshot correct hit %@ %@ elapsed %ld", control.type, operate.text ?: @"", (long)elapsed);
    }
    else
    {
        // The guessed point is not a control. Keep the snapshot tree and do not tap it.
        NSLog(@"snapshot correct miss no-control elapsed %ld", (long)elapsed);
        result.operate = [[PGOperate alloc] init];
    }
    result.nodes = [PGSnapshotTree nodesByAddingHoles:[self tallHoles:pixelNodes pixelSize:pixelSize screenSize:screen.screenSize] toSnapshotNodes:snapshotNodes pixelSize:pixelSize screenSize:screen.screenSize];
    result.corrected = result.nodes.count > 0;
    return result;
}

- (BOOL)clickNeedsCorrection:(PGOperate *)operate
{
    if(operate == nil || [operate.act caseInsensitiveCompare:@"CLICK"] != NSOrderedSame)
    {
        return NO;
    }
    if(operate.text.length == 0)
    {
        return YES;
    }
    return operate.rect.height > 0 && operate.rect.height < 20;
}

- (NSArray<PGElementNode *> *)tallHoles:(NSArray<PGElementNode *> *)holes pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize
{
    if(holes.count == 0 || pixelSize.height < 2 || screenSize.height < 2)
    {
        return @[];
    }
    NSMutableArray<PGElementNode *> *kept = [NSMutableArray array];
    for(PGElementNode *hole in holes)
    {
        if(!hole.clickable)
        {
            continue;
        }
        NSInteger height = (NSInteger)(hole.rect.height * screenSize.height / pixelSize.height);
        if(height < 20)
        {
            continue;
        }
        [kept addObject:hole];
    }
    return kept;
}

@end
