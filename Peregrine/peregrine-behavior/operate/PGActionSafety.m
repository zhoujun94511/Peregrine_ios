#import "PGActionSafety.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"

@implementation PGActionSafety
+ (BOOL)textIsDestructive:(NSString *)text
{
    if(text.length == 0) return NO;
    if([PGOverlayRules textIsDestructive:text]) return YES;
    PGLexicon *lex = PGLexicon.sharedLexicon;
    // Check compact/localized account-removal terms from unified safety lexicon.
    NSString *compact = [[[text lowercaseString] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] componentsJoinedByString:@""];
    if([[lex safetyMatcherForKey:@"accountRemoval"] containsSubstringIn:compact]) return YES;

    // Asset/accessibility names often join words. Normalize common identifier
    // conventions; do not maintain a list of target-app assets or coordinates.
    static NSRegularExpression *camel, *separator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        camel = [NSRegularExpression regularExpressionWithPattern:@"([a-z0-9])([A-Z])" options:0 error:nil];
        separator = [NSRegularExpression regularExpressionWithPattern:@"[_./\\-]+" options:0 error:nil];
    });
    NSString *words = [camel stringByReplacingMatchesInString:text options:0 range:NSMakeRange(0, text.length) withTemplate:@"$1 $2"];
    words = [separator stringByReplacingMatchesInString:words options:0 range:NSMakeRange(0, words.length) withTemplate:@" "];
    if([PGOverlayRules textIsDestructive:words]) return YES;
    NSRegularExpression *compound = [lex regexForPattern:[lex safetyPatternForKey:@"destructiveCompoundPattern"] caseInsensitive:YES];
    return compound != nil && [compound firstMatchInString:words options:0 range:NSMakeRange(0, words.length)] != nil;
}

