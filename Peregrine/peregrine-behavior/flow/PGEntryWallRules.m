#import "PGEntryWallRules.h"
#import "PGLexicon.h"
#import "PGOverlayRules.h"
#import "PGActionSafety.h"

@implementation PGEntryWallDecision
@end

static NSString *PGEntryNodeText(PGElementNode *node)
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if(node.label.length > 0) [parts addObject:node.label];
    if(node.value.length > 0) [parts addObject:node.value];
    if(node.identifier.length > 0) [parts addObject:node.identifier];
    return [parts componentsJoinedByString:@" "];
}

static BOOL PGEntryNodeIsTextInput(PGElementNode *node)
{
    NSString *type = node.type.lowercaseString ?: @"";
    return [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
}

static BOOL PGEntryNodeIsSafeClickable(PGElementNode *node)
{
    if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) return NO;
    if(!(node.clickable || node.interactive)) return NO;
    if(node.enabled != nil && !node.enabled.boolValue) return NO;
    if(PGEntryNodeIsTextInput(node)) return NO;
    if([PGActionSafety nodeIsDestructive:node]) return NO;
    NSString *text = PGEntryNodeText(node);
    if([PGOverlayRules textHasPrice:text] || [PGOverlayRules textIsPurchase:text] ||
       [PGOverlayRules textIsInstall:text] || [PGOverlayRules textIsShareEntry:text])
        return NO;
    return YES;
}

static BOOL PGEntryNodeMatchesMatcher(PGElementNode *node, PGLexiconMatcher *matcher, BOOL exactPreferred)
{
    if(matcher == nil) return NO;
    for(NSString *part in @[node.label ?: @"", node.value ?: @"", node.identifier ?: @""])
    {
        if(part.length == 0) continue;
        if(exactPreferred && [matcher matchesExact:part]) return YES;
        if([matcher containsKeywordIn:part]) return YES;
    }
    return NO;
}

static BOOL PGEntryNodeIsInTabBar(PGElementNode *node, CGSize screenSize)
{
    if(screenSize.height <= 0) return NO;
    NSString *type = node.type.lowercaseString ?: @"";
    if([type containsString:@"tab"]) return YES;
    return node.rect.top >= (NSInteger)(screenSize.height * 0.88) && node.rect.height <= 80 && node.rect.width < (NSInteger)(screenSize.width * 0.35);
}

static PGElementNode *PGEntryFindMatchingControl(NSArray<PGElementNode *> *nodes, PGLexiconMatcher *matcher)
{
    PGElementNode *exactHit = nil;
    PGElementNode *keywordHit = nil;
    for(PGElementNode *node in nodes)
    {
        if(!PGEntryNodeIsSafeClickable(node)) continue;
        NSString *label = node.label ?: @"";
        if(label.length > 0 && [matcher matchesExact:label])
        {
            if(exactHit == nil) exactHit = node;
            continue;
        }
        if(keywordHit == nil && PGEntryNodeMatchesMatcher(node, matcher, NO))
        {
            keywordHit = node;
        }
    }
    return exactHit ?: keywordHit;
}

@implementation PGEntryWallRules

+ (NSString *)nameForKind:(PGEntryWallKind)kind
{
    switch(kind)
    {
        case PGEntryWallKindConsent: return @"consent";
        case PGEntryWallKindUpdatePrompt: return @"update_prompt";
        case PGEntryWallKindAuthWall: return @"auth_wall";
        case PGEntryWallKindOnboarding: return @"onboarding";
        case PGEntryWallKindLoadRetry: return @"load_retry";
        default: return @"none";
    }
}

