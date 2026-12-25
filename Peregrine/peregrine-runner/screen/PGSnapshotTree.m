#import "PGSnapshotTree.h"
#import "PGVisibilityEvidence.h"
#import "PGSystemPicker.h"
#import "PGEnvironment.h"
#import "PGElementExclusion.h"
#import "PGSnapshotStructure.h"
#include <math.h>

static const NSInteger PGSnapshotNodeCap = 200;

// Walk the already-acquired public value tree, not XCUIElement queries. Stop at
// the first limit so a truncated result is an unambiguous DFS prefix. Native
// types/order are retained facts; they never establish z-order or interception.
static PGSnapshotStructure *PGSnapshotRawStructure(id<XCUIElementSnapshot> root, NSString *generation)
{
    NSMutableArray *records=[NSMutableArray new];
    __block NSString *stop=nil;
    __block NSUInteger bytes=2048; // bounded envelope/generation reserve
    __block __weak void (^recurse)(id<XCUIElementSnapshot>,NSString *,id,NSUInteger);
    void (^append)(id<XCUIElementSnapshot>,NSString *,id,NSUInteger)=^(id<XCUIElementSnapshot> snapshot,NSString *path,id parent,NSUInteger depth) {
        if(stop) return;
        if(depth>30) {stop=@"depth_limit";return;}
        if(records.count>=512) {stop=@"node_limit";return;}
        if(snapshot==nil) {stop=@"invalid_structure";return;}
        CGRect frame=snapshot.frame;
        NSArray *children=snapshot.children;
        if(!isfinite(frame.origin.x) || !isfinite(frame.origin.y) || !isfinite(frame.size.width) || !isfinite(frame.size.height) ||
           fabs(frame.origin.x)>1e7 || fabs(frame.origin.y)>1e7 || frame.size.width<0 || frame.size.height<0 ||
           frame.size.width>1e7 || frame.size.height>1e7 || children.count>999999)
        {stop=@"invalid_structure";return;}
        NSDictionary *record=@{@"path":path,@"parent":parent,@"elementType":@(snapshot.elementType),
            @"frame":@[@(frame.origin.x),@(frame.origin.y),@(frame.size.width),@(frame.size.height)],
            @"enabled":@(snapshot.enabled),@"childCount":@(children.count)};
        NSData *encoded=[NSJSONSerialization dataWithJSONObject:record options:0 error:NULL];
        if(!encoded) {stop=@"invalid_structure";return;}
        if(encoded.length+bytes+1>131072) {stop=@"byte_limit";return;}
        bytes+=encoded.length+1;[records addObject:record];
        NSUInteger index=0;
        for(id<XCUIElementSnapshot> child in children)
        {
            recurse(child,[path stringByAppendingFormat:@"/%lu",(unsigned long)index++],path,depth+1);
            if(stop) break;
        }
    };
    recurse=append;
    @try {append(root,@"0",NSNull.null,0);}
    @catch(NSException *exception) {stop=@"invalid_structure";}
    @finally {recurse=nil;}
    if([stop isEqual:@"invalid_structure"] || records.count==0)
        return [PGSnapshotStructure unavailableWithGeneration:generation reason:@"invalid_structure"];
    PGSnapshotStructure *structure=[PGSnapshotStructure structureFromFields:@{@"version":@1,@"basis":@"public_snapshot",
        @"generation":generation,@"status":stop?@"truncated":@"complete",@"reasons":stop?@[stop]:@[],@"nodes":records}];
    return structure ?: [PGSnapshotStructure unavailableWithGeneration:generation reason:@"invalid_structure"];
}

// A Cell/Image/container may have a clickable region without establishing
// semantic control ownership. Use only explicit public control types.
static BOOL PGSnapshotIsOwnershipControl(XCUIElementType type)
{
    return type == XCUIElementTypeButton || type == XCUIElementTypeSwitch || type == XCUIElementTypeLink ||
        type == XCUIElementTypeToolbarButton || type == XCUIElementTypeMenuItem;
}

@implementation PGSnapshotTree

+ (PGSnapshotSourceMode)sourceModeInEnvironment:(NSDictionary *)environment
{
    NSString *text = [PGEnvironment stringForKey:@"PEREGRINE_UI_SOURCE" inEnvironment:environment];
    if(text.length == 0)
    {
        return PGSnapshotSourceModeCombined;
    }
    if([text caseInsensitiveCompare:@"screenshot"] == NSOrderedSame)
    {
        return PGSnapshotSourceModeScreenshot;
    }
    if([text caseInsensitiveCompare:@"snapshot"] == NSOrderedSame)
    {
        return PGSnapshotSourceModeSnapshot;
    }
    if([text caseInsensitiveCompare:@"combined"] != NSOrderedSame)
    {
        NSLog(@"PEREGRINE_UI_SOURCE %@ not recognized, using combined", text);
    }
    return PGSnapshotSourceModeCombined;
}