+ (BOOL)nodeIsDestructive:(PGElementNode *)node
{
    NSString *type = node.type.lowercaseString;
    BOOL entry = [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
    // User-entered text is data, not an action label.
    return [self textIsDestructive:node.label] || [self textIsDestructive:node.identifier] || (!entry && [self textIsDestructive:node.value]);
}

+ (BOOL)textIsExternalRisk:(NSString *)text
{
    if(text.length == 0) return NO;
    PGLexicon *lex = PGLexicon.sharedLexicon;
    return [[lex safetyMatcherForKey:@"externalRiskMarkers"] containsKeywordIn:text] ||
           [[lex safetyMatcherForKey:@"handoffOrPayment"] containsKeywordIn:text];
}

static const NSUInteger PGActionSafetyMembershipLabelLimit = 48;

+ (BOOL)nodeIsMembershipEntry:(PGElementNode *)node
{
    // Identifier tokens such as settings_vip_bg are the control's name; a short label can be too.
    // The value is entered or displayed content.
    if([PGOverlayRules textIsMembershipEntry:node.identifier ?: @""]) return YES;
    NSString *label = [node.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return label.length > 0 && label.length <= PGActionSafetyMembershipLabelLimit && [PGOverlayRules textIsMembershipEntry:label];
}

+ (BOOL)nodeIsPurchase:(PGElementNode *)node
{
    if(node == nil) return NO;
    NSString *text = [NSString stringWithFormat:@"%@ %@ %@", node.label ?: @"", node.value ?: @"", node.identifier ?: @""];
    // A price opens the system payment sheet. It is not a control to explore.
    return [PGOverlayRules textIsPurchase:text] || [PGOverlayRules textHasPrice:text] || [self nodeIsMembershipEntry:node];
}

+ (BOOL)textIsPurchaseOrPrice:(NSString *)text
{
    return text.length > 0 && ([PGOverlayRules textIsPurchase:text] || [PGOverlayRules textHasPrice:text]);
}

// Last line of defence for ordinary (non-gate) actions: the selector already drops purchase / price /
// membership controls, but visual, OCR, blind-grid and recovery paths build operates from other evidence.
+ (NSString *)purchaseDenialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    NSString *act = operate.act.uppercaseString ?: @"";
    if(![@[@"CLICK", @"CLICK_ID", @"CLICK_TEXT", @"LONG_PRESS", @"DOUBLE_TAP"] containsObject:act]) return nil;
    if([self textIsPurchaseOrPrice:operate.queryText] || [self textIsPurchaseOrPrice:operate.text] ||
       (operate.queryText.length > 0 && operate.queryText.length <= 48 && [PGOverlayRules textIsMembershipEntry:operate.queryText]) ||
       (operate.text.length > 0 && operate.text.length <= 48 && [PGOverlayRules textIsMembershipEntry:operate.text]) ||
       [PGOverlayRules textIsPurchase:operate.queryIdentifier ?: @""] || [PGOverlayRules textIsMembershipEntry:operate.queryIdentifier ?: @""])
        return @"purchase_target";
    // Judge coordinate & synthetic-box taps by the innermost enclosing native node under the tap center.
    // Parents/containers (a whole card/sheet merely mentioning a price) must not veto a tap on a harmless
    // native child, and recovery operates are only checked by explicit identity/text match.
    BOOL isPointTap = operate.rect.width == 1 && operate.rect.height == 1;
    BOOL hasRect = operate.rect.width > 0 && operate.rect.height > 0;
    BOOL recovery = operate.recoverySource.length > 0;
    PGElementNode *innermost = nil;
    double innermostArea = 0;
    BOOL enclosingPurchaseButton = NO;
    if(hasRect && !recovery)
    {
        NSInteger cx = isPointTap ? operate.rect.left : (operate.rect.left + operate.rect.width / 2);
        NSInteger cy = isPointTap ? operate.rect.top : (operate.rect.top + operate.rect.height / 2);
        for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
        {
            if(node.rect.width <= 0 || node.rect.height <= 0) continue;
            // When checking a visual/OCR child box, skip the synthetic node itself so an enclosing
            // native purchase/VIP button can still be detected.
            if(!isPointTap)
            {
                NSString *t = node.type.lowercaseString ?: @"";
                BOOL synthetic = [t hasPrefix:@"ocr-"] || [node.rawType isEqualToString:@"VisualIcon"] ||
                    [node.identifier hasPrefix:@"visual-icon:"] || [node.path hasPrefix:@"ocr/"] ||
                    [node.path hasPrefix:@"visual-icon/"];
                if(synthetic) continue;
            }
            if(cx < node.rect.left || cx >= node.rect.left + node.rect.width) continue;
            if(cy < node.rect.top || cy >= node.rect.top + node.rect.height) continue;
            double area = (double)node.rect.width * (double)node.rect.height;
            if(innermost == nil || area < innermostArea) { innermost = node; innermostArea = area; }
            // Also catch a compact interactive purchase Button/Control enclosing a non-text child Image/StaticText
            // (width <= 600 covers full-width CTAs on 428-440pt Plus/Pro Max iPhones while height <= 160 excludes full sheets).
            if((node.clickable || node.interactive) && node.rect.width <= 600 && node.rect.height <= 160 && [self nodeIsPurchase:node])
                enclosingPurchaseButton = YES;
        }
    }
    if((innermost != nil && [self nodeIsPurchase:innermost]) || enclosingPurchaseButton) return @"purchase_target";
    BOOL hasExplicitBox = operate.rect.width > 1 && operate.rect.height > 1;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        BOOL sameRect = operate.rect.width > 0 && operate.rect.height > 0 && !isPointTap &&
            node.rect.left == operate.rect.left && node.rect.top == operate.rect.top &&
            node.rect.width == operate.rect.width && node.rect.height == operate.rect.height;
        BOOL rectOverlaps = hasExplicitBox && node.rect.width > 0 && node.rect.height > 0 &&
            operate.rect.left < node.rect.left + node.rect.width &&
            node.rect.left < operate.rect.left + operate.rect.width &&
            operate.rect.top < node.rect.top + node.rect.height &&
            node.rect.top < operate.rect.top + operate.rect.height;
        BOOL nodeHasBox = node.rect.width > 0 && node.rect.height > 0;
        BOOL sameID = operate.queryIdentifier.length > 0 && [operate.queryIdentifier isEqual:node.identifier] &&
            (!hasExplicitBox || !nodeHasBox || rectOverlaps);
        BOOL sameText = operate.queryText.length > 0 && ([operate.queryText isEqual:node.label] || [operate.queryText isEqual:node.value]);
        if((sameRect || sameID || sameText) && [self nodeIsPurchase:node]) return @"purchase_target";
    }
    return nil;
}

