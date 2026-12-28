#import "PGOverlayAdExit.h"
#import "PGOverlayCloseResolver.h"
#import "PGStepScreen.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"
#import <TargetConditionals.h>
#if __has_include("PGAdVisualClose.h")
#import "PGAdVisualClose.h"
#endif
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

@implementation PGOverlayAdExit
{
    BOOL _tappedLeft;
    BOOL _tappedRight;
    BOOL _adRetriedLeft;
    BOOL _adRetriedRight;
    PGOverlayDecision *_pendingAdDecision;
    BOOL _pendingAdRetry;
    BOOL _adNeedsEffectObservation;
    NSTimeInterval _adEffectStarted;
    NSTimeInterval _adVisualObservedAt;
    BOOL _adVisualAttempted;
    BOOL _adVisualRetried;
    BOOL _sentBack;
    BOOL _confirming;
    BOOL _tappedExit;
    NSTimeInterval _adWaitStarted;
}

- (BOOL)isPendingDecision:(PGOverlayDecision *)decision
{
    return decision != nil && decision == _pendingAdDecision;
}

- (void)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded
{
    if(decision != _pendingAdDecision) return;
    [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"action_result",
        @"act": decision.operate.act ?: @"", @"retry": @(_pendingAdRetry), @"succeeded": @(succeeded)}];
    _adNeedsEffectObservation = succeeded && ![decision.operate.act isEqual:@"RESTART"];
    _adEffectStarted = 0;
    _pendingAdDecision = nil;
}

- (void)clearAdEffect
{
    _adRetriedLeft = NO;
    _adRetriedRight = NO;
    _pendingAdDecision = nil;
    _adNeedsEffectObservation = NO;
    _adEffectStarted = 0;
    _adVisualObservedAt = 0;
    _adVisualAttempted = NO;
    _adVisualRetried = NO;
}

- (void)reset
{
    [self clearAdEffect];
    _adWaitStarted = 0;
    _tappedLeft = NO;
    _tappedRight = NO;
    _sentBack = NO;
    _confirming = NO;
    _tappedExit = NO;
}

- (NSTimeInterval)observationUptime
{
    if(self.uptimeProvider != nil) return self.uptimeProvider();
    return self.eventLog ? [self.eventLog traceUptimeForSite:@"ad_close_wait"] : NSProcessInfo.processInfo.systemUptime;
}

- (BOOL)adCloseStillLoading
{
    NSTimeInterval now = [self observationUptime];
    if(_adWaitStarted <= 0)
    {
        _adWaitStarted = now;
    }
    return now - _adWaitStarted < 8.0;
}