+ (PGElementNode *)controlCoveringRect:(PGElementRect)rect inNodes:(NSArray<PGElementNode *> *)nodes
{
    if(rect.width <= 0 || rect.height <= 0)
    {
        return nil;
    }
    if([self rect:rect intersectsDisabledNodeIn:nodes]) return nil;
    CGPoint center = CGPointMake(rect.left + rect.width / 2.0, rect.top + rect.height / 2.0);
    PGElementNode *best = nil;
    long long bestArea = 0;
    for(PGElementNode *node in nodes)
    {
        if(!node.clickable || node.rect.height < 20 || node.rect.width < 8 || ![self typeIsTappableControl:node.type])
        {
            continue;
        }
        if(center.x < node.rect.left || center.y < node.rect.top || center.x >= node.rect.left + node.rect.width || center.y >= node.rect.top + node.rect.height)
        {
            continue;
        }
        long long area = (long long)node.rect.width * (long long)node.rect.height;
        if(best == nil || area < bestArea)
        {
            best = node;
            bestArea = area;
        }
    }
    return best.enabled != nil && !best.enabled.boolValue ? nil : best;
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp navigationOnly:NULL];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp navigationOnly:navigationOnly bodyAvailable:NULL];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
                                     bodyAvailable:(BOOL *)bodyAvailable
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp
        navigationOnly:navigationOnly bodyAvailable:bodyAvailable exclusion:nil];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
                                     bodyAvailable:(BOOL *)bodyAvailable
                                         exclusion:(PGElementExclusion *)exclusion
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp
        navigationOnly:navigationOnly bodyAvailable:bodyAvailable exclusion:exclusion bodyTextPaths:NULL];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
                                     bodyAvailable:(BOOL *)bodyAvailable
                                         exclusion:(PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> **)bodyTextPaths
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp navigationOnly:navigationOnly
        bodyAvailable:bodyAvailable exclusion:exclusion bodyTextPaths:bodyTextPaths structure:NULL];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
                                     bodyAvailable:(BOOL *)bodyAvailable
                                         exclusion:(PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> **)bodyTextPaths
                                         structure:(PGSnapshotStructure * __strong *)structure
{
    return [self nodesFromApplication:application pageName:pageName outsideApp:outsideApp navigationOnly:navigationOnly
        bodyAvailable:bodyAvailable exclusion:exclusion bodyTextPaths:bodyTextPaths structure:structure
        keyboardVisible:NULL keyboardTopY:NULL keyboardHasSubmit:NULL];
}

