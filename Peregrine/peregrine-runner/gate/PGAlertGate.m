#import "PGAlertGate.h"
#import "PGAlertChoice.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"
#import "PGXCTestIdleBudget.h"

static NSTimeInterval PGAlertGateIdleWaitLimit = 0;
static NSString *PGAlertGateLastSheetKey = nil;
static NSUInteger PGAlertGateSheetStreak = 0;
static NSUInteger PGAlertGateSheetCooldown = 0;
static NSUInteger PGAlertGateAppQueryFailureStreak = 0;
// Consecutive holds where a known alert/prompt had no safe button to tap (scoped by kind).
static NSString *PGAlertGateNoTargetKind = nil;
static NSUInteger PGAlertGateNoTargetStreak = 0;
static const NSUInteger PGAlertGateNoTargetEscalationLimit = 12;
// Consecutive taps on the exact same alert+button that failed to dismiss it
// (e.g. SpringBoard coordinate space mismatch while a landscape app is foreground).
static NSString *PGAlertGateLastTapKey = nil;
static NSUInteger PGAlertGateSameTapStreak = 0;

static NSLock *PGAlertGateInteractionLock(void)
{
    static NSLock *lock = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        lock = [[NSLock alloc] init];
    });
    return lock;
}

// SpringBoard is the only system process queried every step.
// Walking the rest of the system UI catalog stalled exploration for minutes.

static NSArray<NSString *> *PGDismissLabels(void)
{
    return [PGLexicon.sharedLexicon gateWordsForSection:@"alertGate" key:@"dismissLabels"];
}

@implementation PGAlertGate

+ (void)setIdleWaitLimit:(NSTimeInterval)limit
{
    @synchronized([PGAlertGate class])
    {
        PGAlertGateIdleWaitLimit = (isfinite(limit) && limit >= 0.1 && limit <= 5.0) ? limit : 0;
    }
}

+ (NSTimeInterval)idleWaitLimit
{
    @synchronized([PGAlertGate class])
    {
        return PGAlertGateIdleWaitLimit;
    }
}

+ (void)resetHoldState
{
    @synchronized([PGAlertGate class])
    {
        PGAlertGateLastSheetKey = nil;
        PGAlertGateSheetStreak = 0;
        PGAlertGateSheetCooldown = 0;
        PGAlertGateAppQueryFailureStreak = 0;
        PGAlertGateNoTargetStreak = 0;
        PGAlertGateNoTargetKind = nil;
        PGAlertGateLastTapKey = nil;
        PGAlertGateSameTapStreak = 0;
    }
}

+ (BOOL)alertStreaksWithinEscalationLimit
{
    @synchronized([PGAlertGate class])
    {
        return PGAlertGateSameTapStreak <= PGAlertGateNoTargetEscalationLimit &&
            PGAlertGateNoTargetStreak <= PGAlertGateNoTargetEscalationLimit &&
            PGAlertGateSheetStreak <= PGAlertGateNoTargetEscalationLimit;
    }
}

+ (NSUInteger)consecutiveAppQueryFailures
{
    @synchronized([PGAlertGate class])
    {
        return PGAlertGateAppQueryFailureStreak;
    }
}

+ (void)noteAppQueryFailure:(BOOL)failed
{
    @synchronized([PGAlertGate class])
    {
        if(failed) PGAlertGateAppQueryFailureStreak++;
        else PGAlertGateAppQueryFailureStreak = 0;
    }
}

+ (void)installSystemMonitorOn:(XCTestCase *)testCase
{
    [testCase addUIInterruptionMonitorWithDescription:@"system-alert" handler:^BOOL(XCUIElement *alert) {
        NSLock *lock = PGAlertGateInteractionLock();
        if(![lock tryLock])
        {
            return NO;
        }
        @try {
            NSTimeInterval idleLimit = [self idleWaitLimit];
            if(idleLimit > 0)
            {
                __block BOOL handled = NO;
                [[PGXCTestIdleBudget runtimeBudget] performWithLimit:idleLimit block:^{
                    handled = [self tapPrompt:alert kind:@"system-monitor" origin:[self springboard]];
                }];
                return handled;
            }
            return [self tapPrompt:alert kind:@"system-monitor" origin:[self springboard]];
        } @catch (NSException *exception) {
            NSLog(@"alert gate skipped %@", exception.reason ?: exception.name);
            return NO;
        } @finally {
            [lock unlock];
        }
    }];
}