+ (PGEntryWallDecision *)decisionForNodes:(NSArray<PGElementNode *> *)nodes
                               screenSize:(CGSize)screenSize
{
    PGEntryWallDecision *decision = [[PGEntryWallDecision alloc] init];
    if(nodes.count == 0) return decision;

    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:nodes];
    PGLexicon *lex = PGLexicon.sharedLexicon;

    // Never touch screens carrying paywall / ad / price / subscription signals;
    // those remain strictly isolated inside PGOverlayGate.
    NSMutableArray<NSString *> *allTexts = [NSMutableArray array];
    NSMutableArray<NSString *> *actionTexts = [NSMutableArray array];
    NSInteger clickableCount = 0;
    double screenArea = (screenSize.width > 0 && screenSize.height > 0) ? (double)screenSize.width * (double)screenSize.height : 0.0;
    double largestArea = 0.0;
    NSUInteger safeInteractiveCount = 0;
    NSUInteger inputCount = 0;
    NSUInteger tabBarCount = 0;
    for(PGElementNode *node in flat)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        if(screenArea > 0.0)
        {
            double ratio = ((double)node.rect.width * (double)node.rect.height) / screenArea;
            if(ratio > largestArea) largestArea = ratio;
        }
        BOOL isTextInput = PGEntryNodeIsTextInput(node);
        BOOL isClickable = (node.clickable || node.interactive);
        if(isClickable) clickableCount += 1;
        NSString *text = PGEntryNodeText(node);
        if(text.length > 0)
        {
            if([PGOverlayRules textHasPrice:text] || [PGOverlayRules textIsPurchase:text])
            {
                return decision;
            }
            [allTexts addObject:text];
            if(isClickable && !isTextInput) [actionTexts addObject:text];
        }
        if(isTextInput) inputCount += 1;
        if(PGEntryNodeIsSafeClickable(node)) safeInteractiveCount += 1;
        if(PGEntryNodeIsInTabBar(node, screenSize)) tabBarCount += 1;
    }
    if([PGOverlayRules kindForTexts:allTexts actionTexts:actionTexts clickable:clickableCount largestArea:largestArea] != PGOverlayKindNone)
    {
        return decision;
    }

    // 1. Update prompt: dismiss with Later / Not Now / Skip (never Update Now).
    PGLexiconMatcher *updateMarkers = [lex localeMatcherForKey:@"updateDialogMarkers"];
    PGLexiconMatcher *updateDismiss = [lex localeMatcherForKey:@"updateDismissTargets"];
    BOOL hasUpdateMarker = NO;
    for(NSString *t in allTexts)
    {
        if([updateMarkers containsKeywordIn:t]) { hasUpdateMarker = YES; break; }
    }
    if(hasUpdateMarker)
    {
        PGElementNode *dismiss = PGEntryFindMatchingControl(flat, updateDismiss);
        if(dismiss != nil)
        {
            decision.kind = PGEntryWallKindUpdatePrompt;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = dismiss;
            decision.reason = @"update_dismiss";
            return decision;
        }
    }

    // 2. Privacy / Terms consent dialog: click safe Agree / Accept / Continue.
    PGLexiconMatcher *consentMarkers = [lex localeMatcherForKey:@"consentMarkers"];
    PGLexiconMatcher *consentAccept = [lex localeMatcherForKey:@"consentAcceptLabels"];
    BOOL hasConsentMarker = NO;
    for(NSString *t in allTexts)
    {
        if([consentMarkers containsKeywordIn:t]) { hasConsentMarker = YES; break; }
    }
    if(hasConsentMarker && tabBarCount < 3)
    {
        PGElementNode *accept = PGEntryFindMatchingControl(flat, consentAccept);
        if(accept != nil)
        {
            decision.kind = PGEntryWallKindConsent;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = accept;
            decision.reason = @"consent_accept";
            return decision;
        }
    }

    // 3. Auth / Login / OTP wall: prefer Skip / Guest / Close, else BACK (never blind-type credentials).
    PGLexiconMatcher *authMarkers = [lex localeMatcherForKey:@"authWallMarkers"];
    PGLexiconMatcher *authContext = [lex localeMatcherForKey:@"authContextSignals"];
    PGLexiconMatcher *authSkip = [lex localeMatcherForKey:@"authSkipTargets"];
    PGLexiconMatcher *dismissTargets = [lex localeMatcherForKey:@"dismissTargets"];
    BOOL hasAuthMarker = NO;
    NSUInteger authSignals = 0;
    for(NSString *t in allTexts)
    {
        if(!hasAuthMarker && [authMarkers containsKeywordIn:t]) hasAuthMarker = YES;
        if([authContext containsKeywordIn:t]) authSignals += 1;
    }
    if(hasAuthMarker && (inputCount > 0 || authSignals >= 2) && tabBarCount < 3)
    {
        PGElementNode *skip = PGEntryFindMatchingControl(flat, authSkip);
        if(skip == nil) skip = PGEntryFindMatchingControl(flat, dismissTargets);
        if(skip != nil)
        {
            decision.kind = PGEntryWallKindAuthWall;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = skip;
            decision.reason = @"auth_skip";
            return decision;
        }
        decision.kind = PGEntryWallKindAuthWall;
        decision.action = PGEntryWallActionBack;
        decision.reason = @"auth_wall_back";
        return decision;
    }

    // 4. Load failure / network error retry screen (low-density screen only).
    PGLexiconMatcher *loadFailure = [lex localeMatcherForKey:@"loadFailureMarkers"];
    PGLexiconMatcher *loadRetry = [lex localeMatcherForKey:@"loadRetryTargets"];
    BOOL hasLoadFailure = NO;
    for(NSString *t in allTexts)
    {
        if([loadFailure containsKeywordIn:t]) { hasLoadFailure = YES; break; }
    }
    if(hasLoadFailure && safeInteractiveCount <= 5)
    {
        PGElementNode *retry = PGEntryFindMatchingControl(flat, loadRetry);
        if(retry != nil)
        {
            decision.kind = PGEntryWallKindLoadRetry;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = retry;
            decision.reason = @"load_retry";
            return decision;
        }
    }

    // 5. First-launch Onboarding / Walkthrough (no tab bar, no text inputs).
    // Preference-chip / summary screens expose many tappable decorations (chips, images), so density alone must
    // not hide an unambiguous control: an EXACT "Skip"-style label is accepted at any density, while fuzzy
    // keyword matches and Continue/Next style buttons still require a low-density screen (<= 10).
    if(tabBarCount < 3 && inputCount == 0 && safeInteractiveCount > 0)
    {
        BOOL lowDensity = safeInteractiveCount <= 10;
        PGLexiconMatcher *onboardSkip = [lex localeMatcherForKey:@"onboardingSkipMarkers"];
        PGLexiconMatcher *onboardForward = [lex localeMatcherForKey:@"onboardingForwardMarkers"];
        PGElementNode *skip = PGEntryFindMatchingControl(flat, onboardSkip);
        BOOL skipIsExact = skip != nil && skip.label.length > 0 && [onboardSkip matchesExact:skip.label];
        if(skip != nil && (lowDensity || skipIsExact))
        {
            decision.kind = PGEntryWallKindOnboarding;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = skip;
            decision.reason = @"onboarding_skip";
            return decision;
        }
        PGElementNode *forward = lowDensity ? PGEntryFindMatchingControl(flat, onboardForward) : nil;
        if(forward != nil)
        {
            decision.kind = PGEntryWallKindOnboarding;
            decision.action = PGEntryWallActionClickNode;
            decision.targetNode = forward;
            decision.reason = @"onboarding_forward";
            return decision;
        }
    }

    return decision;
}

@end
