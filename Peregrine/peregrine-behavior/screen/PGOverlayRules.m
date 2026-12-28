#import "PGOverlayRules.h"
#import "PGElementTree.h"
#import "PGLexicon.h"

static NSArray<NSString *> *PGRulesList(NSString *key)
{
    return [PGLexicon.sharedLexicon gateWordsForSection:@"overlayRules" key:key];
}

static PGLexiconMatcher *PGRulesMatcher(NSString *key)
{
    return [PGLexicon.sharedLexicon gateMatcherForSection:@"overlayRules" key:key];
}

static NSRegularExpression *PGRulesRegex(NSString *key)
{
    PGLexicon *lex = PGLexicon.sharedLexicon;
    return [lex regexForPattern:[lex gatePatternForSection:@"overlayRules" key:key] caseInsensitive:YES];
}

static BOOL PGTextIsPureASCII(NSString *text)
{
    NSUInteger len = text.length;
    for(NSUInteger i = 0; i < len; i++)
    {
        if([text characterAtIndex:i] > 0x7F) return NO;
    }
    return YES;
}

static BOOL PGCharIsLetter(unichar c)
{
    if((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) return YES;
    if(c <= 0x7F) return NO;
    static NSCharacterSet *letters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        letters = [NSCharacterSet letterCharacterSet];
    });
    return [letters characterIsMember:c];
}

static BOOL PGTextMatchesExactPhrase(NSString *key, NSString *text)
{
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if(trimmed.length == 0) return NO;
    for(NSString *phrase in PGRulesList(key))
    {
        if(phrase.length > 0 && [trimmed isEqualToString:phrase.lowercaseString]) return YES;
    }
    return NO;
}

static BOOL PGTextIsShortClose(NSString *text)
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(PGTextMatchesExactPhrase(@"contentSkipPhrases", trimmed)) return NO;
    PGLexiconMatcher *matcher = PGRulesMatcher(@"shortCloseActionWords");
    NSArray<NSString *> *tokens = [trimmed componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(tokens.count > 1)
    {
        tokens = [tokens arrayByAddingObject:trimmed];
    }
    for(NSString *token in tokens)
    {
        if(token.length == 0) continue;
        if([matcher matchesExact:token]) return YES;
    }
    return NO;
}

// Ad badges count only as the whole text, so a setting such as 个性化广告 does not.
static BOOL PGTextIsBadge(NSString *text)
{
    return [PGRulesMatcher(@"adBadges") matchesExact:text];
}

@implementation PGOverlayRules

+ (PGOverlayKind)kindForTexts:(NSArray<NSString *> *)texts actionTexts:(NSArray<NSString *> *)actionTexts clickable:(NSInteger)clickable largestArea:(double)largestArea
{
    PGOverlayKind kind = [self kindForTexts:texts clickable:clickable largestArea:largestArea];
    // Strictly additive: control roles may supply missing offer evidence, but
    // never revoke an existing paywall/ad classification.
    if(kind != PGOverlayKindNone) return kind;
    if([self textsDescribeSubscriptionOffer:texts actionTexts:actionTexts]) return PGOverlayKindPaywall;
    return kind;
}

