#import "PGOverlayGate.h"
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

static PGLexiconMatcher *PGOverlayGateMatcher(NSString *key)
{
    return [PGLexicon.sharedLexicon gateMatcherForSection:@"overlayGate" key:key];
}

static BOOL PGPaywallExitActionPhrase(NSString *text)
{
    if(text.length == 0) return NO;
    if([PGOverlayRules textIsBackAction:text] || [PGOverlayRules textIsShortCloseAction:text]) return YES;
    return [PGOverlayGateMatcher(@"closeWords") matchesExact:text];
}

static BOOL PGPaywallResourceExitAction(NSString *text, BOOL backOnly)
{
    // Resource names are supporting chrome evidence, not arbitrary sentences
    // containing a command. The terminal action and a UI role must both exist.
    if(text.length == 0 || [text rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return NO;
    static NSRegularExpression *camel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        camel = [NSRegularExpression regularExpressionWithPattern:@"([a-z0-9])([A-Z])" options:0 error:NULL];
    });
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSSet<NSString *> *roles = [lex platformSetForKey:@"chromeRoleTokens"];
    NSSet<NSString *> *suffixes = [lex platformSetForKey:@"chromeSuffixTokens"];
    NSString *words = [camel stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1.$2"];
    NSArray<NSString *> *parts = [words.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"._-/:\\"]];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    BOOL role = NO;
    for(NSString *part in parts) if(part.length > 0) { [tokens addObject:part]; role = role || [roles containsObject:part]; }
    while(tokens.count && [suffixes containsObject:tokens.lastObject]) [tokens removeLastObject];
    if(!role || tokens.count == 0 || !PGPaywallExitActionPhrase(tokens.lastObject)) return NO;
    // A content namespace cannot acquire an exit role merely by appending
    // icon.cancel. Only the complete chrome-role/action structure qualifies.
    for(NSUInteger index = 0; index + 1 < tokens.count; index++)
        if(![roles containsObject:tokens[index]]) return NO;
    return !backOnly || [PGOverlayRules textIsBackAction:tokens.lastObject];
}

static PGLexiconMatcher *PGPaywallAvoidMatcher(void)
{
    return PGOverlayGateMatcher(@"paywallAvoidWords");
}

static PGLexiconMatcher *PGAdAvoidMatcher(void)
{
    return PGOverlayGateMatcher(@"adAvoidWords");
}

static PGLexiconMatcher *PGAdCloseMatcher(void)
{
    return PGOverlayGateMatcher(@"adCloseWords");
}

static PGLexiconMatcher *PGExitMatcher(void)
{
    return PGOverlayGateMatcher(@"exitWords");
}

static PGLexiconMatcher *PGExitPhraseMatcher(void)
{
    return PGOverlayGateMatcher(@"exitPhraseWords");
}

static PGLexiconMatcher *PGContinueMatcher(void)
{
    return PGOverlayGateMatcher(@"continueWords");
}

@implementation PGOverlayDecision
@end

@implementation PGOverlayGate
{
    PGPaywallExit *_paywall;
    PGOverlayDecision *_pendingPaywallDecision;
    PGOverlayKind _kind;
    NSInteger _absent;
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
    PGFormRecovery *_form;
    PGReviewPrompt *_review;
    PGOverlayDecision *_pendingFormDecision;
    NSDictionary *_ordinaryFormContext;
    NSDictionary *_formOriginContext;
    BOOL _observedThisStep;
    NSTimeInterval _adWaitStarted;
}

