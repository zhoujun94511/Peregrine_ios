#import "PGElementGeometry.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static BOOL PGGeometryTuple(id values, BOOL positiveSize)
{
    if(![values isKindOfClass:NSArray.class] || [values count] != 4) return NO;
    for(id value in values)
    {
        if(![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() ||
           !isfinite([value doubleValue]) || fabs([value doubleValue]) > (double)(NSIntegerMax / 16)) return NO;
    }
    double width = [values[2] doubleValue], height = [values[3] doubleValue];
    return positiveSize ? width > 0 && height > 0 : width >= 0 && height >= 0;
}

@implementation PGElementGeometry
+ (instancetype)geometryFromFields:(id)fields
{
    if(![fields isKindOfClass:NSDictionary.class] || [fields count] != 2 ||
       !PGGeometryTuple(fields[@"frame"], NO) || !PGGeometryTuple(fields[@"clip"], YES)) return nil;
    PGElementGeometry *geometry = [self new];
    geometry->_frame = [fields[@"frame"] copy];
    geometry->_clip = [fields[@"clip"] copy];
    return geometry;
}
- (NSDictionary *)fields { return @{@"frame": self.frame, @"clip": self.clip}; }
- (NSArray<NSNumber *> *)clippedFrame
{
    double x = MAX(self.frame[0].doubleValue, self.clip[0].doubleValue);
    double y = MAX(self.frame[1].doubleValue, self.clip[1].doubleValue);
    double right = MIN(self.frame[0].doubleValue + self.frame[2].doubleValue, self.clip[0].doubleValue + self.clip[2].doubleValue);
    double bottom = MIN(self.frame[1].doubleValue + self.frame[3].doubleValue, self.clip[1].doubleValue + self.clip[3].doubleValue);
    // Match the producer's >=1pt on-screen threshold. A sub-point parent can
    // still contain visible children when it does not clip to its own bounds.
    if(right - x < 1 || bottom - y < 1) return nil;
    return @[@(x), @(y), @(right - x), @(bottom - y)];
}
- (BOOL)matchesRect:(PGElementRect)rect
{
    NSArray<NSNumber *> *shown = [self clippedFrame];
    // The Stub's rectDictionary rounds each component. Preserve that source
    // contract while keeping the original doubles for identity and injection.
    PGElementRect expected = shown ? (PGElementRect){(NSInteger)round(shown[0].doubleValue), (NSInteger)round(shown[1].doubleValue),
        (NSInteger)round(shown[2].doubleValue), (NSInteger)round(shown[3].doubleValue)} : (PGElementRect){0, 0, 0, 0};
    return rect.left == expected.left && rect.top == expected.top && rect.width == expected.width && rect.height == expected.height;
}
@end
