#import "PGStubViewExtractor.h"
#import "PGStubPerf.h"
#import <objc/message.h>
#include <math.h>

static BOOL PGStubSafeBool(id target, SEL sel)
{
    if(target == nil || ![target respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(target, sel);
}

static id _Nullable PGStubSafeObject(id target, SEL sel)
{
    if(target == nil || ![target respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static NSInteger PGStubSafeInteger(id target, SEL sel)
{
    if(target == nil || ![target respondsToSelector:sel]) return NSNotFound;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(target, sel);
}

static double PGStubSafeDouble(id target, SEL sel)
{
    if(target == nil || ![target respondsToSelector:sel]) return NAN;
    return ((double (*)(id, SEL))objc_msgSend)(target, sel);
}

static float PGStubSafeFloat(id target, SEL sel)
{
    if(target == nil || ![target respondsToSelector:sel]) return NAN;
    return ((float (*)(id, SEL))objc_msgSend)(target, sel);
}

static BOOL PGStubFrameValid(CGRect rect)
{
    if(CGRectIsNull(rect) || CGRectIsInfinite(rect)) return NO;
    CGRect std = CGRectStandardize(rect);
    return isfinite(std.origin.x) && isfinite(std.origin.y)
        && isfinite(std.size.width) && isfinite(std.size.height)
        && fabs(std.origin.x) <= 1e9 && fabs(std.origin.y) <= 1e9
        && std.size.width >= 1.0 && std.size.height >= 1.0
        && std.size.width <= 1e9 && std.size.height <= 1e9;
}

static NSString *PGStubNonNullString(id _Nullable value)
{
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : @"";
}

static BOOL PGStubClassNameMatchesAny(NSString *name, NSArray<NSString *> *needles)
{
    for(NSString *needle in needles)
    {
        if([name isEqualToString:needle] || [name containsString:needle]) return YES;
    }
    return NO;
}

static BOOL PGStubSubmitKeyText(NSString *text)
{
    if(text.length == 0) return NO;
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    if(trimmed.length == 0 || trimmed.length > 16) return NO;
    static NSSet<NSString *> *keys;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keys = [NSSet setWithArray:@[
            @"return", @"done", @"go", @"search", @"send", @"next", @"join", @"continue", @"route", @"ok",
            @"换行", @"完成", @"前往", @"搜索", @"发送", @"下一步", @"确认", @"确定", @"加入"
        ]];
    });
    return [keys containsObject:trimmed];
}

@implementation PGStubViewExtractor

+ (BOOL)isSensitiveTextInput:(UIView *)view
{
    if(view == nil) return NO;
    if([view isKindOfClass:[UITextField class]] && ((UITextField *)view).secureTextEntry) return YES;
    if([view isKindOfClass:[UITextView class]] && ((UITextView *)view).secureTextEntry) return YES;
    static SEL sSecureSel;
    static SEL sContentTypeSel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sSecureSel = NSSelectorFromString(@"isSecureTextEntry");
        sContentTypeSel = NSSelectorFromString(@"textContentType");
    });
    if(PGStubSafeBool(view, sSecureSel)) return YES;

    id contentType = PGStubSafeObject(view, sContentTypeSel);
    if([contentType isKindOfClass:[NSString class]])
    {
        NSString *lower = [(NSString *)contentType lowercaseString];
        if([lower containsString:@"password"] ||
           [lower containsString:@"one-time-code"] ||
           [lower containsString:@"onetimecode"] ||
           [lower containsString:@"credit-card"] ||
           [lower containsString:@"creditcard"] ||
           [lower containsString:@"passcode"] ||
           [lower containsString:@"pin"])
        {
            return YES;
        }
    }
    return NO;
}

+ (NSString *)canonicalTypeForClassName:(NSString *)className traits:(UIAccessibilityTraits)traits secure:(BOOL)secure
{
    NSString *name = className ?: @"";
    if([name isEqualToString:@"UITextField"] || [name hasSuffix:@"TextField"])
    {
        if([name containsString:@"Search"]) return @"SearchField";
        return secure ? @"SecureTextField" : @"TextField";
    }
    if([name isEqualToString:@"UITextView"] || [name hasSuffix:@"TextView"])
    {
        return secure ? @"SecureTextField" : @"TextView";
    }
    if([name isEqualToString:@"UISearchBar"] || [name containsString:@"SearchField"] || [name containsString:@"SearchBar"])
    {
        return @"SearchField";
    }
    if([name isEqualToString:@"UIButton"] ||
       [name isEqualToString:@"_UIModernBarButton"] ||
       [name isEqualToString:@"_UIButtonBarButton"] ||
       [name isEqualToString:@"UITabBarButton"] ||
       [name isEqualToString:@"UINavigationButton"] ||
       [name hasSuffix:@"Button"])
    {
        return @"Button";
    }
    if([name isEqualToString:@"UILabel"] || [name hasSuffix:@"Label"]) return @"StaticText";
    if([name isEqualToString:@"UISwitch"]) return @"Switch";
    if([name isEqualToString:@"UISlider"]) return @"Slider";
    if([name isEqualToString:@"UIStepper"]) return @"Stepper";
    if([name isEqualToString:@"UISegmentedControl"]) return @"SegmentedControl";
    if([name isEqualToString:@"UIPickerView"] || [name isEqualToString:@"UIPickerColumnView"]) return @"PickerWheel";
    if([name isEqualToString:@"UIDatePicker"]) return @"DatePicker";
    if([name isEqualToString:@"UITableViewCell"] || [name isEqualToString:@"UICollectionViewCell"]) return @"Cell";
    if([name isEqualToString:@"UITableView"]) return @"Table";
    if([name isEqualToString:@"UICollectionView"]) return @"CollectionView";
    if([name isEqualToString:@"UIScrollView"]) return @"ScrollView";
    if([name isEqualToString:@"UIImageView"]) return @"Image";
    if([name isEqualToString:@"WKWebView"] || [name isEqualToString:@"UIWebView"] || [name isEqualToString:@"WKContentView"]) return @"WebView";
    if([name isEqualToString:@"UINavigationBar"]) return @"NavigationBar";
    if([name isEqualToString:@"UITabBar"]) return @"TabBar";
    if([name isEqualToString:@"UIToolbar"]) return @"Toolbar";
    if([name isEqualToString:@"UIActivityIndicatorView"]) return @"ActivityIndicator";
    if([name isEqualToString:@"UIProgressView"]) return @"ProgressIndicator";
    if([name isEqualToString:@"UIPageControl"]) return @"PageIndicator";

    if((traits & UIAccessibilityTraitButton) != 0) return @"Button";
    if((traits & UIAccessibilityTraitLink) != 0) return @"Link";
    return name;
}

+ (NSString *)canonicalTypeForView:(UIView *)view
{
    if(view == nil) return @"";
    static Class sSearchBar, sButton, sLabel, sSwitch, sSlider, sStepper, sSegmented, sTable, sCollection, sWebView, sImageView;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sSearchBar = NSClassFromString(@"UISearchBar");
        sButton = NSClassFromString(@"UIButton");
        sLabel = NSClassFromString(@"UILabel");
        sSwitch = NSClassFromString(@"UISwitch");
        sSlider = NSClassFromString(@"UISlider");
        sStepper = NSClassFromString(@"UIStepper");
        sSegmented = NSClassFromString(@"UISegmentedControl");
        sTable = NSClassFromString(@"UITableView");
        sCollection = NSClassFromString(@"UICollectionView");
        sWebView = NSClassFromString(@"WKWebView");
        sImageView = NSClassFromString(@"UIImageView");
    });
    BOOL secure = [self isSensitiveTextInput:view];
    if(sSearchBar != nil && [view isKindOfClass:sSearchBar]) return @"SearchField";
    if([view isKindOfClass:[UITextField class]]) return secure ? @"SecureTextField" : @"TextField";
    if([view isKindOfClass:[UITextView class]]) return secure ? @"SecureTextField" : @"TextView";
    if(sButton != nil && [view isKindOfClass:sButton]) return @"Button";
    if(sLabel != nil && [view isKindOfClass:sLabel]) return @"StaticText";
    if(sSwitch != nil && [view isKindOfClass:sSwitch]) return @"Switch";
    if(sSlider != nil && [view isKindOfClass:sSlider]) return @"Slider";
    if(sStepper != nil && [view isKindOfClass:sStepper]) return @"Stepper";
    if(sSegmented != nil && [view isKindOfClass:sSegmented]) return @"SegmentedControl";
    if([view isKindOfClass:[UITableViewCell class]] || [view isKindOfClass:[UICollectionViewCell class]]) return @"Cell";
    if(sTable != nil && [view isKindOfClass:sTable]) return @"Table";
    if(sCollection != nil && [view isKindOfClass:sCollection]) return @"CollectionView";
    if(sWebView != nil && [view isKindOfClass:sWebView]) return @"WebView";
    if(sImageView != nil && [view isKindOfClass:sImageView]) return @"Image";
    if([view isKindOfClass:[UIScrollView class]]) return @"ScrollView";

    return [self canonicalTypeForClassName:NSStringFromClass([view class]) traits:view.accessibilityTraits secure:secure];
}