+ (BOOL)textsDescribeSubscriptionOffer:(NSArray<NSString *> *)texts actionTexts:(NSArray<NSString *> *)actionTexts
{
    PGLexiconMatcher *trialMatcher = PGRulesMatcher(@"trialWords");
    PGLexiconMatcher *restoreMatcher = PGRulesMatcher(@"restorePurchaseWords");
    PGLexiconMatcher *contextualRestore = PGRulesMatcher(@"contextualRestoreWords");
    PGLexiconMatcher *offerContinue = PGRulesMatcher(@"offerContinueWords");

    BOOL price = NO, membership = NO, trial = NO;
    NSMutableSet<NSString *> *pricedTexts = [NSMutableSet set];
    NSMutableSet<NSString *> *memberTexts = [NSMutableSet set];
    for(NSString *text in texts)
    {
        // Whole article paragraphs may discuss trials/prices. Offer labels and
        // short pricing disclosures carry evidence; long prose alone does not.
        if(text.length == 0) continue;
        NSString *normalized = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
        if([self textHasPrice:text] && [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location != NSNotFound)
        {
            price = YES;
            [pricedTexts addObject:normalized];
        }
        if(text.length > 80) continue;
        if([self textIsMembership:text]) { membership = YES; [memberTexts addObject:normalized]; }
        trial |= [trialMatcher containsKeywordIn:text];
    }
    BOOL purchaseAction = NO, trialAction = NO, restoreAction = NO, continueAction = NO;
    BOOL closeOnly = actionTexts.count > 0;
    for(NSString *text in actionTexts)
    {
        NSString *label = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(label.length == 0 || label.length > 100) { closeOnly = NO; continue; }
        purchaseAction |= [self textIsPurchase:label] || [self textHasPrice:label];
        trialAction |= [self textIsPurchase:label] && [trialMatcher containsKeywordIn:label];
        restoreAction |= [restoreMatcher containsKeywordIn:label];
        // Contextual restore labels (e.g. Wiederherstellen) count only in an evidenced offer.
        restoreAction |= [contextualRestore matchesExact:label];
        closeOnly &= [self textIsShortClose:label] || [self textIsBack:label];
        continueAction |= [offerContinue matchesExact:label];
    }
    // No area or clickable-count requirement: snapshots retain controls while
    // dropping containers, and may repeat controls in accessibility wrappers.
    BOOL independentCopy = NO;
    for(NSString *memberText in memberTexts)
        for(NSString *pricedText in pricedTexts)
            independentCopy |= ![memberText isEqual:pricedText];
    if(price && membership && (purchaseAction || restoreAction || ((continueAction || closeOnly) && independentCopy))) return YES;
    // An unpriced trial needs two distinct commerce actions; bare trial copy,
    // cancellation settings, and ordinary Continue remain outside this branch.
    return trial && trialAction && restoreAction;
}

+ (PGOverlayKind)kindForVisualDetections:(NSArray<NSDictionary<NSString *, id> *> *)detections
{
    BOOL skipEdge = NO, badge = NO, closeCorner = NO, closeOrBackTop = NO, purchase = NO;
    for(NSDictionary<NSString *, id> *det in detections)
    {
        if(![det isKindOfClass:NSDictionary.class]) continue;
        NSString *cls = [det[@"class"] isKindOfClass:NSString.class] ? [det[@"class"] lowercaseString] : @"";
        double x = [det[@"x"] respondsToSelector:@selector(doubleValue)] ? [det[@"x"] doubleValue] : -1;
        double y = [det[@"y"] respondsToSelector:@selector(doubleValue)] ? [det[@"y"] doubleValue] : -1;
        double w = [det[@"w"] respondsToSelector:@selector(doubleValue)] ? [det[@"w"] doubleValue] : 0;
        double h = [det[@"h"] respondsToSelector:@selector(doubleValue)] ? [det[@"h"] doubleValue] : 0;
        if(!isfinite(x) || !isfinite(y) || !isfinite(w) || !isfinite(h) || x < 0 || y < 0 || w <= 0 || h <= 0 || x > 1 || y > 1) continue;
        double cx = x + w / 2.0, cy = y + h / 2.0;
        BOOL topBand = cy <= 0.20, bottomBand = cy >= 0.85;
        BOOL corner = (topBand || bottomBand) && (cx <= 0.25 || cx >= 0.75);
        if([cls isEqualToString:@"skip_icon"] && (cy <= 0.25 || cy >= 0.80)) skipEdge = YES;
        else if([cls isEqualToString:@"ad_badge"]) badge = YES;
        else if([cls isEqualToString:@"close_icon"])
        {
            if(corner) closeCorner = YES;
            if(topBand) closeOrBackTop = YES;
        }
        else if([cls isEqualToString:@"back_icon"] && topBand) closeOrBackTop = YES;
        else if([cls isEqualToString:@"purchase_cta"]) purchase = YES;
    }
    if(skipEdge || (badge && closeCorner)) return PGOverlayKindAd;
    if(purchase && closeOrBackTop) return PGOverlayKindPaywall;
    return PGOverlayKindNone;
}

+ (PGOverlayKind)kindForTexts:(NSArray<NSString *> *)texts clickable:(NSInteger)clickable largestArea:(double)largestArea
{
    PGLexiconMatcher *subMatcher = PGRulesMatcher(@"subscriptionWords");
    PGLexiconMatcher *trialMatcher = PGRulesMatcher(@"trialWords");
    PGLexiconMatcher *explicitDismissMatcher = PGRulesMatcher(@"explicitDismissPhrases");
    PGLexiconMatcher *adContentMatcher = PGRulesMatcher(@"adContentWords");
    PGLexiconMatcher *weakAdMatcher = PGRulesMatcher(@"weakAdWords");

    NSInteger subscription = 0;
    NSInteger weakAd = 0;
    BOOL price = NO;
    BOOL countdown = NO;
    BOOL explicitDismiss = NO;
    BOOL adContent = NO;
    BOOL shortClose = NO;
    for(NSString *text in texts)
    {
        if(text.length == 0) continue;
        if([subMatcher containsKeywordIn:text] || [trialMatcher containsKeywordIn:text])
        {
            subscription += 1;
        }
        if([explicitDismissMatcher containsKeywordIn:text])
        {
            explicitDismiss = YES;
            adContent = YES;
        }
        else if(PGTextIsBadge(text) || [adContentMatcher containsKeywordIn:text])
        {
            adContent = YES;
        }
        else if([weakAdMatcher containsKeywordIn:text])
        {
            weakAd += 1;
        }
        if(PGTextIsShortClose(text))
        {
            shortClose = YES;
        }
        price = price || [self textHasPrice:text];
        countdown = countdown || [self textIsCountdown:text];
    }
    if(clickable > 0 && clickable <= 16 && (explicitDismiss || (adContent && shortClose)))
    {
        return PGOverlayKindAd;
    }
    if(largestArea >= 0.70 && clickable <= 12 && (subscription >= 2 || (subscription >= 1 && price)))
    {
        return PGOverlayKindPaywall;
    }
    if(largestArea >= 0.15 && clickable > 0 && clickable <= 8 && subscription == 0 && (countdown || (weakAd >= 2 && shortClose)))
    {
        return PGOverlayKindAd;
    }
    return PGOverlayKindNone;
}

+ (BOOL)textsConfirmExit:(NSArray<NSString *> *)texts
{
    NSArray<NSString *> *markers = PGRulesList(@"confirmGiveUpMarkers");
    for(NSString *text in texts)
    {
        NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if(trimmed.length == 0) continue;
        BOOL ascii = PGTextIsPureASCII(trimmed);
        for(NSString *marker in markers)
        {
            if(marker.length == 0 || trimmed.length > marker.length + 6) continue;
            if(ascii && [marker characterAtIndex:0] > 0x7F) continue;
            if([self text:trimmed containsKeyword:marker])
            {
                return YES;
            }
        }
    }
    return NO;
}

+ (BOOL)text:(NSString *)text hasAny:(NSArray<NSString *> *)words
{
    if(text.length == 0 || words.count == 0) return NO;
    BOOL ascii = PGTextIsPureASCII(text);
    for(NSString *word in words)
    {
        if(word.length == 0 || word.length > text.length) continue;
        if(ascii && [word characterAtIndex:0] > 0x7F) continue;
        if([self text:text containsKeyword:word])
        {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)text:(NSString *)text containsKeyword:(NSString *)keyword
{
    if(text.length == 0 || keyword.length == 0 || keyword.length > text.length) return NO;
    unichar first = [keyword characterAtIndex:0];
    NSRange search = NSMakeRange(0, text.length);
    while(search.length > 0)
    {
        NSRange range = [text rangeOfString:keyword options:NSCaseInsensitiveSearch range:search];
        if(range.location == NSNotFound) return NO;
        if(first > 0x7F) return YES;
        BOOL insideWord = (range.location > 0 && PGCharIsLetter([text characterAtIndex:range.location - 1]));
        NSUInteger end = NSMaxRange(range);
        if(!insideWord && end < text.length && PGCharIsLetter([text characterAtIndex:end]))
        {
            insideWord = YES;
        }
        if(!insideWord) return YES;
        if(end >= text.length) return NO;
        search = NSMakeRange(end, text.length - end);
    }
    return NO;
}

+ (BOOL)textIsCountdown:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(trimmed.length == 0 || trimmed.length > 28) return NO;
    NSRegularExpression *expr = PGRulesRegex(@"countdownPattern");
    return expr != nil && [expr numberOfMatchesInString:trimmed options:0 range:NSMakeRange(0, trimmed.length)] > 0;
}

+ (BOOL)textHasPrice:(NSString *)text
{
    if(text.length == 0) return NO;
    NSRegularExpression *expr = PGRulesRegex(@"pricePattern");
    return expr != nil && [expr numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)] > 0;
}

+ (BOOL)textIsMembership:(NSString *)text
{
    return [PGRulesMatcher(@"subscriptionWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"trialWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"restorePurchaseWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"membershipExtraWords") containsKeywordIn:text];
}

+ (BOOL)textIsMembershipEntry:(NSString *)text
{
    return [PGRulesMatcher(@"subscriptionWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"restorePurchaseWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"membershipExtraWords") containsKeywordIn:text];
}

+ (BOOL)textIsPurchase:(NSString *)text
{
    return [PGRulesMatcher(@"purchaseWords") containsKeywordIn:text] ||
        [PGRulesMatcher(@"restorePurchaseWords") containsKeywordIn:text];
}

+ (BOOL)textIsShareEntry:(NSString *)text
{
    return [PGRulesMatcher(@"shareEntryWords") containsKeywordIn:text];
}

+ (BOOL)textIsGiveUp:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(trimmed.length == 0) return NO;
    BOOL ascii = PGTextIsPureASCII(trimmed);
    for(NSString *marker in PGRulesList(@"confirmGiveUpMarkers"))
    {
        if(marker.length == 0 || trimmed.length > marker.length + 6) continue;
        if(ascii && [marker characterAtIndex:0] > 0x7F) continue;
        if([self text:trimmed containsKeyword:marker])
        {
            return YES;
        }
    }
    return NO;
}

+ (BOOL)textIsShortClose:(NSString *)text
{
    return PGTextIsShortClose(text);
}

+ (BOOL)textIsContentSkipLink:(NSString *)text
{
    return PGTextMatchesExactPhrase(@"contentSkipPhrases", text);
}

+ (BOOL)textIsSlideChrome:(NSString *)text
{
    return PGTextMatchesExactPhrase(@"slideChromePhrases", text);
}

+ (BOOL)textBlocksExitSelection:(NSString *)text
{
    return [self textIsContentSkipLink:text] || [self textIsSlideChrome:text];
}

+ (BOOL)nodesDescribeContentDocument:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in nodes)
    {
        if(!node.visible) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        if([type containsString:@"webview"]) return YES;
        if([self textIsContentSkipLink:node.label] || [self textIsContentSkipLink:node.identifier]) return YES;
    }
    return NO;
}

