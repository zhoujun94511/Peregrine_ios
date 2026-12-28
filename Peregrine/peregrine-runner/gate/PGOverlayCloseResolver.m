#import "PGOverlayCloseResolver.h"
#import "PGFormExit.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"
#import "PGActionFilter.h"
#import "PGEventLog.h"

static PGLexiconMatcher *PGOverlayGateMatcher(NSString *key)
{
    return [PGLexicon.sharedLexicon gateMatcherForSection:@"overlayGate" key:key];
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

@implementation PGOverlayCloseResolver

+ (BOOL)paywallExitActionPhrase:(NSString *)text
{
    if(text.length == 0) return NO;
    if([PGOverlayRules textIsBackAction:text] || [PGOverlayRules textIsShortCloseAction:text]) return YES;
    return [PGOverlayGateMatcher(@"closeWords") matchesExact:text];
}

+ (BOOL)paywallResourceExitAction:(NSString *)text backOnly:(BOOL)backOnly
{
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
    if(!role || tokens.count == 0 || ![self paywallExitActionPhrase:tokens.lastObject]) return NO;
    for(NSUInteger index = 0; index + 1 < tokens.count; index++)
        if(![roles containsObject:tokens[index]]) return NO;
    return !backOnly || [PGOverlayRules textIsBackAction:tokens.lastObject];
}

+ (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes
                         space:(CGSize)space
                       paywall:(BOOL)paywall
                        points:(BOOL)points
                          side:(NSInteger)side
                          form:(BOOL)form
                     accepting:(BOOL (^)(PGElementNode *))accepting
                      eventLog:(PGEventLog *)eventLog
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
        [eventLog recordEventType:@"paywall_exit" fields:@{@"phase": @"candidates",
            @"rejected_roles": @(rejectedRoles), @"has_exit": @(best != nil)}];
    return best;
}

+ (PGElementNode *)exitNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points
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

+ (BOOL)nodesConfirmExit:(NSArray<PGElementNode *> *)nodes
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

+ (NSString *)paywallExitBasisForNode:(PGElementNode *)node space:(CGSize)space
{
    if(!node.visible || !node.clickable || [node.enabled isEqual:@NO]) return nil;
    NSString *type = node.type.lowercaseString;
    for(NSString *input in @[@"textfield", @"textview", @"searchfield", @"switch", @"slider", @"picker"])
        if([type containsString:input]) return nil;
    NSString *text = node.label.length > 0 ? node.label : node.identifier;
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if([self paywallExitActionPhrase:text]) return @"action_phrase";
    if([self rectIsTopCorner:node.rect inSpace:space] && [self paywallResourceExitAction:text backOnly:NO]) return @"resource_action";
    return nil;
}

+ (BOOL)node:(PGElementNode *)node coversSide:(NSInteger)side space:(CGSize)space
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

+ (BOOL)nodeIsNamedClose:(PGElementNode *)node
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

+ (BOOL)nodeIsShortClose:(PGElementNode *)node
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

+ (BOOL)nodeIsWide:(PGElementNode *)node
{
    return node != nil && node.rect.height > 0 && node.rect.width > node.rect.height * 2;
}

+ (BOOL)nodesHaveText:(NSArray<PGElementNode *> *)nodes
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

+ (PGOverlayKind)visualEvidenceKindForNodes:(NSArray<PGElementNode *> *)nodes
                             visualEvidence:(nullable NSArray<NSDictionary<NSString *, id> *> *)visualEvidence
                                      space:(CGSize)space
{
    if(space.width < 2 || space.height < 2 || [self nodesHaveNonOCRText:nodes]) return PGOverlayKindNone;
    NSMutableArray<NSDictionary<NSString *, id> *> *detections = [NSMutableArray array];
    if(visualEvidence.count > 0)
    {
        [detections addObjectsFromArray:visualEvidence];
    }
    else
    {
        static NSString *const prefix = @"visual-icon:";
        for(PGElementNode *node in nodes)
        {
            if(![node.identifier hasPrefix:prefix] || node.rect.width <= 0 || node.rect.height <= 0) continue;
            [detections addObject:@{
                @"class": [node.identifier substringFromIndex:prefix.length],
                @"x": @((double)node.rect.left / space.width),
                @"y": @((double)node.rect.top / space.height),
                @"w": @((double)node.rect.width / space.width),
                @"h": @((double)node.rect.height / space.height)
            }];
        }
    }
    PGOverlayKind kind = detections.count > 0 ? [PGOverlayRules kindForVisualDetections:detections] : PGOverlayKindNone;
    if(kind != PGOverlayKindNone) NSLog(@"overlay %@ visual evidence", kind == PGOverlayKindPaywall ? @"paywall" : @"ad");
    return kind;
}

+ (BOOL)nodesHaveNonOCRText:(NSArray<PGElementNode *> *)nodes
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

+ (NSString *)textOfNode:(PGElementNode *)node
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if(node.label.length > 0) [parts addObject:node.label];
    if(node.value.length > 0) [parts addObject:node.value];
    if(node.identifier.length > 0) [parts addObject:node.identifier];
    return [parts componentsJoinedByString:@" "];
}

