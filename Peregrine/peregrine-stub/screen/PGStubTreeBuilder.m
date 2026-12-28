#import "PGStubTreeBuilder.h"
#import "PGStubPerf.h"
#import "PGStubHitTest.h"
#import "PGStubViewExtractor.h"
#import "PGStubLeakTracker.h"

enum {
    PGStubCoverSiblingLimit = 64,
};
// Hard main-thread budget for elementTree traversal to prevent iOS watchdog (0x8badf00d).
static const NSTimeInterval PGStubTreeWalkBudget = 1.8;
static const NSUInteger PGStubTreeMaxNodes = 1500;
static const NSUInteger PGStubTreeMaxNodesCeiling = 3000;
// Each recursion frame holds ~4.5 KB of cover-rect scratch space and the walk runs on the 1 MB main-thread
// stack of the app under test: an unbounded depth would be an uncatchable stack-overflow crash there.
static const NSUInteger PGStubTreeMaxDepth = 64;
static const CGFloat PGStubMaxCoordBound = 1e9;

typedef struct {
    double deadline;
    NSUInteger visitedNodes;
    NSUInteger maxNodes;
    NSUInteger depth;
    BOOL truncated;
    BOOL depthLimited;
} PGStubTreeBudget;

static BOOL PGStubClipValid(CGRect clip)
{
    if(CGRectIsNull(clip) || CGRectIsInfinite(clip)) return NO;
    CGRect std = CGRectStandardize(clip);
    return isfinite(std.origin.x) && isfinite(std.origin.y) &&
           isfinite(std.size.width) && isfinite(std.size.height) &&
           fabs(std.origin.x) <= PGStubMaxCoordBound && fabs(std.origin.y) <= PGStubMaxCoordBound &&
           std.size.width > 0.0 && std.size.height > 0.0 &&
           std.size.width <= PGStubMaxCoordBound && std.size.height <= PGStubMaxCoordBound;
}