#pragma mark - Lifecycle & Feedback

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _allowsRestart = YES;
        _paywall = [PGPaywallExit new];
        _form = [[PGFormRecovery alloc] init];
        _review = [[PGReviewPrompt alloc] init];
        __weak PGOverlayGate *weakSelf = self;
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
    if(decision!=_pendingPaywallDecision && decision!=_pendingAdDecision && decision!=_pendingFormDecision) return NO;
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
    if(decision == _pendingAdDecision)
    {
        [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"action_result",
            @"act": decision.operate.act ?: @"", @"retry": @(_pendingAdRetry), @"succeeded": @(succeeded)}];
        // A returned command is not proof that the advertisement has closed.
        // Start the effect window on the next still-protected observation.
        _adNeedsEffectObservation = succeeded && ![decision.operate.act isEqual:@"RESTART"];
        _adEffectStarted = 0;
        _pendingAdDecision = nil;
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
        else
        {
            nodes = snapNodes;
            points = YES;
            space = screen.screenSize;
        }
    }
    space = [self space:space coveringNodes:nodes];
    PGOverlayKind overlay = [self kindOfNodes:nodes inSpace:space];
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
    if(overlay == PGOverlayKindNone && _kind == PGOverlayKindAd && [self nodesConfirmExit:nodes])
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
        _adWaitStarted = 0;
        _tappedLeft = NO;
        _tappedRight = NO;
        [self clearAdEffect];
        _sentBack = NO;
        _confirming = NO;
        _tappedExit = NO;
    }
    BOOL paywall = overlay == PGOverlayKindPaywall;
    if(!paywall)
    {
        [_paywall suspend];
        [self decideAd:decision nodes:nodes space:space points:points screen:screen];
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
                ([PGOverlayRules textIsBackAction:text] || PGPaywallResourceExitAction(text, YES));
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

- (BOOL)nodesArePurchaseOnly:(NSArray<PGElementNode *> *)nodes
{
    BOOL purchase = NO;
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        PGElementNode *evidence = node;
        if([type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"])
        {
            // Isolate only entered data; retain any purchase evidence in the
            // field's own label/identifier and the legacy eligibility decision.
            evidence = [PGElementNode new];
            evidence.type = node.type; evidence.label = node.label; evidence.identifier = node.identifier;
            evidence.value = @""; evidence.rect = node.rect; evidence.visible = node.visible;
            evidence.enabled = node.enabled;
            evidence.clickable = node.clickable; evidence.interactive = node.interactive;
        }
        if([PGActionFilter includeNode:evidence kind:PGActionFilterSceneEvidence visits:0])
        {
            return NO;
        }
        if([PGOverlayRules textIsPurchase:[self textOfNode:evidence]])
        {
            purchase = YES;
        }
    }
    return purchase;
}

#pragma mark - Ad Exit & Confirmation

- (void)decideAd:(PGOverlayDecision *)decision nodes:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points screen:(PGStepScreen *)screen
{
    if([self nodesConfirmExit:nodes])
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
    PGElementNode *left = [self closeNodeIn:nodes space:space paywall:NO points:points side:0];
    PGElementNode *right = [self closeNodeIn:nodes space:space paywall:NO points:points side:1];
    BOOL wide = [self nodeIsWide:left] || [self nodeIsWide:right];
    BOOL rightDistinct = right != nil && (right != left || wide);
    BOOL leftNamed = [self nodeIsNamedClose:left];
    BOOL rightNamed = [self nodeIsNamedClose:right];
    BOOL leftDisabled = [left.enabled isEqual:@NO];
    BOOL rightDisabled = [right.enabled isEqual:@NO];
    // A corner is only a loading candidate. Time passing does not establish
    // that an unnamed advertiser control is a close control. Keep the bounded
    // opportunity for fresh semantics/visual evidence, then BACK/restart.
    NSUInteger unverified = (left != nil && !leftNamed ? 1 : 0) +
        (rightDistinct && !rightNamed ? 1 : 0);
    if(unverified > 0)
        [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"unverified_observation",
            @"candidate_count": @(unverified), @"reason": @"missing_close_evidence"}];
    if(leftNamed && !leftDisabled && !_tappedLeft)
    {
        _tappedLeft = YES;
        [self adCloseStillLoading]; // Anchor one loading window at the first attempt.
        [self tapClose:decision node:left end:[self nodeIsWide:left] ? -1 : 0 name:@"left" space:space];
        [self noteAdRequest:decision phase:@"close_requested" side:@"left" retry:NO];
        return;
    }
    if(rightDistinct && rightNamed && !rightDisabled && !_tappedRight)
    {
        _tappedRight = YES;
        [self adCloseStillLoading];
        [self tapClose:decision node:right end:[self nodeIsWide:right] ? 1 : 0 name:@"right" space:space];
        [self noteAdRequest:decision phase:@"close_requested" side:@"right" retry:NO];
        return;
    }
    if([self decideVisualAdClose:decision screen:screen nodes:nodes]) return;
    // Observe the result even when later OCR/AX evidence disappears. Never
    // replay a previous image's coordinates or let OCR throttling skip this
    // bounded window. A fresh visual retry still requires fresh evidence.
    if(_adVisualAttempted && !_adVisualRetried && [self adCloseStillLoading])
    {
        [self waitForAd:decision phase:@"loading_wait"];
        return;
    }
    // A successful tap may precede the SDK enabling its close control. Keep the
    // original loading window, then allow one retry per present named side.
    // Neither changing pixels/labels nor a missing side renews that window.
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
        [self tapClose:decision node:node end:[self nodeIsWide:node] ? (retryLeft ? -1 : 1) : 0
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
        decision.operate = [self backOperate];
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

- (void)decideConfirmExit:(PGOverlayDecision *)decision nodes:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points
{
    PGElementNode *exit = [self exitNodeIn:nodes space:space points:points];
    if(exit != nil && !_tappedExit)
    {
        _tappedExit = YES;
        [self tapClose:decision node:exit end:0 name:@"exit" space:space];
        return;
    }
    if(exit == nil && [self adCloseStillLoading])
    {
        decision.action = PGOverlayActionOperate;
        decision.operate = [self waitOperate];
        NSLog(@"overlay ad wait exit");
        return;
    }
    decision.action = PGOverlayActionOperate;
    if(!_sentBack)
    {
        _sentBack = YES;
        decision.operate = [self backOperate];
        NSLog(@"overlay ad back");
        return;
    }
    decision.operate = [PGOperate restartWithSource:@"ad_confirmation_exit"];
    NSLog(@"overlay ad restart");
    [self clearAdEffect];
    _tappedLeft = NO;
    _tappedRight = NO;
    _sentBack = NO;
    _confirming = NO;
    _tappedExit = NO;
    _adWaitStarted = 0;
}

- (BOOL)nodesConfirmExit:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        for(NSString *part in @[node.label ?: @"", node.value ?: @"", node.identifier ?: @""])
        {
            if(part.length > 0)
            {
                [texts addObject:part];
            }
        }
    }
    return [PGOverlayRules textsConfirmExit:texts];
}

- (PGElementNode *)exitNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points
{
    if(!points || space.width < 2 || space.height < 2)
    {
        return nil;
    }
    PGElementNode *best = nil;
    NSInteger bestScore = 0;
    CGFloat bestArea = 2;
    for(PGElementNode *node in nodes)
    {
        if(!node.clickable && ![self nodeIsShortClose:node])
        {
            continue;
        }
        NSString *text = [self textOfNode:node];
        if([PGOverlayRules textIsCountdown:text] || [PGContinueMatcher() containsKeywordIn:text] || [PGAdAvoidMatcher() containsKeywordIn:text])
        {
            continue;
        }
        CGRect rect = [self rect:node.rect inSpace:space];
        CGFloat area = rect.size.width * rect.size.height;
        if(area > 0.25)
        {
            continue;
        }
        NSInteger score = 0;
        BOOL giveUp = NO;
        for(NSString *part in @[node.label ?: @"", node.value ?: @"", node.identifier ?: @""])
        {
            if([PGOverlayRules textIsGiveUp:part])
            {
                giveUp = YES;
                break;
            }
        }
        if(giveUp || [PGExitPhraseMatcher() containsKeywordIn:text])
        {
            score = 120;
        }
        else if([PGExitMatcher() containsKeywordIn:text] || [self nodeIsShortClose:node] || [self textIsMark:text])
        {
            score = 100;
        }
        if(score == 0)
        {
            continue;
        }
        if(score > bestScore || (score == bestScore && area < bestArea))
        {
            best = node;
            bestScore = score;
            bestArea = area;
        }
    }
    return best;
}

#pragma mark - Close Candidate Resolution

- (void)tapClose:(PGOverlayDecision *)decision node:(PGElementNode *)node end:(NSInteger)end name:(NSString *)name space:(CGSize)space
{
    decision.action = PGOverlayActionOperate;
    decision.operate = [PGOperate clickOnNode:node];
    [self aimClose:decision.operate node:node end:end];
    NSLog(@"overlay ad close %@ %@ %@ point %ld,%ld", name, [self cornerNameForRect:node.rect space:space], decision.operate.text ?: @"", (long)decision.operate.rect.left, (long)decision.operate.rect.top);
}
- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side
{
    return [self closeNodeIn:nodes space:space paywall:paywall points:points side:side form:NO];
}

- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side form:(BOOL)form
{
    return [self closeNodeIn:nodes space:space paywall:paywall points:points side:side form:form accepting:nil];
}

- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space paywall:(BOOL)paywall points:(BOOL)points side:(NSInteger)side form:(BOOL)form accepting:(BOOL (^)(PGElementNode *))accepting
{
    if(!points || space.width < 2 || space.height < 2)
    {
        return nil;
    }
    PGLexiconMatcher *safe = paywall ? PGOverlayGateMatcher(@"closeWords") : PGAdCloseMatcher();
    PGLexiconMatcher *avoid = paywall ? PGPaywallAvoidMatcher() : PGAdAvoidMatcher();
    PGElementNode *best = nil;
    NSInteger bestScore = 0;
    CGFloat bestArea = 2;
    BOOL paywallRoles = paywall && !form;
    NSUInteger rejectedRoles = 0;
    for(PGElementNode *node in nodes)
    {
        if([PGOverlayRules textBlocksExitSelection:node.label] || [PGOverlayRules textBlocksExitSelection:node.identifier])
        {
            continue;
        }
        if((form || paywallRoles) && [PGFormExit isEntryAccessory:node inNodes:nodes])
        {
            if(paywallRoles) rejectedRoles++;
            continue;
        }
        if(![self node:node coversSide:side space:space])
        {
            continue;
        }
        if(!node.clickable && ![self nodeIsShortClose:node])
        {
            continue;
        }
        NSString *text = [self textOfNode:node];
        if([PGOverlayRules textIsCountdown:text] || [avoid containsKeywordIn:text] || (paywall && ([PGOverlayRules textIsPurchase:text] || [PGOverlayRules textHasPrice:text])))
        {
            continue;
        }
        if(paywallRoles && [self paywallExitBasisForNode:node space:space] == nil)
        {
            rejectedRoles++;
            continue;
        }
        if(accepting && !accepting(node)) continue;
        NSInteger score = 0;
        if(paywallRoles)
        {
            score = 100;
        }
        else if(form && node.clickable && [PGOverlayRules textIsBack:text])
        {
            score = 140;
        }
        else if([self nodeIsShortClose:node])
        {
            score = 120;
        }
        else if(!node.clickable)
        {
            continue;
        }
        else if([safe containsKeywordIn:text] || [self textIsMark:text] || (form && [PGOverlayRules textIsBack:text]))
        {
            score = 100;
        }
        // An unnamed form corner can be a task/reward control, not an exit.
        else if(!form && !paywall && [self rectIsCorner:node.rect inSpace:space])
        {
            score = 80;
        }
        if(score == 0)
        {
            continue;
        }
        CGRect rect = [self rect:node.rect inSpace:space];
        CGFloat area = rect.size.width * rect.size.height;
        if(area > 0.25)
        {
            continue;
        }
        if(score > bestScore || (score == bestScore && area < bestArea))
        {
            best = node;
            bestScore = score;
            bestArea = area;
        }
    }
    if(paywallRoles && !accepting)
        [self.eventLog recordEventType:@"paywall_exit" fields:@{@"phase": @"candidates",
            @"rejected_roles": @(rejectedRoles), @"has_exit": @(best != nil)}];
    return best;
}

- (NSString *)paywallExitBasisForNode:(PGElementNode *)node space:(CGSize)space
{
    if(!node.visible || !node.clickable || [node.enabled isEqual:@NO]) return nil;
    NSString *type = node.type.lowercaseString;
    for(NSString *input in @[@"textfield", @"textview", @"searchfield", @"switch", @"slider", @"picker"])
        if([type containsString:input]) return nil;
    // A value is entered/displayed data, not the action's name. A content label
    // also cannot be overridden by a conveniently named identifier.
    NSString *text = node.label.length > 0 ? node.label : node.identifier;
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(PGPaywallExitActionPhrase(text)) return @"action_phrase";
    if([self rectIsTopCorner:node.rect inSpace:space] && PGPaywallResourceExitAction(text, NO)) return @"resource_action";
    return nil;
}

- (BOOL)node:(PGElementNode *)node coversSide:(NSInteger)side space:(CGSize)space
{
    if(side < 0)
    {
        return YES;
    }
    CGRect rect = [self rect:node.rect inSpace:space];
    if(side == 0)
    {
        return CGRectGetMinX(rect) < 0.50 && CGRectGetMidX(rect) <= 0.62;
    }
    return CGRectGetMaxX(rect) > 0.50 && CGRectGetMidX(rect) >= 0.38;
}

- (BOOL)nodeIsNamedClose:(PGElementNode *)node
{
    if(node == nil || [PGOverlayRules textBlocksExitSelection:node.label] || [PGOverlayRules textBlocksExitSelection:node.identifier])
    {
        return NO;
    }
    if([self nodeIsShortClose:node])
    {
        return YES;
    }
    NSString *text = [self textOfNode:node];
    return [PGAdCloseMatcher() containsKeywordIn:text] || [self textIsMark:text];
}

- (BOOL)nodeIsShortClose:(PGElementNode *)node
{
    for(NSString *part in @[node.label ?: @"", node.value ?: @"", node.identifier ?: @""])
    {
        if([PGOverlayRules textIsShortClose:part])
        {
            return YES;
        }
    }
    return NO;
}

- (BOOL)nodeIsWide:(PGElementNode *)node
{
    return node != nil && node.rect.height > 0 && node.rect.width > node.rect.height * 2;
}

#pragma mark - Text & Geometry Helpers

- (BOOL)nodesHaveText:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if([self textOfNode:node].length > 0)
        {
            return YES;
        }
    }
    return NO;
}