+ (BOOL)textIsShortCloseAction:(NSString *)text
{
    return [PGRulesMatcher(@"shortCloseActionWords") matchesExact:text];
}

+ (BOOL)textIsCancel:(NSString *)text
{
    return [PGRulesMatcher(@"cancelWords") matchesExact:text];
}

+ (BOOL)textIsFormSubmission:(NSString *)text
{
    return [PGRulesMatcher(@"formSubmissionWords") matchesExact:text];
}

+ (BOOL)textIsTaskPrompt:(NSString *)text
{
    return [PGRulesMatcher(@"taskPromptWords") containsKeywordIn:text];
}

+ (BOOL)textIsBack:(NSString *)text
{
    return [PGRulesMatcher(@"backActionWords") containsKeywordIn:text];
}

+ (BOOL)textIsBackAction:(NSString *)text
{
    return [PGRulesMatcher(@"backActionWords") matchesExact:text];
}

+ (BOOL)textClosesWideBar:(NSString *)text
{
    return [PGRulesMatcher(@"wideBarCloseWords") containsKeywordIn:text];
}

+ (BOOL)textIsInstall:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if(trimmed.length == 0) return NO;
    BOOL ascii = PGTextIsPureASCII(trimmed);
    for(NSString *word in PGRulesList(@"installWords"))
    {
        if(word.length == 0 || word.length > trimmed.length) continue;
        unichar first = [word characterAtIndex:0];
        if(ascii && first > 0x7F) continue;
        if(![self text:trimmed containsKeyword:word]) continue;
        // 更新 inside 内容已更新 is ordinary copy. 立即更新 and 软件更新 stay install prompts.
        if(first > 0x7F && word.length <= 2 && trimmed.length > word.length + 2) continue;
        return YES;
    }
    return NO;
}