- (void)waitForAd:(PGOverlayDecision *)decision phase:(NSString *)phase
{
    decision.action = PGOverlayActionOperate;
    decision.operate = [PGOverlayCloseResolver waitOperate];
    [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": phase}];
}

- (BOOL)adEffectStillPending:(PGOverlayDecision *)decision
{
    if(!_adNeedsEffectObservation) return NO;
    NSTimeInterval now = [self observationUptime];
    if(_adEffectStarted <= 0) _adEffectStarted = now;
    if(now - _adEffectStarted < 1.0)
    {
        [self waitForAd:decision phase:@"effect_wait"];
        return YES;
    }
    _adNeedsEffectObservation = NO;
    return NO;
}

- (void)noteAdRequest:(PGOverlayDecision *)decision phase:(NSString *)phase side:(NSString *)side retry:(BOOL)retry
{
    _pendingAdDecision = decision;
    _pendingAdRetry = retry;
    NSMutableDictionary *fields = [@{@"phase": phase, @"side": side,
        @"retry": @(retry), @"act": decision.operate.act ?: @""} mutableCopy];
    if([phase isEqual:@"close_requested"])
    {
        fields[@"close_basis"] = [side isEqual:@"visual"] ? @"current_visual" : @"semantic";
        fields[@"target_type"] = decision.operate.name ?: @"";
        PGElementRect rect = decision.operate.rect;
        fields[@"target_rect"] = @[@(rect.left), @(rect.top), @(rect.width), @(rect.height)];
    }
    [self.eventLog recordEventType:@"ad_exit" fields:fields];
}

+ (PGElementNode *)defaultVisualAdCloseForScreen:(PGStepScreen *)screen
{
#if TARGET_OS_IPHONE && __has_include("PGAdVisualClose.h")
    UIImage *image = screen.image ?: [screen ensureScreenshot];
    if(image.CGImage != NULL)
        return [PGAdVisualClose nodeInImage:image.CGImage screenSize:screen.screenSize];
#endif
    return nil;
}

- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen
{
    if(self.visualCloseProvider != nil)
    {
        return self.visualCloseProvider(screen);
    }
    return [PGOverlayAdExit defaultVisualAdCloseForScreen:screen];
}

- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes
{
    if(_adVisualRetried || _sentBack) return NO;
    NSTimeInterval now = [self observationUptime];
    if(_adVisualObservedAt > 0 && now - _adVisualObservedAt < 1.0 &&
       (!_adVisualAttempted || [self adCloseStillLoading])) return NO;
    _adVisualObservedAt = now;
    PGElementNode *node = [self visualAdCloseForScreen:screen];
    NSArray *rect = node ? @[@(node.rect.left), @(node.rect.top), @(node.rect.width), @(node.rect.height)] : nil;
    [self.eventLog traceKind:@"ad_visual" payload:@{
        @"call_id": self.eventLog.observationTrace.lastGateCallID ?: @"", @"gate": @"overlay",
        @"observation_id": screen.observationID ?: (id)NSNull.null,
        @"node": rect ? @{@"rect": rect, @"label": node.label ?: @""} : (id)NSNull.null}];
    NSString *veto = @"unavailable";
    if(node != nil)
    {
        PGElementRect r = node.rect;
        CGFloat width = screen.screenSize.width, height = screen.screenSize.height;
        CGPoint center = CGPointMake(r.left + r.width / 2.0, r.top + r.height / 2.0);
        BOOL isVisualModel = [node.label isEqualToString:@"Visual ad close"];
        BOOL isLandscape = width > height;
        CGFloat maxDim = isVisualModel ? 56.0 : 32.0;
        CGFloat maxTopBand = isVisualModel ? (isLandscape ? 0.28 : 0.22) : 0.20;
        CGFloat cornerEdge = isVisualModel ? (isLandscape ? 0.20 : 0.25) : 0.20;
        BOOL corner = center.x <= width * cornerEdge || center.x >= width * (1.0 - cornerEdge);
        BOOL bounded = r.width >= 9 && r.width <= maxDim && r.height >= 9 && r.height <= maxDim &&
            r.left >= 0 && r.top >= 0 && r.left + r.width <= width && r.top + r.height <= height * maxTopBand;
        veto = !corner || !bounded || [node.enabled isEqual:@NO] ? @"invalid_glyph" : @"";
        if(veto.length == 0)
            for(PGElementNode *other in nodes)
                if([other.enabled isEqual:@NO] && [PGOverlayCloseResolver nodeIsNamedClose:other] &&
                   CGRectIntersectsRect(CGRectMake(r.left,r.top,r.width,r.height),
                       CGRectMake(other.rect.left,other.rect.top,other.rect.width,other.rect.height)))
                { veto = @"disabled_source_conflict"; break; }
    }
    [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"visual_probe", @"found": @(node != nil), @"veto": veto}];
    if(veto.length > 0) return NO;
    if(_adVisualAttempted && [self adCloseStillLoading])
    {
        [self waitForAd:decision phase:@"loading_wait"];
        return YES;
    }
    BOOL retry = _adVisualAttempted;
    if(retry) _adVisualRetried = YES;
    else { _adVisualAttempted = YES; [self adCloseStillLoading]; }
    [PGOverlayCloseResolver tapClose:decision node:node end:0 name:retry ? @"visual_retry" : @"visual" space:screen.screenSize];
    [self noteAdRequest:decision phase:@"close_requested" side:@"visual" retry:retry];
    [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"visual_close_requested", @"retry": @(retry)}];
    return YES;
}

- (void)decideConfirmExit:(PGOverlayDecision *)decision nodes:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points
{
    PGElementNode *exit = [PGOverlayCloseResolver exitNodeIn:nodes space:space points:points];
    if(exit != nil && !_tappedExit)
    {
        _tappedExit = YES;
        [PGOverlayCloseResolver tapClose:decision node:exit end:0 name:@"exit" space:space];
        return;
    }
    if(exit == nil && [self adCloseStillLoading])
    {
        decision.action = PGOverlayActionOperate;
        decision.operate = [PGOverlayCloseResolver waitOperate];
        NSLog(@"overlay ad wait exit");
        return;
    }
    decision.action = PGOverlayActionOperate;
    if(!_sentBack)
    {
        _sentBack = YES;
        decision.operate = [PGOverlayCloseResolver backOperate];
        NSLog(@"overlay ad back");
        return;
    }
    decision.operate = [PGOperate restartWithSource:@"ad_confirmation_exit"];
    NSLog(@"overlay ad restart");
    [self reset];
}