- (BOOL)nodesHaveNonOCRText:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if([[node.type ?: @"" lowercaseString] hasPrefix:@"ocr-"] ||
           [node.rawType isEqualToString:@"VisualIcon"] ||
           [node.identifier hasPrefix:@"visual-icon:"] ||
           [node.path hasPrefix:@"ocr/"] ||
           [node.path hasPrefix:@"visual-icon/"]) continue;
        if([self textOfNode:node].length > 0)
        {
            return YES;
        }
    }
    return NO;
}

- (NSString *)textOfNode:(PGElementNode *)node
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if(node.label.length > 0)
    {
        [parts addObject:node.label];
    }
    if(node.value.length > 0)
    {
        [parts addObject:node.value];
    }
    if(node.identifier.length > 0)
    {
        [parts addObject:node.identifier];
    }
    return [parts componentsJoinedByString:@" "];
}

- (BOOL)textIsMark:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [trimmed isEqualToString:@"x"] || [trimmed isEqualToString:@"X"] || [trimmed isEqualToString:@"×"] || [trimmed isEqualToString:@"✕"] || [trimmed isEqualToString:@"✖"];
}

- (CGRect)rect:(PGElementRect)rect inSpace:(CGSize)space
{
    return CGRectMake(rect.left / space.width, rect.top / space.height, rect.width / space.width, rect.height / space.height);
}

