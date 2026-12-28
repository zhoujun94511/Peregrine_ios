#import "PGImageGate.h"
#import "PGSnapshotTree.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"

static NSArray<NSString *> *PGImageWords(void)
{
    return [PGLexicon.sharedLexicon gateWordsForSection:@"imageGate" key:@"previewWords"];
}

static NSArray<NSString *> *PGImageCloseWords(void)
{
    return [PGLexicon.sharedLexicon gateWordsForSection:@"imageGate" key:@"closeWords"];
}

static NSArray<NSString *> *PGImageAvoidWords(void)
{
    return [PGLexicon.sharedLexicon gateWordsForSection:@"imageGate" key:@"avoidWords"];
}

@implementation PGImageGate
{
    uint64_t _fingerprint;
    NSInteger _repeats;
    NSInteger _streak;
    BOOL _active;
    NSInteger _protectedSteps;
    NSInteger _absent;
    NSInteger _nonBusinessHoldSteps;
    NSInteger _snapshotSkip;
}

- (BOOL)protectingPreview { return _active; }

- (BOOL)noteUnavailableObservation
{
    if(_active && ++_protectedSteps >= 12 && !_exhausted)
    {
        _exhausted = YES;
        [self recordPhase:@"exhausted"];
    }
    return _exhausted;
}

- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    [self.eventLog.observationTrace beginGate:@"image" screen:screen uptime:[self.eventLog currentUptime]];
    PGOverlayDecision *decision = [self decideForScreen:screen application:application];
    // Unknown/blank reads cannot confirm exit and cannot hold a known preview
    // forever. This budget spans fingerprint/source changes and command failure.
    if([self noteUnavailableObservation])
    {
        NSString *scene = decision.outcomeScene;
        decision = [self holdDecision];
        decision.outcomeScene = scene;
    }
    [self.eventLog.observationTrace endGate:decision screen:screen uptime:[self.eventLog currentUptime]];
    return decision;
}

- (PGOverlayDecision *)decideForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    PGOverlayDecision *decision = [[PGOverlayDecision alloc] init];
    if(screen.fingerprint == 0)
    {
        _absent = 0;
        return [self holdDecision];
    }
    if(screen.fingerprint != _fingerprint)
    {
        _fingerprint = screen.fingerprint;
        _repeats = 1;
    }
    else
    {
        _repeats += 1;
    }
    if(_active && screen.hierarchyUnread)
    {
        _absent = 0;
        return [self holdDecision];
    }
    BOOL points = screen.usePoints;
    CGSize space = points ? screen.screenSize : screen.pixelSize;
    NSArray<PGElementNode *> *nodes = [PGElementNode flattenedNodes:screen.nodes];
    // The step owns snapshot reuse. A sampled fingerprint does not prove that
    // the semantic hierarchy is unchanged, and the first pixel frame is gated.
    if(!points)
    {
        nodes = [self snapshotNodesForScreen:screen application:application];
        if(nodes.count == 0)
        {
            // A canvas/game whose AX tree is readable (or skipped via AX backoff) but empty has no image preview
            // this gate could protect; holding here would swallow pixel-fallback steps. An active preview keeps its hold.
            if(screen.pixelFallback && !_active && (screen.hierarchyInspected || screen.axSkipped) && !screen.hierarchyUnread)
                return decision;
            return [self holdDecision];
        }
        points = YES;
        space = screen.screenSize;
    }
    BOOL sparse = _repeats >= 2 && nodes.count <= 2;
    BOOL named = [self nodesNamedImage:nodes];
    space = [self space:space coveringNodes:nodes];
    BOOL gallery = [self nodesHaveGalleryChrome:nodes space:space];
    BOOL preview = gallery || ((named || sparse) && [self nodes:nodes inSpace:space lookLikeZoom:named]);
    if(!preview)
    {
        if(_active)
        {
            // Splash frames, empty/failed reads and preview chrome are not
            // evidence that ordinary business exploration can resume.
            BOOL hasBusiness = [self nodesHaveBusinessControls:nodes];
            _absent = hasBusiness ? _absent + 1 : 0;
            if(!hasBusiness && !_exhausted)
            {
                _nonBusinessHoldSteps += 1;
                // A readable non-business frame that persists after our prior
                // escape attempt (e.g. a loading/chrome-less viewer shell with
                // only a "Save" control) should advance the escape ladder
                // instead of holding silently until the 12-step cap exhausts
                // without ever attempting restart.
                if(_nonBusinessHoldSteps >= 2 && _streak < 4)
                {
                    _nonBusinessHoldSteps = 0;
                    goto escalate_preview;
                }
            }
            else
            {
                _nonBusinessHoldSteps = 0;
            }
            if(_absent < 2)
            {
                PGOverlayDecision *hold = [self holdDecision];
                // Retain correlation only for the first readable business
                // return confirmation, never a logo/blank transition frame.
                hold.outcomeScene = _absent > 0 ? @"image_preview" : nil;
                return hold;
            }
            [self recordPhase:@"exited"];
        }
        _active = NO;
        _absent = 0;
        _nonBusinessHoldSteps = 0;
        _streak = 0;
        _exhausted = NO;
        _protectedSteps = 0;
        return decision;
    }
    if(!_active) [self recordPhase:@"detected"];
    _nonBusinessHoldSteps = 0;
