#import "PGStubLeakTracker.h"
#import "PGStubViewExtractor.h"

@implementation PGStubLeakTracker

+ (NSArray<NSDictionary *> *)trackAndCollectFromWindows:(NSArray<UIWindow *> *)windows
{
#if TARGET_OS_IPHONE
    static NSMapTable<UIViewController *, NSMutableDictionary *> *sSeenVCs = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sSeenVCs = [NSMapTable weakToStrongObjectsMapTable];
    });
    NSArray<UIViewController *> *liveKeys = [[sSeenVCs keyEnumerator] allObjects];
    __block NSUInteger liveCount = liveKeys.count;
    NSHashTable<UIViewController *> *active = [NSHashTable weakObjectsHashTable];
    void (^__block walk)(UIViewController *, NSUInteger) = nil;
    walk = ^(UIViewController *vc, NSUInteger depth) {
        if(vc == nil || depth > 24 || [active containsObject:vc]) return;
        [active addObject:vc];
        NSString *clsName = NSStringFromClass([vc class]) ?: @"";
        if(![clsName hasPrefix:@"UI"] && ![clsName hasPrefix:@"_UI"] && ![clsName hasPrefix:@"AV"] && ![clsName hasPrefix:@"SF"])
        {
            NSMutableDictionary *meta = [sSeenVCs objectForKey:vc];
            if(meta == nil && liveCount < 256)
            {
                meta = [@{@"class": clsName} mutableCopy];
                [sSeenVCs setObject:meta forKey:vc];
                liveCount += 1;
            }
            if(meta != nil) [meta removeObjectForKey:@"departed_at"];
        }
        for(UIViewController *child in vc.childViewControllers) walk(child, depth + 1);
        if(vc.presentedViewController != nil) walk(vc.presentedViewController, depth + 1);
    };
    @try {
        for(UIWindow *win in [PGStubViewExtractor businessWindowsFromWindows:windows])
        {
            if(!win.hidden && win.alpha > 0.01 && win.rootViewController != nil) walk(win.rootViewController, 0);
        }
    } @finally {
        walk = nil;
    }
    double now = CFAbsoluteTimeGetCurrent();
    NSMutableArray<NSDictionary *> *leaks = [NSMutableArray array];
    for(UIViewController *vc in [[sSeenVCs keyEnumerator] allObjects])
    {
        if([active containsObject:vc]) continue;
        NSMutableDictionary *meta = [sSeenVCs objectForKey:vc];
        if(meta == nil) continue;
        NSNumber *dep = meta[@"departed_at"];
        if(dep == nil)
        {
            meta[@"departed_at"] = @(now);
            continue;
        }
        double aliveSec = now - dep.doubleValue;
        BOOL detached = (!vc.isViewLoaded || vc.view.window == nil) && vc.parentViewController == nil && vc.presentingViewController == nil;
        if(detached && aliveSec >= 3.0 && leaks.count < 32)
        {
            [leaks addObject:@{
                @"class": meta[@"class"] ?: @"",
                @"alive_after_pop_s": @(round(aliveSec * 10.0) / 10.0)
            }];
        }
    }
    return leaks;
#else
    return @[];
#endif
}

@end