- (NSString *)cornerNameForRect:(PGElementRect)rect space:(CGSize)space
{
    if(![self rectIsCorner:rect inSpace:space])
    {
        return @"text";
    }
    CGRect normal = [self rect:rect inSpace:space];
    BOOL top = CGRectGetMidY(normal) <= 0.50;
    BOOL left = CGRectGetMidX(normal) <= 0.50;
    if(top && left)
    {
        return @"top-left";
    }
    if(top)
    {
        return @"top-right";
    }
    return left ? @"bottom-left" : @"bottom-right";
}

- (BOOL)rectIsCorner:(PGElementRect)rect inSpace:(CGSize)space
{
    CGRect normal = [self rect:rect inSpace:space];
    if(normal.size.width <= 0 || normal.size.height <= 0 || normal.size.width > 0.28 || normal.size.height > 0.18)
    {
        return NO;
    }
    CGFloat midX = CGRectGetMidX(normal);
    CGFloat midY = CGRectGetMidY(normal);
    BOOL top = midY <= 0.28;
    BOOL bottom = midY >= 0.72;
    BOOL left = midX <= 0.30;
    BOOL right = midX >= 0.70;
    return (top || bottom) && (left || right);
}

- (BOOL)rectIsTopCorner:(PGElementRect)rect inSpace:(CGSize)space
{
    CGRect normal = [self rect:rect inSpace:space];
    return CGRectGetMidY(normal) <= 0.28 && [self rectIsCorner:rect inSpace:space];
}