+ (NSString *)extractLabelForView:(UIView *)view
{
    if(view == nil) return @"";
    NSString *axLabel = PGStubNonNullString(view.accessibilityLabel);
    if(axLabel.length > 0) return axLabel;

    static Class sLabel, sButton, sSearchBar, sSegmented;
    static SEL sTextSel, sCurrentTitleSel, sPlaceholderSel, sSelectedIndexSel, sTitleAtSel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sLabel = NSClassFromString(@"UILabel");
        sButton = NSClassFromString(@"UIButton");
        sSearchBar = NSClassFromString(@"UISearchBar");
        sSegmented = NSClassFromString(@"UISegmentedControl");
        sTextSel = NSSelectorFromString(@"text");
        sCurrentTitleSel = NSSelectorFromString(@"currentTitle");
        sPlaceholderSel = NSSelectorFromString(@"placeholder");
        sSelectedIndexSel = NSSelectorFromString(@"selectedSegmentIndex");
        sTitleAtSel = NSSelectorFromString(@"titleForSegmentAtIndex:");
    });

    if(sLabel != nil && [view isKindOfClass:sLabel])
    {
        NSString *text = PGStubNonNullString(PGStubSafeObject(view, sTextSel));
        if(text.length > 0) return text;
    }

    if(sButton != nil && [view isKindOfClass:sButton])
    {
        NSString *title = PGStubNonNullString(PGStubSafeObject(view, sCurrentTitleSel));
        if(title.length > 0) return title;
    }

    if([view isKindOfClass:[UITextField class]])
    {
        NSString *placeholder = PGStubNonNullString(PGStubSafeObject(view, sPlaceholderSel));
        if(placeholder.length > 0) return placeholder;
    }

    if(sSearchBar != nil && [view isKindOfClass:sSearchBar])
    {
        NSString *placeholder = PGStubNonNullString(PGStubSafeObject(view, sPlaceholderSel));
        if(placeholder.length > 0) return placeholder;
    }

    if(sSegmented != nil && [view isKindOfClass:sSegmented])
    {
        NSInteger idx = PGStubSafeInteger(view, sSelectedIndexSel);
        if(idx >= 0 && idx != NSNotFound && [view respondsToSelector:sTitleAtSel])
        {
            id title = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(view, sTitleAtSel, (NSUInteger)idx);
            NSString *str = PGStubNonNullString(title);
            if(str.length > 0) return str;
        }
    }

    return @"";
}

