#import "PGOutsideGate.h"
#import "PGActionFilter.h"
#import "PGOverlayRules.h"
#import "PGLexicon.h"
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGSystemPicker.h"
#import "PGEventLog.h"
#import "PGObservationTrace.h"

@implementation PGOutsideGate
{
    NSUInteger _systemSheetCloseAttempts;
    NSUInteger _shareCloseAttempts;
    NSUInteger _shareSwipeAttempts;
}

- (PGOverlayDecision *)decisionForScreen:(PGStepScreen *)screen
{
    [self.eventLog.observationTrace beginGate:@"outside" screen:screen uptime:[self.eventLog currentUptime]];
    PGOverlayDecision *decision = [self decideForScreen:screen];
    [self.eventLog.observationTrace endGate:decision screen:screen uptime:[self.eventLog currentUptime]];
    return decision;
}

- (void)scaleOperateIfNeeded:(PGOperate *)operate forScreen:(PGStepScreen *)screen
{
    if(operate != nil && !screen.usePoints &&
       screen.pixelSize.width > 0 && screen.pixelSize.height > 0 &&
       screen.screenSize.width > 0 && screen.screenSize.height > 0)
    {
        [operate scaleFromSize:screen.pixelSize toSize:screen.screenSize];
    }
}

- (PGOverlayDecision *)decideForScreen:(PGStepScreen *)screen
{
    // Stub activity is controller metadata. Snapshot/corrected activity can be
    // an arbitrary navigation title; it cannot establish system ownership.
    // An already isolated snapshot retains its canonical marker after trimming.
    NSString *controller = [screen.source isEqualToString:@"stub"] || screen.outside ? screen.activity : nil;
    if([PGSystemPicker canonicalActivityForPickerInNodes:screen.nodes activity:controller] != nil)
    {
        // Stub/corrected observations also pass this boundary. The public
        // snapshot path marks outside earlier and uses PGAppWatch's existing
        // covering-screen dismissal/restart budget. Never select picker content.
        _systemSheetCloseAttempts = 0;
        _shareCloseAttempts = 0;
        _shareSwipeAttempts = 0;
        screen.outside = YES;
        PGOverlayDecision *decision = [PGOverlayDecision new];
        decision.action = PGOverlayActionForeground;
        NSLog(@"system picker return through outside gate");
        return decision;
    }
    if([self screenIsSystemSheet:screen controller:controller])
    {
        _shareCloseAttempts = 0;
        _shareSwipeAttempts = 0;
        screen.outside = YES;
        PGOverlayDecision *decision = [[PGOverlayDecision alloc] init];
        decision.outcomeScene = @"system_sheet";
        PGElementNode *close = _systemSheetCloseAttempts < 2 ? [self closeNodeIn:screen.nodes] : nil;
        if(close != nil)
        {
            _systemSheetCloseAttempts += 1;
            decision.action = PGOverlayActionOperate;
            decision.operate = [PGOperate clickOnNode:close];
            [self scaleOperateIfNeeded:decision.operate forScreen:screen];
            NSLog(@"system sheet dismiss %@", decision.operate.text ?: @"");
            return decision;
        }
        _systemSheetCloseAttempts = 0;
        decision.action = PGOverlayActionForeground;
        NSLog(@"system sheet return through outside gate");
        return decision;
    }
    _systemSheetCloseAttempts = 0;
    if(![self screenIsShare:screen])
    {
        _shareCloseAttempts = 0;
        _shareSwipeAttempts = 0;
        // A covering sheet is timed by PGAppWatch. Acting here would swipe or activate on the first sighting.
        return [[PGOverlayDecision alloc] init];
    }
    [PGActionFilter noteShareSheetSeen];
    PGOverlayDecision *decision = [[PGOverlayDecision alloc] init];
    // Preserve the detector's evidence for exit verification. A sharing sheet
    // inside the app does not establish foreign-process ownership.
    decision.outcomeScene = @"share";
    PGElementNode *close = _shareCloseAttempts < 2 ? [self closeNodeIn:screen.nodes] : nil;
    if(close != nil)
    {
        _shareCloseAttempts += 1;
        decision.action = PGOverlayActionOperate;
        decision.operate = [PGOperate clickOnNode:close];
        [self scaleOperateIfNeeded:decision.operate forScreen:screen];
        NSLog(@"share sheet dismiss %@", decision.operate.text ?: @"");
        return decision;
    }
    if(_shareSwipeAttempts < 3)
    {
        _shareSwipeAttempts += 1;
        decision.action = PGOverlayActionOperate;
        decision.operate = [self dismissOperateForScreen:screen.screenSize];
        NSLog(@"share sheet dismiss swipe");
        return decision;
    }
    _shareCloseAttempts = 0;
    _shareSwipeAttempts = 0;
    decision.action = PGOverlayActionForeground;
    NSLog(@"share sheet return through outside gate after exhausted dismiss");
    return decision;
}