static CGRect PGStubSanitizeFrame(CGRect frame)
{
    if(CGRectIsNull(frame) || CGRectIsInfinite(frame) ||
       !isfinite(frame.origin.x) || !isfinite(frame.origin.y) ||
       !isfinite(frame.size.width) || !isfinite(frame.size.height))
    {
        return CGRectZero;
    }
    CGRect std = CGRectStandardize(frame);
    double x1 = MIN(MAX((double)std.origin.x, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double y1 = MIN(MAX((double)std.origin.y, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double x2 = MIN(MAX((double)std.origin.x + (double)std.size.width, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    double y2 = MIN(MAX((double)std.origin.y + (double)std.size.height, -PGStubMaxCoordBound), PGStubMaxCoordBound);
    return CGRectMake((CGFloat)x1, (CGFloat)y1, (CGFloat)MAX(0.0, x2 - x1), (CGFloat)MAX(0.0, y2 - y1));
}

@interface PGStubTreeBuilder ()
@property (nonatomic, copy, nullable) NSSet<NSString *> *frameExcludedClasses;
@end

@implementation PGStubTreeBuilder

#pragma mark - Window & View Facts

+ (NSArray<UIWindow *> *)applicationWindows
{
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for(UIScene *scene in app.connectedScenes)
        {
            if([scene isKindOfClass:[UIWindowScene class]] && scene.activationState != UISceneActivationStateUnattached)
            {
                [windows addObjectsFromArray:((UIWindowScene *)scene).windows];
            }
        }
    } else {
        [windows addObjectsFromArray:app.windows];
    }
    return windows;
}

+ (BOOL)windowCarriesAppContent:(UIWindow *)window
{
    if(window.hidden || window.alpha <= 0.01)
    {
        return NO;
    }
    return ![PGStubViewExtractor isSystemAuxiliaryWindow:window];
}

+ (NSArray<UIWindow *> *)sortedWindowsFromWindows:(NSArray<UIWindow *> *)windows
{
    return [windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *w1, UIWindow *w2) {
        if([w1 windowLevel] == [w2 windowLevel])
        {
            if([w1 isKeyWindow] && ![w2 isKeyWindow]){
                return NSOrderedAscending;
            }
            if([w2 isKeyWindow] && ![w1 isKeyWindow]){
                return NSOrderedDescending;
            }
            return NSOrderedSame;
        }
        return [w1 windowLevel] < [w2 windowLevel] ? NSOrderedDescending : NSOrderedAscending;
    }];
}

+ (NSArray<UIWindow *> *)contentWindowsFromWindows:(NSArray<UIWindow *> *)windows
{
    NSMutableArray<UIWindow *> *result = [NSMutableArray array];
    for(UIWindow *window in [self sortedWindowsFromWindows:windows])
    {
        if([self windowCarriesAppContent:window])
        {
            [result addObject:window];
        }
    }
    return result;
}

+ (CGRect)screenRectOfView:(UIView *)view
{
    return [view convertRect:view.bounds toCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
}

+ (NSDictionary *)rectDictionary:(CGRect)rect
{
    return @{
        @"left": @(round(rect.origin.x)),
        @"top": @(round(rect.origin.y)),
        @"width": @(round(rect.size.width)),
        @"height": @(round(rect.size.height)),
    };
}

+ (BOOL)uiViewScrollable:(UIView *)view
{
    if([view isKindOfClass:[UIScrollView class]])
    {
        return ((UIScrollView *)view).scrollEnabled;
    }
    return NO;
}

+ (BOOL)uiViewClickable:(UIView *)view
{
    if(view.hidden || view.alpha <= 0.01)
    {
        return NO;
    }
    if([view isKindOfClass:[UIControl class]])
    {
        UIControl *control = (UIControl *)view;
        return control.enabled && control.userInteractionEnabled;
    }
    UIAccessibilityTraits traits = view.accessibilityTraits;
    if((traits & UIAccessibilityTraitButton) != 0 || (traits & UIAccessibilityTraitLink) != 0)
    {
        return YES;
    }
    if([view isKindOfClass:[UITableViewCell class]] || [view isKindOfClass:[UICollectionViewCell class]])
    {
        return view.userInteractionEnabled;
    }
    for(UIGestureRecognizer *recognizer in view.gestureRecognizers)
    {
        if([recognizer isKindOfClass:[UITapGestureRecognizer class]] && recognizer.enabled)
        {
            return YES;
        }
    }
    return NO;
}

+ (id)uiViewViewController:(UIView *)view
{
    id responder = [view nextResponder];
    if ([responder isKindOfClass:[UIViewController class]] &&
        ((UIViewController *)responder).isViewLoaded &&
        ((UIViewController *)responder).view.window) {
        return responder;
    }
    return nil;
}

+ (NSString *)nonullNSString:(nullable NSString *)str
{
    return str ? str : @"";
}

#pragma mark - Element Tree Walk

- (BOOL)shouldExposeView:(UIView *)view
{
    if(view == nil) return NO;
    NSSet<NSString *> *excluded = self.frameExcludedClasses ?: [PGStubViewExtractor configuredExcludedClasses];
    if(excluded.count > 0)
    {
        NSString *name = NSStringFromClass([view class]);
        if([excluded containsObject:name]) return NO;
    }
    return YES;
}

- (NSArray *)buildElementTreeFromWindows:(NSArray<UIWindow *> *)allWindows stats:(NSDictionary<NSString *, id> * _Nullable * _Nullable)outStats
{
    double startedAt = PGStubPerfNow();
    NSMutableArray *result = [[NSMutableArray alloc] init];
    CGRect screen = [UIScreen mainScreen].bounds;
    static double sLastVCTrackAt = 0.0;
    if(startedAt - sLastVCTrackAt >= 2.0)
    {
        sLastVCTrackAt = startedAt;
        [PGStubLeakTracker trackAndCollectFromWindows:allWindows];
    }
    NSArray<UIWindow *> *hitTestWindows = [PGStubViewExtractor businessWindowsFromWindows:allWindows];
    NSDictionary<NSString *, id> *keyboardState = [PGStubViewExtractor keyboardStateFromWindows:allWindows screenBounds:screen];
    CGRect contentClip = screen;
    if([keyboardState[@"visible"] boolValue])
    {
        CGFloat kbTop = [keyboardState[@"top_y"] doubleValue];
        if(kbTop > 0 && kbTop < screen.origin.y + screen.size.height)
        {
            contentClip.size.height = MAX(0.0, kbTop - screen.origin.y);
        }
    }
    PGStubHitTest *hits = [[PGStubHitTest alloc] initWithWindows:hitTestWindows limit:128];
    NSUInteger maxNodes = [PGStubViewExtractor configuredMaxNodesWithDefault:PGStubTreeMaxNodes ceiling:PGStubTreeMaxNodesCeiling];
    PGStubTreeBudget budget = {
        .deadline = startedAt + PGStubTreeWalkBudget,
        .visitedNodes = 0,
        .maxNodes = maxNodes,
        .truncated = NO
    };
    self.frameExcludedClasses = [PGStubViewExtractor configuredExcludedClasses];
    @try
    {
        for(UIView *view in [PGStubTreeBuilder contentWindowsFromWindows:allWindows])
        {
            if(budget.truncated)
            {
                break;
            }
            NSDictionary *node = [self elementNodeForView:view clip:contentClip interactionAllowed:YES ancestorDisabled:NO hitTest:hits legacyBlocked:NO budget:&budget];
            if(node != nil)
            {
                [result addObject:node];
            }
        }
    }
    @finally
    {
        self.frameExcludedClasses = nil;
    }
    NSDictionary *hitDiag = nil;
    if(result.count > 0)
    {
        @try
        {
            NSMutableDictionary *root = [result.firstObject mutableCopy];
            hitDiag = [hits diagnostics];
            NSMutableDictionary *diag = [hitDiag mutableCopy] ?: [NSMutableDictionary dictionary];
            diag[@"truncated"] = @(budget.truncated);
            diag[@"visited_nodes"] = @(budget.visitedNodes);
            root[@"source_diagnostics"] = diag;
            if([keyboardState[@"visible"] boolValue])
            {
                root[@"keyboard_state"] = keyboardState;
            }
            result[0] = root;
        }
        @catch(NSException *exception) { /* Optional diagnostics cannot discard the tree. */ }
    }
    double buildMs = MAX(0.0, (PGStubPerfNow() - startedAt) * 1000.0);
    NSUInteger hitKnown = [hitDiag[@"target"] unsignedIntegerValue] + [hitDiag[@"blocked"] unsignedIntegerValue];
    NSUInteger hitRequests = [hitDiag[@"requests"] unsignedIntegerValue];
    if(outStats != NULL)
    {
        *outStats = @{
            @"truncated": @(budget.truncated || budget.depthLimited),
            @"depth_limited": @(budget.depthLimited),
            @"visited_nodes": @(budget.visitedNodes),
            @"max_nodes": @(budget.maxNodes),
            @"build_ms": @(round(buildMs * 10.0) / 10.0),
            @"hit_test_known": @(hitKnown),
            @"hit_test_requests": @(hitRequests)
        };
    }
    return result;
}

- (NSDictionary *)elementNodeForView:(UIView *)view windows:(NSArray<UIWindow *> *)allWindows clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed
{
    PGStubHitTest *hits = [[PGStubHitTest alloc] initWithWindows:allWindows limit:128];
    PGStubTreeBudget budget = {
        .deadline = PGStubPerfNow() + PGStubTreeWalkBudget,
        .visitedNodes = 0,
        .maxNodes = PGStubTreeMaxNodes,
        .truncated = NO
    };
    BOOL inheritedDisabled = NO;
    for(UIView *ancestor = view.superview; ancestor != nil; ancestor = ancestor.superview)
    {
        if([self viewDisablesSubtree:ancestor])
        {
            inheritedDisabled = YES;
            break;
        }
    }
    self.frameExcludedClasses = [PGStubViewExtractor configuredExcludedClasses];
    @try
    {
        return [self elementNodeForView:view clip:clip interactionAllowed:interactionAllowed ancestorDisabled:inheritedDisabled hitTest:hits legacyBlocked:NO budget:&budget];
    }
    @finally
    {
        self.frameExcludedClasses = nil;
    }
}

- (BOOL)viewDisablesSubtree:(UIView *)view
{
    BOOL control = [view isKindOfClass:UIControl.class];
    BOOL semanticControl = (view.accessibilityTraits & (UIAccessibilityTraitButton | UIAccessibilityTraitLink)) != 0;
    return (control && !((UIControl *)view).enabled) ||
           ((control || semanticControl) && (view.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0);
}

- (NSDictionary *)elementNodeForView:(UIView *)view clip:(CGRect)clip interactionAllowed:(BOOL)interactionAllowed
                    ancestorDisabled:(BOOL)ancestorDisabled hitTest:(PGStubHitTest *)hits
                       legacyBlocked:(BOOL)legacyBlocked budget:(PGStubTreeBudget *)budget
{
    if(budget != NULL)
    {
        if(budget->truncated || budget->visitedNodes >= budget->maxNodes ||
           ((budget->visitedNodes & 0x07) == 0 && PGStubPerfNow() >= budget->deadline))
        {
            budget->truncated = YES;
            return nil;
        }
        budget->visitedNodes += 1;
    }
    BOOL exposed = self.shouldExposeViewBlock != nil ? self.shouldExposeViewBlock(view) : [self shouldExposeView:view];
    if(!exposed || view.hidden || view.alpha <= 0.01)
    {
        return nil;
    }
    if(!PGStubClipValid(clip))
    {
        return nil;
    }
    CGRect safeClip = CGRectStandardize(clip);
    CGRect safeFrame = PGStubSanitizeFrame([PGStubTreeBuilder screenRectOfView:view]);
    CGRect shown = CGRectIntersection(safeFrame, safeClip);
    BOOL onScreen = !CGRectIsNull(shown) && shown.size.width >= 1 && shown.size.height >= 1;
    CGRect childClip = safeClip;
    if(view.clipsToBounds)
    {
        if(!onScreen)
        {
            return nil;
        }
        childClip = shown;
    }
    BOOL childInteraction = interactionAllowed && view.userInteractionEnabled;
    BOOL subtreeDisabled = ancestorDisabled || [self viewDisablesSubtree:view];
    NSMutableDictionary *info = [self propertiesForView:view frame:safeFrame shown:onScreen ? shown : CGRectZero ancestorDisabled:ancestorDisabled];
    info[@"geometry"] = @{
        @"frame": @[@(safeFrame.origin.x), @(safeFrame.origin.y), @(safeFrame.size.width), @(safeFrame.size.height)],
        @"clip": @[@(safeClip.origin.x), @(safeClip.origin.y), @(safeClip.size.width), @(safeClip.size.height)]};
    info[@"visible"] = @(onScreen);
    info[@"visibility"] = @{@"version":@1,@"basis":@"uikit_hierarchy",@"state":onScreen?@"unknown":@"not_present"};
    NSDictionary *hit = nil;
    if(onScreen && childInteraction && ([info[@"clickable"] boolValue] || [info[@"interactive"] boolValue] || [info[@"scrollable"] boolValue]))
    {
        if(budget != NULL && PGStubPerfNow() >= budget->deadline)
        {
            budget->truncated = YES;
            return nil;
        }
        hit = [hits evidenceForView:view shownFrame:shown];
    }
    if(hit != nil) info[@"hit_test"] = hit;
    if(!onScreen || !childInteraction || (legacyBlocked && hit == nil))
    {
        info[@"clickable"] = @NO;
        info[@"interactive"] = @NO;
    }
    NSMutableArray *children = [[NSMutableArray alloc] init];
    NSArray<UIView *> *subviews = view.subviews;
    NSUInteger subCount = subviews.count;
    BOOL coveredFlags[PGStubCoverSiblingLimit];
    BOOL hasCoveredFlags = NO;
    if(!legacyBlocked && subCount > 1 && subCount <= PGStubCoverSiblingLimit)
    {
        memset(coveredFlags, 0, sizeof(BOOL) * subCount);
        hasCoveredFlags = YES;
        CGRect coverRects[PGStubCoverSiblingLimit * 2];
        NSUInteger coverCount = 0;
        NSUInteger coverCap = sizeof(coverRects) / sizeof(coverRects[0]);
        NSUInteger coverVisited = 0;
        for(NSInteger idx = (NSInteger)subCount - 1; idx >= 0; idx--)
        {
            if(budget != NULL && (budget->truncated || ((idx & 0x07) == 0 && PGStubPerfNow() >= budget->deadline)))
            {
                budget->truncated = YES;
                break;
            }
            UIView *sub = subviews[(NSUInteger)idx];
            if(coverCount > 0 && !sub.hidden && sub.alpha > 0.01)
            {
                CGRect target = [PGStubTreeBuilder screenRectOfView:sub];
                if(target.size.width >= 1 && target.size.height >= 1)
                {
                    for(NSUInteger c = 0; c < coverCount; c++)
                    {
                        if(CGRectContainsRect(coverRects[c], target))
                        {
                            coveredFlags[idx] = YES;
                            break;
                        }
                    }
                }
            }
            [self collectCoveringRectsFromView:sub depth:2 into:coverRects count:&coverCount capacity:coverCap visited:&coverVisited budget:budget];
            if(coverCount > 0 && CGRectContainsRect(coverRects[coverCount - 1], childClip))
            {
                for(NSInteger rem = idx - 1; rem >= 0; rem--) coveredFlags[rem] = YES;
                break;
            }
        }
    }
    for(NSUInteger index = 0; index < subCount; index++)
    {
        if(budget != NULL && budget->truncated)
        {
            break;
        }
        UIView *subview = subviews[index];
        BOOL covered = hasCoveredFlags ? coveredFlags[index] : NO;
        if(budget != NULL && budget->depth >= PGStubTreeMaxDepth)
        {
            budget->depthLimited = YES;
            continue;
        }
        if(budget != NULL) budget->depth += 1;
        NSDictionary *child = [self elementNodeForView:subview clip:childClip interactionAllowed:childInteraction
            ancestorDisabled:subtreeDisabled hitTest:hits legacyBlocked:legacyBlocked || covered budget:budget];
        if(budget != NULL) budget->depth -= 1;
        if(child != nil)
        {
            [children addObject:child];
        }
    }
    if(budget == NULL || !budget->truncated)
    {
        NSArray<NSDictionary *> *axChildren = [PGStubViewExtractor syntheticAccessibilityChildrenForView:view
            clip:childClip
            interactionAllowed:childInteraction
            deadline:budget != NULL ? budget->deadline : (PGStubPerfNow() + PGStubTreeWalkBudget)
            visitedNodes:budget != NULL ? &budget->visitedNodes : NULL
            maxNodes:budget != NULL ? budget->maxNodes : PGStubTreeMaxNodes
            truncated:budget != NULL ? &budget->truncated : NULL];
        if(axChildren.count > 0)
        {
            [children addObjectsFromArray:axChildren];
        }
        if(budget == NULL || !budget->truncated)
        {
            NSArray<NSDictionary *> *domChildren = [PGStubViewExtractor syntheticWebViewDOMChildrenForView:view
                screenOrigin:safeFrame.origin
                clip:childClip
                interactionAllowed:childInteraction
                visitedNodes:budget != NULL ? &budget->visitedNodes : NULL
                maxNodes:budget != NULL ? budget->maxNodes : PGStubTreeMaxNodes
                truncated:budget != NULL ? &budget->truncated : NULL];
            if(domChildren.count > 0)
            {
                [children addObjectsFromArray:domChildren];
            }
        }
    }
    if(!onScreen && children.count == 0)
    {
        return nil;
    }
    return @{@"elem_info": info, @"children": children};
}

- (void)collectCoveringRectsFromView:(UIView *)cover depth:(NSInteger)depth into:(CGRect *)rects count:(NSUInteger *)count capacity:(NSUInteger)capacity visited:(NSUInteger *)visited budget:(PGStubTreeBudget *)budget
{
    if(*count >= capacity || *visited >= 512 || cover.hidden || cover.alpha <= 0.01 || !cover.userInteractionEnabled)
    {
        return;
    }
    *visited += 1;
    if(budget != NULL && ((*visited & 0x0F) == 0) && PGStubPerfNow() >= budget->deadline)
    {
        budget->truncated = YES;
        return;
    }
    BOOL drawn = [NSStringFromClass([cover class]) containsString:@"Dimming"];
    if(!drawn)
    {
        CGFloat red = 0, green = 0, blue = 0, alpha = 0;
        drawn = [cover.backgroundColor getRed:&red green:&green blue:&blue alpha:&alpha] && alpha > 0.01;
    }
    if(drawn)
    {
        CGRect coverRect = [PGStubTreeBuilder screenRectOfView:cover];
        if(coverRect.size.width >= 1 && coverRect.size.height >= 1)
        {
            rects[*count] = coverRect;
            *count += 1;
            if(*count >= capacity) return;
        }
    }
    if(depth <= 0 || cover.subviews.count > PGStubCoverSiblingLimit)
    {
        return;
    }
    for(UIView *inner in cover.subviews)
    {
        [self collectCoveringRectsFromView:inner depth:depth - 1 into:rects count:count capacity:capacity visited:visited budget:budget];
        if(*count >= capacity || *visited >= 512 || (budget != NULL && budget->truncated)) return;
    }
}

- (NSMutableDictionary *)propertiesForView:(UIView *)view frame:(CGRect)frame shown:(CGRect)shown ancestorDisabled:(BOOL)ancestorDisabled
{
    BOOL clickable = [PGStubTreeBuilder uiViewClickable:view];
    BOOL textEntry = [view isKindOfClass:[UITextField class]] || [view isKindOfClass:[UITextView class]];
    BOOL sensitive = [PGStubViewExtractor isSensitiveTextInput:view];
    NSString *rawType = NSStringFromClass([view class]);
    NSString *canonicalType = [PGStubViewExtractor canonicalTypeForView:view];
    NSString *ident = [PGStubTreeBuilder nonullNSString:[view accessibilityIdentifier]];
    if([rawType isEqualToString:@"_UIButtonBarButton"] && [ident isEqualToString:@"BackButton"])
    {
        ident = @"";
    }
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:@{
        @"rect":        [PGStubTreeBuilder rectDictionary:shown],
        @"type":        canonicalType,
        @"role":        canonicalType,
        @"raw_type":    rawType,
        @"identifier":  ident,
        @"visible":     @(!view.hidden && view.alpha > 0.01),
        @"interactive": @(clickable || textEntry),
        @"value":       [PGStubViewExtractor extractValueForView:view sensitive:sensitive],
        @"label":       [PGStubViewExtractor extractLabelForView:view],
        @"scrollable":  @([PGStubTreeBuilder uiViewScrollable:view]),
        @"clickable":   @(clickable)
    }];
    if(sensitive)
    {
        info[@"sensitive"] = @YES;
    }
#if TARGET_OS_IPHONE
    if([view isKindOfClass:[UIScrollView class]])
    {
        UIScrollView *sv = (UIScrollView *)view;
        if(sv.scrollEnabled)
        {
            CGFloat maxOffsetY = MAX(0.0, sv.contentSize.height - sv.bounds.size.height);
            CGFloat maxOffsetX = MAX(0.0, sv.contentSize.width - sv.bounds.size.width);
            BOOL atBottom = sv.contentSize.height <= sv.bounds.size.height + 2.0 || sv.contentOffset.y >= maxOffsetY - 4.0;
            BOOL atRight = sv.contentSize.width <= sv.bounds.size.width + 2.0 || sv.contentOffset.x >= maxOffsetX - 4.0;
            info[@"scroll_at_bottom"] = @(atBottom);
            info[@"scroll_at_right"] = @(atRight);
            info[@"scroll_decelerating"] = @(sv.decelerating);
        }
    }
#endif
    if([view isKindOfClass:UIControl.class]) info[@"enabled"] = @(((UIControl *)view).enabled);
    if((view.accessibilityTraits & UIAccessibilityTraitNotEnabled) != 0 || ancestorDisabled) info[@"enabled"] = @NO;
    UIViewController *vc = [PGStubTreeBuilder uiViewViewController:view];
    if(vc != nil)
    {
        NSString *controller = NSStringFromClass([vc class]);
        if(controller.length != 0) info[@"controller"] = controller;
        if([self viewIsTallSheet:view frame:frame]) info[@"sheet"] = @YES;
    }
    return info;
}

- (BOOL)viewIsTallSheet:(UIView *)view frame:(CGRect)frame
{
    UIViewController *controller = [PGStubTreeBuilder uiViewViewController:view];
    if(controller == nil || controller.presentingViewController == nil)
    {
        return NO;
    }
    BOOL sheet = controller.modalPresentationStyle == UIModalPresentationPageSheet || controller.modalPresentationStyle == UIModalPresentationFormSheet;
    if(@available(iOS 15.0, *))
    {
        sheet = sheet || [controller.presentationController isKindOfClass:[UISheetPresentationController class]];
    }
    if(!sheet)
    {
        return NO;
    }
    CGFloat height = [UIScreen mainScreen].bounds.size.height;
    return height > 0 && frame.size.height >= height * 0.55;
}

@end