+ (BOOL)dismissBlockingAlertsInApplication:(XCUIApplication *)application
{
    return [self dismissBlockingAlertsInApplication:application checkInApp:YES];
}

+ (BOOL)dismissBlockingAlertsInApplication:(XCUIApplication *)application checkInApp:(BOOL)checkInApp
{
    NSLock *lock = PGAlertGateInteractionLock();
    if(![lock lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.25]])
    {
        return YES;
    }
    @try {
        NSTimeInterval idleLimit = [self idleWaitLimit];
        if(idleLimit > 0)
        {
            __block BOOL handled = NO;
            [[PGXCTestIdleBudget runtimeBudget] performWithLimit:idleLimit block:^{
                if([self dismissSystemAlerts])
                {
                    if([self alertStreaksWithinEscalationLimit])
                        [self noteAppQueryFailure:NO];
                    handled = YES;
                    return;
                }
                handled = checkInApp ? [self dismissInApplication:application] : NO;
            }];
            return handled;
        }
        if([self dismissSystemAlerts])
        {
            if([self alertStreaksWithinEscalationLimit])
                [self noteAppQueryFailure:NO];
            return YES;
        }
        return checkInApp ? [self dismissInApplication:application] : NO;
    } @catch (NSException *exception) {
        NSLog(@"alert gate holding system query unavailable: %@", exception.reason ?: exception.name);
        return YES;
    } @finally {
        [lock unlock];
    }
}

+ (XCUIApplication *)springboard
{
    static XCUIApplication *board = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        board = [[XCUIApplication alloc] initWithBundleIdentifier:@"com.apple.springboard"];
    });
    return board;
}

+ (BOOL)dismissSystemAlerts
{
    XCUIApplication *board = [self springboard];
    return [self dismissContainers:board.alerts kind:@"springboard-alert" origin:board];
}

