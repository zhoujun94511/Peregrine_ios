#import "PGVisualAttemptGuard.h"

@implementation PGVisualAttemptGuard
{
    NSString *_page;
    NSMutableDictionary<NSString *, NSNumber *> *_attempts;
    NSInteger _attemptCount;
}
- (NSInteger)attemptCount { return _attemptCount; }
- (BOOL)shouldBackBeforeOperate:(PGOperate *)operate page:(NSString *)page fingerprint:(uint64_t)fingerprint
{
    _attemptCount = 0;
    NSString *scope = page.length > 0 ? page : [NSString stringWithFormat:@"fp:%llu", (unsigned long long)fingerprint];
    if(![scope isEqual:_page]) { _page = scope; _attempts = [NSMutableDictionary dictionary]; }
    if(![@[@"CLICK", @"DOUBLE_TAP", @"LONG_PRESS", @"TYPE"] containsObject:operate.act.uppercaseString ?: @""]) return NO;
    NSString *identity = operate.actionID;
    if(identity.length == 0 && operate.queryIdentifier.length > 0) identity = [@"id:" stringByAppendingString:operate.queryIdentifier];
    if(identity.length == 0 && operate.queryText.length > 0) identity = [@"text:" stringByAppendingString:operate.queryText];
    if(identity.length == 0 && operate.name.length > 0) identity = [@"name:" stringByAppendingString:operate.name];
    if(identity.length == 0 && operate.text.length > 0) identity = [@"value:" stringByAppendingString:operate.text];
    if(identity.length == 0 && operate.rect.width > 0 && operate.rect.height > 0)
        identity = [NSString stringWithFormat:@"rect:%ld:%ld:%ld:%ld", (long)(operate.rect.left / 16), (long)(operate.rect.top / 16),
                    (long)(operate.rect.width / 16), (long)(operate.rect.height / 16)];
    if(identity.length == 0) return NO;
    if(_attempts[identity] == nil && _attempts.count >= 256) [_attempts removeAllObjects];
    _attemptCount = _attempts[identity].integerValue + 1;
    _attempts[identity] = @(_attemptCount);
    if(_attemptCount < 3) return NO;
    [_attempts removeAllObjects];
    return YES;
}
@end