+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
                                          pageName:(NSString **)pageName
                                        outsideApp:(BOOL *)outsideApp
                                    navigationOnly:(BOOL *)navigationOnly
                                     bodyAvailable:(BOOL *)bodyAvailable
                                         exclusion:(PGElementExclusion *)exclusion
                                     bodyTextPaths:(NSArray<NSString *> **)bodyTextPaths
                                         structure:(PGSnapshotStructure * __strong *)structure
                                   keyboardVisible:(BOOL *)keyboardVisible
                                      keyboardTopY:(CGFloat *)keyboardTopY
                                 keyboardHasSubmit:(BOOL *)keyboardHasSubmit
{
    NSString *generation=NSUUID.UUID.UUIDString;
    // Also survives nil/throwing transport: the caller's @catch can retain an
    // explicit unavailable value without laundering an empty read as complete.
    if(structure) *structure=[PGSnapshotStructure unavailableWithGeneration:generation reason:@"transport_error"];
    if(bodyTextPaths) *bodyTextPaths = nil;
    if(navigationOnly) *navigationOnly = NO;
    if(bodyAvailable) *bodyAvailable = NO;
    if(keyboardVisible) *keyboardVisible = NO;
    if(keyboardTopY) *keyboardTopY = 0;
    if(keyboardHasSubmit) *keyboardHasSubmit = NO;
    if(pageName != nil)
    {
        *pageName = nil;
    }
    if(outsideApp != nil)
    {
        *outsideApp = NO;
    }
    if(application == nil)
    {
        return @[];
    }
    NSError *error = nil;
    id<XCUIElementSnapshot> snapshot = [application snapshotWithError:&error];
    // A nil snapshot is an unread hierarchy. An empty array would look like a screen with no sheet.
    if(snapshot == nil)
    {
        NSString *reason = error.localizedDescription.length > 0 ? error.localizedDescription : @"snapshot nil";
        [NSException raise:NSGenericException format:@"%@", reason];
    }
    if(structure && error==nil) *structure=PGSnapshotRawStructure(snapshot,generation);
    CGRect screen = snapshot.frame;
    if(screen.size.width < 2 || screen.size.height < 2)
    {
        screen = CGRectMake(0, 0, 2000, 2000);
    }
    NSMutableArray<PGElementNode *> *nodes = [NSMutableArray array];
    NSString *page = nil;
    NSString *selectedTab = nil;
    NSString *topHeader = nil;
    BOOL outside = NO;
    NSUInteger navigationBars = 0;
    NSMutableArray<PGElementNode *> *navigationEvidence = [NSMutableArray array], *bodyEvidence = [NSMutableArray array];
    NSMutableArray<PGElementNode *> *rawCovers = [NSMutableArray array], *excludedNodes = [NSMutableArray array];
    NSMutableSet<PGElementNode *> *bodyTextNodes = [NSMutableSet set];
    NSMutableArray<NSValue *> *keyboardFrames = [NSMutableArray array];
    NSMutableArray<PGElementNode *> *keyboardSubmitNodes = [NSMutableArray array];
    [self appendSnapshot:snapshot toNodes:nodes screen:screen pageName:&page selectedTab:&selectedTab topHeader:&topHeader outsideApp:&outside depth:0
        inNavigation:NO inTabBar:NO navigationBars:&navigationBars navigationEvidence:navigationEvidence bodyEvidence:bodyEvidence
        exclusion:exclusion excludedAncestor:NO disabledControlAncestor:NO rawCovers:rawCovers excludedNodes:excludedNodes
        inChrome:NO disabledTextAncestor:NO bodyTextNodes:bodyTextNodes
        keyboardFrames:keyboardFrames keyboardSubmitNodes:keyboardSubmitNodes
        generation:generation rawPath:@"0" ownerPath:nil];
    if(keyboardFrames.count > 0)
    {
        CGFloat minTopY = CGFLOAT_MAX;
        for(NSValue *box in keyboardFrames)
        {
            CGRect kframe = CGRectZero;
            [box getValue:&kframe];
            if(CGRectGetMinY(kframe) < minTopY) minTopY = CGRectGetMinY(kframe);
        }
        if(keyboardVisible) *keyboardVisible = YES;
        if(keyboardTopY && minTopY < CGFLOAT_MAX) *keyboardTopY = minTopY;
        if(keyboardHasSubmit) *keyboardHasSubmit = keyboardSubmitNodes.count > 0;
        NSMutableArray<PGElementNode *> *occluded = [NSMutableArray array];
        for(PGElementNode *node in nodes)
        {
            if(!(node.clickable || node.interactive)) continue;
            CGPoint center = CGPointMake(node.rect.left + node.rect.width * 0.5, node.rect.top + node.rect.height * 0.5);
            for(NSValue *box in keyboardFrames)
            {
                CGRect kframe = CGRectZero;
                [box getValue:&kframe];
                if(CGRectContainsPoint(kframe, center)) { [occluded addObject:node]; break; }
            }
        }
        if(occluded.count > 0)
        {
            [nodes removeObjectsInArray:occluded];
            [bodyEvidence removeObjectsInArray:occluded];
        }
        for(PGElementNode *submit in keyboardSubmitNodes)
        {
            [nodes addObject:submit];
            [bodyEvidence addObject:submit];
        }
    }
    // Public snapshots expose a navigation title, not a UIViewController class.
    // Only platform node evidence can establish picker ownership on this path.
    NSString *picker = [PGSystemPicker canonicalActivityForPickerInNodes:[nodes arrayByAddingObjectsFromArray:navigationEvidence] activity:nil];
    if(picker != nil)
    {
        outside = YES;
        page = picker;
        NSLog(@"system picker isolated by platform evidence %@", picker);
    }
    // Exclusions cannot erase platform ownership, but excluded/covered controls
    // cannot prove readiness. Use the complete point tree before the node cap.
    // Matching non-target containers must survive type pruning as cover evidence.
    // Their descendants stay excluded even when drawn outside the parent's frame.
    [nodes removeObjectsInArray:excludedNodes];
    [navigationEvidence removeObjectsInArray:excludedNodes];
    [bodyEvidence removeObjectsInArray:excludedNodes];
    NSArray<PGElementNode *> *covers = rawCovers;
    NSArray<PGElementNode *> *navigation = exclusion ? [exclusion nodes:navigationEvidence clearOfCovers:covers] : navigationEvidence;
    NSArray<PGElementNode *> *body = exclusion ? [exclusion nodes:bodyEvidence clearOfCovers:covers] : bodyEvidence;
    if(navigationOnly) *navigationOnly = navigationBars > 0 && navigation.count > 0 && body.count == 0;
    if(bodyAvailable) *bodyAvailable = body.count > 0;
    if(exclusion) nodes = [[exclusion nodes:nodes clearOfCovers:covers] mutableCopy];
    if(nodes.count > PGSnapshotNodeCap)
    {
        NSMutableArray<PGElementNode *> *preferred = [NSMutableArray array];
        for(PGElementNode *node in nodes)
        {
            if(node.clickable || node.interactive || node.scrollable)
            {
                [preferred addObject:node];
            }
        }
        if(preferred.count > PGSnapshotNodeCap)
        {
            // Preserve tail foreground overlays (sheets) and top/bottom chrome
            // (tab bars, bottom toolbars, header close buttons) that appear
            // after long feed lists, without disturbing plain list ordering.
            NSMutableArray<PGElementNode *> *priorityTail = [NSMutableArray array];
            for(NSUInteger i = PGSnapshotNodeCap; i < preferred.count && priorityTail.count < 40; i++)
            {
                PGElementNode *tail = preferred[i];
                BOOL isChrome = (screen.size.height > 0 && screen.size.height < 1500) &&
                    (tail.rect.top >= (NSInteger)(screen.size.height * 0.80) ||
                     tail.rect.top + tail.rect.height <= (NSInteger)(screen.size.height * 0.15));
                if(tail.sheet || isChrome)
                {
                    [priorityTail addObject:tail];
                }
            }
            if(priorityTail.count > 0)
            {
                NSUInteger headCount = PGSnapshotNodeCap - priorityTail.count;
                NSMutableArray<PGElementNode *> *sampled = [[preferred subarrayWithRange:NSMakeRange(0, headCount)] mutableCopy];
                [sampled addObjectsFromArray:priorityTail];
                nodes = sampled;
            }
            else
            {
                nodes = [[preferred subarrayWithRange:NSMakeRange(0, PGSnapshotNodeCap)] mutableCopy];
            }
        }
        else
        {
            nodes = preferred;
        }
    }
    if(page.length > 0)
    {
        for(PGElementNode *node in nodes)
        {
            node.controller = page;
        }
    }
    NSString *resolvedPage = page;
    // Apps without native UINavigationBar (SwiftUI custom headers, Flutter, RN)
    // otherwise collapse every page to bundleID. Synthesize a stable secondary
    // page signature from selected Tab + top header title without altering
    // node.controller or impersonating platform pickers.
    if(resolvedPage.length == 0 && !outside)
    {
        if(selectedTab.length > 0 && topHeader.length > 0 && ![selectedTab isEqualToString:topHeader])
            resolvedPage = [NSString stringWithFormat:@"Page:%@/%@", selectedTab, topHeader];
        else if(selectedTab.length > 0)
            resolvedPage = [NSString stringWithFormat:@"Page:%@", selectedTab];
        else if(topHeader.length > 0)
            resolvedPage = [NSString stringWithFormat:@"Page:%@", topHeader];
    }
    [PGElementNode assignPaths:nodes parentPath:@""];
    if(bodyTextPaths)
    {
        NSMutableOrderedSet<NSString *> *paths = [NSMutableOrderedSet orderedSet];
        NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
        for(PGElementNode *node in nodes)
            if(node.path.length > 0) counts[node.path] = @([counts[node.path] unsignedIntegerValue] + 1);
        for(PGElementNode *node in nodes)
            if([bodyTextNodes containsObject:node] && node.path.length > 0 && [counts[node.path] unsignedIntegerValue] == 1)
                [paths addObject:node.path];
        *bodyTextPaths = paths.array;
    }
    if(pageName != nil)
    {
        *pageName = resolvedPage;
    }
    if(outsideApp != nil)
    {
        *outsideApp = outside;
    }
    return nodes;
}

