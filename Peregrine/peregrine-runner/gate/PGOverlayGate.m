#import "PGOverlayGate.h"
#import "PGOverlayCloseResolver.h"
#import "PGOverlayAdExit.h"
#import "PGFormExit.h"
#import "PGPaywallExit.h"
#import "PGTreeIntegrity.h"
#import "PGSnapshotTree.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"
#import "PGActionFilter.h"
#import "PGFormRecovery.h"
#import "PGReviewPrompt.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"
#import <TargetConditionals.h>
#if __has_include("PGAdVisualClose.h")
#import "PGAdVisualClose.h"
#endif
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif

@implementation PGOverlayDecision
@end

@implementation PGOverlayGate
{
    PGPaywallExit *_paywall;
    PGOverlayAdExit *_adExit;
    PGOverlayDecision *_pendingPaywallDecision;
    PGOverlayKind _kind;
    NSInteger _absent;
    PGFormRecovery *_form;
    PGReviewPrompt *_review;
    PGOverlayDecision *_pendingFormDecision;
    NSDictionary *_ordinaryFormContext;
    NSDictionary *_formOriginContext;
    BOOL _observedThisStep;
}

#pragma mark - Lifecycle & Feedback

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _allowsRestart = YES;
        _paywall = [PGPaywallExit new];
        _adExit = [[PGOverlayAdExit alloc] init];
        _form = [[PGFormRecovery alloc] init];
        _review = [[PGReviewPrompt alloc] init];
        __weak PGOverlayGate *weakSelf = self;
        _adExit.uptimeProvider = ^NSTimeInterval {
            PGOverlayGate *owner = weakSelf;
            return owner ? [owner observationUptime] : NSProcessInfo.processInfo.systemUptime;
        };
        _adExit.visualCloseProvider = ^PGElementNode *(PGStepScreen *screen) {
            PGOverlayGate *owner = weakSelf;
            return owner ? [owner visualAdCloseForScreen:screen] : nil;
        };
        _adExit.visualCloseDecider = ^BOOL(PGOverlayDecision *decision, PGStepScreen *screen, NSArray<PGElementNode *> *nodes) {
            PGOverlayGate *owner = weakSelf;
            return owner ? [owner decideVisualAdClose:decision screen:screen nodes:nodes] : NO;
        };
        _review.eventHandler = ^(NSDictionary *fields) {
            [weakSelf.eventLog recordEventType:@"review_prompt" fields:fields];
            NSLog(@"overlay review %@ attempt %@", fields[@"phase"], fields[@"attempt"]);
        };
        _form.eventHandler = ^(NSDictionary *fields) {
            PGOverlayGate *owner=weakSelf;
            if(owner && [fields[@"phase"] isEqual:@"detected"])
            {
                // A new visit may use only the preceding ordinary observation.
                // A second form detected within a visit has no such origin.
                owner->_formOriginContext=owner->_ordinaryFormContext;
                owner->_ordinaryFormContext=nil;
            }
            [weakSelf.eventLog recordEventType:@"form_recovery" fields:fields];
            NSLog(@"overlay form %@ stage %@ attempt %@", fields[@"phase"], fields[@"stage"] ?: @"observe", fields[@"attempt"]);
        };
    }
    return self;
}

- (void)beginStep
{
    [self.eventLog traceKind:@"step" payload:@{@"component": @"overlay"}];
    if(!_observedThisStep)
    {
        [_paywall suspend];
        _pendingPaywallDecision=nil;
        [_form suspendObservation];
        if(!_form.active) _ordinaryFormContext=nil;
    }
    _observedThisStep = NO;
}

- (BOOL)protectingPaywall {return _paywall.active;}
- (NSString *)paywallExitEndReason {return _paywall.endReason;}
- (NSString *)formExitEndReason {return _form.endReason;}
- (NSDictionary *)paywallExitFields {return _paywall.fields;}
- (void)noteOrdinaryExploration {[_paywall clearReturnedWithoutExit];}
- (void)noteUnavailablePaywallObservation
{
    [self noteUnavailablePaywallScreen:nil];
}
- (void)noteUnavailablePaywallScreen:(PGStepScreen *)screen
{
    [_paywall suspend];
    _pendingPaywallDecision=nil;
    [_paywall observeSettlementScene:nil observationID:screen.observationID captured:screen.captureStartedAt readable:NO];
}

- (void)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded
{
    [self noteDecision:decision succeeded:succeeded returnedAt:self.eventLog ? [self.eventLog currentUptime] : NSProcessInfo.processInfo.systemUptime];
}

- (BOOL)noteDecision:(PGOverlayDecision *)decision succeeded:(BOOL)succeeded returnedAt:(NSTimeInterval)returnedAt
{
    // Only the outstanding object can supply return correlation. A late or
    // duplicate decision must not masquerade as the latest trace call.
    if(decision!=_pendingPaywallDecision && ![_adExit isPendingDecision:decision] && decision!=_pendingFormDecision) return NO;
    [self.eventLog traceKind:@"gate_feedback" payload:@{
        @"call_id": self.eventLog.observationTrace.lastGateCallID ?: @"", @"succeeded": @(succeeded), @"returned_at": @(returnedAt)}];
    if(decision==_pendingPaywallDecision)
    {
        [_paywall noteCommandReturnedAt:returnedAt];
        NSMutableDictionary *fields=[_paywall.fields mutableCopy];
        fields[@"phase"]=@"command_returned"; fields[@"act"]=decision.operate.act ?: @"";
        fields[@"succeeded"]=@(succeeded); fields[@"returned_at"]=@(returnedAt);
        [self.eventLog recordEventType:@"paywall_exit" fields:fields];
        _pendingPaywallDecision=nil;
    }
    if([_adExit isPendingDecision:decision])
    {
        _adExit.eventLog = self.eventLog;
        [_adExit noteDecision:decision succeeded:succeeded];
    }
    if(decision == _pendingFormDecision)
    { [_form noteActionSucceeded:succeeded]; _pendingFormDecision = nil; }
    return YES;
}