+ (NSString *)extractValueForView:(UIView *)view sensitive:(BOOL)sensitive
{
    if(view == nil || sensitive) return @"";
    NSString *axValue = PGStubNonNullString(view.accessibilityValue);
    if(axValue.length > 0) return axValue;

    static Class sSearchBarClass, sSwitchClass, sSliderClass, sStepperClass, sSegmentedClass, sPageControlClass;
    static SEL sTextSel, sIsOnSel, sValueSel, sSelectedSegSel, sTitleAtSel, sCurrentPageSel, sNumPagesSel;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sSearchBarClass = NSClassFromString(@"UISearchBar");
        sSwitchClass = NSClassFromString(@"UISwitch");
        sSliderClass = NSClassFromString(@"UISlider");
        sStepperClass = NSClassFromString(@"UIStepper");
        sSegmentedClass = NSClassFromString(@"UISegmentedControl");
        sPageControlClass = NSClassFromString(@"UIPageControl");
        sTextSel = NSSelectorFromString(@"text");
        sIsOnSel = NSSelectorFromString(@"isOn");
        sValueSel = NSSelectorFromString(@"value");
        sSelectedSegSel = NSSelectorFromString(@"selectedSegmentIndex");
        sTitleAtSel = NSSelectorFromString(@"titleForSegmentAtIndex:");
        sCurrentPageSel = NSSelectorFromString(@"currentPage");
        sNumPagesSel = NSSelectorFromString(@"numberOfPages");
    });

    if([view isKindOfClass:[UITextField class]] || [view isKindOfClass:[UITextView class]])
    {
        return PGStubNonNullString(PGStubSafeObject(view, sTextSel));
    }

    if(sSearchBarClass != nil && [view isKindOfClass:sSearchBarClass])
    {
        return PGStubNonNullString(PGStubSafeObject(view, sTextSel));
    }

    if(sSwitchClass != nil && [view isKindOfClass:sSwitchClass])
    {
        return PGStubSafeBool(view, sIsOnSel) ? @"1" : @"0";
    }

    if(sSliderClass != nil && [view isKindOfClass:sSliderClass])
    {
        float v = PGStubSafeFloat(view, sValueSel);
        if(isfinite(v)) return [NSString stringWithFormat:@"%.2f", v];
    }

    if(sStepperClass != nil && [view isKindOfClass:sStepperClass])
    {
        double v = PGStubSafeDouble(view, sValueSel);
        if(isfinite(v)) return [NSString stringWithFormat:@"%.2f", v];
    }

    if(sSegmentedClass != nil && [view isKindOfClass:sSegmentedClass])
    {
        NSInteger idx = PGStubSafeInteger(view, sSelectedSegSel);
        if(idx >= 0 && idx != NSNotFound && [view respondsToSelector:sTitleAtSel])
        {
            id title = ((id (*)(id, SEL, NSUInteger))objc_msgSend)(view, sTitleAtSel, (NSUInteger)idx);
            return PGStubNonNullString(title);
        }
    }

    if(sPageControlClass != nil && [view isKindOfClass:sPageControlClass])
    {
        NSInteger current = PGStubSafeInteger(view, sCurrentPageSel);
        NSInteger total = PGStubSafeInteger(view, sNumPagesSel);
        if(current >= 0 && total > 0 && current != NSNotFound && total != NSNotFound)
        {
            return [NSString stringWithFormat:@"%ld/%ld", (long)(current + 1), (long)total];
        }
    }

    return @"";
}

+ (BOOL)isSystemAuxiliaryWindow:(UIWindow *)window
{
    if(window == nil) return YES;
    NSString *name = NSStringFromClass([window class]);
    return PGStubClassNameMatchesAny(name, @[
        @"TextEffects", @"Keyboard", @"Cursor", @"EditingOverlay", @"InteractiveHighlight"
    ]);
}

+ (NSArray<UIWindow *> *)businessWindowsFromWindows:(NSArray<UIWindow *> *)windows
{
    NSMutableArray<UIWindow *> *filtered = [NSMutableArray arrayWithCapacity:windows.count];
    for(UIWindow *window in windows)
    {
        if(![self isSystemAuxiliaryWindow:window])
        {
            [filtered addObject:window];
        }
    }
    return filtered;
}