+ (NSArray<PGElementNode *> *)nodesByAddingHoles:(NSArray<PGElementNode *> *)holes
                                 toSnapshotNodes:(NSArray<PGElementNode *> *)snapshotNodes
                                       pixelSize:(CGSize)pixelSize
                                      screenSize:(CGSize)screenSize
{
    if(holes.count == 0 || pixelSize.width < 2 || pixelSize.height < 2 || screenSize.width < 2 || screenSize.height < 2)
    {
        return snapshotNodes ?: @[];
    }
    NSMutableArray<PGElementNode *> *merged = [NSMutableArray arrayWithArray:snapshotNodes ?: @[]];
    NSArray<PGElementNode *> *flatSnapshot = [PGElementNode flattenedNodes:snapshotNodes];
    NSInteger added = 0;
    for(PGElementNode *hole in holes)
    {
        if(added >= 16 || hole == nil || !hole.clickable)
        {
            continue;
        }
        PGElementNode *scaled = [self node:hole scaledFrom:pixelSize to:screenSize];
        if(scaled.rect.width < 8 || scaled.rect.height < 8)
        {
            continue;
        }
        if([self rect:scaled.rect intersectsDisabledNodeInFlatNodes:flatSnapshot] || [self rect:scaled.rect overlapsNodes:snapshotNodes])
        {
            continue;
        }
        [merged addObject:scaled];
        added += 1;
    }
    [PGElementNode assignPaths:merged parentPath:@""];
    return merged;
}

+ (BOOL)isKeyboardSubmitButton:(id<XCUIElementSnapshot>)snapshot
{
    if(snapshot == nil || snapshot.elementType != XCUIElementTypeButton || !snapshot.enabled) return NO;
    static NSSet<NSString *> *submitKeys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        submitKeys = [NSSet setWithArray:@[
            @"search", @"return", @"done", @"go", @"send", @"join", @"route", @"continue", @"next",
            @"搜索", @"完成", @"前往", @"发送", @"加入", @"继续", @"下一步"
        ]];
    });
    NSString *ident = [(snapshot.identifier ?: @"") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    NSString *label = [(snapshot.label ?: @"") stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    return [submitKeys containsObject:ident] || [submitKeys containsObject:label];
}

+ (void)appendKeyboardSubmitButtons:(id<XCUIElementSnapshot>)snapshot
                            toNodes:(NSMutableArray<PGElementNode *> *)submitNodes
                             screen:(CGRect)screen
                              depth:(NSInteger)depth
                         generation:(NSString *)generation
                            rawPath:(NSString *)rawPath
{
    if(snapshot == nil || depth > 8) return;
    if([self isKeyboardSubmitButton:snapshot])
    {
        PGElementNode *node = [self nodeFromSnapshot:snapshot screen:screen];
        if(node != nil)
        {
            node.enabled = @YES;
            node.ownership = [PGNodeOwnership ownershipWithGeneration:generation path:rawPath ownerPath:nil];
            [submitNodes addObject:node];
        }
        return;
    }
    NSUInteger childIndex = 0;
    for(id<XCUIElementSnapshot> child in snapshot.children)
    {
        NSString *childPath = [rawPath stringByAppendingFormat:@"/%lu", (unsigned long)childIndex++];
        [self appendKeyboardSubmitButtons:child toNodes:submitNodes screen:screen depth:depth + 1 generation:generation rawPath:childPath];
    }
}

+ (BOOL)isStableHeaderTitle:(NSString *)text
{
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length < 2 || trimmed.length > 40) return NO;
    // Skip clocks, percentages, and pure numeric badges (e.g. "12:30", "98%", "42").
    NSCharacterSet *digitsAndPunct = [NSCharacterSet characterSetWithCharactersInString:@"0123456789:.,%+-/ "];
    if([trimmed stringByTrimmingCharactersInSet:digitsAndPunct].length == 0) return NO;
    // Skip volatile reward/coin/countdown ticker badges (e.g. "得505金币", "领120金币", "15s后", "30秒后", "+50 coins").
    NSRange digitRange = [trimmed rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet];
    if(digitRange.location != NSNotFound)
    {
        NSString *lower = trimmed.lowercaseString;
        NSArray<NSString *> *volatileTokens = @[@"金币", @"积分", @"红包", @"现金", @"秒后", @"秒可领", @"后可领", @"coins", @"coin", @"pts", @"sec", @"s后"];
        for(NSString *tok in volatileTokens)
        {
            if([lower containsString:tok]) return NO;
        }
        // Short countdown like "15s" or "05秒"
        if(trimmed.length <= 6 && ([lower hasSuffix:@"s"] || [lower hasSuffix:@"秒"]))
        {
            NSString *prefix = [trimmed substringToIndex:trimmed.length - 1];
            if([prefix stringByTrimmingCharactersInSet:digitsAndPunct].length == 0) return NO;
        }
    }
    return YES;
}

