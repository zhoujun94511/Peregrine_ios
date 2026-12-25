#import "PGKeyboardEscape.h"
#import "PGActionSafety.h"
#import "PGOverlayRules.h"
#import <math.h>

static const NSUInteger PGKeyboardEscapeTriggerSteps = 2;
static const NSUInteger PGKeyboardEscapeMaxAttemptsPerPage = 2;

static BOOL PGKeyboardDismissLabelMatches(NSString *text)
{
    if(text.length == 0) return NO;
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if(trimmed.length == 0 || trimmed.length > 24) return NO;
    static NSSet<NSString *> *exactWords;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exactWords = [NSSet setWithArray:@[
            @"done", @"hide", @"hide keyboard", @"dismiss", @"close", @"ok",
            @"完成", @"收起", @"隐藏键盘", @"收起键盘", @"关闭", @"确定",
            @"完了", @"閉じる", @"완료", @"닫기", @"fertig", @"listo", @"terminer"
        ]];
    });
    return [exactWords containsObject:trimmed];
}

static BOOL PGKeyboardPointHitsInteractiveOrDestructive(CGPoint point, NSArray<PGElementNode *> *flat)
{
    if([PGActionSafety denialForInjectionPoint:point nodes:flat] != nil) return YES;
    for(PGElementNode *node in flat)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(!(node.clickable || node.interactive)) continue;
        PGElementRect r = node.rect;
        if(point.x >= r.left - 4 && point.x <= r.left + r.width + 4 &&
           point.y >= r.top - 4 && point.y <= r.top + r.height + 4)
        {
            return YES;
        }
    }
    return NO;
}

@implementation PGKeyboardEscape
{
    NSUInteger _consecutiveKeyboardSteps;
    uint64_t _lastFingerprint;
    NSMutableDictionary<NSNumber *, NSNumber *> *_attemptsByPage;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _attemptsByPage = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSUInteger)consecutiveKeyboardSteps
{
    return _consecutiveKeyboardSteps;
}

- (void)reset
{
    _consecutiveKeyboardSteps = 0;
    _lastFingerprint = 0;
    [_attemptsByPage removeAllObjects];
}

- (nullable PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes
                            fingerprint:(uint64_t)fingerprint
                        keyboardVisible:(BOOL)keyboardVisible
                           keyboardTopY:(CGFloat)keyboardTopY
                      keyboardHasSubmit:(BOOL)keyboardHasSubmit
                             screenSize:(CGSize)screenSize
{
    if(!keyboardVisible || screenSize.width < 100 || screenSize.height < 160 || !isfinite(keyboardTopY) || keyboardTopY <= 0)
    {
        _consecutiveKeyboardSteps = 0;
        _lastFingerprint = fingerprint;
        return nil;
    }

    // Only escalate when keyboard exposes no submit key, OR the exact same
    // screen stays stuck with the keyboard open across repeated steps.
    BOOL stuckSamePage = (fingerprint != 0 && fingerprint == _lastFingerprint);
    if(!keyboardHasSubmit || stuckSamePage)
    {
        _consecutiveKeyboardSteps += 1;
    }
    else
    {
        _consecutiveKeyboardSteps = 0;
    }
    _lastFingerprint = fingerprint;

    if(_consecutiveKeyboardSteps < PGKeyboardEscapeTriggerSteps) return nil;

    NSNumber *pageKey = @(fingerprint);
    NSUInteger used = [_attemptsByPage[pageKey] unsignedIntegerValue];
    if(used >= PGKeyboardEscapeMaxAttemptsPerPage) return nil;

    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:nodes ?: @[]];

    // 1. Prefer an explicit safe keyboard accessory toolbar button (Done / 完成 / 收起)
    // immediately above keyboardTopY.
    PGElementNode *toolbarDismiss = nil;
    for(PGElementNode *node in flat)
    {
        if(!node.visible || !(node.clickable || node.interactive)) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        if([PGActionSafety nodeIsDestructive:node]) continue;
        PGElementRect r = node.rect;
        if(r.width <= 0 || r.height <= 0 || r.height > 64) continue;
        if(r.top < (NSInteger)(keyboardTopY - 84) || r.top + r.height > (NSInteger)(keyboardTopY + 16)) continue;
        NSString *label = node.label.length > 0 ? node.label : (node.identifier ?: @"");
        if([PGOverlayRules textHasPrice:label] || [PGOverlayRules textIsPurchase:label] ||
           [PGOverlayRules textIsFormSubmission:label]) continue;
        if(PGKeyboardDismissLabelMatches(label))
        {
            toolbarDismiss = node;
            break;
        }
    }

    if(_attemptsByPage.count >= 256) [_attemptsByPage removeAllObjects];
    _attemptsByPage[pageKey] = @(used + 1);
    _consecutiveKeyboardSteps = 0;

    if(toolbarDismiss != nil)
    {
        PGOperate *tap = [PGOperate clickOnNode:toolbarDismiss];
        tap.name = @"keyboard:toolbar_dismiss";
        tap.actionID = @"KEYBOARD_DISMISS_TOOLBAR";
        return tap;
    }

    // 2. Otherwise tap a clear non-interactive point just above the keyboard
    // (or gentle downward swipe if no clear point exists) to dismiss it.
    CGFloat safeY = MAX(100.0, keyboardTopY - 26.0);
    if(safeY < keyboardTopY - 8.0)
    {
        const CGFloat xFractions[] = {0.5, 0.18, 0.82};
        for(NSUInteger i = 0; i < 3; i++)
        {
            CGPoint pt = CGPointMake(screenSize.width * xFractions[i], safeY);
            if(!PGKeyboardPointHitsInteractiveOrDestructive(pt, flat))
            {
                PGOperate *tap = [[PGOperate alloc] init];
                tap.act = @"CLICK";
                tap.name = @"keyboard:blank_dismiss";
                tap.actionID = @"KEYBOARD_DISMISS_TAP";
                tap.rect = (PGElementRect){(NSInteger)llround(pt.x), (NSInteger)llround(pt.y), 1, 1};
                return tap;
            }
        }
    }

    PGOperate *swipe = [[PGOperate alloc] init];
    swipe.act = @"SWIPE";
    swipe.name = @"keyboard:swipe_dismiss";
    swipe.actionID = @"KEYBOARD_DISMISS_SWIPE";
    NSInteger startY = (NSInteger)llround(MAX(120.0, keyboardTopY - 40.0));
    NSInteger endY = (NSInteger)llround(MIN(screenSize.height - 40.0, keyboardTopY + 120.0));
    swipe.rect = (PGElementRect){(NSInteger)llround(screenSize.width * 0.5), startY, 1, MAX(60, endY - startY)};
    return swipe;
}

@end