// Observed semantic context, not proof of a complete UI or a foreground form
// container. Preserve multiplicity and all visible node identities; raw paths
// and generations cannot be compared between acquisitions. Image position alone
// may animate within an otherwise unchanged page, so keep image identity/count
// but require exact geometry for other nodes. Unknown/changed contexts retain
// the existing conservative bank protection.
#pragma mark - Form Classification & Decision

- (NSDictionary *)formContextForNodes:(NSArray<PGElementNode *> *)nodes screen:(PGStepScreen *)screen points:(BOOL)points readable:(BOOL)readable
{
    if(!readable || !points || !screen.hierarchyInspected || screen.outside ||
       screen.hierarchyUnread || !screen.observationID.length || !screen.source.length) return nil;
    NSMutableArray<NSString *> *contracts=[NSMutableArray arrayWithCapacity:nodes.count];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width<=0 || node.rect.height<=0) continue;
        NSString *type=node.type.lowercaseString ?: @"";
        NSString *ident=node.identifier ?: @"";
        NSString *label=node.label ?: @"";
        BOOL isImage=[type isEqual:@"image"] || [type isEqual:@"uiimageview"];
        NSString *geom=isImage ? @"-" : [NSString stringWithFormat:@"%ld,%ld,%ld,%ld",
            (long)node.rect.left,(long)node.rect.top,(long)node.rect.width,(long)node.rect.height];
        NSString *entry=[NSString stringWithFormat:@"%lu:%@|%lu:%@|%lu:%@|%@|%d%d%d",
            (unsigned long)type.length,type,(unsigned long)ident.length,ident,
            (unsigned long)label.length,label,geom,
            node.clickable ? 1 : 0,node.interactive ? 1 : 0,node.scrollable ? 1 : 0];
        [contracts addObject:entry];
    }
    if(!contracts.count) return nil;
    NSArray *scope=@[screen.source,screen.activity ?: @"",@(screen.screenSize.width),@(screen.screenSize.height)];
    return @{@"scope":scope,@"nodes":[contracts sortedArrayUsingSelector:@selector(compare:)],
        @"observation_id":screen.observationID};
}

- (BOOL)decideForm:(PGOverlayDecision *)decision nodes:(NSArray<PGElementNode *> *)nodes screen:(PGStepScreen *)screen space:(CGSize)space points:(BOOL)points readable:(BOOL)readable
{
    NSTimeInterval classificationStarted = NSProcessInfo.processInfo.systemUptime;
    PGElementNode *field = [self emptyEntryIn:nodes];
    PGElementNode *close = [self closeNodeIn:nodes space:space paywall:YES points:YES side:-1 form:YES];
    NSDictionary *evidence = readable ? [self formEvidenceInNodes:nodes space:space] :
        @{@"role": @"unknown", @"basis": @"unreadable", @"recognized": @NO};
    BOOL recognized=readable && [evidence[@"recognized"] boolValue];
    NSDictionary *context=[self formContextForNodes:nodes screen:screen points:points readable:readable];
    // Validate before the detected event binds a candidate to the new visit,
    // including a form that disappears immediately after its very first frame.
    if(recognized && (!context || ![context[@"scope"] isEqual:_ordinaryFormContext[@"scope"]]))
        _ordinaryFormContext=nil;
    if(_form.active && context && ![context[@"scope"] isEqual:_formOriginContext[@"scope"]])
        _formOriginContext=nil;
    BOOL originObserved=context && _formOriginContext &&
        ![context[@"observation_id"] isEqual:_formOriginContext[@"observation_id"]] &&
        [context[@"scope"] isEqual:_formOriginContext[@"scope"]] &&
        [context[@"nodes"] isEqual:_formOriginContext[@"nodes"]];
    NSMutableDictionary *fields = [evidence mutableCopy];
    fields[@"observation_id"] = screen.observationID ?: @"";
    fields[@"source"] = screen.source ?: @"";
    fields[@"pre_form_context_observed"] = @(originObserved);
    fields[@"duration_ms"] = @((NSProcessInfo.processInfo.systemUptime - classificationStarted) * 1000);
    [self.eventLog recordEventType:@"form_classification" fields:fields];
    PGFormStep step = [_form observeNodes:nodes activity:screen.activity
        recognized:recognized
        readable:readable hasEmptyEntry:field != nil hasClose:close != nil allowsRestart:self.allowsRestart
        observationID:screen.observationID preFormContextObserved:originObserved];
    if(step == PGFormStepNone)
    {
        _ordinaryFormContext=!recognized ? context : nil;
        _formOriginContext=nil;
        return NO;
    }
    decision.outcomeScene = readable ? @"form" : nil;
    decision.action = PGOverlayActionOperate;
    switch(step)
    {
        case PGFormStepFill:
            decision.operate = [PGOperate clickOnNode:field];
            decision.operate.act = @"TYPE";
            decision.operate.text = @"peregrine";
            break;
        case PGFormStepClose:
            decision.operate = [PGOperate clickOnNode:close];
            break;
        case PGFormStepBack:
            decision.operate = [self backOperate];
            break;
        case PGFormStepDismiss:
            decision.operate = [[PGOperate alloc] init];
            decision.operate.act = @"SWIPE";
            decision.operate.rect = (PGElementRect){(NSInteger)(screen.screenSize.width / 2), (NSInteger)(screen.screenSize.height * 0.12), 1, (NSInteger)(screen.screenSize.height * 0.65)};
            decision.operate.actionID = @"DISMISS";
            break;
        case PGFormStepRestart:
            decision.operate = [PGOperate restartWithSource:@"form_exit"];
            break;
        default:
            decision.operate = [self waitOperate];
            decision.operate.throttle = 500;
            break;
    }
    if(!points && (step == PGFormStepFill || step == PGFormStepClose))
        [decision.operate scaleFromSize:space toSize:screen.screenSize];
    _pendingFormDecision = step == PGFormStepWait ? nil : decision;
    return YES;
}