+ (void)appendSnapshot:(id<XCUIElementSnapshot>)snapshot
               toNodes:(NSMutableArray<PGElementNode *> *)nodes
                screen:(CGRect)screen
              pageName:(NSString **)pageName
           selectedTab:(NSString **)selectedTab
             topHeader:(NSString **)topHeader
            outsideApp:(BOOL *)outsideApp
                 depth:(NSInteger)depth
          inNavigation:(BOOL)inNavigation
              inTabBar:(BOOL)inTabBar
        navigationBars:(NSUInteger *)navigationBars
    navigationEvidence:(NSMutableArray<PGElementNode *> *)navigationEvidence
          bodyEvidence:(NSMutableArray<PGElementNode *> *)bodyEvidence
             exclusion:(PGElementExclusion *)exclusion
      excludedAncestor:(BOOL)excludedAncestor
 disabledControlAncestor:(BOOL)disabledControlAncestor
             rawCovers:(NSMutableArray<PGElementNode *> *)rawCovers
         excludedNodes:(NSMutableArray<PGElementNode *> *)excludedNodes
              inChrome:(BOOL)inChrome
  disabledTextAncestor:(BOOL)disabledTextAncestor
         bodyTextNodes:(NSMutableSet<PGElementNode *> *)bodyTextNodes
        keyboardFrames:(NSMutableArray<NSValue *> *)keyboardFrames
   keyboardSubmitNodes:(NSMutableArray<PGElementNode *> *)keyboardSubmitNodes
            generation:(NSString *)generation
               rawPath:(NSString *)rawPath
             ownerPath:(NSString *)ownerPath
{
    if(snapshot == nil || depth > 30)
    {
        return;
    }
    NSString *identifier = snapshot.identifier ?: @"";
    NSString *label = snapshot.label ?: @"";
    XCUIElementType type = snapshot.elementType;
    PGNodeOwnership *ownership = [PGNodeOwnership ownershipWithGeneration:generation path:rawPath ownerPath:ownerPath];
    // Qualification ancestry is independent of inNavigation/bodyAvailable.
    // Even pruned containers and enabled grandchildren retain these vetoes.
    inChrome = inChrome || type == XCUIElementTypeNavigationBar || type == XCUIElementTypeTabBar ||
        type == XCUIElementTypeToolbar || type == XCUIElementTypeStatusBar || type == XCUIElementTypeKeyboard ||
        [self typeIsTextEntry:type];
    // Keep actual ancestry, rather than guessing from the flattened nodes'
    // positions or localized titles. Offscreen navigation bars cannot prove a shell.
    if(type == XCUIElementTypeNavigationBar)
    {
        inNavigation = YES;
        if([self shouldKeepFrame:snapshot.frame screen:screen])
        {
            *navigationBars += 1;
            // Preserve typed platform ownership before the bar is omitted from
            // the action tree. A label/title must never stand in for its ID.
            PGElementNode *structure = [PGElementNode new];
            structure.type = @"NavigationBar"; structure.identifier = identifier;
            structure.ownership = ownership;
            structure.visible = YES; structure.children = @[];
            structure.visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"public_snapshot",@"state":@"unknown"}];
            if([PGSystemPicker canonicalActivityForPickerInNodes:@[structure] activity:nil] != nil)
                [navigationEvidence addObject:structure];
        }
    }
    // A sheet this tall is covering the target. Its title is not what decides that.
    if(!*outsideApp && type == XCUIElementTypeSheet && screen.size.height > 0 && snapshot.frame.size.height >= screen.size.height * 0.55)
    {
        *outsideApp = YES;
        NSLog(@"foreground covered by sheet");
    }
    if(type == XCUIElementTypeNavigationBar && (*pageName).length == 0)
    {
        *pageName = identifier.length > 0 ? identifier : (label.length > 0 ? label : nil);
    }
    BOOL childInTabBar = inTabBar || type == XCUIElementTypeTabBar;
    if(inTabBar && selectedTab != NULL && (*selectedTab).length == 0 &&
       (type == XCUIElementTypeButton || type == XCUIElementTypeTab) && snapshot.enabled)
    {
        BOOL isSelected = NO;
        @try
        {
            if([(id)snapshot respondsToSelector:@selector(isSelected)])
                isSelected = [[(id)snapshot valueForKey:@"selected"] boolValue];
        }
        @catch(NSException *ignored) {}
        if(isSelected)
        {
            NSString *tabTitle = label.length > 0 ? label : identifier;
            if([self isStableHeaderTitle:tabTitle]) *selectedTab = tabTitle;
        }
    }
    if(topHeader != NULL && (*topHeader).length == 0 && !inTabBar &&
       type == XCUIElementTypeStaticText && snapshot.enabled && !disabledTextAncestor && !excludedAncestor)
    {
        CGRect f = snapshot.frame;
        if(screen.size.height > 0 && screen.size.height < 1500 &&
           f.origin.y >= 20 && CGRectGetMaxY(f) <= screen.size.height * 0.16 &&
           f.size.width >= 24 && f.size.height >= 14 && [self isStableHeaderTitle:label])
        {
            *topHeader = [label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        }
    }
    if(type == XCUIElementTypeKeyboard)
    {
        CGRect kframe = snapshot.frame;
        if(kframe.size.width > 0 && kframe.size.height > 0)
            [keyboardFrames addObject:[NSValue valueWithBytes:&kframe objCType:@encode(CGRect)]];
        [self appendKeyboardSubmitButtons:snapshot toNodes:keyboardSubmitNodes screen:screen depth:0 generation:generation rawPath:rawPath];
        return;
    }
    if(type == XCUIElementTypeStatusBar)
    {
        return;
    }
    if(exclusion.names.count > 0)
    {
        PGElementNode *candidate = [PGElementNode new];
        candidate.identifier = identifier; candidate.label = label;
        candidate.ownership = ownership;
        if([exclusion matchesNode:candidate])
        {
            excludedAncestor = YES;
            CGRect frame = snapshot.frame;
            if(frame.size.width > 0 && frame.size.height > 0)
            {
                candidate.rect = (PGElementRect){(NSInteger)frame.origin.x, (NSInteger)frame.origin.y,
                    (NSInteger)frame.size.width, (NSInteger)frame.size.height};
                candidate.children = @[];
                [rawCovers addObject:candidate];
            }
        }
    }
    PGElementNode *node = [self nodeFromSnapshot:snapshot screen:screen];
    if(node != nil)
    {
        node.enabled = snapshot.enabled && !disabledControlAncestor ? @YES : @NO;
        node.ownership = ownership;
    }
    BOOL blocksChildren = disabledControlAncestor || (!snapshot.enabled && [self typeBlocksDisabledDescendants:type]);
    // Large scroll containers are deliberately omitted from the flat action
    // list. They still provide body structure (e.g. a full-screen article).
    // Preserve that evidence before output pruning without making them targets.
    BOOL scrollContainer = type == XCUIElementTypeScrollView || type == XCUIElementTypeTable || type == XCUIElementTypeCollectionView || type == XCUIElementTypeWebView;
    if(node == nil && !inNavigation && scrollContainer && snapshot.frame.size.width >= 8 && snapshot.frame.size.height >= 8 &&
       CGRectContainsPoint(screen, CGPointMake(CGRectGetMidX(snapshot.frame), CGRectGetMidY(snapshot.frame))))
    {
        PGElementNode *structure = [PGElementNode new];
        structure.type = [self typeName:type]; structure.identifier = identifier; structure.label = label;
        structure.ownership = ownership;
        CGRect frame = snapshot.frame;
        structure.rect = (PGElementRect){(NSInteger)frame.origin.x, (NSInteger)frame.origin.y, (NSInteger)frame.size.width, (NSInteger)frame.size.height};
        structure.enabled = snapshot.enabled && !disabledControlAncestor ? @YES : @NO;
        structure.scrollable = YES; structure.visible = YES; structure.children = @[];
        structure.visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"public_snapshot",@"state":@"unknown"}];
        [bodyEvidence addObject:structure];
        if(excludedAncestor) [excludedNodes addObject:structure];
    }
    if(node != nil)
    {
        [nodes addObject:node];
        if(type == XCUIElementTypeStaticText && !node.clickable && !node.interactive &&
           !inChrome && !disabledTextAncestor && snapshot.enabled && !excludedAncestor)
            [bodyTextNodes addObject:node];
        if(excludedAncestor) [excludedNodes addObject:node];
        if(node.clickable || node.interactive || node.scrollable)
        {
            if(inNavigation) [navigationEvidence addObject:node];
            else
            {
                // A transition can render a banner close just below the native
                // bar before its body arrives. Header-only buttons are chrome,
                // not evidence that the body is ready. Inputs, images and
                // scrollable content keep their normal evidence semantics.
                BOOL headerButton = [self typeIsTappableControl:node.type] &&
                    CGRectGetMaxY(snapshot.frame) <= CGRectGetMinY(screen) + screen.size.height * 0.20;
                if(!headerButton) [bodyEvidence addObject:node];
            }
        }
    }
    // Raw indices are assigned before useful/frame/exclusion/cap pruning. A
    // pruned control or wrapper still determines its descendants' provenance.
    NSString *childOwner = PGSnapshotIsOwnershipControl(type) ? rawPath : ownerPath;
    NSUInteger childIndex = 0;
    for(id<XCUIElementSnapshot> child in snapshot.children)
    {
        NSString *childPath = [rawPath stringByAppendingFormat:@"/%lu", (unsigned long)childIndex++];
        [self appendSnapshot:child toNodes:nodes screen:screen pageName:pageName selectedTab:selectedTab topHeader:topHeader outsideApp:outsideApp depth:depth + 1
            inNavigation:inNavigation inTabBar:childInTabBar navigationBars:navigationBars navigationEvidence:navigationEvidence bodyEvidence:bodyEvidence
            exclusion:exclusion excludedAncestor:excludedAncestor disabledControlAncestor:blocksChildren rawCovers:rawCovers excludedNodes:excludedNodes
            inChrome:inChrome disabledTextAncestor:(disabledTextAncestor || !snapshot.enabled) bodyTextNodes:bodyTextNodes
            keyboardFrames:keyboardFrames keyboardSubmitNodes:keyboardSubmitNodes
            generation:generation rawPath:childPath ownerPath:childOwner];
    }
}

