// Dedicated local UIKit fixture. No replacement snapshot, Stub or hitTest.
// Facts are written independently of the Runner and contain no UI identifiers.
#import <UIKit/UIKit.h>
@class RecoveryController;
@interface RecoveryWindow : UIWindow
@property (weak) RecoveryController *fixture;
@end
@interface RecoveryController : UIViewController
@property NSUInteger touches, closes;
@property NSString *phase;
- (void)persist;
- (void)show:(NSString *)phase;
@end
@implementation RecoveryWindow
- (void)sendEvent:(UIEvent *)event
{
    if(event.type==UIEventTypeTouches)
        for(UITouch *touch in [event touchesForWindow:self]) if(touch.phase==UITouchPhaseBegan) {self.fixture.touches++;[self.fixture persist];}
    [super sendEvent:event];
}
@end
@implementation RecoveryController
- (void)viewDidLoad { [super viewDidLoad]; [self show:@"preview"]; }
- (void)persist
{
    NSDictionary *facts=@{@"phase":self.phase ?: @"initial",@"total_touches":@(self.touches),@"close_activations":@(self.closes)};
    NSString *directory=[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,NSUserDomainMask,YES) firstObject];
    [[NSJSONSerialization dataWithJSONObject:facts options:NSJSONWritingSortedKeys error:NULL]
        writeToFile:[directory stringByAppendingPathComponent:@"hit-facts.json"] options:NSDataWritingAtomic error:NULL];
}
- (void)addText:(NSString *)text frame:(CGRect)frame to:(UIView *)parent
{
    UILabel *label=[[UILabel alloc] initWithFrame:frame]; label.text=text;label.numberOfLines=0;label.isAccessibilityElement=YES;
    [parent addSubview:label];
}
- (void)show:(NSString *)phase
{
    for(UIView *view in self.view.subviews.copy) [view removeFromSuperview];
    self.phase=phase; self.view.backgroundColor=UIColor.whiteColor;
    CGFloat w=self.view.bounds.size.width,h=self.view.bounds.size.height;
    if([phase isEqual:@"preview"])
    {
        UIImageView *image=[[UIImageView alloc] initWithFrame:CGRectMake(0.06*w,0.06*h,0.88*w,0.88*h)]; image.image=[UIImage systemImageNamed:@"leaf.fill"];
        image.isAccessibilityElement=YES;image.accessibilityLabel=@"Photo viewer";image.userInteractionEnabled=YES; [self.view addSubview:image];
        UIButton *close=[UIButton buttonWithType:UIButtonTypeSystem];close.frame=CGRectMake(12,65,60,44);[close setTitle:@"Close" forState:UIControlStateNormal];
        [close addTarget:self action:@selector(closePreview) forControlEvents:UIControlEventTouchUpInside];[self.view addSubview:close];
    }
    else
    {
        if([phase isEqual:@"chrome"])
        {
            UINavigationBar *bar=[[UINavigationBar alloc] initWithFrame:CGRectMake(0,60,w,100)];
            UINavigationItem *item=[[UINavigationItem alloc] initWithTitle:@"Navigation heading"];
            UIView *title=[[UIView alloc] initWithFrame:CGRectMake(0,0,240,75)];
            [self addText:@"Navigation heading" frame:CGRectMake(0,0,240,30) to:title];
            [self addText:@"Navigation subtitle" frame:CGRectMake(0,35,240,30) to:title];item.titleView=title;
            [bar setItems:@[item]];[self.view addSubview:bar];
        }
        else
        {
            [self addText:@"Independent article heading" frame:CGRectMake(25,180,w-50,40) to:self.view];
            [self addText:@"This is a full article description. It is separate from the title and belongs to the application content area."
                frame:CGRectMake(25,235,w-50,100) to:self.view];
        }
        // The interactive control intentionally has no accessible name.
        UIButton *button=[UIButton buttonWithType:UIButtonTypeCustom];button.frame=CGRectMake(25,380,140,150);
        button.backgroundColor=UIColor.systemGreenColor;button.isAccessibilityElement=YES;button.accessibilityLabel=@"";
        button.accessibilityIdentifier=nil;[self.view addSubview:button];
    }
    [self persist];
}
- (void)closePreview { self.closes++;[self show:@"body"]; }
@end
@interface RecoveryDelegate : UIResponder <UIApplicationDelegate>
@property RecoveryWindow *window;
@end
@implementation RecoveryDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window=[[RecoveryWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    RecoveryController *controller=[RecoveryController new];self.window.fixture=controller;self.window.rootViewController=controller;
    [self.window makeKeyAndVisible];return YES;
}
- (BOOL)application:(UIApplication *)application openURL:(NSURL *)url options:(NSDictionary *)options
{
    if(![url.scheme isEqual:@"peregrine-binding-fixture"] || ![url.host isEqual:@"chrome"]) return NO;
    [self.window.fixture show:@"chrome"];return YES;
}
@end
int main(int argc,char *argv[]) { @autoreleasepool {return UIApplicationMain(argc,argv,nil,NSStringFromClass(RecoveryDelegate.class));} }
