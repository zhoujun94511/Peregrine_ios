#import <Foundation/Foundation.h>
#import <XCTest/XCTest.h>
#import "PGAlertGate.h"
@interface PGAlertGate (AlertWhitebox)
+ (id)buttonToTap:(NSArray *)buttons inContainer:(id)container;
+ (BOOL)dismissContainers:(id)containers kind:(NSString *)kind origin:(id)origin;
+ (BOOL)tapPrompt:(id)container kind:(NSString *)kind origin:(id)origin;
@end
@interface PGAlertFixture : NSObject
@property(nonatomic,copy) NSString *label;
@property(nonatomic,copy) NSArray *children;
@property(nonatomic) XCUIElementType elementType;
@property(nonatomic) CGRect frame;
@end
@implementation PGAlertFixture
- (id)snapshotWithError:(NSError **)error { return self; }
@end
@interface PGAlertQueryFixture : NSObject
@property(nonatomic,copy) NSArray *allElementsBoundByIndex;
@property(nonatomic) BOOL failCount;
@end
@implementation PGAlertQueryFixture
- (NSUInteger)count { if(self.failCount) @throw [NSException exceptionWithName:@"FixtureReadFailure" reason:@"count unavailable" userInfo:nil]; return self.allElementsBoundByIndex.count; }
@end
@interface PGAlertOriginFixture : NSObject
@property(nonatomic) NSUInteger taps;
@end
@implementation PGAlertOriginFixture
- (id)coordinateWithNormalizedOffset:(CGVector)offset { return self; }
- (id)coordinateWithOffset:(CGVector)offset { return self; }
- (void)tap { self.taps++; }
@end
static PGAlertFixture *Prompt(NSArray *labels) {
    NSMutableArray *buttons=[NSMutableArray array];
    for(NSString *label in labels) {
        PGAlertFixture *button=[PGAlertFixture new]; button.label=label; button.elementType=XCUIElementTypeButton;
        button.children=@[]; button.frame=CGRectMake(10,10,80,40); [buttons addObject:button];
    }
    PGAlertFixture *prompt=[PGAlertFixture new]; prompt.label=@"Prompt"; prompt.elementType=XCUIElementTypeAlert;
    prompt.children=buttons; prompt.frame=CGRectMake(0,0,300,300); return prompt;
}
int main(void) { @autoreleasepool {
    NSMutableArray *results=[NSMutableArray array];
    for(NSArray *labels in @[@[@"Delete",@"Reset"],@[@"Delete"]]) {
        PGAlertFixture *prompt=Prompt(labels);
        id chosen=[PGAlertGate buttonToTap:prompt.children inContainer:prompt];
        [results addObject:@{@"name":labels.count==1?@"single_destructive_returns_nil":@"all_destructive_returns_nil",@"passed":@(chosen==nil),@"chosen":chosen?[chosen label]:@"nil"}];
    }
    PGAlertFixture *prompt=Prompt(@[@"Delete",@"Reset"]);
    PGAlertQueryFixture *query=[PGAlertQueryFixture new]; query.allElementsBoundByIndex=@[prompt];
    PGAlertOriginFixture *origin=[PGAlertOriginFixture new];
    BOOL held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"unresolved_dangerous_prompt_holds_without_tap",@"passed":@(held && origin.taps==0),@"blocks_model":@(held),@"tap_count":@(origin.taps)}];
    BOOL tapped=[PGAlertGate tapPrompt:prompt kind:@"interruption-target" origin:origin];
    [results addObject:@{@"name":@"interruption_target_reports_no_tap",@"passed":@(!tapped && origin.taps==0)}];
    query.allElementsBoundByIndex=@[];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"absent_prompt_releases_model",@"passed":@(!held && origin.taps==0)}];
    prompt=Prompt(@[@"Cancel",@"Delete"]); query.allElementsBoundByIndex=@[prompt];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"safe_cancel_taps_once_and_blocks_step",@"passed":@(held && origin.taps==1)}];
    prompt=Prompt(@[@"Don't Allow",@"Allow"]);
    id chosen=[PGAlertGate buttonToTap:prompt.children inContainer:prompt];
    [results addObject:@{@"name":@"two_button_permission_keeps_deny_priority",@"passed":@(chosen==prompt.children.firstObject)}];
    prompt=Prompt(@[@"Allow Once",@"Allow While Using App",@"More Options"]);
    chosen=[PGAlertGate buttonToTap:prompt.children inContainer:prompt];
    [results addObject:@{@"name":@"three_button_permission_keeps_second",@"passed":@(chosen==prompt.children[1])}];
    prompt=Prompt(@[@"1",@"2",@"3"]); query.allElementsBoundByIndex=@[prompt];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"passcode_without_cancel_holds",@"passed":@(held && origin.taps==1)}];
    prompt=Prompt(@[@"Log In",@"Continue"]);
    PGAlertFixture *field=[PGAlertFixture new]; field.elementType=XCUIElementTypeSecureTextField; field.children=@[];
    prompt.children=[prompt.children arrayByAddingObject:field]; query.allElementsBoundByIndex=@[prompt];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"text_entry_without_cancel_holds",@"passed":@(held && origin.taps==1)}];
    prompt=Prompt(@[@"Continue"]);
    PGAlertFixture *text=[PGAlertFixture new]; text.elementType=XCUIElementTypeStaticText; text.label=@"Install software update"; text.children=@[];
    prompt.children=[prompt.children arrayByAddingObject:text]; query.allElementsBoundByIndex=@[prompt];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"install_text_without_cancel_holds",@"passed":@(held && origin.taps==1)}];
    prompt=Prompt(@[@"Delete"]); prompt.frame=CGRectZero; query.allElementsBoundByIndex=@[prompt];
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"unreadable_known_prompt_holds",@"passed":@(held && origin.taps==1)}];
    query.failCount=YES;
    held=[PGAlertGate dismissContainers:query kind:@"whitebox" origin:origin];
    [results addObject:@{@"name":@"failed_prompt_count_keeps_hold",@"passed":@(held && origin.taps==1)}];
    [PGAlertGate resetHoldState];
    query.failCount=YES;
    BOOL sbHeld=[PGAlertGate dismissContainers:query kind:@"springboard-alert" origin:origin];
    BOOL sbNoCount=(sbHeld && [PGAlertGate consecutiveAppQueryFailures]==0);
    BOOL appHeld1=[PGAlertGate dismissContainers:query kind:@"app-prompt" origin:origin];
    BOOL appHeld2=[PGAlertGate dismissContainers:query kind:@"app-prompt" origin:origin];
    BOOL appCounted=(appHeld1 && appHeld2 && [PGAlertGate consecutiveAppQueryFailures]==2);
    query.failCount=NO; query.allElementsBoundByIndex=@[];
    BOOL appClear=![PGAlertGate dismissContainers:query kind:@"app-prompt" origin:origin];
    BOOL appReset=(appClear && [PGAlertGate consecutiveAppQueryFailures]==0);
    [results addObject:@{@"name":@"app_prompt_query_failure_streak_tracks_and_resets",@"passed":@(sbNoCount && appCounted && appReset)}];
    NSData *data=[NSJSONSerialization dataWithJSONObject:results options:NSJSONWritingPrettyPrinted error:nil];
    puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) return 1;
    return 0;
} }