+ (BOOL)snapshotIsNamedLeafOther:(id<XCUIElementSnapshot>)snapshot screen:(CGRect)screen
{
    if(snapshot == nil || snapshot.elementType != XCUIElementTypeOther || !snapshot.enabled) return NO;
    if(snapshot.children.count > 0) return NO;
    NSString *ident = snapshot.identifier ?: @"";
    NSString *label = snapshot.label ?: @"";
    if(ident.length == 0 && label.length == 0) return NO;
    CGRect frame = snapshot.frame;
    if(frame.size.width < 20 || frame.size.height < 20) return NO;
    if(screen.size.width > 0 && screen.size.width < 1500 &&
       (frame.size.width > screen.size.width * 0.85 || frame.size.height > screen.size.height * 0.35)) return NO;
    return YES;
}

+ (PGElementNode *)nodeFromSnapshot:(id<XCUIElementSnapshot>)snapshot screen:(CGRect)screen
{
    XCUIElementType type = snapshot.elementType;
    BOOL leafOther = [self snapshotIsNamedLeafOther:snapshot screen:screen];
    if(![self typeIsUseful:type] && !leafOther)
    {
        return nil;
    }
    CGRect frame = snapshot.frame;
    if(![self shouldKeepFrame:frame screen:screen])
    {
        return nil;
    }
    PGElementNode *node = [[PGElementNode alloc] init];
    node.type = leafOther ? @"Other" : [self typeName:type];
    node.identifier = snapshot.identifier ?: @"";
    node.label = snapshot.label ?: @"";
    node.value = [self stringFromValue:snapshot.value];
    node.rect = (PGElementRect){(NSInteger)frame.origin.x, (NSInteger)frame.origin.y, (NSInteger)frame.size.width, (NSInteger)frame.size.height};
    node.visible = YES;
    node.visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"public_snapshot",@"state":@"unknown"}];
    node.scrollable = type == XCUIElementTypeTable || type == XCUIElementTypeCollectionView || type == XCUIElementTypeScrollView || type == XCUIElementTypeWebView;
    node.clickable = [self typeIsClickable:type] || leafOther;
    node.interactive = node.clickable || [self typeIsTextEntry:type] || type == XCUIElementTypeSlider || type == XCUIElementTypePickerWheel || type == XCUIElementTypeDatePicker;
    node.children = @[];
    node.controller = @"";
    node.path = @"";
    return node;
}