static BOOL PGOverlayPixelFallbackHasReadableCanvas(PGStepScreen *screen)
{
    // Pure-canvas games (e.g., Cocos/Unity) legitimately have empty AX trees
    // after a paywall restart while returning to ordinary gameplay (pixelFallback=YES,
    // hierarchyInspected=YES, !hierarchyUnread, non-empty OCR/visual/pixel nodes,
    // and overlay==PGOverlayKindNone). Treat such verified canvases as readable
    // so paywall exit settlement does not falsely terminate as paywall_exit_unverified.
    if(!screen.pixelFallback || screen.fingerprint == 0 || screen.nodes.count == 0) return NO;
    // A synthetic backoff snapshot never read the AX tree: it cannot verify that a paywall is gone.
    if(screen.axSkipped) return NO;
    if(screen.hierarchyUnread || !screen.hierarchyInspected) return NO;
    if(screen.treeIntegrity && !screen.treeIntegrity.isValid) return NO;
    return YES;
}

#pragma mark - Entry Point & Scene Classification

- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    [self.eventLog.observationTrace beginGate:@"overlay" screen:screen uptime:[self.eventLog currentUptime]];
    PGOverlayDecision *decision = [self decideForScreen:screen application:application];
    BOOL settlementReadable = screen.fingerprint!=0 && (screen.usePoints || PGOverlayPixelFallbackHasReadableCanvas(screen)) &&
        screen.nodes.count>0 && !screen.hierarchyUnread && screen.hierarchyInspected &&
        (!screen.treeIntegrity || screen.treeIntegrity.isValid);
    [_paywall observeSettlementScene:decision.outcomeScene observationID:screen.observationID captured:screen.captureStartedAt
        readable:settlementReadable];
    if([decision.operate.act isEqual:@"RESTART"] && ![decision.operate.restartSource isEqual:@"paywall_exit"])
        [_paywall stopBeforeCompetingRestart];
    [self.eventLog.observationTrace endGate:decision screen:screen uptime:[self.eventLog currentUptime]];
    return decision;
}

