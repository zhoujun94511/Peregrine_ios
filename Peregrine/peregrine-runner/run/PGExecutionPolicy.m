#import "PGExecutionPolicy.h"
#import "PGVisibilityEvidence.h"
#import "PGActionSafety.h"
#import "PGOverlayGate.h"
#import "PGHitTestEvidence.h"
#import "PGTreeIntegrity.h"

@implementation PGExecutionPolicy
{
    PGOperate *_permitted;
    NSDictionary *_sealed;
}
- (instancetype)initWithAllowsRestart:(BOOL)allowsRestart
{
    self = [super init];
    if(self) { _allowsRestart = allowsRestart; _scene = @"ordinary"; }
    return self;
}
- (void)beginStep
{
    _permitted = nil;
    _sealed = nil;
}
- (void)observeTreeIntegrity:(PGTreeIntegrity *)integrity
{
    if(integrity!=nil) _treeIntegrity=integrity;
}
- (void)resetTreeIntegrity
{
    _treeIntegrity = nil;
}
- (void)holdForScene:(NSString *)scene
{
    [self beginStep];
    _protectedScene = YES;
    _scene = scene.length > 0 ? [scene copy] : @"protected";
}
- (NSDictionary *)contentsOfOperate:(PGOperate *)operate
{
    NSMutableDictionary *fields = [[operate dictionary] mutableCopy];
    fields[@"query_id"] = operate.queryIdentifier ?: @"";
    fields[@"query_text"] = operate.queryText ?: @"";
    fields[@"exact_target"] = @(operate.exactTarget);
    fields[@"interior_offset"] = operate.preparedTapOffset ?: NSNull.null;
    fields[@"path"] = operate.path ?: @[];
    // Deep-freeze paths as well: a caller may retain mutable point dictionaries.
    @try
    {
        NSData *data = [NSJSONSerialization dataWithJSONObject:fields options:0 error:NULL];
        return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    }
    @catch(NSException *exception) { return nil; }
}
- (void)observeDecision:(PGOverlayDecision *)decision scene:(NSString *)scene
{
    if(decision == nil) { [self holdForScene:@"unreadable"]; return; }
    [self beginStep];
    _protectedScene = decision.action != PGOverlayActionNone;
    _scene = _protectedScene ? (scene.length > 0 ? [scene copy] : @"protected") : @"ordinary";
    if(decision.action == PGOverlayActionOperate && decision.operate != nil)
    {
        _permitted = decision.operate;
        _sealed = [self contentsOfOperate:_permitted];
    }
}
- (void)authorizeCoverDismissal:(PGOperate *)operate
{
    PGOverlayDecision *decision = [PGOverlayDecision new];
    decision.action = PGOverlayActionOperate;
    decision.operate = operate;
    [self observeDecision:decision scene:@"outside"];
}
- (NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes foreground:(BOOL)foreground resolveElement:(BOOL)resolveElement
{
    NSString *act = operate.act.uppercaseString ?: @"";
    if(self.treeIntegrity!=nil && !self.treeIntegrity.isValid && act.length>0 && ![act isEqual:@"WAIT"])
        return @"source_tree_invalid";
    if(([act isEqual:@"RESTART"] || [act isEqual:@"START"] || [act isEqual:@"TERMINATE"]) && !self.allowsRestart) return @"restart_disabled";
    if(self.protectedScene && act.length > 0 && ![act isEqual:@"WAIT"])
    {
        if(_permitted != operate || _sealed == nil || ![_sealed isEqual:[self contentsOfOperate:operate]])
            return @"protected_scene";
        // Named gate controls are deliberately coordinate-only. Resolving their
        // backing XCUI element can turn a visual ad close into its content CTA.
        if(resolveElement || operate.queryIdentifier.length > 0 || operate.queryText.length > 0)
            return @"protected_element_resolution";
    }
    NSString *denial = [PGActionSafety denialForOperate:operate nodes:nodes foreground:foreground];
    // Gate-sealed operates (paywall/ad exit controls) are exempt; every other action must not tap a
    // purchase / price / membership control, whichever evidence (AX, OCR, visual, grid) produced it.
    BOOL sealedGateOperate = _permitted != nil && _permitted == operate && _sealed != nil;
    if(denial == nil && !sealedGateOperate) denial = [PGActionSafety purchaseDenialForOperate:operate nodes:nodes];
    denial = denial ?: [PGHitTestEvidence denialForOperate:operate nodes:nodes];
    // Dedicated gate controls retain their sealed coordinate-only contract.
    return denial ?: (self.protectedScene ? nil : [PGVisibilityEvidence denialForOperate:operate nodes:nodes]);
}
- (void)finishOperate:(PGOperate *)operate
{
    if(_permitted == operate) [self beginStep];
}
@end