+ (void)scanKeyboardView:(UIView *)view
            screenBounds:(CGRect)screenBounds
                  depth:(NSUInteger)depth
                visited:(NSUInteger *)visited
                visible:(BOOL *)visible
                   topY:(CGFloat *)topY
              hasSubmit:(BOOL *)hasSubmit
{
    if(view == nil || depth > 12 || view.hidden || view.alpha <= 0.01) return;
    if(visited != NULL)
    {
        if(*visited >= 256) return;
        *visited += 1;
    }
    NSString *name = NSStringFromClass([view class]);
    CGRect frame = [view convertRect:view.bounds toCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
    CGRect shown = CGRectIntersection(frame, screenBounds);
    BOOL onScreen = PGStubFrameValid(shown);

    if(onScreen &&
       ([name containsString:@"UIInputSetHostView"] ||
        [name containsString:@"UIKeyboardImpl"] ||
        [name containsString:@"UIKeyboardLayout"] ||
        [name containsString:@"UIKeyboardDockView"] ||
        [name containsString:@"UIKeyboardCandidate"]) &&
       shown.size.width >= screenBounds.size.width * 0.5 &&
       shown.size.height >= 120.0 &&
       shown.origin.y >= screenBounds.size.height * 0.35)
    {
        *visible = YES;
        if(shown.origin.y < *topY) *topY = shown.origin.y;
    }

    if(onScreen && !(*hasSubmit))
    {
        NSString *label = PGStubNonNullString(view.accessibilityLabel);
        NSString *identifier = PGStubNonNullString(view.accessibilityIdentifier);
        if(PGStubSubmitKeyText(label) || PGStubSubmitKeyText(identifier))
        {
            *hasSubmit = YES;
        }
    }

    for(UIView *subview in view.subviews)
    {
        [self scanKeyboardView:subview screenBounds:screenBounds depth:depth + 1 visited:visited visible:visible topY:topY hasSubmit:hasSubmit];
    }
}

+ (NSDictionary<NSString *, id> *)keyboardStateFromWindows:(NSArray<UIWindow *> *)windows
                                              screenBounds:(CGRect)screenBounds
{
    BOOL visible = NO;
    CGFloat topY = CGFLOAT_MAX;
    BOOL hasSubmit = NO;
    NSUInteger visited = 0;
    for(UIWindow *window in windows)
    {
        if(window.hidden || window.alpha <= 0.01) continue;
        if(![self isSystemAuxiliaryWindow:window]) continue;
        [self scanKeyboardView:window screenBounds:screenBounds depth:0 visited:&visited visible:&visible topY:&topY hasSubmit:&hasSubmit];
    }
    if(!visible || topY >= CGFLOAT_MAX)
    {
        return @{@"visible": @NO, @"top_y": @0, @"has_submit": @NO};
    }
    return @{
        @"visible": @YES,
        @"top_y": @(round(topY)),
        @"has_submit": @(hasSubmit)
    };
}

+ (BOOL)viewShouldInspectAccessibilityElements:(UIView *)view
{
    if(view == nil) return NO;
    static NSSet<NSString *> *sStandardLeafClasses = nil;
    static dispatch_once_t leafOnce;
    dispatch_once(&leafOnce, ^{
        sStandardLeafClasses = [NSSet setWithArray:@[
            @"UILabel", @"UIImageView", @"UIButton", @"UITextField", @"UITextView",
            @"UISwitch", @"UISlider", @"UIStepper", @"UISegmentedControl",
            @"UIPageControl", @"UIActivityIndicatorView", @"UIProgressView"
        ]];
    });
    NSString *name = NSStringFromClass([view class]);
    if([sStandardLeafClasses containsObject:name]) return NO;
    if([name containsString:@"HostingView"] ||
       [name containsString:@"SwiftUI"] ||
       [name containsString:@"CGDrawingView"] ||
       [name containsString:@"DisplayList"])
    {
        return YES;
    }
    if(view.subviews.count != 0) return NO;
    // Cache [NSBundle bundleForClass:] per Class on the main thread to avoid repeated filesystem lookups.
    static NSMutableDictionary<NSString *, NSNumber *> *sSystemClassCache = nil;
    static dispatch_once_t cacheOnce;
    dispatch_once(&cacheOnce, ^{ sSystemClassCache = [NSMutableDictionary dictionaryWithCapacity:128]; });
    NSNumber *cached = sSystemClassCache[name];
    if(cached != nil) return !cached.boolValue;
    NSString *bundlePath = [NSBundle bundleForClass:[view class]].bundlePath ?: @"";
    BOOL systemClass = [bundlePath hasPrefix:@"/System/"] || [bundlePath containsString:@"/RuntimeRoot/System/"] ||
        [bundlePath containsString:@"/Library/Developer/CoreSimulator/"];
    if(sSystemClassCache.count < 1024) sSystemClassCache[name] = @(systemClass);
    return !systemClass;
}

+ (CGRect)screenFrameForAccessibilityElement:(id)element container:(UIView *)container
{
    static SEL sContainerFrameSel, sScreenFrameSel;
    static dispatch_once_t frameOnce;
    dispatch_once(&frameOnce, ^{
        sContainerFrameSel = NSSelectorFromString(@"accessibilityFrameInContainerSpace");
        sScreenFrameSel = NSSelectorFromString(@"accessibilityFrame");
    });
    if([element respondsToSelector:sContainerFrameSel])
    {
#if defined(__x86_64__)
        CGRect localFrame = ((CGRect (*)(id, SEL))objc_msgSend_stret)(element, sContainerFrameSel);
#else
        CGRect localFrame = ((CGRect (*)(id, SEL))objc_msgSend)(element, sContainerFrameSel);
#endif
        if(PGStubFrameValid(localFrame))
        {
            return [container convertRect:localFrame toCoordinateSpace:[UIScreen mainScreen].coordinateSpace];
        }
    }
    if([element respondsToSelector:sScreenFrameSel])
    {
#if defined(__x86_64__)
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend_stret)(element, sScreenFrameSel);
#else
        CGRect frame = ((CGRect (*)(id, SEL))objc_msgSend)(element, sScreenFrameSel);
#endif
        if(PGStubFrameValid(frame)) return frame;
    }
    return CGRectNull;
}