escalate_preview:
    decision.outcomeScene = @"image_preview";
    _active = YES;
    _absent = 0;
    if(_exhausted)
    {
        PGOverlayDecision *hold = [self holdDecision];
        hold.outcomeScene = @"image_preview";
        return hold;
    }
    _streak += 1;
    if(_streak >= 4)
    {
        if(_streak == 4 && self.allowsRestart)
        {
            decision.action = PGOverlayActionOperate;
            decision.operate = [PGOperate restartWithSource:@"image_preview_exhaustion"];
            [self recordPhase:@"restart_requested"];
            return decision;
        }
        _exhausted = YES;
        [self recordPhase:@"exhausted"];
        PGOverlayDecision *hold = [self holdDecision];
        hold.outcomeScene = @"image_preview";
        return hold;
    }
    if(_streak == 3)
    {
        decision.action = PGOverlayActionForeground;
        [self recordPhase:@"foreground"];
        NSLog(@"image zoom step %ld foreground", (long)_streak);
        return decision;
    }
    decision.action = PGOverlayActionOperate;
    if(_streak == 2)
    {
        decision.operate = [self backOperate];
        [self recordPhase:@"back"];
        NSLog(@"image zoom step %ld back repeat", (long)_streak);
        return decision;
    }
    PGElementNode *close = [self closeNodeIn:nodes space:space points:points];
    if(close != nil)
    {
        decision.operate = [PGOperate clickOnNode:close];
        [self recordPhase:@"close"];
        NSLog(@"image zoom step %ld close %@", (long)_streak, decision.operate.text ?: @"");
        return decision;
    }
    decision.operate = [self backOperate];
    [self recordPhase:@"back"];
    NSLog(@"image zoom step %ld back no-close", (long)_streak);
    return decision;
}

- (void)recordPhase:(NSString *)phase
{
    [self.eventLog recordEventType:@"image_preview" fields:@{@"phase": phase}];
}

- (PGOverlayDecision *)holdDecision
{
    PGOverlayDecision *decision = [PGOverlayDecision new];
    decision.action = PGOverlayActionOperate;
    decision.operate = [PGOperate new];
    decision.operate.act = @"";
    return decision;
}

- (BOOL)nodesHaveGalleryChrome:(NSArray<PGElementNode *> *)nodes space:(CGSize)space
{
    if(space.width < 2 || space.height < 2) return NO;
    BOOL largeImage = NO, counter = NO, topClose = NO;
    static NSRegularExpression *pages;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pages = [NSRegularExpression regularExpressionWithPattern:@"^\\s*\\d{1,4}\\s*[/／]\\s*\\d{1,4}\\s*$" options:0 error:NULL];
    });
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || node.rect.width <= 0 || node.rect.height <= 0) continue;
        CGRect r = [self rect:node.rect inSpace:space];
        if([node.type.lowercaseString containsString:@"image"] && r.size.width >= 0.65 && r.size.width * r.size.height >= 0.20)
            largeImage = YES;
        if(CGRectGetMidY(r) >= 0.75)
            for(NSString *field in @[node.label ?: @"", node.value ?: @""])
                if([pages firstMatchInString:field options:0 range:NSMakeRange(0, field.length)] != nil) counter = YES;
        NSString *text = [self textOfNode:node];
        if(node.clickable && ![self nodeLooksLikeImage:node] && CGRectGetMidY(r) <= 0.28 &&
           r.size.width <= 0.28 && r.size.height <= 0.18 && ![PGOverlayRules textIsBack:text] &&
           ![self text:text hasAny:PGImageAvoidWords()] &&
           ([self text:text hasAny:PGImageCloseWords()] || [self textIsMark:text])) topClose = YES;
    }
    // Once anchored, a temporarily missing page label cannot release a viewer
    // whose large image and exit chrome are still present.
    return largeImage && topClose && (counter || _active);
}

- (BOOL)nodesHaveBusinessControls:(NSArray<PGElementNode *> *)nodes
{
    NSInteger smallImages = 0;
    for(PGElementNode *node in nodes)
    {
        if(!node.visible || (!node.clickable && !node.interactive && !node.scrollable)) continue;
        NSString *text = [self textOfNode:node];
        if([self text:text hasAny:PGImageAvoidWords()] || [self text:text hasAny:PGImageCloseWords()] || [self textIsMark:text]) continue;
        if(![self nodeLooksLikeImage:node] && (![node.type isEqual:@"StaticText"] || (node.interactive && node.clickable))) return YES;
        if([node.type isEqual:@"Image"] && node.rect.width <= 100 && node.rect.height <= 100 &&
           (node.label.length > 0 || node.identifier.length > 0)) smallImages++;
    }
    return smallImages >= 2;
}

