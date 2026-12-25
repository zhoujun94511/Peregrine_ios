#import "PGReviewPrompt.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"

@implementation PGReviewPrompt
{
    NSString *_activity;
    NSUInteger _stage;
    NSUInteger _absent;
}

- (BOOL)isRatingControl:(PGElementNode *)node
{
    if(!node.visible || !node.clickable || ![node.type.lowercaseString containsString:@"button"]) return NO;
    NSString *text = [NSString stringWithFormat:@"%@ %@", node.label ?: @"", node.value ?: @""];
    if([text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location == NSNotFound) return NO;
    return [PGOverlayRules text:text hasAny:[PGLexicon.sharedLexicon gateWordsForSection:@"reviewPrompt" key:@"ratingStarWords"]];
}

- (BOOL)isDeferral:(PGElementNode *)node
{
    if(!node.visible || !node.clickable || ![node.type.lowercaseString containsString:@"button"]) return NO;
    // Exact phrases: "deselected/取消选择" describes a star's state, not a dismiss action.
    return [[PGLexicon.sharedLexicon gateMatcherForSection:@"reviewPrompt" key:@"deferralPhrases"] matchesExact:node.label ?: @""];
}

- (PGOperate *)operateForNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity allowsRestart:(BOOL)allowsRestart
{
    NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:nodes];
    NSArray<NSString *> *storeKeywords = [PGLexicon.sharedLexicon gateWordsForSection:@"reviewPrompt" key:@"storeKeywords"];
    BOOL store = NO;
    NSMutableSet<NSString *> *ratings = [NSMutableSet set];
    PGElementNode *defer = nil;
    BOOL ambiguousExit = NO;
    for(PGElementNode *node in flat)
    {
        if(!node.visible) continue;
        NSString *text = [NSString stringWithFormat:@"%@ %@", node.label ?: @"", node.value ?: @""];
        store = store || [PGOverlayRules text:text hasAny:storeKeywords];
        if([self isRatingControl:node]) [ratings addObject:node.label ?: @""];
        if([self isDeferral:node] && node.rect.width > 0 && node.rect.height > 0)
        {
            // Multiple possible exits are ambiguous; never select an arbitrary underlying button.
            if(defer != nil) ambiguousExit = YES;
            defer = node;
        }
    }
    if(!store || ratings.count < 3)
    {
        if(++_absent >= 2) { _stage = 0; _activity = nil; }
        return nil;
    }
    _absent = 0;
    if(ambiguousExit) defer = nil;
    if(![_activity isEqual:activity ?: @""]) { _activity = [activity copy] ?: @""; _stage = 0; }
    PGOperate *operate = [PGOperate new];
    NSString *phase = @"wait";
    if(_stage == 0 && defer != nil) { operate = [PGOperate clickOnNode:defer]; phase = @"close"; }
    else if(_stage == 2 || (_stage == 0 && defer == nil)) { operate.act = @"BACK"; phase = @"back"; }
    else if(_stage == 3 && allowsRestart) { operate = [PGOperate restartWithSource:@"review_prompt"]; phase = @"restart"; }
    else { operate.act = @"WAIT"; operate.throttle = 500; }
    if(_stage < 4) _stage++;
    if(self.eventHandler != nil) self.eventHandler(@{@"phase": phase, @"attempt": @(_stage)});
    return operate;
}

@end