+ (NSArray<NSDictionary *> *)syntheticAccessibilityChildrenForView:(UIView *)view
                                                              clip:(CGRect)clip
                                                interactionAllowed:(BOOL)interactionAllowed
                                                          deadline:(CFAbsoluteTime)deadline
                                                      visitedNodes:(NSUInteger *)visitedNodes
                                                          maxNodes:(NSUInteger)maxNodes
                                                         truncated:(BOOL *)truncated
{
    if(view == nil || !PGStubFrameValid(clip) || ![self viewShouldInspectAccessibilityElements:view]) return @[];
    if(truncated != NULL && *truncated) return @[];
    CGRect safeClip = CGRectStandardize(clip);

    static SEL sAxElementsSel, sCountSel, sAtSel, sAxHiddenSel;
    static dispatch_once_t containerOnce;
    dispatch_once(&containerOnce, ^{
        sAxElementsSel = NSSelectorFromString(@"accessibilityElements");
        sCountSel = NSSelectorFromString(@"accessibilityElementCount");
        sAtSel = NSSelectorFromString(@"accessibilityElementAtIndex:");
        sAxHiddenSel = NSSelectorFromString(@"accessibilityElementsHidden");
    });

    NSMutableArray *elements = nil;
    if([view respondsToSelector:sAxElementsSel])
    {
        id raw = PGStubSafeObject(view, sAxElementsSel);
        if([raw isKindOfClass:[NSArray class]] && [(NSArray *)raw count] > 0)
        {
            elements = [NSMutableArray arrayWithArray:(NSArray *)raw];
        }
    }
    if(elements.count == 0)
    {
        if([view respondsToSelector:sCountSel] && [view respondsToSelector:sAtSel])
        {
            NSInteger count = PGStubSafeInteger(view, sCountSel);
            if(count > 0 && count != NSNotFound)
            {
                NSUInteger capped = (NSUInteger)MIN(count, (NSInteger)256);
                elements = [NSMutableArray arrayWithCapacity:capped];
                for(NSUInteger idx = 0; idx < capped; idx++)
                {
                    id el = ((id (*)(id, SEL, NSInteger))objc_msgSend)(view, sAtSel, (NSInteger)idx);
                    if(el != nil) [elements addObject:el];
                }
            }
        }
    }
    if(elements.count == 0) return @[];

    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray array];
    NSArray *queue = [elements copy];
    NSUInteger cursor = 0;
    NSMutableArray *work = [NSMutableArray arrayWithArray:queue];
    NSHashTable *seen = [NSHashTable hashTableWithOptions:NSPointerFunctionsOpaqueMemory | NSPointerFunctionsObjectPointerPersonality];
    NSUInteger steps = 0;

    while(cursor < work.count)
    {
        if((visitedNodes != NULL && *visitedNodes >= maxNodes) ||
           ((steps & 0x07) == 0 && PGStubPerfNow() >= deadline))
        {
            if(truncated != NULL) *truncated = YES;
            break;
        }
        steps += 1;
        id element = work[cursor++];
        if([seen containsObject:element]) continue;
        [seen addObject:element];
        if([element isKindOfClass:[UIView class]]) continue;
        if(PGStubSafeBool(element, sAxHiddenSel)) continue;

        if([element respondsToSelector:sAxElementsSel])
        {
            id nested = PGStubSafeObject(element, sAxElementsSel);
            if([nested isKindOfClass:[NSArray class]] && [(NSArray *)nested count] > 0 && work.count < 512)
            {
                [work addObjectsFromArray:(NSArray *)nested];
            }
        }

        CGRect frame = CGRectStandardize([self screenFrameForAccessibilityElement:element container:view]);
        if(!PGStubFrameValid(frame)) continue;
        CGRect shown = CGRectIntersection(frame, safeClip);
        if(!PGStubFrameValid(shown)) continue;

        if(visitedNodes != NULL) *visitedNodes += 1;

        static SEL sLabelSel;
        static SEL sValueSel;
        static SEL sIdSel;
        static SEL sTraitsSel;
        static SEL sSecureSel;
        static dispatch_once_t sSelOnce;
        dispatch_once(&sSelOnce, ^{
            sLabelSel = NSSelectorFromString(@"accessibilityLabel");
            sValueSel = NSSelectorFromString(@"accessibilityValue");
            sIdSel = NSSelectorFromString(@"accessibilityIdentifier");
            sTraitsSel = NSSelectorFromString(@"accessibilityTraits");
            sSecureSel = NSSelectorFromString(@"isSecureTextEntry");
        });

        NSString *label = PGStubNonNullString(PGStubSafeObject(element, sLabelSel));
        NSString *value = PGStubNonNullString(PGStubSafeObject(element, sValueSel));
        NSString *identifier = PGStubNonNullString(PGStubSafeObject(element, sIdSel));

        UIAccessibilityTraits traits = 0;
        if([element respondsToSelector:sTraitsSel])
        {
            traits = ((UIAccessibilityTraits (*)(id, SEL))objc_msgSend)(element, sTraitsSel);
        }

        BOOL notEnabled = (traits & UIAccessibilityTraitNotEnabled) != 0;
        BOOL isButton = (traits & UIAccessibilityTraitButton) != 0;
        BOOL isLink = (traits & UIAccessibilityTraitLink) != 0;
        BOOL isAdjustable = NO;
        BOOL isSearchField = NO;
#if TARGET_OS_IPHONE
        isAdjustable = (traits & UIAccessibilityTraitAdjustable) != 0;
        isSearchField = (traits & UIAccessibilityTraitSearchField) != 0;
#endif
        NSString *rawClass = NSStringFromClass([element class]) ?: @"AccessibilityElement";
        NSString *valLower = value.lowercaseString ?: @"";
        BOOL isSwitch = [rawClass containsString:@"Switch"] || [rawClass containsString:@"Toggle"] ||
            (isButton && ([valLower isEqualToString:@"0"] || [valLower isEqualToString:@"1"] ||
                          [valLower isEqualToString:@"on"] || [valLower isEqualToString:@"off"]));
        BOOL isTextField = isSearchField || [rawClass containsString:@"TextField"] || [rawClass containsString:@"TextEditor"];
        BOOL clickable = interactionAllowed && !notEnabled && (isButton || isLink || isAdjustable || isSwitch || isTextField);
        NSString *canonical = isSearchField ? @"SearchField"
            : (isTextField ? @"TextField"
            : (isSwitch ? @"Switch"
            : (isAdjustable ? @"Slider"
            : (isButton ? @"Button"
            : (isLink ? @"Link"
            : (label.length > 0 ? @"StaticText" : @"Other"))))));

        BOOL sensitive = NO;
        if([element respondsToSelector:sSecureSel])
        {
            sensitive = ((BOOL (*)(id, SEL))objc_msgSend)(element, sSecureSel);
        }
        if(!sensitive)
        {
            NSString *hintText = [[NSString stringWithFormat:@"%@ %@ %@", label, identifier, rawClass] lowercaseString];
            if([hintText containsString:@"password"] || [hintText containsString:@"passcode"] ||
               [hintText containsString:@"securetext"] || [hintText containsString:@"secret"] ||
               [hintText containsString:@"cvv"] || [hintText containsString:@"otp"])
            {
                sensitive = YES;
            }
        }
        if(sensitive)
        {
            value = @"";
        }

        NSMutableDictionary *info = [@{
            @"rect": @{
                @"left": @(round(shown.origin.x)),
                @"top": @(round(shown.origin.y)),
                @"width": @(round(shown.size.width)),
                @"height": @(round(shown.size.height))
            },
            @"geometry": @{
                @"frame": @[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)],
                @"clip": @[@(safeClip.origin.x), @(safeClip.origin.y), @(safeClip.size.width), @(safeClip.size.height)]
            },
            @"type": canonical,
            @"role": canonical,
            @"raw_type": rawClass,
            @"identifier": identifier,
            @"visible": @YES,
            @"visibility": @{@"version": @1, @"basis": @"uikit_hierarchy", @"state": @"unknown"},
            @"interactive": @(clickable),
            @"value": value,
            @"label": label,
            @"scrollable": @NO,
            @"clickable": @(clickable)
        } mutableCopy];
        if(notEnabled) info[@"enabled"] = @NO;
        if(sensitive) info[@"sensitive"] = @YES;

        [nodes addObject:@{@"elem_info": info, @"children": @[]}];
    }
    return nodes;
}