- (CGSize)space:(CGSize)space coveringNodes:(NSArray<PGElementNode *> *)nodes
{
    if(space.width >= 2 && space.height >= 2)
    {
        return space;
    }
    NSInteger width = 0;
    NSInteger height = 0;
    for(PGElementNode *node in nodes)
    {
        width = MAX(width, node.rect.left + node.rect.width);
        height = MAX(height, node.rect.top + node.rect.height);
    }
    return CGSizeMake(MAX(width, 2), MAX(height, 2));
}

- (PGOperate *)backOperate
{
    PGOperate *operate = [[PGOperate alloc] init];
    operate.act = @"BACK";
    return operate;
}

- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen
{
#if TARGET_OS_IPHONE && __has_include("PGAdVisualClose.h")
    UIImage *image = screen.image ?: [screen ensureScreenshot];
    if(image.CGImage != NULL)
        return [PGAdVisualClose nodeInImage:image.CGImage screenSize:screen.screenSize];
#endif
    return nil;
}

- (BOOL)decideVisualAdClose:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen nodes:(NSArray<PGElementNode *> *)nodes
{
    if(_adVisualRetried || _sentBack) return NO;
    NSTimeInterval now = [self observationUptime];
    // Normal probes are at most once per second. Once the existing loading
    // window expires, permit its one final fresh probe before BACK even if the
    // last scheduled probe was less than a second ago. Do not extend the timer.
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
                if([other.enabled isEqual:@NO] && [self nodeIsNamedClose:other] &&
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
    [self tapClose:decision node:node end:0 name:retry ? @"visual_retry" : @"visual" space:screen.screenSize];
    [self noteAdRequest:decision phase:@"close_requested" side:@"visual" retry:retry];
    [self.eventLog recordEventType:@"ad_exit" fields:@{@"phase": @"visual_close_requested", @"retry": @(retry)}];
    return YES;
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

- (void)waitForAd:(PGOverlayDecision *)decision phase:(NSString *)phase
{
    decision.action = PGOverlayActionOperate;
    decision.operate = [self waitOperate];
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

- (void)clearRound
{
    [self clearAdEffect];
    [_paywall reset];
    _pendingPaywallDecision=nil;
    _kind = PGOverlayKindNone;
    _absent = 0;
    _adWaitStarted = 0;
    _tappedLeft = NO;
    _tappedRight = NO;
    _sentBack = NO;
    _confirming = NO;
    _tappedExit = NO;
}

- (PGOperate *)waitOperate
{
    PGOperate *operate = [[PGOperate alloc] init];
    operate.act = @"";
    return operate;
}

- (NSTimeInterval)observationUptime
{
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

- (void)aimClose:(PGOperate *)operate node:(PGElementNode *)node end:(NSInteger)end
{
    PGElementRect rect = node.rect;
    if(end == 0 || rect.height <= 0 || rect.width <= rect.height * 2)
    {
        return;
    }
    NSString *text = [self textOfNode:node];
    if(![PGOverlayRules textClosesWideBar:text])
    {
        return;
    }
    NSInteger x = end < 0 ? rect.left + rect.height / 2 : rect.left + rect.width - rect.height / 2;
    NSInteger y = rect.top + rect.height / 2;
    operate.rect = (PGElementRect){x, y, 1, 1};
}

@end