+ (BOOL)dismissInApplication:(XCUIApplication *)application
{
    // Querying an app that has exited records an XCTest failure, which a @catch cannot stop.
    if(application == nil || application.state != XCUIApplicationStateRunningForeground)
    {
        return NO;
    }
    XCUIElementQuery *alerts = [application descendantsMatchingType:XCUIElementTypeAlert];
    if([self dismissContainers:alerts kind:@"app-prompt" origin:application])
    {
        return YES;
    }
    BOOL coolingDown = NO;
    @synchronized([PGAlertGate class])
    {
        if(PGAlertGateSheetCooldown > 0)
        {
            PGAlertGateSheetCooldown--;
            coolingDown = YES;
        }
    }
    if(coolingDown)
    {
        return NO;
    }
    XCUIElementQuery *sheets = [application descendantsMatchingType:XCUIElementTypeSheet];
    NSUInteger sheetCount = 0;
    @try {
        sheetCount = sheets.count;
    } @catch (NSException *exception) {
        NSLog(@"alert gate holding app-sheet count unavailable: %@", exception.reason ?: exception.name);
        [self noteAppQueryFailure:YES];
        return YES;
    }
    if(sheetCount == 0)
    {
        @synchronized([PGAlertGate class])
        {
            PGAlertGateLastSheetKey = nil;
            PGAlertGateSheetStreak = 0;
            PGAlertGateAppQueryFailureStreak = 0;
        }
        return NO;
    }
    NSArray<XCUIElement *> *allSheets = nil;
    @try {
        allSheets = sheets.allElementsBoundByIndex;
    } @catch (NSException *exception) {
        NSLog(@"alert gate holding app-sheet: %@", exception.reason ?: exception.name);
        [self noteAppQueryFailure:YES];
        return YES;
    }
    for(XCUIElement *sheet in allSheets)
    {
        NSError *error = nil;
        id<XCUIElementSnapshot> shot = nil;
        @try { shot = [sheet snapshotWithError:&error]; } @catch (NSException *exception) { [self noteAppQueryFailure:YES]; return YES; }
        BOOL sheetWithinLimit = [self alertStreaksWithinEscalationLimit];
        if(sheetWithinLimit) [self noteAppQueryFailure:NO];
        if(shot == nil || shot.frame.size.width <= 0 || shot.frame.size.height <= 0) continue;
        NSMutableArray<id<XCUIElementSnapshot>> *buttons = [NSMutableArray array];
        [self collectFrom:shot into:buttons type:XCUIElementTypeButton];
        // Passcode/install/purchase/destructive sheets always stay protected here.
        BOOL sensitiveSheet = [self buttonsLookLikePasscode:buttons] || [self containerOffersInstall:buttons text:shot];
        if(!sensitiveSheet)
        {
            for(id<XCUIElementSnapshot> btn in buttons)
            {
                if([PGOverlayRules textIsPurchase:btn.label] || [PGOverlayRules textHasPrice:btn.label] ||
                   [PGOverlayRules textIsDestructive:btn.label] || [PGOverlayRules textIsGiveUp:btn.label])
                {
                    sensitiveSheet = YES;
                    break;
                }
            }
        }
        id<XCUIElementSnapshot> chosen = [self buttonToTap:buttons inContainer:shot];
        NSString *sheetKey = [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f|%lu|%@",
                              shot.frame.origin.x, shot.frame.origin.y, shot.frame.size.width, shot.frame.size.height,
                              (unsigned long)buttons.count, chosen.label ?: @""];
        NSUInteger streak = 0;
        @synchronized([PGAlertGate class])
        {
            if([sheetKey isEqualToString:PGAlertGateLastSheetKey]) PGAlertGateSheetStreak++;
            else { PGAlertGateLastSheetKey = sheetKey; PGAlertGateSheetStreak = 1; }
            streak = PGAlertGateSheetStreak;
        }
        if(!sensitiveSheet && streak > 2)
        {
            // An in-app Sheet (e.g. SwiftUI .sheet / UISheetPresentationController)
            // that cannot be dismissed by alert taps must not deadlock the run
            // loop forever; release briefly so PGOutsideGate/swipe can handle it.
            NSLog(@"alert gate releasing non-dismissable in-app sheet after %lu tries", (unsigned long)streak);
            @synchronized([PGAlertGate class])
            {
                PGAlertGateSheetStreak = 0;
                PGAlertGateSheetCooldown = 4;
            }
            return NO;
        }
        if(sensitiveSheet && streak > PGAlertGateNoTargetEscalationLimit)
        {
            @synchronized([PGAlertGate class]) { PGAlertGateAppQueryFailureStreak++; }
            NSLog(@"alert gate escalating stuck sensitive sheet (holds=%lu)", (unsigned long)streak);
        }
        if(chosen != nil && !CGRectIsEmpty(chosen.frame))
        {
            NSLog(@"dismiss app-sheet button %@", chosen.label ?: @"");
            XCUICoordinate *top = [application coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
            XCUICoordinate *target = [top coordinateWithOffset:CGVectorMake(CGRectGetMidX(chosen.frame), CGRectGetMidY(chosen.frame))];
            NSTimeInterval idleLimit = [self idleWaitLimit];
            if(idleLimit > 0)
                [[PGXCTestIdleBudget runtimeBudget] performWithLimit:idleLimit block:^{ [target tap]; }];
            else [target tap];
            return YES;
        }
        // In-app sheet with text entry and no Cancel/dismiss button (e.g. search/filter
        // sheet) cannot be dismissed by AlertGate; release after bounded hold.
        if(!sensitiveSheet && [self containerAcceptsText:shot])
        {
            @synchronized([PGAlertGate class])
            {
                PGAlertGateSheetStreak = 0;
                PGAlertGateSheetCooldown = 4;
            }
            return NO;
        }
        return YES;
    }
    return NO;
}

+ (BOOL)dismissContainers:(XCUIElementQuery *)containers kind:(NSString *)kind origin:(XCUIApplication *)origin
{
    BOOL isAppPrompt = [kind isEqualToString:@"app-prompt"];
    NSUInteger count = 0;
    @try {
        count = containers.count;
    } @catch (NSException *exception) {
        NSLog(@"alert gate holding %@ count unavailable: %@", kind, exception.reason ?: exception.name);
        if(isAppPrompt) [self noteAppQueryFailure:YES];
        return YES;
    }
    if(count == 0)
    {
        @synchronized([PGAlertGate class])
        {
            if([PGAlertGateNoTargetKind isEqualToString:kind])
            {
                PGAlertGateNoTargetKind = nil;
                PGAlertGateNoTargetStreak = 0;
            }
            if([PGAlertGateLastTapKey hasPrefix:[kind stringByAppendingString:@"|"]])
            {
                PGAlertGateLastTapKey = nil;
                PGAlertGateSameTapStreak = 0;
            }
        }
        if(isAppPrompt && [self alertStreaksWithinEscalationLimit]) [self noteAppQueryFailure:NO];
        return NO;
    }
    @try {
        for(XCUIElement *container in containers.allElementsBoundByIndex)
        {
            if([self tapPrompt:container kind:kind origin:origin])
            {
                @synchronized([PGAlertGate class])
                {
                    if([PGAlertGateNoTargetKind isEqualToString:kind])
                    {
                        PGAlertGateNoTargetKind = nil;
                        PGAlertGateNoTargetStreak = 0;
                    }
                }
                if(isAppPrompt && [self alertStreaksWithinEscalationLimit]) [self noteAppQueryFailure:NO];
                return YES;
            }
        }
        // A known prompt with no safe tap keeps holding, but must not pin the run forever:
        // after a bounded number of holds feed the existing app-unavailable restart escalation.
        BOOL escalate = NO;
        @synchronized([PGAlertGate class])
        {
            if([PGAlertGateNoTargetKind isEqualToString:kind]) PGAlertGateNoTargetStreak++;
            else { PGAlertGateNoTargetKind = kind; PGAlertGateNoTargetStreak = 1; }
            if(PGAlertGateNoTargetStreak > PGAlertGateNoTargetEscalationLimit)
            {
                PGAlertGateAppQueryFailureStreak++;
                escalate = YES;
            }
        }
        if(escalate)
            NSLog(@"alert gate escalating unanswerable %@ (holds=%lu)", kind, (unsigned long)PGAlertGateNoTargetStreak);
        else if(isAppPrompt && [self alertStreaksWithinEscalationLimit]) [self noteAppQueryFailure:NO];
    } @catch (NSException *exception) {
        NSLog(@"alert gate holding %@: %@", kind, exception.reason ?: exception.name);
        if(isAppPrompt) [self noteAppQueryFailure:YES];
    }
    // A known prompt with no safe tap (or a failed observation/injection) still blocks exploration.
    // This BOOL tells the run loop to wait; the interruption monitor uses tapPrompt's actual result.
    return YES;
}

+ (BOOL)tapPrompt:(XCUIElement *)container kind:(NSString *)kind origin:(XCUIApplication *)origin
{
    if(container == nil)
    {
        return NO;
    }
    // A vanished alert records an XCTest failure when its buttons are queried. One snapshot either
    // yields the buttons or says the alert is already gone, and @catch cannot clear that failure.
    NSError *error = nil;
    id<XCUIElementSnapshot> shot = [container snapshotWithError:&error];
    if(shot == nil || shot.frame.size.width <= 0 || shot.frame.size.height <= 0)
    {
        return NO;
    }
    NSMutableArray<id<XCUIElementSnapshot>> *buttons = [NSMutableArray array];
    [self collectFrom:shot into:buttons type:XCUIElementTypeButton];
    id<XCUIElementSnapshot> button = [self buttonToTap:buttons inContainer:shot];
    CGRect frame = button == nil ? CGRectZero : button.frame;
    if(button == nil || CGRectIsEmpty(frame))
    {
        NSLog(@"alert gate holding %@ no safe target", kind);
        return NO;
    }
    NSString *buttonLabel = button.label ?: @"";
    NSString *tapKey = [NSString stringWithFormat:@"%@|%.0f,%.0f,%.0f,%.0f|%@",
                        kind ?: @"", shot.frame.origin.x, shot.frame.origin.y,
                        shot.frame.size.width, shot.frame.size.height, buttonLabel];
    NSUInteger sameTapStreak = 1;
    @synchronized([PGAlertGate class])
    {
        if([tapKey isEqualToString:PGAlertGateLastTapKey])
        {
            PGAlertGateSameTapStreak++;
        }
        else
        {
            PGAlertGateLastTapKey = tapKey;
            PGAlertGateSameTapStreak = 1;
        }
        sameTapStreak = PGAlertGateSameTapStreak;
        if(sameTapStreak > PGAlertGateNoTargetEscalationLimit)
        {
            PGAlertGateAppQueryFailureStreak++;
        }
    }
    NSTimeInterval idleLimit = [self idleWaitLimit];
    if(sameTapStreak >= 2)
    {
        // Coordinate tap on SpringBoard can miss when a landscape app is foreground
        // (SpringBoard's normalized origin does not match rotated alert frame coords).
        // Fall back to direct XCUIElement tap so XCTest resolves the real hit point.
        NSLog(@"dismiss %@ element-tap button %@ (retry=%lu)", kind, buttonLabel, (unsigned long)sameTapStreak);
        BOOL tappedElement = NO;
        @try {
            XCUIElement *buttonElement = buttonLabel.length > 0 ? [container.buttons[buttonLabel] firstMatch] : nil;
            if(buttonElement != nil && buttonElement.exists)
            {
                if(idleLimit > 0)
                    [[PGXCTestIdleBudget runtimeBudget] performWithLimit:idleLimit block:^{ [buttonElement tap]; }];
                else [buttonElement tap];
                tappedElement = YES;
            }
        } @catch (NSException *exception) {
            NSLog(@"alert gate element-tap failed %@: %@", kind, exception.reason ?: exception.name);
        }
        if(tappedElement) return YES;
    }
    NSLog(@"dismiss %@ button %@", kind, buttonLabel);
    // XCUIElement tap waits for the app's animations to finish, up to a minute.
    XCUICoordinate *top = [origin coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
    XCUICoordinate *target = [top coordinateWithOffset:CGVectorMake(CGRectGetMidX(frame), CGRectGetMidY(frame))];
    if(idleLimit > 0)
        [[PGXCTestIdleBudget runtimeBudget] performWithLimit:idleLimit block:^{ [target tap]; }];
    else [target tap];
    return YES;
}

+ (void)collectFrom:(id<XCUIElementSnapshot>)node into:(NSMutableArray<id<XCUIElementSnapshot>> *)found type:(XCUIElementType)type
{
    if(node.elementType == type)
    {
        [found addObject:node];
    }
    for(id<XCUIElementSnapshot> child in node.children)
    {
        [self collectFrom:child into:found type:type];
    }
}

+ (id<XCUIElementSnapshot>)buttonToTap:(NSArray<id<XCUIElementSnapshot>> *)buttons inContainer:(id<XCUIElementSnapshot>)container
{
    NSMutableArray<NSString *> *labels = [NSMutableArray arrayWithCapacity:buttons.count];
    for(id<XCUIElementSnapshot> button in buttons)
        [labels addObject:button.label ?: @""];
    BOOL dismissOnly = [self buttonsLookLikePasscode:buttons] || [self containerAcceptsText:container] ||
        [self containerOffersInstall:buttons text:container];
    NSNumber *index = [PGAlertChoice indexForLabels:labels dismissLabels:PGDismissLabels() dismissOnly:dismissOnly];
    return index == nil ? nil : buttons[index.unsignedIntegerValue];
}

+ (BOOL)containerOffersInstall:(NSArray<id<XCUIElementSnapshot>> *)buttons text:(id<XCUIElementSnapshot>)container
{
    for(id<XCUIElementSnapshot> button in buttons)
    {
        if([PGOverlayRules textIsInstall:button.label])
        {
            return YES;
        }
    }
    NSMutableArray<id<XCUIElementSnapshot>> *texts = [NSMutableArray array];
    [self collectFrom:container into:texts type:XCUIElementTypeStaticText];
    for(id<XCUIElementSnapshot> text in texts)
    {
        if([PGOverlayRules textIsInstall:text.label])
        {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)buttonsLookLikePasscode:(NSArray<id<XCUIElementSnapshot>> *)buttons
{
    for(id<XCUIElementSnapshot> button in buttons)
    {
        NSString *label = [button.label stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if(label.length == 1 && [label rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet]].location != NSNotFound)
        {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)containerAcceptsText:(id<XCUIElementSnapshot>)container
{
    NSMutableArray<id<XCUIElementSnapshot>> *fields = [NSMutableArray array];
    [self collectFrom:container into:fields type:XCUIElementTypeTextField];
    if(fields.count > 0)
    {
        return YES;
    }
    [self collectFrom:container into:fields type:XCUIElementTypeSecureTextField];
    return fields.count > 0;
}

@end