- (PGOverlayDecision *)decideForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    PGOverlayDecision *decision = [[PGOverlayDecision alloc] init];
    if(_pendingPaywallDecision) {[_paywall suspend]; _pendingPaywallDecision=nil;}
    if(screen.fingerprint == 0)
    {
        [_paywall suspend];
        _observedThisStep = YES;
        [self decideForm:decision nodes:@[] screen:screen space:screen.screenSize points:YES readable:NO];
        if(_paywall.active) {decision.action=PGOverlayActionOperate;decision.operate=[self waitOperate];}
        return decision;
    }
    BOOL points = screen.usePoints;
    CGSize space = points ? screen.screenSize : screen.pixelSize;
    NSArray<PGElementNode *> *nodes = [PGElementNode flattenedNodes:screen.nodes];
    BOOL hasText = [self nodesHaveText:nodes];
    BOOL onlyOCRText = !points && hasText && ![self nodesHaveNonOCRText:nodes];
    if(!hasText || onlyOCRText)
    {
        // Protection must use this step's semantics on the first frame and
        // while pixels change. When pixel-space text comes solely from Vision
        // OCR (onlyOCRText), still inspect the AX snapshot so protected close
        // buttons and AX-only paywalls/ads remain operable in point space.
        NSArray<PGElementNode *> *snapNodes = [PGElementNode flattenedNodes:[self snapshotNodesForScreen:screen application:application]];
        if(onlyOCRText)
        {
            BOOL canScale = screen.pixelSize.width > 0 && screen.pixelSize.height > 0 &&
                screen.screenSize.width > 0 && screen.screenSize.height > 0;
            if(snapNodes.count > 0 || canScale)
            {
                NSMutableArray<PGElementNode *> *merged = [snapNodes mutableCopy] ?: [NSMutableArray array];
                CGFloat sx = canScale ? (screen.screenSize.width / screen.pixelSize.width) : 1.0;
                CGFloat sy = canScale ? (screen.screenSize.height / screen.pixelSize.height) : 1.0;
                for(PGElementNode *ocrNode in nodes)
                {
                    if(ocrNode.label.length == 0 && ocrNode.value.length == 0 && ocrNode.identifier.length == 0) continue;
                    PGElementNode *scaled = [PGElementNode new];
                    scaled.type = ocrNode.type;
                    scaled.rawType = ocrNode.rawType;
                    scaled.identifier = ocrNode.identifier;
                    scaled.label = ocrNode.label;
                    scaled.value = ocrNode.value;
                    scaled.controller = ocrNode.controller;
                    scaled.path = ocrNode.path;
                    scaled.visible = ocrNode.visible;
                    scaled.clickable = ocrNode.clickable;
                    scaled.interactive = ocrNode.interactive;
                    scaled.scrollable = ocrNode.scrollable;
                    scaled.sheet = ocrNode.sheet;
                    scaled.enabled = ocrNode.enabled;
                    scaled.rect = canScale ? (PGElementRect){
                        (NSInteger)llround(ocrNode.rect.left * sx),
                        (NSInteger)llround(ocrNode.rect.top * sy),
                        MAX(1, (NSInteger)llround(ocrNode.rect.width * sx)),
                        MAX(1, (NSInteger)llround(ocrNode.rect.height * sy))
                    } : ocrNode.rect;
                    [merged addObject:scaled];
                }
                nodes = merged;
                points = YES;
                space = screen.screenSize;
            }
        }
        else if(snapNodes.count > 0)
        {
            nodes = snapNodes;
            points = YES;
            space = screen.screenSize;
        }
    }
    space = [self space:space coveringNodes:nodes];
    PGOverlayKind overlay = [self kindOfNodes:nodes inSpace:space];
    if(overlay == PGOverlayKindNone) overlay = [PGOverlayCloseResolver visualEvidenceKindForNodes:nodes visualEvidence:screen.visualEvidence space:space];
    if(overlay == PGOverlayKindNone && [screen.source isEqualToString:@"stub"] && screen.activity.length > 0)
    {
        for(NSString *marker in [PGLexicon.sharedLexicon platformWordsForKey:@"adControllerMarkers"])
        {
            if([screen.activity rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound)
            {
                overlay = PGOverlayKindAd;
                NSLog(@"overlay ad controller marker %@", screen.activity);
                break;
            }
        }
    }
    if(overlay == PGOverlayKindNone && _kind == PGOverlayKindAd && [PGOverlayCloseResolver nodesConfirmExit:nodes])
    {
        overlay = PGOverlayKindAd;
        NSLog(@"overlay ad keep exit");
    }
    _observedThisStep = YES;
    if(overlay != PGOverlayKindNone)
    {
        [_form suspendObservation];
        if(!_form.active) _ordinaryFormContext=nil;
    }
    else
    {
        // An uncertain departure cancels the preceding command association,
        // but only two independent ordinary captures can replenish budgets.
        // Screenshot candidates have no rating semantics. PGStepScreen has
        // already acquired this step's public hierarchy for ownership checks;
        // borrow it on the first frame rather than allowing a pixel tap first.
        NSArray<PGElementNode *> *reviewNodes = nodes;
        BOOL reviewPoints = points;
        if(!points)
        {
            PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
            if(snapshot.failure == nil && !snapshot.outside && snapshot.elapsedMillis <= 1500)
            {
                reviewNodes = snapshot.nodes ?: @[];
                reviewPoints = YES;
            }
        }
        PGOperate *review = [_review operateForNodes:reviewNodes activity:screen.activity allowsRestart:self.allowsRestart];
        if(review != nil)
        {
            [_paywall suspend];
            [_form suspendObservation];
            if(!_form.active) _ordinaryFormContext=nil;
            if(!reviewPoints && [review.act isEqual:@"CLICK"]) [review scaleFromSize:space toSize:screen.screenSize];
            decision.action = PGOverlayActionOperate;
            decision.operate = review;
            decision.outcomeScene = @"review";
            return decision;
        }
        if([self decideForm:decision nodes:nodes screen:screen space:space points:points
        readable:nodes.count > 0 && !screen.hierarchyUnread && (points || [self nodesHaveText:nodes])])
        { [_paywall suspend]; return decision; }
    }
    if(overlay == PGOverlayKindNone)
    {
        BOOL absenceReadable = ((points && nodes.count>0) || PGOverlayPixelFallbackHasReadableCanvas(screen)) &&
            !screen.hierarchyUnread && (!screen.treeIntegrity || screen.treeIntegrity.isValid) &&
            (!screen.observationID.length || screen.hierarchyInspected);
        if(_paywall.active && ![_paywall observeAbsence:screen.observationID captured:screen.captureStartedAt
            readable:absenceReadable])
        {
            decision.action=PGOverlayActionOperate; decision.operate=[self waitOperate]; return decision;
        }
        if(!_paywall.active && _kind != PGOverlayKindNone && _absent < 1)
        {
            _absent += 1;
            decision.action = PGOverlayActionOperate;
            decision.operate = [self waitOperate];
            // Absence keeps the existing safety wait, but is not positive
            // detector evidence for carrying an ordinary origin across frames.
            NSLog(@"overlay %@ absent", _kind == PGOverlayKindPaywall ? @"paywall" : @"ad");
            return decision;
        }
        [self clearRound];
        return decision;
    }
    _absent = 0;
    decision.outcomeScene = overlay == PGOverlayKindPaywall ? @"paywall" : @"ad";
    if(overlay != _kind)
    {
        _kind = overlay;
        [_adExit reset];
    }
    BOOL paywall = overlay == PGOverlayKindPaywall;
    if(!paywall)
    {
        [_paywall suspend];
        _adExit.eventLog = self.eventLog;
        [_adExit decideAd:decision nodes:nodes space:space points:points screen:screen];
        return decision;
    }
    PGElementNode *close = [self closeNodeIn:nodes space:space paywall:YES points:points side:-1];
    if(close == nil && [_paywall returnedWithoutExitAfterRestart] && !_paywall.endReason.length)
    {
        [_paywall exhaustReturnedVisit];
        decision.action = PGOverlayActionOperate;
        decision.operate = [self waitOperate];
        [self.eventLog recordEventType:@"paywall_exit" fields:_paywall.fields];
        NSLog(@"overlay paywall returned without exit after restart");
        return decision;
    }
    if(close != nil) [_paywall clearReturnedWithoutExit];
    PGElementNode *navigationExit=[self closeNodeIn:nodes space:space paywall:YES points:points side:-1 form:NO
        accepting:^BOOL(PGElementNode *node) {
            NSString *text=[(node.label.length ? node.label : node.identifier) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            // Expanded content bounds cannot turn off-screen chrome into a
            // usable navigation control. All normal exit filters still apply.
            return node.rect.width>0 && node.rect.height>0 &&
                CGRectContainsRect(CGRectMake(0,0,screen.screenSize.width,screen.screenSize.height),
                    CGRectMake(node.rect.left,node.rect.top,node.rect.width,node.rect.height)) &&
                ![_paywall hasAttemptedExit:node] &&
                ([PGOverlayRules textIsBackAction:text] || [PGOverlayCloseResolver paywallResourceExitAction:text backOnly:YES]);
        }];
    NSString *action=[_paywall actionForExit:close navigationExit:navigationExit observationID:screen.observationID captured:screen.captureStartedAt
        readable:points && nodes.count>0 && !screen.hierarchyUnread && (!screen.treeIntegrity || screen.treeIntegrity.isValid) && (!screen.observationID.length || screen.hierarchyInspected)
        allowsRestart:self.allowsRestart];
    decision.action = PGOverlayActionOperate;
    NSMutableDictionary *fields=[_paywall.fields mutableCopy];
    if([action isEqual:@"CLICK"])
    {
        PGElementNode *target=_paywall.requestedExit;
        decision.operate = [PGOperate clickOnNode:target];
        [self aimClose:decision.operate node:target end:0];
        fields[@"close_basis"]=[self paywallExitBasisForNode:target space:space] ?: @"unknown";
        fields[@"target_rect"]=@[@(target.rect.left),@(target.rect.top),@(target.rect.width),@(target.rect.height)];
    }
    else if([action isEqual:@"BACK"]) decision.operate=[self backOperate];
    else if([action isEqual:@"RESTART"])
    {
        decision.operate=[PGOperate restartWithSource:@"paywall_exit"];
        if(close == nil) [_paywall noteRestartIssuedWithoutExit];
    }
    else decision.operate=[self waitOperate];
    if(action.length) _pendingPaywallDecision=decision;
    [self.eventLog recordEventType:@"paywall_exit" fields:fields];
    NSLog(@"overlay paywall %@ closes %@ backs %@ restarts %@", fields[@"phase"],fields[@"close_requests"],fields[@"back_requests"],fields[@"restart_requests"]);
    return decision;
}

- (NSArray<PGElementNode *> *)snapshotNodesForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
    if(snapshot.failure != nil)
    {
        NSLog(@"overlay snapshot failed %@", snapshot.failure);
        return @[];
    }
    NSArray<PGElementNode *> *nodes = snapshot.nodes;
    BOOL outside = snapshot.outside;
    NSInteger elapsed = snapshot.elapsedMillis;
    if(elapsed > 1500)
    {
        NSLog(@"overlay snapshot slow %ld", (long)elapsed);
        return @[];
    }
    if(outside)
    {
        NSLog(@"overlay snapshot outside");
        return @[];
    }
    return nodes ?: @[];
}

