#import "PGRouteAction.h"

@implementation PGRouteAction
- (instancetype)initWithOperate:(PGOperate *)operate
{
    self=[super init];
    if(self)
    {
        _act=[operate.act copy] ?: @"";
        _text=[_act isEqual:@"TYPE"] ? [operate.text copy] : nil;
        _replayable=[@[@"CLICK",@"DOUBLE_TAP",@"LONG_PRESS",@"BACK",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT"] containsObject:_act] ||
            ([_act isEqual:@"TYPE"] && _text.length>0);
    }
    return self;
}
- (void)applyToOperate:(PGOperate *)operate
{
    if(!self.replayable) return;
    operate.act=self.act;
    if([self.act isEqual:@"TYPE"]) operate.text=self.text;
    operate.path=nil;
}
@end