// Decide by the original enum, before useful-node/type-name pruning. Compound
// controls may expose enabled children while the container itself is disabled.
+ (BOOL)typeBlocksDisabledDescendants:(XCUIElementType)type
{
    switch(type)
    {
        case XCUIElementTypeButton: case XCUIElementTypeSwitch: case XCUIElementTypeLink:
        case XCUIElementTypeToolbarButton: case XCUIElementTypeMenuItem:
        case XCUIElementTypeTextField: case XCUIElementTypeSecureTextField:
        case XCUIElementTypeTextView: case XCUIElementTypeSearchField: case XCUIElementTypeSlider:
        case XCUIElementTypeSegmentedControl: case XCUIElementTypeStepper:
        case XCUIElementTypePageIndicator: case XCUIElementTypeColorWell:
        case XCUIElementTypeCheckBox: case XCUIElementTypeRadioButton:
        case XCUIElementTypePopUpButton: case XCUIElementTypeTab:
        case XCUIElementTypePickerWheel: case XCUIElementTypeDatePicker:
            return YES;
        default: return NO;
    }
}

+ (BOOL)typeIsUseful:(XCUIElementType)type
{
    return [self typeIsClickable:type] || [self typeIsTextEntry:type] || type == XCUIElementTypeSlider ||
           type == XCUIElementTypePickerWheel || type == XCUIElementTypeDatePicker ||
           type == XCUIElementTypeTable || type == XCUIElementTypeCollectionView ||
           type == XCUIElementTypeScrollView || type == XCUIElementTypeWebView ||
           type == XCUIElementTypeStaticText || type == XCUIElementTypeImage || type == XCUIElementTypeIcon;
}

+ (BOOL)typeIsTappableControl:(NSString *)type
{
    return [type isEqualToString:@"Button"] || [type isEqualToString:@"Switch"] || [type isEqualToString:@"Cell"] ||
           [type isEqualToString:@"Link"] || [type isEqualToString:@"ToolbarButton"] || [type isEqualToString:@"MenuItem"] ||
           [type isEqualToString:@"SegmentedControl"] || [type isEqualToString:@"Stepper"] ||
           [type isEqualToString:@"CheckBox"] || [type isEqualToString:@"RadioButton"] ||
           [type isEqualToString:@"PopUpButton"] || [type isEqualToString:@"PageIndicator"] || [type isEqualToString:@"Tab"];
}

+ (BOOL)typeIsClickable:(XCUIElementType)type
{
    switch(type)
    {
        case XCUIElementTypeButton:
        case XCUIElementTypeSwitch:
        case XCUIElementTypeCell:
        case XCUIElementTypeLink:
        case XCUIElementTypeToolbarButton:
        case XCUIElementTypeMenuItem:
        case XCUIElementTypeSegmentedControl:
        case XCUIElementTypeStepper:
        case XCUIElementTypeCheckBox:
        case XCUIElementTypeRadioButton:
        case XCUIElementTypePopUpButton:
        case XCUIElementTypePageIndicator:
        case XCUIElementTypeTab:
        case XCUIElementTypeImage:
        case XCUIElementTypeIcon:
            return YES;
        default:
            return NO;
    }
}

+ (BOOL)typeIsTextEntry:(XCUIElementType)type
{
    switch(type)
    {
        case XCUIElementTypeTextField:
        case XCUIElementTypeSecureTextField:
        case XCUIElementTypeTextView:
        case XCUIElementTypeSearchField:
            return YES;
        default:
            return NO;
    }
}

+ (NSString *)typeName:(XCUIElementType)type
{
    switch(type)
    {
        case XCUIElementTypeButton: return @"Button";
        case XCUIElementTypeSwitch: return @"Switch";
        case XCUIElementTypeCell: return @"Cell";
        case XCUIElementTypeLink: return @"Link";
        case XCUIElementTypeToolbarButton: return @"ToolbarButton";
        case XCUIElementTypeMenuItem: return @"MenuItem";
        case XCUIElementTypeSegmentedControl: return @"SegmentedControl";
        case XCUIElementTypeStepper: return @"Stepper";
        case XCUIElementTypePickerWheel: return @"PickerWheel";
        case XCUIElementTypeDatePicker: return @"DatePicker";
        case XCUIElementTypeCheckBox: return @"CheckBox";
        case XCUIElementTypeRadioButton: return @"RadioButton";
        case XCUIElementTypePopUpButton: return @"PopUpButton";
        case XCUIElementTypePageIndicator: return @"PageIndicator";
        case XCUIElementTypeTab: return @"Tab";
        case XCUIElementTypeWebView: return @"WebView";
        case XCUIElementTypeImage: return @"Image";
        case XCUIElementTypeIcon: return @"Icon";
        case XCUIElementTypeTextField: return @"TextField";
        case XCUIElementTypeSecureTextField: return @"SecureTextField";
        case XCUIElementTypeTextView: return @"TextView";
        case XCUIElementTypeSearchField: return @"SearchField";
        case XCUIElementTypeSlider: return @"Slider";
        case XCUIElementTypeTable: return @"Table";
        case XCUIElementTypeCollectionView: return @"CollectionView";
        case XCUIElementTypeScrollView: return @"ScrollView";
        case XCUIElementTypeStaticText: return @"StaticText";
        default: return @"View";
    }
}