- (PGOverlayKind)kindOfNodes:(NSArray<PGElementNode *> *)nodes inSpace:(CGSize)space
{
    if(space.width < 2 || space.height < 2)
    {
        return PGOverlayKindNone;
    }
    NSInteger clickable = 0;
    CGFloat maxArea = 0;
    NSArray<NSString *> *texts = [self offerTextsInNodes:nodes actionsOnly:NO];
    NSArray<NSString *> *actionTexts = [self offerTextsInNodes:nodes actionsOnly:YES];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        CGRect rect = [self rect:node.rect inSpace:space];
        maxArea = MAX(maxArea, rect.size.width * rect.size.height);
        if(node.clickable)
        {
            clickable += 1;
        }
    }
    PGOverlayKind kind = [PGOverlayRules kindForTexts:texts actionTexts:actionTexts clickable:clickable largestArea:maxArea];
    // A membership page can fill the screen and still have a back control at the top left.
    // Prices on it open the system payment sheet, so this path closes the page instead of exploring them.
    // Price and membership words beside an ordinary control are the app itself.
    // The strict offer classifier still owns a real subscription page.
    if(kind == PGOverlayKindNone &&
       (([self nodesLookLikeMembership:nodes] && ![self nodesExposeOrdinaryControl:nodes]) ||
        [self nodesLookLikeExplicitTrialWithPrice:nodes]))
    {
        NSLog(@"overlay paywall membership");
        return PGOverlayKindPaywall;
    }
    // Purchase buttons are not explored. When they are the only clickable controls, edge back
    // does not leave the sheet, so the paywall path closes it and then relaunches.
    if(kind == PGOverlayKindNone && [self nodesArePurchaseOnly:nodes])
    {
        NSLog(@"overlay paywall purchase-only");
        return PGOverlayKindPaywall;
    }
    return kind;
}

- (BOOL)nodesLookLikeMembership:(NSArray<PGElementNode *> *)nodes
{
    // Price plus a membership word, without the strict offer structure.
    // An ordinary control keeps this screen out of the paywall ladder.
    BOOL price = NO, member = NO;
    for(NSString *text in [self offerTextsInNodes:nodes actionsOnly:NO])
    {
        price |= [PGOverlayRules textHasPrice:text];
        member |= [PGOverlayRules textIsMembership:text];
    }
    return price && member;
}

- (BOOL)nodesLookLikeExplicitTrialWithPrice:(NSArray<PGElementNode *> *)nodes
{
    static NSCharacterSet *nonZeroDigits;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        nonZeroDigits = [NSCharacterSet characterSetWithCharactersInString:@"123456789"];
    });
    PGLexiconMatcher *trialMatcher = [PGLexicon.sharedLexicon gateMatcherForSection:@"overlayRules" key:@"trialWords"];
    BOOL positivePrice = NO, explicitTrial = NO;
    for(NSString *text in [self offerTextsInNodes:nodes actionsOnly:NO])
    {
        if([PGOverlayRules textHasPrice:text] && [text rangeOfCharacterFromSet:nonZeroDigits].location != NSNotFound)
        {
            positivePrice = YES;
        }
        if([trialMatcher containsKeywordIn:text])
        {
            explicitTrial = YES;
        }
        if(positivePrice && explicitTrial) return YES;
    }
    return NO;
}

- (BOOL)nodesExposeOrdinaryControl:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if([PGActionFilter includeNode:node kind:PGActionFilterSceneEvidence visits:0])
            return YES;
    }
    return NO;
}

- (NSArray<NSString *> *)offerTextsInNodes:(NSArray<PGElementNode *> *)nodes actionsOnly:(BOOL)actionsOnly
{
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        BOOL entry = [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
        if(actionsOnly && (entry || (!node.clickable && !node.interactive))) continue;
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for(NSString *part in @[node.label ?: @"", entry ? @"" : (node.value ?: @""), node.identifier ?: @""])
            if(part.length > 0) [parts addObject:part];
        // Preserve legacy phrases joined across label/value/id as well as the
        // separate fields needed by the additional semantic offer path.
        if(!actionsOnly) [texts addObject:[parts componentsJoinedByString:@" "]];
        // Keep fields separate: accessibility label/value may repeat, and an
        // identifier appended to Continue must not hide its navigation meaning.
        for(NSString *text in parts)
            if(text.length > 0) [texts addObject:text];
    }
    return texts;
}

// A role observation is not permission to act. Numeric text alone cannot
// distinguish answer chips from a selector; require a relation between controls.
- (NSString *)quantitySignature:(NSString *)text
{
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression regularExpressionWithPattern:
            @"^[+−-]?\\p{Nd}+(?:[.,]\\p{Nd}+)?(?:\\s*([~–—-])\\s*[+−-]?\\p{Nd}+(?:[.,]\\p{Nd}+)?)?\\s*([\\p{L}\\p{M}%×°/]+)?$"
            options:0 error:NULL];
    });
    NSTextCheckingResult *match = [pattern firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if(match == nil) return nil;
    NSString *unit = [match rangeAtIndex:2].location == NSNotFound ? @"" : [text substringWithRange:[match rangeAtIndex:2]].lowercaseString;
    return [NSString stringWithFormat:@"%@|%@", [match rangeAtIndex:1].location == NSNotFound ? @"value" : @"range", unit];
}