+ (void)collectControllerChainFrom:(UIViewController *)controller
                             stack:(NSMutableArray<NSString *> *)stack
                  activeTransition:(BOOL *)activeTransition
                             depth:(NSUInteger)depth
{
    if(controller == nil || depth > 24) return;
    NSString *name = NSStringFromClass([controller class]);
    if(name.length > 0) [stack addObject:name];

    if(!(*activeTransition))
    {
        if(PGStubSafeObject(controller, NSSelectorFromString(@"transitionCoordinator")) != nil ||
           PGStubSafeBool(controller, NSSelectorFromString(@"isBeingPresented")) ||
           PGStubSafeBool(controller, NSSelectorFromString(@"isBeingDismissed")))
        {
            *activeTransition = YES;
        }
    }

    UIViewController *selected = PGStubSafeObject(controller, NSSelectorFromString(@"selectedViewController"));
    if([selected isKindOfClass:[UIViewController class]])
    {
        [self collectControllerChainFrom:selected stack:stack activeTransition:activeTransition depth:depth + 1];
    }
    else
    {
        UIViewController *visible = PGStubSafeObject(controller, NSSelectorFromString(@"visibleViewController"));
        if([visible isKindOfClass:[UIViewController class]] && visible != controller)
        {
            [self collectControllerChainFrom:visible stack:stack activeTransition:activeTransition depth:depth + 1];
        }
    }

    UIViewController *presented = PGStubSafeObject(controller, NSSelectorFromString(@"presentedViewController"));
    if([presented isKindOfClass:[UIViewController class]] && presented != controller)
    {
        [self collectControllerChainFrom:presented stack:stack activeTransition:activeTransition depth:depth + 1];
    }
}

