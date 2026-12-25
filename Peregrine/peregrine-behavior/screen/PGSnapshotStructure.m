#import "PGSnapshotStructure.h"
#import <CoreFoundation/CoreFoundation.h>
#include <math.h>

static const NSUInteger PGSnapshotMaximumNodes = 512;
static const NSUInteger PGSnapshotMaximumBytes = 131072;
static const NSUInteger PGSnapshotMaximumPathSegments = 31;

// Valid fields have at most four container/value levels below the root. Shape
// validation precedes this copy; retain bounds for mutable or cyclic input too.
static id PGSnapshotFreeze(id value, NSUInteger depth, NSUInteger *remaining)
{
    if(value == nil || depth > 4 || *remaining == 0) return nil;
    --*remaining;
    if([value isKindOfClass:NSString.class])
    {
        if([value length] > PGSnapshotMaximumBytes) return nil;
        NSUInteger bytes = [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if(bytes > *remaining) return nil;
        *remaining -= bytes;
        return [[NSString alloc] initWithString:value];
    }
    if([value isKindOfClass:NSNumber.class]) return [value copy];
    if(value == NSNull.null) return NSNull.null;
    if([value isKindOfClass:NSArray.class])
    {
        if([value count] > PGSnapshotMaximumNodes) return nil;
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:[value count]];
        for(id item in value)
        {
            id frozen = PGSnapshotFreeze(item, depth + 1, remaining);
            if(frozen == nil) return nil;
            [items addObject:frozen];
        }
        return [items copy];
    }
    if([value isKindOfClass:NSDictionary.class])
    {
        if([value count] > 6) return nil;
        NSMutableDictionary *items = [NSMutableDictionary dictionaryWithCapacity:[value count]];
        for(id key in value)
        {
            if(![key isKindOfClass:NSString.class]) return nil;
            NSString *frozenKey = PGSnapshotFreeze(key, depth + 1, remaining);
            id frozenValue = PGSnapshotFreeze([value objectForKey:key], depth + 1, remaining);
            if(frozenKey == nil || frozenValue == nil) return nil;
            items[frozenKey] = frozenValue;
        }
        return [items copy];
    }
    return nil;
}