- (BOOL)node:(PGElementNode *)node descendsFrom:(PGElementNode *)container
{
    NSDictionary *child = node.ownership.fields, *parent = container.ownership.fields;
    NSString *path = child[@"path"], *root = parent[@"path"];
    if(path.length > 0 && root.length > 0 && [child[@"generation"] isEqual:parent[@"generation"]] &&
       [path hasPrefix:[root stringByAppendingString:@"/"]]) return YES;
    return [[PGElementNode flattenedNodes:container.children ?: @[]] containsObject:node];
}

- (NSString *)selectionRelationIn:(NSArray<PGElementNode *> *)nodes compact:(NSArray<PGElementNode *> *)compact
{
    // Keep evidence work bounded; an oversized or ambiguous tree retains the
    // conservative form candidate path rather than acquiring an exemption.
    if(nodes.count > 512 || compact.count > 128) return nil;
    NSUInteger relationWork = 0;
    NSMutableDictionary<NSString *, NSMutableArray<PGElementNode *> *> *families = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<PGElementNode *> *> *columns = [NSMutableDictionary dictionary];
    for(PGElementNode *node in compact)
    {
        if(![node.type.lowercaseString isEqual:@"button"]) continue;
        NSString *text = [node.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *signature = [self quantitySignature:text];
        if(signature == nil) continue;
        if(!families[signature]) families[signature] = [NSMutableArray array];
        [families[signature] addObject:node];
        NSString *column = [NSString stringWithFormat:@"%@|%ld|%ld|%ld", signature, (long)node.rect.left, (long)node.rect.width, (long)node.rect.height];
        if(!columns[column]) columns[column] = [NSMutableArray array];
        [columns[column] addObject:node];
    }
    for(NSArray<PGElementNode *> *column in columns.allValues)
    {
        if(column.count < 6) continue;
        NSArray<PGElementNode *> *sorted = [column sortedArrayUsingComparator:^NSComparisonResult(PGElementNode *a, PGElementNode *b) {
            return a.rect.top < b.rect.top ? NSOrderedAscending : a.rect.top > b.rect.top ? NSOrderedDescending : NSOrderedSame;
        }];
        NSMutableSet *values = [NSMutableSet set];
        NSInteger bottom = sorted.firstObject.rect.top;
        BOOL disjoint = YES;
        for(PGElementNode *node in sorted)
        {
            disjoint &= node.rect.top >= bottom;
            bottom = node.rect.top + node.rect.height;
            [values addObject:node.label.lowercaseString];
        }
        if(!disjoint || values.count < 6) continue;
        PGElementNode *first = sorted.firstObject;
        for(PGElementNode *current in nodes)
        {
            if(++relationWork > 4096) return nil;
            if(!current.visible || !current.clickable || ![current.type.lowercaseString isEqual:@"button"] ||
               current.rect.width <= 0 || current.rect.height <= 0 || [column containsObject:current]) continue;
            BOOL outside = current.rect.left + current.rect.width <= first.rect.left || current.rect.left >= first.rect.left + first.rect.width ||
                current.rect.top + current.rect.height <= first.rect.top || current.rect.top >= bottom;
            if(outside && [values containsObject:current.label.lowercaseString]) return @"current_value_and_option_column";
        }
    }
    // A retained collection groups range tabs and their indexed choices. Mere
    // geometric containment or labels that happen to contain numbers do not.
    for(NSString *signature in families)
    {
        if(![signature hasPrefix:@"value|"]) continue;
        NSArray<PGElementNode *> *values = families[signature];
        NSArray<PGElementNode *> *ranges = families[[@"range|" stringByAppendingString:[signature substringFromIndex:6]]];
        if(values.count < 6 || ranges.count < 2) continue;
        for(PGElementNode *container in nodes)
        {
            if(++relationWork > 4096) return nil;
            if(!container.visible || ![PGElementNode queryNamesListContainer:container.type]) continue;
            // Require separate retained scrolling branches: navigation ranges
            // and indexed values, not a single list mixing possible answers.
            for(PGElementNode *valuePane in nodes)
            {
                if(++relationWork > 4096) return nil;
                if(!valuePane.visible || ![valuePane.type.lowercaseString isEqual:@"scrollview"] || ![self node:valuePane descendsFrom:container]) continue;
                NSMutableSet *insideValues = [NSMutableSet set];
                for(PGElementNode *node in values) if([self node:node descendsFrom:valuePane]) [insideValues addObject:node.label];
                if(insideValues.count < 6) continue;
                for(PGElementNode *rangePane in nodes)
                {
                    if(++relationWork > 4096) return nil;
                    if(rangePane == valuePane || !rangePane.visible || ![rangePane.type.lowercaseString isEqual:@"scrollview"] ||
                       ![self node:rangePane descendsFrom:container] || [self node:rangePane descendsFrom:valuePane] || [self node:valuePane descendsFrom:rangePane]) continue;
                    NSMutableSet *insideRanges = [NSMutableSet set];
                    for(PGElementNode *node in ranges) if([self node:node descendsFrom:rangePane]) [insideRanges addObject:node.label];
                    if(insideRanges.count >= 2) return @"retained_range_navigation_and_value_panes";
                }
            }
        }
    }
    return nil;
}

- (BOOL)isFormEntry:(PGElementNode *)node
{
    NSString *type = node.type.lowercaseString ?: @"";
    // Disabled fields remain task evidence. Eligibility to type is independent.
    return node.visible && node.rect.width > 0 && node.rect.height > 0 &&
        ([type containsString:@"field"] || [type containsString:@"textview"]) &&
        ![type containsString:@"search"] && ![type containsString:@"secure"];
}

- (BOOL)nodesHaveBottomTabBar:(NSArray<PGElementNode *> *)nodes space:(CGSize)space
{
    if(space.width < 2 || space.height < 2) return NO;
    NSMutableArray<PGElementNode *> *bottomTabs = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        CGFloat midY = node.rect.top + node.rect.height * 0.5;
        if([type isEqual:@"tabbar"] && node.rect.width >= space.width * 0.6 && midY >= space.height * 0.85)
        {
            return YES;
        }
        if(node.clickable && midY >= space.height * 0.88 &&
           node.rect.height <= space.height * 0.14 &&
           node.rect.width <= space.width * 0.35)
        {
            NSString *label = [(node.label.length > 0 ? node.label : (node.value ?: @""))
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            // Reject pure numeric/range cells (e.g. "1", "2", "1-50") from numeric grids,
            // while still accepting icon-only custom tab buttons whose text sits in a child label.
            static NSCharacterSet *nonNumericSet = nil;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{
                nonNumericSet = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789-–—/.,: "] invertedSet];
            });
            if(label.length == 0 || [label rangeOfCharacterFromSet:nonNumericSet].location != NSNotFound)
            {
                [bottomTabs addObject:node];
            }
        }
    }
    if(bottomTabs.count < 3) return NO;
    // Deduplicate overlapping nested controls inside the same tab slot by X-center bucket.
    NSArray<PGElementNode *> *sorted = [bottomTabs sortedArrayUsingComparator:^NSComparisonResult(PGElementNode *a, PGElementNode *b) {
        NSInteger ax = a.rect.left + a.rect.width / 2;
        NSInteger bx = b.rect.left + b.rect.width / 2;
        return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
    }];
    NSInteger distinctSlots = 0;
    CGFloat lastCenterX = -1000;
    CGFloat minLeft = space.width, maxRight = 0;
    CGFloat minMidY = space.height, maxMidY = 0;
    for(PGElementNode *node in sorted)
    {
        CGFloat cx = node.rect.left + node.rect.width * 0.5;
        if(cx - lastCenterX < space.width * 0.10) continue;
        distinctSlots++;
        lastCenterX = cx;
        CGFloat right = node.rect.left + node.rect.width;
        CGFloat midY = node.rect.top + node.rect.height * 0.5;
        if(node.rect.left < minLeft) minLeft = node.rect.left;
        if(right > maxRight) maxRight = right;
        if(midY < minMidY) minMidY = midY;
        if(midY > maxMidY) maxMidY = midY;
    }
    return distinctSlots >= 3 && (maxRight - minLeft) >= space.width * 0.60 && (maxMidY - minMidY) <= 28.0;
}

