#import <Foundation/Foundation.h>
#import "PGXCTestIdleBudget.h"
static double timeout=60;static NSUInteger writes=0;static BOOL ignoreWrite=NO;
static double Get(void) {return timeout;}
static int Set(double value) {writes++;if(!ignoreWrite) timeout=value;return 0;}
static void Check(BOOL ok,NSString *reason) {if(!ok) [NSException raise:@"IdleBudgetInvariant" format:@"%@",reason];}
int main(void) {@autoreleasepool {
    PGXCTestIdleBudget *budget=[[PGXCTestIdleBudget alloc] initWithGetter:Get setter:Set];
    __block NSUInteger inputs=0;__block double during=0;
    NSDictionary *r=[budget performWithLimit:2 block:^{inputs++;during=timeout;}];
    Check(inputs==1 && during==2 && timeout==60 && writes==2 && [r[@"applied"] boolValue] && [r[@"restored"] boolValue],@"bounded sustained-animation wait restores prior runtime value");
    @try {[budget performWithLimit:1 block:^{Check(timeout==1,@"exception inside scoped wait");[NSException raise:@"InterruptedInput" format:@"transport interrupted"];}];Check(NO,@"must propagate input exception");}
    @catch(NSException *e) {Check([e.name isEqual:@"InterruptedInput"] && timeout==60,@"input exception propagates after restore");}
    timeout=0.5;writes=0;
    [budget performWithLimit:2 block:^{Check(timeout==0.5,@"existing shorter timeout retained");}];
    Check(writes==0 && timeout==0.5,@"never lengthen existing wait");
    timeout=60;
    for(NSNumber *limit in @[@0,@(-1),@0.01,@6,@(NAN),@(INFINITY)]) {
        writes=0;inputs=0;[budget performWithLimit:limit.doubleValue block:^{inputs++;}];
        Check(inputs==1 && writes==0 && timeout==60,@"disabled/invalid settings cannot change runtime");
    }
    for(NSNumber *mask in @[@0,@1,@2]) {
        PGXCTestIdleBudget *missing=[[PGXCTestIdleBudget alloc] initWithGetter:mask.intValue==1 ? Get : NULL setter:mask.intValue==2 ? Set : NULL];
        writes=0;inputs=0;r=[missing performWithLimit:2 block:^{inputs++;}];
        Check(inputs==1 && writes==0 && [r[@"status"] isEqual:@"unsupported"],@"unsupported runtimes execute original path once");
    }
    writes=0;ignoreWrite=YES;inputs=0;
    r=[budget performWithLimit:2 block:^{inputs++;Check(timeout==60,@"failed write leaves original timeout");}];
    Check(inputs==1 && ![r[@"applied"] boolValue] && [r[@"restored"] boolValue],@"readback detects unsupported setter");ignoreWrite=NO;
    [budget performWithLimit:2 block:^{
        [budget performWithLimit:1 block:^{Check(timeout==1,@"nested budget");}];
        Check(timeout==2,@"nested restore preserves outer value");
    }];Check(timeout==60,@"outer restores original");
    NSLog(@"Idle budget: normal, continuous animation budget, interruption, unavailable ABI, invalid config, shorter existing limit and nesting passed");
    return 0;
}}