+ (BOOL)textIsMark:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [trimmed isEqualToString:@"x"] || [trimmed isEqualToString:@"X"] || [trimmed isEqualToString:@"×"] || [trimmed isEqualToString:@"✕"] || [trimmed isEqualToString:@"✖"];
}

+ (CGRect)rect:(PGElementRect)rect inSpace:(CGSize)space
{
    return CGRectMake(rect.left / space.width, rect.top / space.height, rect.width / space.width, rect.height / space.height);
}

+ (NSString *)cornerNameForRect:(PGElementRect)rect space:(CGSize)space
{
    if(![self rectIsCorner:rect inSpace:space])
    {
        return @"text";
    }
    CGRect normal = [self rect:rect inSpace:space];
    BOOL top = CGRectGetMidY(normal) <= 0.50;
    BOOL left = CGRectGetMidX(normal) <= 0.50;
    if(top && left) return @"top-left";
    if(top) return @"top-right";
    return left ? @"bottom-left" : @"bottom-right";
}

+ (BOOL)rectIsCorner:(PGElementRect)rect inSpace:(CGSize)space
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

+ (BOOL)rectIsTopCorner:(PGElementRect)rect inSpace:(CGSize)space
{
    CGRect normal = [self rect:rect inSpace:space];
    return CGRectGetMidY(normal) <= 0.28 && [self rectIsCorner:rect inSpace:space];
}

+ (CGSize)space:(CGSize)space coveringNodes:(NSArray<PGElementNode *> *)nodes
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

+ (BOOL)nodesArePurchaseOnly:(NSArray<PGElementNode *> *)nodes
{
    BOOL purchase = NO;
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        NSString *type = node.type.lowercaseString ?: @"";
        PGElementNode *evidence = node;
        if([type containsString:@"field"] || [type containsString:@"textview"] || [type containsString:@"search"])
        {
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

+ (PGOperate *)backOperate
{
    PGOperate *operate = [[PGOperate alloc] init];
    operate.act = @"BACK";
    return operate;
}

+ (PGOperate *)waitOperate
{
    PGOperate *operate = [[PGOperate alloc] init];
    operate.act = @"";
    return operate;
}

+ (void)aimClose:(PGOperate *)operate node:(PGElementNode *)node end:(NSInteger)end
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

+ (void)tapClose:(PGOverlayDecision *)decision node:(PGElementNode *)node end:(NSInteger)end name:(NSString *)name space:(CGSize)space
{
    decision.action = PGOverlayActionOperate;
    decision.operate = [PGOperate clickOnNode:node];
    [self aimClose:decision.operate node:node end:end];
    NSLog(@"overlay ad close %@ %@ %@ point %ld,%ld", name, [self cornerNameForRect:node.rect space:space], decision.operate.text ?: @"", (long)decision.operate.rect.left, (long)decision.operate.rect.top);
}

@end