- (BOOL)screenIsSystemSheet:(PGStepScreen *)screen controller:(NSString *)controller
{
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSArray<NSString *> *sheetControllers = [lex platformWordsForKey:@"systemSheetControllers"];
    NSArray<NSString *> *systemBundles = [lex platformWordsForKey:@"systemBundles"];
    if(controller.length > 0)
    {
        for(NSString *marker in sheetControllers)
        {
            if([marker isEqualToString:@"UIActivityViewController"] || [marker isEqualToString:@"SLComposeViewController"]) continue;
            if([controller rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
        }
        for(NSString *bundle in systemBundles)
        {
            if([controller rangeOfString:bundle options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
        }
    }
    BOOL hasSafariAddress = NO;
    BOOL hasSafariOpenIn = NO;
    BOOL hasSafariDone = NO;
    BOOL hasWebView = NO;
    for(PGElementNode *node in [PGElementNode flattenedNodes:screen.nodes])
    {
        NSString *identifier = node.identifier ?: @"";
        NSString *label = node.label ?: @"";
        NSString *type = node.type ?: @"";
        if([type isEqualToString:@"WebView"]) hasWebView = YES;
        if([identifier isEqualToString:@"URL"] || [identifier isEqualToString:@"Address"] ||
           [identifier isEqualToString:@"TabBarItemTitle"] || [identifier isEqualToString:@"ReloadButton"])
        {
            hasSafariAddress = YES;
        }
        if([identifier isEqualToString:@"OpenInSafariButton"] ||
           [label rangeOfString:@"Open in Safari" options:NSCaseInsensitiveSearch].location != NSNotFound)
        {
            hasSafariOpenIn = YES;
        }
        if(([type isEqualToString:@"Button"] || [type isEqualToString:@"ToolbarButton"]) &&
           ([identifier isEqualToString:@"Done"] || [label isEqualToString:@"Done"] || [label isEqualToString:@"完成"]))
        {
            hasSafariDone = YES;
        }
        if(identifier.length == 0) continue;
        for(NSString *marker in sheetControllers)
        {
            if([marker isEqualToString:@"UIActivityViewController"] || [marker isEqualToString:@"SLComposeViewController"]) continue;
            if([identifier rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
        }
        for(NSString *bundle in systemBundles)
        {
            if([identifier rangeOfString:bundle options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
        }
    }
    // Structural SFSafariViewController detection for public snapshots where
    // controller provenance is unavailable.
    if(hasSafariAddress && (hasSafariOpenIn || (hasWebView && hasSafariDone)))
    {
        return YES;
    }
    return NO;
}

- (BOOL)screenIsShare:(PGStepScreen *)screen
{
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSString *activity = screen.activity ?: @"";
    for(NSString *marker in [lex platformWordsForKey:@"shareActivityMarkers"])
    {
        if([activity rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound)
        {
            return YES;
        }
    }
    NSArray<NSString *> *idMarkers = [lex platformWordsForKey:@"shareIdentifierMarkers"];
    for(PGElementNode *node in [PGElementNode flattenedNodes:screen.nodes])
    {
        NSString *identifier = node.identifier ?: @"";
        for(NSString *marker in idMarkers)
        {
            if([identifier rangeOfString:marker options:NSCaseInsensitiveSearch].location != NSNotFound)
            {
                return YES;
            }
        }
    }
    return NO;
}

- (PGElementNode *)closeNodeIn:(NSArray<PGElementNode *> *)nodes
{
    NSArray<NSString *> *words = [PGLexicon.sharedLexicon gateWordsForSection:@"outsideGate" key:@"shareCloseWords"];
    PGElementNode *best = nil;
    NSInteger bestArea = NSIntegerMax;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.clickable || !node.visible || node.rect.width <= 0 || node.rect.height <= 0)
        {
            continue;
        }
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", node.label ?: @"", node.value ?: @"", node.identifier ?: @""];
        if([PGOverlayRules textIsShareEntry:text] || ![PGOverlayRules text:text hasAny:words])
        {
            continue;
        }
        NSInteger area = node.rect.width * node.rect.height;
        if(best == nil || area < bestArea)
        {
            best = node;
            bestArea = area;
        }
    }
    return best;
}

- (PGOperate *)dismissCoveringScreen:(CGSize)screen
{
    return [self dismissOperateForScreen:screen];
}

- (PGOperate *)dismissCoveringScreen:(CGSize)screen snapshot:(PGStepSnapshot *)snapshot
{
    // The public photo picker can be full-screen: dragging it does not dismiss
    // it. Use only its explicit platform Cancel in the navigation corners, not
    // localized content, the onboarding banner's close, or a photo cell.
    BOOL document = [snapshot.pageName isEqualToString:@"Peregrine.SystemDocumentPicker"];
    if(snapshot.outside && snapshot.failure == nil &&
       ([snapshot.pageName isEqualToString:@"Peregrine.SystemPhotosPicker"] || document) &&
       screen.width > 0 && screen.height > 0)
    {
        PGElementNode *cancel = nil;
        NSInteger matches = 0;
        for(PGElementNode *node in [PGElementNode flattenedNodes:snapshot.nodes])
        {
            if(!node.visible || !node.clickable || !node.interactive ||
               ![node.type isEqualToString:@"Button"] ||
               !([node.identifier isEqualToString:@"Cancel"] ||
                 (document && node.identifier.length == 0 && [PGOverlayRules textIsCancel:node.label])))
                continue;
            CGRect rect = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
            if(rect.size.width < 20 || rect.size.width > 96 || rect.size.height < 20 || rect.size.height > 96 ||
               CGRectGetMinX(rect) < 0 || CGRectGetMaxX(rect) > screen.width || CGRectGetMinY(rect) < 0 ||
               CGRectGetMaxY(rect) > screen.height * 0.2 ||
               (CGRectGetMidX(rect) > screen.width * 0.3 && CGRectGetMidX(rect) < screen.width * 0.7))
                continue;
            cancel = node;
            matches += 1;
        }
        if(matches == 1)
        {
            PGOperate *dismiss = [PGOperate clickOnNode:cancel];
            dismiss.rect = (PGElementRect){cancel.rect.left + cancel.rect.width / 2,
                cancel.rect.top + cancel.rect.height / 2, 1, 1};
            dismiss.actionID = @"DISMISS";
            NSLog(@"system picker dismiss explicit Cancel");
            return dismiss;
        }
    }
    return [self dismissCoveringScreen:screen];
}

// Fallback for covering sheets with no confirmed explicit dismissal control.
// Edge back and foreground activation can leave an in-app sheet open.
- (PGOperate *)dismissOperateForScreen:(CGSize)screen
{
    if(screen.width <= 0 || screen.height <= 0)
    {
        return [[PGOperate alloc] init];
    }
    PGOperate *dismiss = [[PGOperate alloc] init];
    dismiss.act = @"SWIPE";
    dismiss.rect = (PGElementRect){(NSInteger)(screen.width / 2), (NSInteger)(screen.height * 0.12), 1, (NSInteger)(screen.height * 0.65)};
    dismiss.actionID = @"DISMISS";
    return dismiss;
}

@end