+ (BOOL)textIsDestructive:(NSString *)text
{
    return [[PGLexicon.sharedLexicon safetyMatcherForKey:@"destructiveActions"] containsKeywordIn:text];
}

static void PGOverlayCollectNodes(NSArray<PGElementNode *> *nodes, NSMutableArray<PGElementNode *> *out)
{
    for(PGElementNode *node in nodes)
    {
        [out addObject:node];
        if(node.children.count > 0) PGOverlayCollectNodes(node.children, out);
    }
}

+ (nullable PGElementNode *)topLeftBackControlInNodes:(NSArray<PGElementNode *> *)nodes
                                           screenSize:(CGSize)screenSize
{
    if(nodes.count == 0 || screenSize.width <= 0 || screenSize.height <= 0) return nil;
    NSMutableArray<PGElementNode *> *flat = [NSMutableArray array];
    PGOverlayCollectNodes(nodes, flat);
    NSMutableArray<PGElementNode *> *matches = [NSMutableArray array];
    for(PGElementNode *node in flat)
    {
        if(!node.visible || !(node.clickable || node.interactive)) continue;
        if(node.enabled != nil && !node.enabled.boolValue) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        BOOL iconControl = [type isEqualToString:@"button"] || [type isEqualToString:@"uibutton"] ||
                           [type isEqualToString:@"image"] || [type isEqualToString:@"uiimageview"];
        if(!iconControl) continue;
        PGElementRect r = node.rect;
        if(r.width < 16 || r.width > 64 || r.height < 16 || r.height > 64) continue;
        if(r.left < 0 || r.left > 64 || r.top < 0 || r.top > 120) continue;
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", node.label ?: @"", node.value ?: @"", node.identifier ?: @""];
        if([self textIsDestructive:text] || [self textIsPurchase:text] || [self textHasPrice:text] ||
           [self textIsInstall:text] || [self textIsShareEntry:text])
            continue;
        [matches addObject:node];
    }
    if(matches.count <= 1) return matches.firstObject;
    // Collapse redundant child Image/UIImageView icons contained within a Button candidate.
    NSMutableArray<PGElementNode *> *deduped = [NSMutableArray array];
    for(PGElementNode *item in matches)
    {
        NSString *t = item.type.lowercaseString ?: @"";
        BOOL isImg = [t isEqualToString:@"image"] || [t isEqualToString:@"uiimageview"];
        BOOL ownedByBtn = NO;
        if(isImg)
        {
            CGRect childRect = CGRectMake(item.rect.left, item.rect.top, item.rect.width, item.rect.height);
            for(PGElementNode *other in matches)
            {
                if(other == item) continue;
                NSString *ot = other.type.lowercaseString ?: @"";
                if(![ot isEqualToString:@"button"] && ![ot isEqualToString:@"uibutton"]) continue;
                CGRect btnRect = CGRectMake(other.rect.left, other.rect.top, other.rect.width, other.rect.height);
                if(CGRectContainsRect(CGRectInset(btnRect, -2, -2), childRect))
                {
                    ownedByBtn = YES;
                    break;
                }
            }
        }
        if(!ownedByBtn) [deduped addObject:item];
    }
    return deduped.count == 1 ? deduped.firstObject : nil;
}

@end
