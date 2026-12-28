// Real platform document picker, with local counters independent of UI state.
#import <UIKit/UIKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface PGDocumentFixtureController : UIViewController <UIDocumentPickerDelegate>
@end
@implementation PGDocumentFixtureController
- (void)record:(NSString *)key
{
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    [store setInteger:[store integerForKey:key] + 1 forKey:key];
    [store synchronize];
    NSMutableDictionary *facts = [NSMutableDictionary dictionary];
    for(NSString *name in @[@"picker_opened", @"picker_cancelled", @"document_selected"])
        facts[name] = @([store integerForKey:name]);
    NSString *directory = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSJSONSerialization dataWithJSONObject:facts options:0 error:NULL];
    if(![data writeToFile:[directory stringByAppendingPathComponent:@"document-facts.json"] options:NSDataWritingAtomic error:NULL])
        [NSException raise:@"FixtureEvidenceWrite" format:@"Cannot persist document event facts"];
}
- (void)viewDidLoad
{
    [super viewDidLoad]; self.view.backgroundColor = UIColor.whiteColor;
    UIButton *open = [UIButton buttonWithType:UIButtonTypeSystem];
    open.frame = CGRectMake(40, 300, 300, 60); open.accessibilityIdentifier = @"fixture.documents.open";
    [open setTitle:@"Open document picker" forState:UIControlStateNormal];
    [open addTarget:self action:@selector(openDocuments) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:open];
}
- (void)openDocuments
{
    [self record:@"picker_opened"];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.delegate = self;
    picker.modalPresentationStyle = UIModalPresentationFullScreen;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller { [self record:@"picker_cancelled"]; }
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls { [self record:@"document_selected"]; }
@end
@interface PGDocumentFixtureDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation PGDocumentFixtureDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options
{
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [PGDocumentFixtureController new];
    [self.window makeKeyAndVisible]; return YES;
}
@end
int main(int argc, char *argv[])
{
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(PGDocumentFixtureDelegate.class)); }
}