- (NSDictionary *)formEvidenceInNodes:(NSArray<PGElementNode *> *)nodes space:(CGSize)space
{
    if([PGOverlayRules nodesDescribeContentDocument:nodes])
    {
        return @{@"role": @"document", @"basis": @"content_document", @"recognized": @NO,
                 @"entry_count": @0, @"compact_count": @0, @"primary_action": @NO,
                 @"submission_action": @NO, @"task_prompt": @NO};
    }
    BOOL hasBottomTabBar = [self nodesHaveBottomTabBar:nodes space:space];
    NSInteger clickable = 0;
    NSInteger chips = 0;
    NSInteger entryFields = 0;
    NSInteger topBarEntryFields = 0;
    NSInteger richEditorFields = 0;
    NSInteger compactTextCells = 0;
    NSMutableArray<PGElementNode *> *compact = [NSMutableArray array];
    BOOL hasSearchField = NO;
    BOOL primaryAction = NO;
    BOOL submission = NO;
    BOOL taskPrompt = NO;
    NSCharacterSet *spaces = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        BOOL search = [type containsString:@"search"];
        hasSearchField |= search;
        if([type isEqual:@"statictext"] && !node.clickable) taskPrompt |= [PGOverlayRules textIsTaskPrompt:node.label ?: @""];
        if([self isFormEntry:node])
        {
            entryFields += 1;
            if(space.height > 1 && space.width > 1 &&
               (node.rect.top + node.rect.height * 0.5) <= space.height * 0.16 &&
               node.rect.width >= space.width * 0.45 && node.rect.height <= 44)
            {
                topBarEntryFields += 1;
            }
            if([type containsString:@"textview"] && space.height > 1 && space.width > 1 &&
               node.rect.width >= space.width * 0.60 && node.rect.height >= 120)
            {
                richEditorFields += 1;
            }
        }
        if(!node.clickable)
        {
            continue;
        }
        clickable += 1;
        NSString *text = node.label.length > 0 ? node.label : (node.value ?: @"");
        text = [text stringByTrimmingCharactersInSet:spaces];
        // Snapshot and Stub preserve different names for the same button role.
        // This only adds task evidence and a veto on selection exemptions.
        BOOL button = [type isEqual:@"button"] || [type isEqual:@"uibutton"];
        submission |= button && [PGOverlayRules textIsFormSubmission:text];
        // A wide action is only a conservative veto on selection evidence.
        // It cannot establish a task: ordinary navigation may also be wide.
        primaryAction |= button && text.length > 0 && node.rect.width >= space.width * 0.5 &&
            node.rect.height <= space.height * 0.15 && ![PGOverlayRules textIsBack:text] &&
            ![PGOverlayRules textIsShortClose:text] && ![PGOverlayRules textIsCancel:text];
        if(text.length == 0 || text.length > 16)
        {
            continue;
        }
        NSInteger words = 0;
        for(NSString *part in [text componentsSeparatedByCharactersInSet:spaces])
        {
            if(part.length > 0)
            {
                words += 1;
            }
        }
        CGFloat widthRatio = space.width > 1 ? (CGFloat)node.rect.width / space.width : 1;
        CGFloat heightRatio = space.height > 1 ? (CGFloat)node.rect.height / space.height : 1;
        BOOL cellLike = node.rect.width > 0 && node.rect.height > 0 && widthRatio <= 0.25 && heightRatio <= 0.12;
        BOOL syntheticVisual = [type hasPrefix:@"ocr-"] || [type hasPrefix:@"visual-"] ||
            [node.rawType isEqualToString:@"VisualIcon"] ||
            [node.identifier hasPrefix:@"visual-icon:"] ||
            [node.path hasPrefix:@"ocr/"] ||
            [node.path hasPrefix:@"visual-icon/"];
        BOOL textControl = !syntheticVisual && ([type containsString:@"cell"] || [type containsString:@"button"] || [type containsString:@"key"] ||
            ([type isEqual:@"statictext"] && node.interactive));
        // Images often expose short asset names, navigation cards have short
        // labels, and pixel OCR/visual synthetic nodes capture arbitrary screen
        // or dimmed-background text. None is evidence of a compact text word bank.
        if(cellLike && textControl && words > 0 && words <= 2)
        {
            compactTextCells += 1;
            chips += 1;
            [compact addObject:node];
        }
    }
    // A single wide top-bar TextField (custom search bar, e.g. y<=16%, width>=45%,
    // height<=44pt) with no submission button and no task prompt is a search bar, not
    // a form—even on a transient post-restart frame before the bottom tab bar hydrates.
    if(entryFields == 1 && topBarEntryFields == 1 && !submission && !taskPrompt)
    {
        hasSearchField = YES;
        entryFields = 0;
    }
    // A single large multiline TextView (note / journal / document composer,
    // width >= 60%, height >= 120pt) with no submission button and no task prompt
    // is a freeform editor, not a task/word-bank form.
    if(entryFields == 1 && richEditorFields == 1 && !submission && !taskPrompt)
    {
        entryFields = 0;
    }
    // Keep existing entry/word-bank structure and recognize an explicit submit
    // destination independently of unrelated background buttons. Entry-free
    // compact text is ambiguous, so retain protection unless a control relation
    // supplies the additional bounded selection evidence above.
    BOOL structuredForm = entryFields > 0 && (compactTextCells >= 4 || submission);
    BOOL textOnlyWordBank = !hasSearchField && !(hasBottomTabBar && !taskPrompt && !submission) && chips >= 6 && chips * 2 >= clickable;
    NSString *relation = entryFields == 0 && !hasSearchField && !primaryAction && !submission && !taskPrompt ? [self selectionRelationIn:nodes compact:compact] : nil;
    BOOL recognized = structuredForm || (textOnlyWordBank && relation == nil);
    NSString *role = structuredForm ? @"entry_task" : relation ? @"selection" : textOnlyWordBank ? @"ambiguous_word_bank" : @"none";
    NSString *basis = structuredForm ? (submission ? @"editable_destination_and_submission" : @"editable_destination_and_compact_controls") :
        relation ?: (textOnlyWordBank ? @"compact_text_without_task_relation" : @"insufficient_task_evidence");
    return @{@"role": role, @"basis": basis, @"recognized": @(recognized), @"entry_count": @(entryFields),
             @"compact_count": @(compactTextCells), @"primary_action": @(primaryAction), @"submission_action": @(submission), @"task_prompt": @(taskPrompt)};
}