+ (BOOL)shouldKeepFrame:(CGRect)frame screen:(CGRect)screen
{
    if(frame.size.width < 8 || frame.size.height < 8)
    {
        return NO;
    }
    if(screen.size.width > 0 && screen.size.width < 1500 && frame.size.width > screen.size.width * 0.92 && frame.size.height > screen.size.height * 0.92)
    {
        return NO;
    }
    CGPoint center = CGPointMake(CGRectGetMidX(frame), CGRectGetMidY(frame));
    return CGRectContainsPoint(screen, center);
}

+ (NSString *)stringFromValue:(id)value
{
    if([value isKindOfClass:[NSString class]])
    {
        return value;
    }
    return value == nil ? @"" : [value description];
}

+ (PGElementNode *)node:(PGElementNode *)node scaledFrom:(CGSize)pixelSize to:(CGSize)screenSize
{
    PGElementNode *scaled = [[PGElementNode alloc] init];
    scaled.type = node.type;
    scaled.identifier = node.identifier;
    scaled.label = node.label;
    scaled.value = node.value;
    scaled.controller = node.controller;
    scaled.path = @"";
    // This is a synthesized pixel hole with a new coordinate/source identity.
    // It cannot inherit ancestry from the node used to construct it.
    scaled.ownership = nil;
    scaled.enabled = node.enabled;
    scaled.visible = node.visible;
    scaled.visibility = node.visibility ?: [PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"pixels",@"state":@"unknown"}];
    scaled.interactive = node.interactive;
    scaled.scrollable = node.scrollable;
    scaled.clickable = node.clickable;
    scaled.children = @[];
    PGElementRect rect = node.rect;
    rect.left = (NSInteger)(rect.left * screenSize.width / pixelSize.width);
    rect.top = (NSInteger)(rect.top * screenSize.height / pixelSize.height);
    rect.width = (NSInteger)(rect.width * screenSize.width / pixelSize.width);
    rect.height = (NSInteger)(rect.height * screenSize.height / pixelSize.height);
    scaled.rect = rect;
    return scaled;
}

// Preserve the whole semantic tree for gates. Only ordinary coordinate candidates
// are vetoed; random injection can choose any pixel, so even a small positive
// overlap must reject the whole candidate rather than checking only its center.
+ (BOOL)rect:(PGElementRect)rect intersectsDisabledNodeInFlatNodes:(NSArray<PGElementNode *> *)flatNodes
{
    if(rect.width <= 0 || rect.height <= 0) return NO;
    for(PGElementNode *node in flatNodes)
    {
        PGElementRect r = node.rect;
        if(node.enabled != nil && !node.enabled.boolValue && r.width > 0 && r.height > 0 &&
           MAX((double)rect.left, (double)r.left) < MIN(rect.left + (double)rect.width, r.left + (double)r.width) &&
           MAX((double)rect.top, (double)r.top) < MIN(rect.top + (double)rect.height, r.top + (double)r.height)) return YES;
    }
    return NO;
}

+ (BOOL)rect:(PGElementRect)rect intersectsDisabledNodeIn:(NSArray<PGElementNode *> *)nodes
{
    if(rect.width <= 0 || rect.height <= 0) return NO;
    return [self rect:rect intersectsDisabledNodeInFlatNodes:[PGElementNode flattenedNodes:nodes]];
}

+ (NSArray<PGElementNode *> *)pixelNodes:(NSArray<PGElementNode *> *)pixels
        avoidingDisabledInSnapshotNodes:(NSArray<PGElementNode *> *)nodes
                              pixelSize:(CGSize)pixelSize screenSize:(CGSize)screenSize
{
    if(pixelSize.width < 2 || pixelSize.height < 2 || screenSize.width < 2 || screenSize.height < 2) return pixels;
    NSArray<PGElementNode *> *flatNodes = [PGElementNode flattenedNodes:nodes];
    NSMutableArray *kept = [NSMutableArray array];
    for(PGElementNode *pixel in pixels)
    {
        PGElementNode *point = [self node:pixel scaledFrom:pixelSize to:screenSize];
        if(![self rect:point.rect intersectsDisabledNodeInFlatNodes:flatNodes]) [kept addObject:pixel];
    }
    return kept;
}

+ (NSDictionary<NSString *, NSNumber *> *)enabledCountsInNodes:(NSArray<PGElementNode *> *)nodes
{
    NSUInteger yes = 0, no = 0, unknown = 0, rejected = 0;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(node.enabled == nil) unknown++;
        else if(node.enabled.boolValue) yes++;
        else { no++; if(node.visible && node.rect.width > 0 && node.rect.height > 0 && (node.clickable || node.interactive)) rejected++; }
    }
    return @{@"known_true": @(yes), @"known_false": @(no), @"unknown": @(unknown), @"disabled_action_nodes": @(rejected)};
}

+ (BOOL)rect:(PGElementRect)rect overlapsNodes:(NSArray<PGElementNode *> *)nodes
{
    NSInteger area = MAX(rect.width * rect.height, 1);
    for(PGElementNode *node in nodes)
    {
        NSInteger left = MAX(rect.left, node.rect.left);
        NSInteger top = MAX(rect.top, node.rect.top);
        NSInteger right = MIN(rect.left + rect.width, node.rect.left + node.rect.width);
        NSInteger bottom = MIN(rect.top + rect.height, node.rect.top + node.rect.height);
        if(right <= left || bottom <= top)
        {
            continue;
        }
        if((right - left) * (bottom - top) * 2 >= area)
        {
            return YES;
        }
    }
    return NO;
}

@end