static BOOL PGSnapshotBoolean(id value)
{
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL PGSnapshotUnsignedInteger(id value, NSUInteger maximum)
{
    if(![value isKindOfClass:NSNumber.class] || PGSnapshotBoolean(value) ||
       CFNumberIsFloatType((__bridge CFNumberRef)value)) return NO;
    double number = [value doubleValue];
    return isfinite(number) && number >= 0 && number <= maximum && floor(number) == number;
}

static BOOL PGSnapshotExactKeys(id value, NSArray<NSString *> *keys)
{
    if(![value isKindOfClass:NSDictionary.class] || [value count] != keys.count) return NO;
    for(NSString *key in keys)
        if([value objectForKey:key] == nil) return NO;
    return YES;
}

static NSArray<NSString *> *PGSnapshotPathParts(id path)
{
    // Root "0", followed by at most 30 separators and six-digit indices.
    if(![path isKindOfClass:NSString.class] || [path length] == 0 ||
       [path length] > 1 + (PGSnapshotMaximumPathSegments - 1) * 7) return nil;
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    if(parts.count > PGSnapshotMaximumPathSegments || ![parts.firstObject isEqualToString:@"0"]) return nil;
    for(NSString *part in parts)
    {
        if(part.length == 0 || part.length > 6 || (part.length > 1 && [part hasPrefix:@"0"])) return nil;
        for(NSUInteger index = 0; index < part.length; index++)
        {
            unichar character = [part characterAtIndex:index];
            if(character < '0' || character > '9') return nil;
        }
    }
    return parts;
}

static BOOL PGSnapshotFrame(id frame)
{
    if(![frame isKindOfClass:NSArray.class] || [frame count] != 4) return NO;
    for(NSUInteger index = 0; index < 4; index++)
    {
        id value = frame[index];
        if(![value isKindOfClass:NSNumber.class] || PGSnapshotBoolean(value)) return NO;
        double number = [value doubleValue];
        if(!isfinite(number) || fabs(number) > 1e7 ||
           [value compare:@(-1e7)] == NSOrderedAscending ||
           [value compare:@(1e7)] == NSOrderedDescending ||
           (index >= 2 && [value compare:@0] == NSOrderedAscending)) return NO;
    }
    return YES;
}

// Inspect the original NSNumber types before copying or serialization. In
// particular, an integral-valued float such as version @1.0 is not an integer;
// a JSON round-trip must never be allowed to normalize it into a valid @1.
static BOOL PGSnapshotRawNumberTypes(id fields)
{
    if(![fields isKindOfClass:NSDictionary.class] ||
       !PGSnapshotUnsignedInteger(fields[@"version"], 1) ||
       [fields[@"version"] unsignedIntegerValue] != 1) return NO;
    id nodes = fields[@"nodes"];
    if(![nodes isKindOfClass:NSArray.class] || [nodes count] > PGSnapshotMaximumNodes) return NO;
    for(id node in nodes)
    {
        if(![node isKindOfClass:NSDictionary.class] ||
           !PGSnapshotUnsignedInteger(node[@"elementType"], 65535) ||
           !PGSnapshotUnsignedInteger(node[@"childCount"], 999999) ||
           !PGSnapshotBoolean(node[@"enabled"]) || !PGSnapshotFrame(node[@"frame"])) return NO;
    }
    return YES;
}

static BOOL PGSnapshotNodes(NSArray *nodes, BOOL complete)
{
    NSMutableSet<NSString *> *paths = [NSMutableSet setWithCapacity:nodes.count];
    NSMutableArray<NSDictionary *> *ancestors = [NSMutableArray array];
    NSMutableArray<NSNumber *> *childCounts = [NSMutableArray array];
    NSArray *keys = @[@"path", @"parent", @"elementType", @"frame", @"enabled", @"childCount"];
    for(id entry in nodes)
    {
        if(!PGSnapshotExactKeys(entry, keys)) return NO;
        NSDictionary *node = entry;
        NSString *path = node[@"path"];
        NSArray<NSString *> *parts = PGSnapshotPathParts(path);
        if(parts == nil || [paths containsObject:path] ||
           !PGSnapshotUnsignedInteger(node[@"elementType"], 65535) ||
           !PGSnapshotFrame(node[@"frame"]) || !PGSnapshotBoolean(node[@"enabled"]) ||
           !PGSnapshotUnsignedInteger(node[@"childCount"], 999999)) return NO;

        if(paths.count == 0)
        {
            if(![path isEqualToString:@"0"] || node[@"parent"] != NSNull.null) return NO;
        }
        else
        {
            if(parts.count < 2 || ![node[@"parent"] isKindOfClass:NSString.class]) return NO;
            NSRange separator = [path rangeOfString:@"/" options:NSBackwardsSearch];
            NSString *parent = [path substringToIndex:separator.location];
            if(![node[@"parent"] isEqualToString:parent] || ![paths containsObject:parent]) return NO;

            while(ancestors.count > 0 && ![ancestors.lastObject[@"path"] isEqualToString:parent])
            {
                // Once DFS leaves a subtree, none of its children may be missing,
                // even in truncated data: a gap there is not a traversal prefix.
                if(childCounts.lastObject.unsignedIntegerValue !=
                   [ancestors.lastObject[@"childCount"] unsignedIntegerValue]) return NO;
                [ancestors removeLastObject];
                [childCounts removeLastObject];
            }
            if(ancestors.count == 0) return NO;
            NSUInteger nextChild = childCounts.lastObject.unsignedIntegerValue;
            if([parts.lastObject integerValue] != (NSInteger)nextChild ||
               nextChild >= [ancestors.lastObject[@"childCount"] unsignedIntegerValue]) return NO;
            childCounts[childCounts.count - 1] = @(nextChild + 1);
        }
        [paths addObject:path];
        [ancestors addObject:node];
        [childCounts addObject:@0];
    }
    if(complete)
    {
        for(NSUInteger index = 0; index < ancestors.count; index++)
            if(childCounts[index].unsignedIntegerValue != [ancestors[index][@"childCount"] unsignedIntegerValue]) return NO;
    }
    return YES;
}

static BOOL PGSnapshotValidFields(NSDictionary *fields, BOOL checkByteSize)
{
    if(!PGSnapshotExactKeys(fields, @[@"version", @"basis", @"generation", @"status", @"reasons", @"nodes"]) ||
       !PGSnapshotUnsignedInteger(fields[@"version"], 1) || [fields[@"version"] unsignedIntegerValue] != 1 ||
       ![fields[@"basis"] isEqual:@"public_snapshot"]) return NO;
    id generation = fields[@"generation"], status = fields[@"status"];
    id reasons = fields[@"reasons"], nodes = fields[@"nodes"];
    if(![generation isKindOfClass:NSString.class] || [generation length] == 0 || [generation length] > 96 ||
       ![status isKindOfClass:NSString.class] || ![reasons isKindOfClass:NSArray.class] ||
       ![nodes isKindOfClass:NSArray.class] || [nodes count] > PGSnapshotMaximumNodes) return NO;

    NSArray<NSString *> *allowedReasons;
    BOOL complete = [status isEqualToString:@"complete"];
    if(complete)
    {
        if([reasons count] != 0 || [nodes count] == 0) return NO;
        allowedReasons = @[];
    }
    else if([status isEqualToString:@"truncated"])
    {
        if([reasons count] == 0 || [nodes count] == 0) return NO;
        allowedReasons = @[@"node_limit", @"depth_limit", @"byte_limit"];
    }
    else if([status isEqualToString:@"unavailable"])
    {
        if([reasons count] != 1 || [nodes count] != 0) return NO;
        allowedReasons = @[@"transport_error", @"invalid_structure"];
    }
    else return NO;

    NSMutableSet<NSString *> *seenReasons = [NSMutableSet set];
    for(id reason in reasons)
    {
        if(![reason isKindOfClass:NSString.class] || ![allowedReasons containsObject:reason] ||
           [seenReasons containsObject:reason]) return NO;
        [seenReasons addObject:reason];
    }
    if(!PGSnapshotNodes(nodes, complete)) return NO;
    if(!checkByteSize) return YES;
    // Compact Foundation JSON is the byte-budget representation, including all
    // six fields, keys, escaping and UTF-8 encoding, not merely the node payload.
    NSData *serialized = [NSJSONSerialization dataWithJSONObject:fields options:0 error:NULL];
    return serialized != nil && serialized.length <= PGSnapshotMaximumBytes;
}

@interface PGSnapshotStructure ()
- (instancetype)initWithValidatedFields:(NSDictionary<NSString *, id> *)fields;
@end

@implementation PGSnapshotStructure
{
    NSDictionary<NSString *, id> *_fields;
}

+ (nullable instancetype)structureFromFields:(nullable id)fields
{
    @try
    {
        // Reject impossible shapes before expanding any shared string payloads.
        if(!PGSnapshotRawNumberTypes(fields) || !PGSnapshotValidFields(fields, NO)) return nil;
        // Every visited value occupies at least one byte in any valid JSON;
        // this also bounds work on oversized or cyclic non-JSON input.
        NSUInteger remaining = PGSnapshotMaximumBytes;
        NSDictionary *frozen = PGSnapshotFreeze(fields, 0, &remaining);
        if(!PGSnapshotValidFields(frozen, YES)) return nil;
        return [[self alloc] initWithValidatedFields:frozen];
    }
    @catch(NSException *exception)
    {
        (void)exception;
        return nil;
    }
}

+ (nullable instancetype)unavailableWithGeneration:(NSString *)generation reason:(NSString *)reason
{
    @try
    {
        if(generation == nil || reason == nil) return nil;
        return [self structureFromFields:@{@"version": @1, @"basis": @"public_snapshot",
            @"generation": generation, @"status": @"unavailable", @"reasons": @[reason], @"nodes": @[]}];
    }
    @catch(NSException *exception)
    {
        (void)exception;
        return nil;
    }
}

- (instancetype)initWithValidatedFields:(NSDictionary<NSString *, id> *)fields
{
    self = [super init];
    if(self != nil) _fields = fields;
    return self;
}

// Disable unchecked construction at runtime as well as in the public header.
- (instancetype)init { return nil; }
+ (instancetype)new { return nil; }
+ (BOOL)accessInstanceVariablesDirectly { return NO; }

- (NSDictionary<NSString *, id> *)fields { return _fields; }
- (NSString *)generation { return _fields[@"generation"]; }
- (NSString *)status { return _fields[@"status"]; }
- (NSArray<NSDictionary<NSString *, id> *> *)nodes { return _fields[@"nodes"]; }
- (NSArray<NSString *> *)reasons { return _fields[@"reasons"]; }
- (id)copyWithZone:(NSZone *)zone { return self; }

- (BOOL)isEqual:(id)object
{
    return object == self || ([object isKindOfClass:PGSnapshotStructure.class] &&
        [_fields isEqualToDictionary:[object fields]]);
}

- (NSUInteger)hash { return _fields.hash; }

@end
