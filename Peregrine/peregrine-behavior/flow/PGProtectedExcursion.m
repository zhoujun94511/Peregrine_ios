#import "PGProtectedExcursion.h"

@implementation PGProtectedExcursion
{
    NSUInteger _observations;
}
- (BOOL)observeScene:(NSString *)scene origin:(NSDictionary *)origin
{
    BOOL known = [@[@"image_preview", @"ad", @"paywall", @"form", @"review"] containsObject:scene ?: @""];
    return [self observeScene:scene origin:origin recognized:known];
}
- (BOOL)observeExternalOrigin:(NSDictionary *)origin
{
    return [self observeScene:@"external_process" origin:origin recognized:YES];
}
- (BOOL)observeScene:(NSString *)scene origin:(NSDictionary *)origin recognized:(BOOL)known
{
    if(!known || (_scene != nil && ![_scene isEqual:scene]) || _observations >= 32)
    {
        [self clear];
        return NO;
    }
    if(_origin == nil)
    {
        if(origin == nil) return NO;
        _origin = [origin copy];
        _scene = [scene copy];
    }
    _observations++;
    return YES;
}
- (void)clear
{
    _origin = nil;
    _scene = nil;
    _observations = 0;
}
@end
