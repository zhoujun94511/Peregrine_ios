#import "PGHitTestEvidence.h"
#import "PGOperate.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

@implementation PGHitTestEvidence
+ (instancetype)evidenceFromFields:(id)fields geometry:(PGElementGeometry *)geometry
{
    if(![fields isKindOfClass:NSDictionary.class] || [fields count] != 3 ||
       ![fields[@"basis"] isEqual:@"uikit_hit_test"] || ![fields[@"point"] isKindOfClass:NSArray.class] ||
       [fields[@"point"] count] != 2) return nil;
    for(id value in fields[@"point"])
        if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
           !isfinite([value doubleValue]) || fabs([value doubleValue]) > (double)(NSIntegerMax / 16)) return nil;
    id reachable = fields[@"reachable"];
    if(![reachable isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)reachable) != CFBooleanGetTypeID()) return nil;
    PGHitTestEvidence *evidence = [self new];
    evidence->_point = [fields[@"point"] copy];
    evidence->_reachable = [reachable boolValue];
    return [evidence matchesGeometry:geometry] ? evidence : nil;
}
- (BOOL)matchesGeometry:(PGElementGeometry *)geometry
{
    if(![geometry isKindOfClass:PGElementGeometry.class] || self.point.count != 2) return NO;
    NSArray<NSNumber *> *shown = geometry.clippedFrame;
    return shown != nil && fabs(self.point[0].doubleValue - (shown[0].doubleValue + shown[2].doubleValue / 2)) <= 0.000001 &&
        fabs(self.point[1].doubleValue - (shown[1].doubleValue + shown[3].doubleValue / 2)) <= 0.000001;
}
- (NSDictionary *)fields { return @{@"basis":@"uikit_hit_test", @"point":self.point, @"reachable":@(self.reachable)}; }
+ (NSString *)denialForOperate:(PGOperate *)operate nodes:(NSArray<PGElementNode *> *)nodes
{
    NSString *act = operate.act.uppercaseString ?: @"";
    if(![@[@"CLICK",@"CLICK_ID",@"CLICK_TEXT",@"TYPE",@"LONG_PRESS",@"DOUBLE_TAP"] containsObject:act]) return nil;
    NSString *expectedType = operate.sourceNodeType.length > 0 ? operate.sourceNodeType : operate.name;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(node.hitTest == nil || (expectedType.length > 0 && ![expectedType isEqual:node.type])) continue;
        BOOL query = operate.queryIdentifier.length > 0 || operate.queryText.length > 0;
        BOOL matches = query ?
            (operate.queryIdentifier.length == 0 || [operate.queryIdentifier isEqual:node.identifier]) &&
            (operate.queryText.length == 0 || [operate.queryText isEqual:node.label] || [operate.queryText isEqual:node.value]) :
            expectedType.length > 0 && operate.rect.left == node.rect.left && operate.rect.top == node.rect.top &&
            operate.rect.width == node.rect.width && operate.rect.height == node.rect.height;
        BOOL valid = [node.hitTest isKindOfClass:self] && [node.hitTest matchesGeometry:node.geometry];
        if(!query && !matches && valid && operate.rect.width == 1 && operate.rect.height == 1)
            matches = operate.rect.left == node.hitTest.point[0].doubleValue &&
                      operate.rect.top == node.hitTest.point[1].doubleValue;
        if(matches && !valid) return @"invalid_source_hit_test";
        if(matches && !node.hitTest.reachable) return @"source_point_blocked";
    }
    return nil;
}
+ (NSDictionary *)countsInNodes:(NSArray<PGElementNode *> *)nodes
{
    NSUInteger target = 0, blocked = 0, unknown = 0;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.clickable && !node.interactive && !node.scrollable) continue;
        if(![node.hitTest isKindOfClass:self] || ![node.hitTest matchesGeometry:node.geometry]) unknown++;
        else if(node.hitTest.reachable) target++;
        else blocked++;
    }
    return @{@"target":@(target), @"blocked":@(blocked), @"unknown":@(unknown)};
}
@end