+ (BOOL)nodeIsExternalRisk:(PGElementNode *)node
{
    if(node == nil) return NO;
    NSString *type = node.type.lowercaseString ?: @"";
    BOOL entry = [type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"];
    return [self textIsExternalRisk:node.label] || [self textIsExternalRisk:node.identifier] || (!entry && [self textIsExternalRisk:node.value]);
}

+ (NSString *)denialForInjectionPoint:(CGPoint)point nodes:(NSArray<PGElementNode *> *)nodes
{
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        PGElementRect r = node.rect;
        if(r.width <= 0 || r.height <= 0) continue;
        if(point.x < r.left || point.x >= r.left + r.width || point.y < r.top || point.y >= r.top + r.height) continue;
        if([self nodeIsDestructive:node]) return @"destructive_target";
        if((node.clickable || node.interactive) && r.width <= 600 && r.height <= 160 && [self nodeIsPurchase:node]) return @"purchase_target";
    }
    return nil;
}

+ (NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes foreground:(BOOL)foreground
{
    NSString *act = operate.act.uppercaseString ?: @"";
    if(!foreground && ![@[@"RESTART", @"START", @"TERMINATE", @"HOME", @"WAIT", @""] containsObject:act])
        return @"target_not_foreground";
    if(![@[@"CLICK", @"CLICK_ID", @"CLICK_TEXT", @"LONG_PRESS", @"DOUBLE_TAP", @"TYPE"] containsObject:act]) return nil;
    if([self textIsDestructive:operate.queryIdentifier] || [self textIsDestructive:operate.queryText] || (![act isEqual:@"TYPE"] && [self textIsDestructive:operate.text]))
        return @"destructive_target";
    BOOL hasExplicitBox = operate.rect.width > 1 && operate.rect.height > 1;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        BOOL sameRect = operate.rect.width > 0 && operate.rect.height > 0 &&
            node.rect.left == operate.rect.left && node.rect.top == operate.rect.top &&
            node.rect.width == operate.rect.width && node.rect.height == operate.rect.height;
        BOOL rectOverlaps = hasExplicitBox && node.rect.width > 0 && node.rect.height > 0 &&
            operate.rect.left < node.rect.left + node.rect.width &&
            node.rect.left < operate.rect.left + operate.rect.width &&
            operate.rect.top < node.rect.top + node.rect.height &&
            node.rect.top < operate.rect.top + operate.rect.height;
        BOOL nodeHasBox = node.rect.width > 0 && node.rect.height > 0;
        BOOL sameID = operate.queryIdentifier.length > 0 && [operate.queryIdentifier isEqual:node.identifier] &&
            (!hasExplicitBox || !nodeHasBox || rectOverlaps);
        BOOL sameText = operate.queryText.length > 0 && ([operate.queryText isEqual:node.label] || [operate.queryText isEqual:node.value]);
        BOOL pointInside = operate.rect.width == 1 && operate.rect.height == 1 && node.rect.width > 0 && node.rect.height > 0 &&
            operate.rect.left >= node.rect.left && operate.rect.left < node.rect.left + node.rect.width &&
            operate.rect.top >= node.rect.top && operate.rect.top < node.rect.top + node.rect.height;
        if((sameRect || sameID || sameText || pointInside) && [self nodeIsDestructive:node]) return @"destructive_target";
    }
    return nil;
}

+ (NSNumber *)isPermanentSafetyDenialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    BOOL denied = [self denialForOperate:operate nodes:nodes foreground:YES] != nil ||
        [self purchaseDenialForOperate:operate nodes:nodes] != nil;
    return @(denied);
}
@end