+ (NSDictionary<NSString *, id> *)controllerStateFromWindows:(NSArray<UIWindow *> *)windows
{
    static SEL sRootVCSel;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ sRootVCSel = NSSelectorFromString(@"rootViewController"); });
    NSMutableArray<NSString *> *stack = [NSMutableArray array];
    BOOL activeTransition = NO;
    for(UIWindow *window in [self businessWindowsFromWindows:windows])
    {
        if(window.hidden || window.alpha <= 0.01) continue;
        UIViewController *root = PGStubSafeObject(window, sRootVCSel);
        if([root isKindOfClass:[UIViewController class]])
        {
            [self collectControllerChainFrom:root stack:stack activeTransition:&activeTransition depth:0];
            if(stack.count > 0) break;
        }
    }
    return @{
        @"top_view_controller": stack.lastObject ?: @"",
        @"view_controller_stack": stack,
        @"active_transition": @(activeTransition)
    };
}

+ (NSSet<NSString *> *)configuredExcludedClasses
{
    NSString *raw = [[NSProcessInfo processInfo] environment][@"PGStubExcludeClasses"];
    if(raw.length == 0) return [NSSet set];
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    for(NSString *part in [raw componentsSeparatedByString:@","])
    {
        NSString *trimmed = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if(trimmed.length > 0) [set addObject:trimmed];
    }
    return set;
}

+ (NSUInteger)configuredMaxNodesWithDefault:(NSUInteger)defaultMax ceiling:(NSUInteger)ceiling
{
    NSString *raw = [[NSProcessInfo processInfo] environment][@"PGStubMaxNodes"];
    if(raw.length == 0) return defaultMax;
    NSInteger parsed = raw.integerValue;
    if(parsed <= 0) return defaultMax;
    if((NSUInteger)parsed < 100) return 100;
    if((NSUInteger)parsed > ceiling) return ceiling;
    return (NSUInteger)parsed;
}