- (NSArray<PGElementNode *> *)snapshotNodesForScreen:(PGStepScreen *)screen application:(XCUIApplication *)application
{
    if(_snapshotSkip > 0)
    {
        _snapshotSkip -= 1;
        return @[];
    }
    PGStepSnapshot *snapshot = [screen snapshotInApplication:application];
    if(snapshot.failure != nil)
    {
        NSLog(@"image zoom snapshot failed %@", snapshot.failure);
        _snapshotSkip = 5;
        return @[];
    }
    NSArray<PGElementNode *> *nodes = snapshot.nodes;
    BOOL outside = snapshot.outside;
    NSInteger elapsed = snapshot.elapsedMillis;
    if(elapsed > 1500)
    {
        NSLog(@"image zoom snapshot slow %ld", (long)elapsed);
        _snapshotSkip = 5;
        return @[];
    }
    if(outside)
    {
        return @[];
    }
    return nodes ?: @[];
}

- (BOOL)nodes:(NSArray<PGElementNode *> *)nodes inSpace:(CGSize)space lookLikeZoom:(BOOL)named
{
    if(space.width < 2 || space.height < 2 || nodes.count == 0)
    {
        return NO;
    }
    PGElementNode *largest = nil;
    CGFloat maxArea = 0;
    NSInteger clickable = 0;
    NSInteger labeled = 0;
    for(PGElementNode *node in nodes)
    {
        CGRect rect = [self rect:node.rect inSpace:space];
        CGFloat area = rect.size.width * rect.size.height;
        if(largest == nil || area > maxArea)
        {
            largest = node;
            maxArea = area;
        }
        if(node.clickable)
        {
            clickable += 1;
        }
        if([self textOfNode:node].length > 0)
        {
            labeled += 1;
        }
    }
    if(maxArea < (named ? 0.55 : 0.70) || labeled >= 8)
    {
        return NO;
    }
    NSInteger extras = clickable;
    if(largest.clickable && extras > 0)
    {
        extras -= 1;
    }
    if(extras > 4)
    {
        return NO;
    }
    if(named)
    {
        return YES;
    }
    return [self nodeLooksLikeImage:largest];
}

- (BOOL)nodesNamedImage:(NSArray<PGElementNode *> *)nodes
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for(PGElementNode *node in nodes)
    {
        NSString *text = [self textOfNode:node];
        if(text.length > 0)
        {
            [parts addObject:text];
        }
    }
    return [self text:[parts componentsJoinedByString:@" "] hasAny:PGImageWords()];
}

- (BOOL)nodeLooksLikeImage:(PGElementNode *)node
{
    NSString *type = [node.type lowercaseString] ?: @"";
    return [type containsString:@"image"] || [type containsString:@"photo"] || [type containsString:@"preview"] || [type containsString:@"scroll"] || [type containsString:@"area"] || [type containsString:@"container"];
}

- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes space:(CGSize)space points:(BOOL)points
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
        if(!node.clickable || [self nodeLooksLikeImage:node])
        {
            continue;
        }
        NSString *text = [self textOfNode:node];
        if([self text:text hasAny:PGImageAvoidWords()] || [PGOverlayRules textIsShareEntry:text])
        {
            continue;
        }
        NSInteger score = 0;
        // A footer's Back button may be the previous photo, not an exit.
        CGRect normal = [self rect:node.rect inSpace:space];
        if(CGRectGetMidY(normal) > 0.5 && [PGOverlayRules textIsBack:text]) continue;
        if([self text:text hasAny:PGImageCloseWords()] || [self textIsMark:text])
        {
            score = 100;
        }
        if(score == 0)
        {
            continue;
        }
        if(CGRectGetMidY(normal) <= 0.28) score += 20;
        CGRect rect = [self rect:node.rect inSpace:space];
        if(rect.size.width > 0.28 || rect.size.height > 0.18)
        {
            continue;
        }
        CGFloat area = rect.size.width * rect.size.height;
        if(score > bestScore || (score == bestScore && area < bestArea))
        {
            best = node;
            bestScore = score;
            bestArea = area;
        }
    }
    return best;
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
    if(node.controller.length > 0)
    {
        [parts addObject:node.controller];
    }
    return [parts componentsJoinedByString:@" "];
}

- (BOOL)text:(NSString *)text hasAny:(NSArray<NSString *> *)words
{
    for(NSString *word in words)
    {
        if(text.length == 0 || word.length == 0)
        {
            continue;
        }
        if([text rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound)
        {
            return YES;
        }
    }
    return NO;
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

@end
