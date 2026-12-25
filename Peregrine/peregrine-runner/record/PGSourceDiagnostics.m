#import "PGSourceDiagnostics.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

// Counts are bounded diagnostic input, never an execution constraint. This
// also keeps sums exact in JSON consumers and rejects bool-as-number values.
static BOOL PGSourceCount(id value)
{
    if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value)==CFBooleanGetTypeID() ||
       CFNumberIsFloatType((__bridge CFNumberRef)value)) return NO;
    double n=[value doubleValue];
    return isfinite(n) && n>=0 && n<=1000000000 && floor(n)==n;
}
static BOOL PGSourceReason(id reason)
{
    if(![reason isKindOfClass:NSString.class] || [reason length]==0 || [reason length]>64) return NO;
    NSCharacterSet *set=[NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyz_0123456789"];
    return [reason rangeOfCharacterFromSet:set.invertedSet].location==NSNotFound;
}
static NSDictionary *PGSourceProbe(id value)
{
    if(![value isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *p=value;
    if(!PGSourceCount(p[@"version"]) || [p[@"version"] integerValue]!=1 || ![p[@"scope"] isEqual:@"eligible_probe_requests"]) return nil;
    NSArray *keys=@[@"requests",@"attempts",@"hit_test_calls",@"target",@"blocked",@"unknown"];
    for(NSString *key in keys) if(!PGSourceCount(p[key])) return nil;
    long long requests=[p[@"requests"] longLongValue],attempts=[p[@"attempts"] longLongValue],calls=[p[@"hit_test_calls"] longLongValue];
    long long known=[p[@"target"] longLongValue]+[p[@"blocked"] longLongValue],unknown=[p[@"unknown"] longLongValue];
    if(known+unknown!=requests || attempts>requests || attempts>128 || calls>attempts || known>calls) return nil;
    id reasons=p[@"unknown_reasons"];
    if(![reasons isKindOfClass:NSDictionary.class] || [reasons count]>64) return nil;
    long long total=0;
    for(id reason in reasons)
    {
        if(!PGSourceReason(reason) || !PGSourceCount(reasons[reason])) return nil;
        total+=[reasons[reason] longLongValue];
    }
    if(total!=unknown) return nil;
    NSMutableDictionary *copy=[@{@"version":@1,@"scope":@"eligible_probe_requests",@"unknown_reasons":[reasons copy]} mutableCopy];
    for(NSString *key in keys) copy[key]=p[key];
    if(p[@"truncated"] != nil && CFGetTypeID((__bridge CFTypeRef)p[@"truncated"]) == CFBooleanGetTypeID())
    {
        copy[@"truncated"] = p[@"truncated"];
    }
    if(p[@"visited_nodes"] != nil && PGSourceCount(p[@"visited_nodes"]))
    {
        copy[@"visited_nodes"] = p[@"visited_nodes"];
    }
    return copy;
}

@implementation PGSourceDiagnostics
+ (NSDictionary *)observationFieldsForSource:(NSString *)source rawTree:(id)tree
    nodes:(NSArray<PGElementNode *> *)nodes failed:(BOOL)failed durationMillis:(double)duration
{
    BOOL stub=[source isEqual:@"stub"];
    NSString *status=failed?@"capture_failed":@"available";
    if(!failed)
    {
        if(stub && ![tree isKindOfClass:NSArray.class]) status=@"tree_unavailable";
        else if(stub && [tree count]==0) status=@"tree_empty";
        else if(nodes.count==0) status=@"parsed_empty";
    }
    NSDictionary *counts=[PGHitTestEvidence countsInNodes:nodes];
    NSMutableDictionary *result=[@{@"diagnostics_version":@1,@"stage":@"capture_end",@"source":source?:@"unknown",
        @"read_status":status,@"duration_ms":isfinite(duration)&&duration>=0?@(duration):(id)NSNull.null,
        @"point_nodes":counts,@"source_probe_status":stub?@"absent":@"not_applicable"} mutableCopy];
    NSDictionary *probe=nil;
    if(stub && [tree isKindOfClass:NSArray.class])
    {
        id candidate=nil;NSUInteger declarations=0,index=0,position=0;
        for(id root in tree)
        {
            if([root isKindOfClass:NSDictionary.class] && root[@"source_diagnostics"]!=nil)
            {candidate=root[@"source_diagnostics"];declarations++;position=index;}
            index++;
        }
        if(declarations)
        {
            if(declarations==1 && position==0) probe=PGSourceProbe(candidate);
            result[@"source_probe_status"]=probe?@"valid":@"invalid";
            if(probe) result[@"source_probe"]=probe;
        }
    }
    result[@"capability"]=probe || [counts[@"target"] integerValue]+[counts[@"blocked"] integerValue]>0
        ? @"source_point_probe":@"point_probe_not_reported";
    result[@"visibility_nodes"]=[PGVisibilityEvidence countsInNodes:nodes];
    return result;
}
@end