+ (NSArray<NSDictionary *> *)syntheticWebViewDOMChildrenForView:(UIView *)view
                                                    screenOrigin:(CGPoint)screenOrigin
                                                            clip:(CGRect)clip
                                              interactionAllowed:(BOOL)interactionAllowed
                                                    visitedNodes:(NSUInteger *)visitedNodes
                                                        maxNodes:(NSUInteger)maxNodes
                                                       truncated:(BOOL *)truncated
{
#if TARGET_OS_IPHONE
    if(view == nil || !interactionAllowed) return @[];
    static BOOL sWebDOMEnabled = NO;
    static Class sWKWebViewClass = Nil;
    static dispatch_once_t webOnce;
    dispatch_once(&webOnce, ^{
        NSString *flag = [[NSProcessInfo processInfo] environment][@"PEREGRINE_STUB_WEBVIEW_DOM"];
        sWebDOMEnabled = (flag.length > 0 && ([flag isEqualToString:@"1"] || [[flag lowercaseString] isEqualToString:@"true"]));
        sWKWebViewClass = NSClassFromString(@"WKWebView");
    });
    if(!sWebDOMEnabled || sWKWebViewClass == Nil || ![view isKindOfClass:sWKWebViewClass]) return @[];

    static const void *kPGStubWebDOMCacheKey = &kPGStubWebDOMCacheKey;
    static const void *kPGStubWebDOMInFlightKey = &kPGStubWebDOMInFlightKey;
    static NSString *const kPGStubWebDOMScript =
        @"(function(){try{"
         "var out=[],vw=window.innerWidth||0,vh=window.innerHeight||0;"
         "var els=document.querySelectorAll('a,button,input,textarea,[role=\"button\"],[onclick]');"
         "for(var i=0;i<Math.min(els.length,400)&&out.length<48;i++){"
           "var e=els[i],r=e.getBoundingClientRect();"
           "if(!r||r.width<6||r.height<6||r.bottom<=0||r.right<=0||r.top>=vh||r.left>=vw)continue;"
           "var s=window.getComputedStyle(e);"
           "if(s&&(s.display==='none'||s.visibility==='hidden'||parseFloat(s.opacity||'1')<=0.01))continue;"
           "var tag=(e.tagName||'').toLowerCase();"
           "var tg=(e.tagName||'').toLowerCase(),ty=(e.getAttribute('type')||'').toLowerCase(),ac=(e.getAttribute('autocomplete')||'').toLowerCase();var secret=(tg==='input'||tg==='textarea')&&(ty==='password'||ac.indexOf('cc-')===0||ac==='one-time-code'||ac.indexOf('password')>=0);if(secret){continue;}var txt=(e.getAttribute('aria-label')||e.innerText||((tg==='input'||tg==='textarea')?'':e.value)||e.placeholder||e.getAttribute('name')||'').trim().slice(0,80);"
           "out.push({x:Math.round(r.left),y:Math.round(r.top),w:Math.round(r.width),h:Math.round(r.height),t:tag,l:txt,id:(e.id||'').slice(0,40)});"
         "}"
         "return JSON.stringify(out);"
        "}catch(_){return '[]';}})();";

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSDictionary *cache = objc_getAssociatedObject(view, kPGStubWebDOMCacheKey);
    CFAbsoluteTime lastTs = [cache[@"ts"] doubleValue];
    // The in-flight marker is a start timestamp: if the web content process dies before the completion
    // handler fires, the marker expires after 3 s instead of disabling DOM extraction for this view forever.
    CFAbsoluteTime inFlightSince = [objc_getAssociatedObject(view, kPGStubWebDOMInFlightKey) doubleValue];
    BOOL inFlight = inFlightSince > 0 && (now - inFlightSince) < 3.0;

    // Trigger an asynchronous non-blocking refresh at most every 400ms so the main runloop is never stalled.
    SEL evalSel = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
    if(!inFlight && (now - lastTs >= 0.4) && [view respondsToSelector:evalSel])
    {
        objc_setAssociatedObject(view, kPGStubWebDOMInFlightKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UIView *weakView = view;
        void (^completion)(id, NSError *) = ^(id result, NSError *error) {
            UIView *strongView = weakView;
            if(strongView == nil) return;
            objc_setAssociatedObject(strongView, kPGStubWebDOMInFlightKey, @0, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if(error != nil || ![result isKindOfClass:[NSString class]]) return;
            NSData *data = [(NSString *)result dataUsingEncoding:NSUTF8StringEncoding];
            id parsed = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            if([parsed isKindOfClass:[NSArray class]])
            {
                objc_setAssociatedObject(strongView, kPGStubWebDOMCacheKey,
                                         @{@"ts": @(CFAbsoluteTimeGetCurrent()), @"items": parsed},
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        };
        ((void (*)(id, SEL, NSString *, void (^)(id, NSError *)))objc_msgSend)(view, evalSel, kPGStubWebDOMScript, completion);
    }

    NSArray *items = [cache[@"items"] isKindOfClass:[NSArray class]] ? cache[@"items"] : nil;
    if(items.count == 0 || (now - lastTs > 5.0)) return @[];

    NSMutableArray<NSDictionary *> *nodes = [NSMutableArray arrayWithCapacity:items.count];
    for(id item in items)
    {
        if(visitedNodes != NULL && *visitedNodes >= maxNodes)
        {
            if(truncated != NULL) *truncated = YES;
            break;
        }
        if(![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = (NSDictionary *)item;
        if(![d[@"x"] isKindOfClass:[NSNumber class]] || ![d[@"y"] isKindOfClass:[NSNumber class]] ||
           ![d[@"w"] isKindOfClass:[NSNumber class]] || ![d[@"h"] isKindOfClass:[NSNumber class]]) continue;
        CGRect rect = CGRectMake(screenOrigin.x + [d[@"x"] doubleValue],
                                 screenOrigin.y + [d[@"y"] doubleValue],
                                 [d[@"w"] doubleValue],
                                 [d[@"h"] doubleValue]);
        if(!PGStubFrameValid(rect)) continue;
        CGRect shown = CGRectIntersection(rect, clip);
        if(CGRectIsNull(shown) || shown.size.width < 4 || shown.size.height < 4) continue;
        NSString *tag = [d[@"t"] isKindOfClass:[NSString class]] ? d[@"t"] : @"";
        BOOL isTextField = [tag isEqualToString:@"input"] || [tag isEqualToString:@"textarea"];
        NSString *role = isTextField ? @"TextField" : @"Button";
        NSString *label = [d[@"l"] isKindOfClass:[NSString class]] ? d[@"l"] : @"";
        NSString *domId = [d[@"id"] isKindOfClass:[NSString class]] ? d[@"id"] : @"";
        if(visitedNodes != NULL) *visitedNodes += 1;
        NSDictionary *info = @{
            @"rect": @{
                @"left": @(round(shown.origin.x)),
                @"top": @(round(shown.origin.y)),
                @"width": @(round(shown.size.width)),
                @"height": @(round(shown.size.height))
            },
            @"type": role,
            @"role": role,
            @"raw_type": tag.length > 0 ? [@"WKDOM." stringByAppendingString:tag] : @"WKDOM.element",
            @"identifier": domId,
            @"visible": @YES,
            @"interactive": @YES,
            @"value": @"",
            @"label": label,
            @"scrollable": @NO,
            @"clickable": @YES,
            @"synthetic": @YES,
            @"webview_dom": @YES
        };
        [nodes addObject:@{@"elem_info": info, @"children": @[]}];
    }
    return nodes;
#else
    (void)view; (void)screenOrigin; (void)clip; (void)interactionAllowed;
    (void)visitedNodes; (void)maxNodes; (void)truncated;
    return @[];
#endif
}

@end
