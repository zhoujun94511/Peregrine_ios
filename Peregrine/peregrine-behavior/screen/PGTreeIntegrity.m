#import "PGTreeIntegrity.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static BOOL PGIntegrityCount(id value)
{
    if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
       CFNumberIsFloatType((__bridge CFNumberRef)value)) return NO;
    double n=[value doubleValue];
    return isfinite(n) && n>=0 && n<=1000000000 && floor(n)==n;
}
@implementation PGTreeIntegrity
{
    NSDictionary *_fields;
}
+ (instancetype)validIntegrity
{
    return [self integrityFromFields:@{@"version":@1,@"scope":@"parsed_tree",@"status":@"valid",
        @"rejected_subtrees":@0,@"reasons":@{}}];
}
+ (instancetype)integrityFromFields:(id)fields
{
    if(![fields isKindOfClass:NSDictionary.class] || [fields count]!=5 ||
       !PGIntegrityCount(fields[@"version"]) || [fields[@"version"] integerValue]!=1 ||
       ![fields[@"scope"] isEqual:@"parsed_tree"] || !PGIntegrityCount(fields[@"rejected_subtrees"]) ||
       ![fields[@"reasons"] isKindOfClass:NSDictionary.class]) return nil;
    NSArray *allowed=@[@"node_object",@"elem_info",@"rect",@"visibility",@"geometry",@"hit_test",@"children"];
    NSDictionary *reasons=fields[@"reasons"];
    unsigned long long total=0;
    for(id reason in reasons)
    {
        if(![allowed containsObject:reason] || !PGIntegrityCount(reasons[reason]) || [reasons[reason] longLongValue]==0) return nil;
        total+=[reasons[reason] unsignedLongLongValue];
    }
    if(total!=[fields[@"rejected_subtrees"] unsignedLongLongValue]) return nil;
    if(![(total==0?@"valid":@"invalid") isEqual:fields[@"status"]]) return nil;
    PGTreeIntegrity *value=[self new];
    value->_fields=@{@"version":@1,@"scope":@"parsed_tree",@"status":total==0?@"valid":@"invalid",
        @"rejected_subtrees":fields[@"rejected_subtrees"],@"reasons":[reasons copy]};
    return value;
}
- (BOOL)isValid { return [_fields[@"status"] isEqual:@"valid"]; }
- (NSDictionary *)fields { return _fields ?: @{}; }
@end