- (PGElementNode *)emptyEntryIn:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if(![self isFormEntry:node] || (node.enabled != nil && !node.enabled.boolValue))
        {
            continue;
        }
        if((node.value ?: @"").length == 0)
        {
            return node;
        }
    }
    return nil;
}

#pragma mark - Delegated Helpers (PGOverlayCloseResolver & PGOverlayAdExit)

- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side { return [PGOverlayCloseResolver closeNodeIn:nodes space:space paywall:paywall points:points side:side form:NO accepting:nil eventLog:self.eventLog]; }
- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side form:(BOOL)form { return [PGOverlayCloseResolver closeNodeIn:nodes space:space paywall:paywall points:points side:side form:form accepting:nil eventLog:self.eventLog]; }
- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side form:(BOOL)form accepting:(BOOL (^)(PGElementNode *))accepting { return [PGOverlayCloseResolver closeNodeIn:nodes space:space paywall:paywall points:points side:side form:form accepting:accepting eventLog:self.eventLog]; }
- (NSString *)paywallExitBasisForNode:(PGElementNode *)node space:(CGSize)space { return [PGOverlayCloseResolver paywallExitBasisForNode:node space:space]; }
- (BOOL)nodesArePurchaseOnly:(NSArray<PGElementNode *> *)nodes { return [PGOverlayCloseResolver nodesArePurchaseOnly:nodes]; }

- (BOOL)nodesHaveText:(NSArray<PGElementNode *> *)nodes { return [PGOverlayCloseResolver nodesHaveText:nodes]; }
- (BOOL)nodesHaveNonOCRText:(NSArray<PGElementNode *> *)nodes { return [PGOverlayCloseResolver nodesHaveNonOCRText:nodes]; }
- (NSString *)textOfNode:(PGElementNode *)node { return [PGOverlayCloseResolver textOfNode:node]; }
- (CGRect)rect:(PGElementRect)rect inSpace:(CGSize)space { return [PGOverlayCloseResolver rect:rect inSpace:space]; }
- (BOOL)rectIsCorner:(PGElementRect)rect inSpace:(CGSize)space { return [PGOverlayCloseResolver rectIsCorner:rect inSpace:space]; }
- (CGSize)space:(CGSize)space coveringNodes:(NSArray<PGElementNode *> *)nodes { return [PGOverlayCloseResolver space:space coveringNodes:nodes]; }
- (PGOperate *)backOperate { return [PGOverlayCloseResolver backOperate]; }
- (PGOperate *)waitOperate { return [PGOverlayCloseResolver waitOperate]; }
- (void)aimClose:(PGOperate *)operate node:(PGElementNode *)node end:(NSInteger)end { [PGOverlayCloseResolver aimClose:operate node:node end:end]; }

- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen
{
    return [PGOverlayAdExit defaultVisualAdCloseForScreen:screen];
}

- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes
{
    _adExit.eventLog = self.eventLog;
    return [_adExit decideVisualAdClose:decision screen:screen nodes:nodes];
}

- (NSTimeInterval)observationUptime
{
    return self.eventLog ? [self.eventLog traceUptimeForSite:@"ad_close_wait"] : NSProcessInfo.processInfo.systemUptime;
}

- (void)clearRound
{
    [_adExit reset];
    [_paywall reset];
    _pendingPaywallDecision = nil;
    _kind = PGOverlayKindNone;
    _absent = 0;
}

@end