- (void)decideAd:(PGOverlayDecision *)decision nodes:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points screen:(PGStepScreen *)screen
{
    if([PGOverlayCloseResolver nodesConfirmExit:nodes])
    {
        if(!_confirming)
        {
            _confirming = YES;
            _tappedExit = NO;
            _sentBack = NO;
            _adWaitStarted = 0;
        }
        [self decideConfirmExit:decision nodes:nodes space:space points:points];
        return;
    }
    if(_confirming)
    {
        _confirming = NO;
        _tappedExit = NO;
    }
    if([self adEffectStillPending:decision]) return;
    PGElementNode *left = [PGOverlayCloseResolver closeNodeIn:nodes space:space paywall:NO points:points side:0 form:NO accepting:nil eventLog:self.eventLog];
    PGElementNode *right = [PGOverlayCloseResolver closeNodeIn:nodes space:space paywall:NO points:points side:1 form:NO accepting:nil eventLog:self.eventLog];
    BOOL wide = [PGOverlayCloseResolver nodeIsWide:left] || [PGOverlayCloseResolver nodeIsWide:right];
    BOOL rightDistinct = right != nil && (right != left || wide);
    BOOL leftNamed = [PGOverlayCloseResolver nodeIsNamedClose:left];
    BOOL rightNamed = [PGOverlayCloseResolver nodeIsNamedClose:right];
    BOOL leftDisabled = [left.enabled isEqual:@NO];
    BOOL rightDisabled = [right.enabled isEqual:@NO];
    NSUInteger unverified = (left != nil && !leftNamed ? 1 : 0) +
        (rightDistinct && !rightNamed ? 1 : 0);
    if(unverified > 0)
        [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"unverified_observation",
            @"candidate_count": @(unverified), @"reason": @"missing_close_evidence"}];
    if(leftNamed && !leftDisabled && !_tappedLeft)
    {
        _tappedLeft = YES;
        [self adCloseStillLoading];
        [PGOverlayCloseResolver tapClose:decision node:left end:[PGOverlayCloseResolver nodeIsWide:left] ? -1 : 0 name:@"left" space:space];
        [self noteAdRequest:decision phase:@"close_requested" side:@"left" retry:NO];
        return;
    }
    if(rightDistinct && rightNamed && !rightDisabled && !_tappedRight)
    {
        _tappedRight = YES;
        [self adCloseStillLoading];
        [PGOverlayCloseResolver tapClose:decision node:right end:[PGOverlayCloseResolver nodeIsWide:right] ? 1 : 0 name:@"right" space:space];
        [self noteAdRequest:decision phase:@"close_requested" side:@"right" retry:NO];
        return;
    }
    BOOL handledVisual = self.visualCloseDecider != nil
        ? self.visualCloseDecider(decision, screen, nodes)
        : [self decideVisualAdClose:decision screen:screen nodes:nodes];
    if(handledVisual) return;
    if(_adVisualAttempted && !_adVisualRetried && [self adCloseStillLoading])
    {
        [self waitForAd:decision phase:@"loading_wait"];
        return;
    }
    BOOL retryLeft = leftNamed && !leftDisabled && _tappedLeft && !_adRetriedLeft;
    BOOL retryRight = rightDistinct && rightNamed && !rightDisabled && _tappedRight && !_adRetriedRight;
    if((retryLeft || retryRight) && [self adCloseStillLoading])
    {
        [self waitForAd:decision phase:@"loading_wait"];
        return;
    }
    if(retryLeft || retryRight)
    {
        PGElementNode *node = retryLeft ? left : right;
        if(retryLeft) _adRetriedLeft = YES;
        else _adRetriedRight = YES;
        [PGOverlayCloseResolver tapClose:decision node:node end:[PGOverlayCloseResolver nodeIsWide:node] ? (retryLeft ? -1 : 1) : 0
            name:retryLeft ? @"left_retry" : @"right_retry" space:space];
        [self noteAdRequest:decision phase:@"close_requested" side:retryLeft ? @"left" : @"right" retry:YES];
        return;
    }
    BOOL leftPending = left != nil && ((!_tappedLeft && !leftNamed) || (leftDisabled && !_adRetriedLeft));
    BOOL rightPending = right != nil && ((!_tappedRight && !rightNamed) || (rightDisabled && !_adRetriedRight));
    if((leftPending || rightPending) && [self adCloseStillLoading])
    {
        [self waitForAd:decision phase:@"loading_wait"];
        if(leftDisabled || rightDisabled)
            [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"disabled_observation"}];
        NSLog(@"overlay ad wait close");
        return;
    }
    decision.action = PGOverlayActionOperate;
    if(!_sentBack)
    {
        _sentBack = YES;
        decision.operate = [PGOverlayCloseResolver backOperate];
        [self noteAdRequest:decision phase:@"back_requested" side:@"" retry:NO];
        NSLog(@"overlay ad back");
        return;
    }
    decision.operate = [PGOperate restartWithSource:@"ad_exit"];
    NSLog(@"overlay ad restart");
    [self clearAdEffect];
    [self noteAdRequest:decision phase:@"restart_requested" side:@"" retry:NO];
    _tappedLeft = NO;
    _tappedRight = NO;
    _sentBack = NO;
    _confirming = NO;
    _tappedExit = NO;
    _adWaitStarted = 0;
}

@end
