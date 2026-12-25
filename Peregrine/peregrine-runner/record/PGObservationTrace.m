#import "PGObservationTrace.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"
#import "PGVisibilityEvidence.h"
#import "PGTreeIntegrity.h"
#import "PGSnapshotStructure.h"
#import "PGStepScreen.h"
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGOverlayGate.h"
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>
#import <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <string.h>
#include <unistd.h>
#include <sys/stat.h>

static const NSUInteger PGTraceFileLimit = 32 * 1024 * 1024;
static const NSUInteger PGTraceRecordLimit = 2 * 1024 * 1024;
static const NSUInteger PGTraceCountLimit = 20000;
static const NSUInteger PGTraceSegmentLimit = 8;
static const NSUInteger PGTraceManifestLimit = 256 * 1024;
static NSString * const PGTraceManifestName = @"peregrine-observations.manifest.json";
static NSString *PGTraceSegmentName(NSUInteger index)
{
    return index == 1 ? @"peregrine-observations.jsonl" :
        [NSString stringWithFormat:@"peregrine-observations-%04lu.jsonl", (unsigned long)index];
}
static NSString *PGTraceDigest(CC_SHA256_CTX context)
{
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &context);
    NSMutableString *digest = [NSMutableString stringWithCapacity:64];
    for(NSUInteger i = 0; i < sizeof(bytes); i++) [digest appendFormat:@"%02x", bytes[i]];
    return digest;
}
// Two task_id strings and one gap reason can each need six JSON bytes per
// UTF-16 unit. Reserve their worst case as well as the fixed tail envelopes.
static const NSUInteger PGTraceTailReserve = 4096 + 18 * 32768;
static const NSUInteger PGTraceStringLimit = 32768;
static const NSUInteger PGTraceNodeLimit = 5000;
static const NSUInteger PGTraceDepthLimit = 64;
// Two independent full-value slots, each <= the unchanged 2 MiB record limit,
// plus one raw structure slot <= 256 KiB. All retain expanded immutable values;
// a reference never creates another link to follow.
// Payload references stay within the run; the storage manifest contains no
// payload data and cannot supply a missing inline source.
static const NSUInteger PGTraceReuseMinimum = 1024;
static const NSUInteger PGTraceStructureReuseLimit = 256 * 1024;
static NSString * const PGTracePayloadCodec = @"previous_payload_v1";
// Node v1 had no enabled evidence. Keep only codec provenance on decoded v1
// objects so historical post-frame comparisons remain lossless; this metadata
// never enters the runtime model, identity hashes, or scene classification.
static char PGTraceLegacyNodeEncodingKey;
// V6 distinguishes omitted optional evidence from explicitly unknown (null).
// Keep wire provenance off the runtime identity, as with legacy v1 above.
static char PGTraceOwnershipOptionalKeys;

// This join applies to a PGStepSnapshot's raw-read action nodes, never a mixed
// screen's optional pixel/cache nodes. A raw context is independent diagnostic
// evidence; no modal/z-order or injection permission follows from it.
static BOOL PGTraceStructureJoins(PGSnapshotStructure *structure,NSArray<PGElementNode *> *nodes)
{
    if(structure==nil) return YES;
    NSMutableSet *paths=[NSMutableSet new];
    for(NSDictionary *record in structure.nodes) [paths addObject:record[@"path"]];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(node.ownership==nil) continue;
        if(![node.ownership isKindOfClass:PGNodeOwnership.class]) return NO;
        NSDictionary *ownership=node.ownership.fields;
        if(![ownership[@"generation"] isEqual:structure.generation]) return NO;
        if([structure.status isEqual:@"complete"] && ![paths containsObject:ownership[@"path"]]) return NO;
    }
    return YES;
}

// Qualification paths are source-local joins, never identity hash material.
// Reject ambiguous paths even when one duplicate happens to be a StaticText.
static BOOL PGTraceBodyTextPaths(id paths, NSArray<PGElementNode *> *nodes)
{
    if(![paths isKindOfClass:NSArray.class] || [paths count] > PGTraceNodeLimit) return NO;
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *eligible = [NSMutableSet set], *seen = [NSMutableSet set];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(node.path.length == 0) continue;
        counts[node.path] = @([counts[node.path] unsignedIntegerValue] + 1);
        if([node.type isEqual:@"StaticText"] && !node.clickable && !node.interactive) [eligible addObject:node.path];
    }
    for(id path in paths)
    {
        if(![path isKindOfClass:NSString.class] || [path length] == 0 || [path length] > PGTraceStringLimit ||
           [seen containsObject:path] || [counts[path] unsignedIntegerValue] != 1 || ![eligible containsObject:path]) return NO;
        [seen addObject:path];
    }
    return YES;
}

static BOOL PGTraceBoolean(id value)
{
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL PGTraceNumber(id value)
{
    return [value isKindOfClass:NSNumber.class] && !PGTraceBoolean(value) && isfinite([value doubleValue]);
}

static BOOL PGTraceInteger(id value)
{
    if(!PGTraceNumber(value)) return NO;
    const char *type = [value objCType];
    return type && type[0] && strchr("cCsSiIlLqQ", type[0]) &&
        [value compare:@(NSIntegerMin)] != NSOrderedAscending &&
        [value compare:@(NSIntegerMax)] != NSOrderedDescending;
}

static BOOL PGTraceString(id value)
{
    return [value isKindOfClass:NSString.class] && [value length] <= PGTraceStringLimit;
}

static BOOL PGTraceNullableString(id value)
{
    return value == NSNull.null || PGTraceString(value);
}

static NSDictionary *PGTraceRejected(NSString *reason)
{
    return @{@"complete": @NO, @"reason": reason ?: @"invalid_input"};
}

static BOOL PGTraceSpend(NSUInteger *remaining, NSUInteger count, NSString **reason)
{
    if(count > *remaining)
    {
        if(reason) *reason = @"record_size_budget";
        return NO;
    }
    *remaining -= count;
    return YES;
}

// Copy synchronously, before the caller can mutate its input. The lower-bound
// byte accounting bounds work/allocation; the serialized byte count is final.
// A separate JSON depth limit accommodates 64 node levels (arrays + objects).
static id PGTraceCopyJSON(id value, NSUInteger depth, NSUInteger *remaining, NSString **reason)
{
    if(depth > 256)
    {
        if(reason) *reason = @"json_depth_or_cycle";
        return nil;
    }
    if([value isKindOfClass:NSString.class])
    {
        if(!PGTraceString(value))
        {
            if(reason) *reason = @"string_budget";
            return nil;
        }
        if(!PGTraceSpend(remaining, [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 2, reason)) return nil;
        return [value copy];
    }
    if(value == NSNull.null)
        return PGTraceSpend(remaining, 4, reason) ? value : nil;
    if([value isKindOfClass:NSNumber.class])
    {
        if(!PGTraceBoolean(value) && !PGTraceNumber(value))
        {
            if(reason) *reason = @"nonfinite_number";
            return nil;
        }
        return PGTraceSpend(remaining, 1, reason) ? [value copy] : nil;
    }
    if([value isKindOfClass:NSArray.class])
    {
        if(!PGTraceSpend(remaining, 2 + [value count], reason)) return nil;
        NSMutableArray *copy = [NSMutableArray array];
        for(id child in value)
        {
            id frozen = PGTraceCopyJSON(child, depth + 1, remaining, reason);
            if(!frozen) return nil;
            [copy addObject:frozen];
        }
        return [copy copy];
    }
    if([value isKindOfClass:NSDictionary.class])
    {
        if(!PGTraceSpend(remaining, 2 + 2 * [value count], reason)) return nil;
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for(id key in value)
        {
            if(![key isKindOfClass:NSString.class])
            {
                if(reason) *reason = @"nonstring_key";
                return nil;
            }
            NSString *frozenKey = PGTraceCopyJSON(key, depth + 1, remaining, reason);
            if(!frozenKey) return nil;
            id frozen = PGTraceCopyJSON(value[key], depth + 1, remaining, reason);
            if(!frozen) return nil;
            copy[frozenKey] = frozen;
        }
        return [copy copy];
    }
    if(reason) *reason = @"non_json_value";
    return nil;
}

static NSDictionary *PGTraceFreeze(id value, NSString **reason)
{
    if(![value isKindOfClass:NSDictionary.class])
    {
        if(reason) *reason = @"expected_dictionary";
        return nil;
    }
    NSUInteger remaining = PGTraceRecordLimit;
    NSDictionary *copy = PGTraceCopyJSON(value, 0, &remaining, reason);
    if(!copy) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:copy options:0 error:NULL];
    if(!data || data.length + 1 > PGTraceRecordLimit)
    {
        if(reason) *reason = data ? @"record_size_budget" : @"invalid_json";
        return nil;
    }
    return copy;
}

// Recognize our codec's rejection marker even inside an otherwise opaque kind.
// This does not assign any meaning to event kinds or to business decisions.
static NSString *PGTraceCodecRejection(id value)
{
    if([value isKindOfClass:NSDictionary.class])
    {
        if([value count] == 2 && PGTraceBoolean(value[@"complete"]) &&
           ![value[@"complete"] boolValue] && PGTraceString(value[@"reason"])) return value[@"reason"];
        for(id key in value)
        {
            NSString *reason = PGTraceCodecRejection(value[key]);
            if(reason) return reason;
        }
    }
    else if([value isKindOfClass:NSArray.class])
    {
        for(id child in value)
        {
            NSString *reason = PGTraceCodecRejection(child);
            if(reason) return reason;
        }
    }
    return nil;
}

static BOOL PGTraceKeys(id value, NSArray<NSString *> *keys)
{
    if(![value isKindOfClass:NSDictionary.class] || [value count] != keys.count) return NO;
    for(NSString *key in keys) if(value[key] == nil) return NO;
    return YES;
}

static BOOL PGTraceTuple(id value, NSUInteger count, BOOL integers)
{
    if(![value isKindOfClass:NSArray.class] || [value count] != count) return NO;
    for(id number in value)
        if(integers ? !PGTraceInteger(number) : !PGTraceNumber(number)) return NO;
    return YES;
}

static id PGTraceStringField(id value, NSUInteger *remaining, NSString **reason)
{
    if(value == nil) return NSNull.null;
    if(!PGTraceString(value))
    {
        if(reason) *reason = @"invalid_string_or_string_budget";
        return nil;
    }
    return PGTraceCopyJSON(value, 0, remaining, reason);
}

static id PGTraceEncodeNodes(id nodes, NSUInteger depth, NSUInteger *count,
                             NSUInteger *remaining, NSString **reason)
{
    if(nodes == nil) return NSNull.null;
    if(![nodes isKindOfClass:NSArray.class])
    {
        if(reason) *reason = @"invalid_nodes";
        return nil;
    }
    if([nodes count] && (depth > PGTraceDepthLimit || [nodes count] > PGTraceNodeLimit - *count))
    {
        if(reason) *reason = depth > PGTraceDepthLimit ? @"node_depth_budget" : @"node_count_budget";
        return nil;
    }
    NSMutableArray *output = [NSMutableArray array];
    for(id input in nodes)
    {
        if(![input isKindOfClass:PGElementNode.class] || *count >= PGTraceNodeLimit)
        {
            if(reason) *reason = @"invalid_node_or_node_count_budget";
            return nil;
        }
        *count += 1;
        PGElementNode *node = input;
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        NSArray *values = @[node.type ?: NSNull.null, node.identifier ?: NSNull.null,
            node.label ?: NSNull.null, node.value ?: NSNull.null,
            node.controller ?: NSNull.null, node.path ?: NSNull.null];
        NSArray *names = @[@"type", @"identifier", @"label", @"value", @"controller", @"path"];
        for(NSUInteger i = 0; i < names.count; i++)
        {
            id value = values[i] == NSNull.null ? NSNull.null : PGTraceStringField(values[i], remaining, reason);
            if(!value) return nil;
            fields[names[i]] = value;
        }
        PGElementRect rect = node.rect;
        fields[@"rect"] = @[@(rect.left), @(rect.top), @(rect.width), @(rect.height)];
        fields[@"visible"] = @(node.visible);
        fields[@"interactive"] = @(node.interactive);
        fields[@"clickable"] = @(node.clickable);
        fields[@"scrollable"] = @(node.scrollable);
        fields[@"sheet"] = @(node.sheet);
        if(node.enabled != nil && !PGTraceBoolean(node.enabled))
        {
            if(reason) *reason = @"invalid_node_enabled";
            return nil;
        }
        // Fresh nodes, including unknown evidence, always declare v2. A legacy
        // node may retain v1 only while it still has no newly supplied evidence.
        if(!objc_getAssociatedObject(node, &PGTraceLegacyNodeEncodingKey) || node.enabled != nil)
        {
            fields[@"nodeVersion"] = @2;
            fields[@"enabled"] = node.enabled ?: NSNull.null;
        }
        if(node.geometry != nil)
        {
            if(![node.geometry isKindOfClass:PGElementGeometry.class] || ![node.geometry matchesRect:node.rect])
            { if(reason) *reason = @"invalid_node_geometry"; return nil; }
            fields[@"nodeVersion"] = @3;
            fields[@"enabled"] = node.enabled ?: NSNull.null;
            fields[@"geometry"] = node.geometry.fields;
        }
        if(node.hitTest != nil)
        {
            if(![node.hitTest isKindOfClass:PGHitTestEvidence.class] || ![node.hitTest matchesGeometry:node.geometry])
            { if(reason) *reason = @"invalid_node_hit_test"; return nil; }
            fields[@"nodeVersion"] = @4;
            fields[@"hit_test"] = node.hitTest.fields;
        }
        if(node.visibility != nil)
        {
            if(![node.visibility isKindOfClass:PGVisibilityEvidence.class] || !node.visibility.isValid)
            { if(reason) *reason = @"invalid_node_visibility"; return nil; }
            NSDictionary *visibility = node.visibility.fields;
            if([PGVisibilityEvidence evidenceFromFields:visibility] == nil)
            { if(reason) *reason = @"invalid_node_visibility"; return nil; }
            // Only explicit source capability upgrades the node schema. Missing
            // geometry/hit evidence stays null; it is never a positive result.
            fields[@"nodeVersion"] = @5;
            fields[@"enabled"] = node.enabled ?: NSNull.null;
            fields[@"visibility"] = visibility;
            fields[@"geometry"] = fields[@"geometry"] ?: NSNull.null;
            fields[@"hit_test"] = fields[@"hit_test"] ?: NSNull.null;
        }
        if(node.ownership != nil)
        {
            if(![node.ownership isKindOfClass:PGNodeOwnership.class] ||
               [PGNodeOwnership ownershipFromFields:node.ownership.fields] == nil)
            { if(reason) *reason = @"invalid_node_ownership"; return nil; }
            id ownershipFields = PGTraceCopyJSON(node.ownership.fields, 0, remaining, reason);
            if(!ownershipFields) return nil;
            fields[@"nodeVersion"] = @6;
            fields[@"enabled"] = node.enabled ?: NSNull.null;
            fields[@"ownership"] = ownershipFields;
            NSArray *originalKeys = objc_getAssociatedObject(node, &PGTraceOwnershipOptionalKeys);
            for(NSString *key in @[@"geometry", @"hit_test", @"visibility"])
            {
                if(fields[key] == nil) fields[key] = NSNull.null;
                if(fields[key] == NSNull.null && originalKeys != nil && ![originalKeys containsObject:key])
                    [fields removeObjectForKey:key];
            }
        }
        id children = PGTraceEncodeNodes(node.children, depth + 1, count, remaining, reason);
        if(!children) return nil;
        fields[@"children"] = children;
        [output addObject:[fields copy]];
    }
    return [output copy];
}

static BOOL PGTraceDecodeNodes(id fields, NSUInteger depth, NSUInteger *count,
                               NSArray<PGElementNode *> **result, NSString **reason)
{
    if(fields == NSNull.null) { *result = nil; return YES; }
    if(![fields isKindOfClass:NSArray.class] ||
       ([fields count] && (depth > PGTraceDepthLimit || [fields count] > PGTraceNodeLimit - *count)))
    {
        if(reason) *reason = @"invalid_nodes_or_node_budget";
        return NO;
    }
    NSMutableArray *nodes = [NSMutableArray array];
    for(id node in fields)
    {
        NSArray *legacyKeys = @[@"type", @"identifier", @"label", @"value", @"controller", @"path", @"rect",
            @"visible", @"interactive", @"clickable", @"scrollable", @"sheet", @"children"];
        BOOL versioned = [node isKindOfClass:NSDictionary.class] && (node[@"nodeVersion"] != nil || node[@"enabled"] != nil);
        NSArray *keys = versioned ? [legacyKeys arrayByAddingObjectsFromArray:@[@"nodeVersion", @"enabled"]] : legacyKeys;
        BOOL ownership = versioned && PGTraceInteger(node[@"nodeVersion"]) && [node[@"nodeVersion"] integerValue] == 6;
        BOOL visibility = ownership || (versioned && PGTraceInteger(node[@"nodeVersion"]) && [node[@"nodeVersion"] integerValue] == 5);
        BOOL hitTest = visibility || (versioned && PGTraceInteger(node[@"nodeVersion"]) && [node[@"nodeVersion"] integerValue] == 4);
        BOOL geometric = versioned && PGTraceInteger(node[@"nodeVersion"]) && ([node[@"nodeVersion"] integerValue] == 3 || hitTest);
        if(geometric && (!ownership || node[@"geometry"] != nil)) keys = [keys arrayByAddingObject:@"geometry"];
        if(hitTest && (!ownership || node[@"hit_test"] != nil)) keys = [keys arrayByAddingObject:@"hit_test"];
        if(visibility && (!ownership || node[@"visibility"] != nil)) keys = [keys arrayByAddingObject:@"visibility"];
        if(ownership) keys = [keys arrayByAddingObject:@"ownership"];
        if(*count >= PGTraceNodeLimit || !PGTraceKeys(node, keys))
        {
            if(reason) *reason = @"invalid_node_fields_or_node_budget";
            return NO;
        }
        if(versioned && (!PGTraceInteger(node[@"nodeVersion"]) || (![node[@"nodeVersion"] isEqual:@2] && !geometric) ||
            (node[@"enabled"] != NSNull.null && !PGTraceBoolean(node[@"enabled"]))))
        {
            if(reason) *reason = @"invalid_node_version_or_enabled";
            return NO;
        }
        *count += 1;
        for(NSString *key in @[@"type", @"identifier", @"label", @"value", @"controller", @"path"])
            if(!PGTraceNullableString(node[key])) { if(reason) *reason = @"invalid_node_string"; return NO; }
        for(NSString *key in @[@"visible", @"interactive", @"clickable", @"scrollable", @"sheet"])
            if(!PGTraceBoolean(node[key])) { if(reason) *reason = @"invalid_node_boolean"; return NO; }
        if(!PGTraceTuple(node[@"rect"], 4, YES)) { if(reason) *reason = @"invalid_node_rect"; return NO; }
        NSArray *children = nil;
        if(!PGTraceDecodeNodes(node[@"children"], depth + 1, count, &children, reason)) return NO;
        PGElementNode *decoded = [[PGElementNode alloc] init];
        decoded.type = node[@"type"] == NSNull.null ? nil : node[@"type"];
        decoded.identifier = node[@"identifier"] == NSNull.null ? nil : node[@"identifier"];
        decoded.label = node[@"label"] == NSNull.null ? nil : node[@"label"];
        decoded.value = node[@"value"] == NSNull.null ? nil : node[@"value"];
        decoded.controller = node[@"controller"] == NSNull.null ? nil : node[@"controller"];
        decoded.path = node[@"path"] == NSNull.null ? nil : node[@"path"];
        NSArray *rect = node[@"rect"];
        decoded.rect = (PGElementRect){[rect[0] integerValue], [rect[1] integerValue],
            [rect[2] integerValue], [rect[3] integerValue]};
        if(geometric && (!visibility || (node[@"geometry"] != nil && node[@"geometry"] != NSNull.null)))
        {
            decoded.geometry = [PGElementGeometry geometryFromFields:node[@"geometry"]];
            if(decoded.geometry == nil || ![decoded.geometry matchesRect:decoded.rect])
            { if(reason) *reason = @"invalid_node_geometry"; return NO; }
        }
        if(hitTest && (!visibility || (node[@"hit_test"] != nil && node[@"hit_test"] != NSNull.null)))
        {
            decoded.hitTest = [PGHitTestEvidence evidenceFromFields:node[@"hit_test"] geometry:decoded.geometry];
            if(decoded.hitTest == nil) { if(reason) *reason = @"invalid_node_hit_test"; return NO; }
        }
        if(visibility && (!ownership || (node[@"visibility"] != nil && node[@"visibility"] != NSNull.null)))
        {
            decoded.visibility = [PGVisibilityEvidence evidenceFromFields:node[@"visibility"]];
            if(decoded.visibility == nil) { if(reason) *reason = @"invalid_node_visibility"; return NO; }
        }
        if(ownership)
        {
            decoded.ownership = [PGNodeOwnership ownershipFromFields:node[@"ownership"]];
            if(decoded.ownership == nil) { if(reason) *reason = @"invalid_node_ownership"; return NO; }
            NSMutableArray *optionalKeys = [NSMutableArray array];
            for(NSString *key in @[@"geometry", @"hit_test", @"visibility"])
                if(node[key] != nil) [optionalKeys addObject:key];
            objc_setAssociatedObject(decoded, &PGTraceOwnershipOptionalKeys, [optionalKeys copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        decoded.visible = [node[@"visible"] boolValue];
        decoded.interactive = [node[@"interactive"] boolValue];
        decoded.clickable = [node[@"clickable"] boolValue];
        decoded.scrollable = [node[@"scrollable"] boolValue];
        decoded.sheet = [node[@"sheet"] boolValue];
        decoded.enabled = versioned && node[@"enabled"] != NSNull.null ? node[@"enabled"] : nil;
        if(!versioned) objc_setAssociatedObject(decoded, &PGTraceLegacyNodeEncodingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        decoded.children = children;
        [nodes addObject:decoded];
    }
    *result = [nodes copy];
    return YES;
}

static void PGTraceError(NSError **error, NSString *reason)
{
    if(error) *error = [NSError errorWithDomain:@"PGObservationTrace" code:1
        userInfo:@{NSLocalizedDescriptionKey: reason ?: @"Invalid or incomplete diagnostic input"}];
}

// File budgets are checked before allocation. Do not follow links or accept
// devices/FIFOs; manifests can only name the eight fixed siblings below.
static NSData *PGTraceReadFile(NSString *path, NSUInteger limit, NSError **error)
{
    int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    struct stat status;
    if(descriptor < 0) { PGTraceError(error, @"missing_or_unreadable_trace_file"); return nil; }
    if(fstat(descriptor, &status) != 0 || !S_ISREG(status.st_mode) || status.st_size <= 0 ||
       (unsigned long long)status.st_size > limit)
    { close(descriptor); PGTraceError(error, @"trace_file_type_or_size_budget"); return nil; }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)status.st_size];
    NSUInteger offset = 0;
    while(offset < data.length)
    {
        ssize_t count = read(descriptor, (char *)data.mutableBytes + offset, data.length - offset);
        if(count < 0 && errno == EINTR) continue;
        if(count <= 0) break;
        offset += (NSUInteger)count;
    }
    char tail; ssize_t extra;
    do { extra = read(descriptor, &tail, 1); } while(extra < 0 && errno == EINTR);
    close(descriptor);
    if(offset != data.length || extra != 0) { PGTraceError(error, @"trace_file_changed_during_read"); return nil; }
    return data;
}

// NSJSONSerialization accepts repeated object keys. Reject them before it can
// discard one value, including keys spelled with equivalent Unicode escapes.
static id PGTraceReadJSON(NSData *data, NSError **error)
{
    const unsigned char *bytes = data.bytes;
    NSMutableArray<NSMutableDictionary *> *stack = [NSMutableArray array];
    for(NSUInteger i = 0; i < data.length; i++)
    {
        unsigned char value = bytes[i];
        if(value == '"')
        {
            NSUInteger start = i;
            BOOL closed = NO;
            while(++i < data.length)
            {
                if(bytes[i] == '\\') { i++; continue; }
                if(bytes[i] == '"') { closed = YES; break; }
            }
            if(!closed) { PGTraceError(error, @"invalid_json_string"); return nil; }
            NSMutableDictionary *context = stack.lastObject;
            if([context[@"key"] boolValue])
            {
                NSData *token = [NSData dataWithBytes:bytes + start length:i - start + 1];
                id key = [NSJSONSerialization JSONObjectWithData:token options:NSJSONReadingFragmentsAllowed error:error];
                NSMutableSet *seen = context[@"seen"];
                if(![key isKindOfClass:NSString.class] || [seen containsObject:key])
                { PGTraceError(error, @"duplicate_or_invalid_json_key"); return nil; }
                [seen addObject:key]; context[@"key"] = @NO;
            }
        }
        else if(value == '{' || value == '[')
        {
            if(stack.count >= 256) { PGTraceError(error, @"json_depth_budget"); return nil; }
            [stack addObject:value == '{' ? [@{@"seen": [NSMutableSet set], @"key": @YES} mutableCopy] : [NSMutableDictionary dictionary]];
        }
        else if(value == '}' || value == ']')
        {
            if(!stack.count) { PGTraceError(error, @"invalid_json_nesting"); return nil; }
            [stack removeLastObject];
        }
        else if(value == ',' && stack.lastObject[@"seen"]) stack.lastObject[@"key"] = @YES;
    }
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:error];
}

static BOOL PGTraceValidManifest(id manifest)
{
    if(!PGTraceKeys(manifest, @[@"trace_storage_version", @"task_id", @"run_id", @"complete", @"records", @"segments"]) ||
       !PGTraceInteger(manifest[@"trace_storage_version"]) || [manifest[@"trace_storage_version"] integerValue] != 1 ||
       !PGTraceString(manifest[@"task_id"]) || ![manifest[@"task_id"] length] ||
       !PGTraceString(manifest[@"run_id"]) || ![manifest[@"run_id"] length] || [manifest[@"run_id"] length] > 128 ||
       !PGTraceBoolean(manifest[@"complete"]) || !PGTraceInteger(manifest[@"records"]) ||
       ![manifest[@"segments"] isKindOfClass:NSArray.class]) return NO;
    NSArray *segments = manifest[@"segments"];
    if(segments.count == 0 || segments.count > PGTraceSegmentLimit) return NO;
    NSUInteger total = 0;
    for(NSUInteger i = 0; i < segments.count; i++)
    {
        NSDictionary *segment = segments[i];
        if(!PGTraceKeys(segment, @[@"name", @"bytes", @"records", @"first_sequence", @"last_sequence", @"sha256"]) ||
           ![segment[@"name"] isEqual:PGTraceSegmentName(i + 1)]) return NO;
        for(NSString *key in @[@"bytes", @"records", @"first_sequence", @"last_sequence"])
            if(!PGTraceInteger(segment[key]) || [segment[key] integerValue] <= 0) return NO;
        NSUInteger count = [segment[@"records"] unsignedIntegerValue];
        if([segment[@"bytes"] unsignedIntegerValue] > PGTraceFileLimit || count > PGTraceCountLimit ||
           [segment[@"first_sequence"] unsignedIntegerValue] != total + 1 ||
           [segment[@"last_sequence"] unsignedIntegerValue] != total + count) return NO;
        id digest = segment[@"sha256"];
        if(![digest isKindOfClass:NSString.class] || [digest length] != 64 ||
           [digest rangeOfCharacterFromSet:[[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet]].location != NSNotFound) return NO;
        total += count;
    }
    return [manifest[@"records"] unsignedIntegerValue] == total;
}

// Canonical bytes preserve boolean/number distinctions and compare the entire
// payload, including provenance, timestamps, optional/null fields and nodes.
static NSData *PGTraceReusableBytes(id value, BOOL allInlineSources)
{
    if(![value isKindOfClass:NSDictionary.class] || !PGTraceBoolean(value[@"complete"]) ||
       ![value[@"complete"] boolValue] || PGTraceCodecRejection(value)) return nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:NULL];
    // New-capability streams seed EVERY complete inline container. The size
    // minimum only controls whether the writer emits a worthwhile reference;
    // rendering differences must never select different source sequences.
    return (allInlineSources || data.length >= PGTraceReuseMinimum) &&
        data.length + 1 <= PGTraceRecordLimit ? data : nil;
}

// A rendering-independent upper bound determines raw-slot eligibility. Number
// renderings (1 versus 1.0) and optional JSON escapes must not change sources.
static BOOL PGTraceStructureCost(id value, NSUInteger depth, NSUInteger *remaining)
{
    if(depth > PGTraceDepthLimit) return NO;
    if([value isKindOfClass:NSString.class])
    {
        NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
        if(!utf8 || !PGTraceSpend(remaining, 2, NULL) || !PGTraceSpend(remaining, utf8.length, NULL)) return NO;
        for(NSUInteger index = 0; index < [value length]; index++)
        {
            unichar character = [value characterAtIndex:index];
            NSUInteger extra = character <= 31 ? 5 :
                (character == '"' || character == '\\' || character == '/') ? 1 :
                (character == 0x2028 || character == 0x2029) ? 3 : 0;
            if(!PGTraceSpend(remaining, extra, NULL)) return NO;
        }
        return YES;
    }
    if(value == NSNull.null) return PGTraceSpend(remaining, 4, NULL);
    if(PGTraceBoolean(value)) return PGTraceSpend(remaining, 5, NULL);
    if(PGTraceNumber(value))
    {
        if([value compare:@(-9007199254740991LL)] == NSOrderedAscending ||
           [value compare:@(9007199254740991LL)] == NSOrderedDescending) return NO;
        return PGTraceSpend(remaining, 64, NULL);
    }
    if([value isKindOfClass:NSArray.class])
    {
        NSUInteger count = [value count];
        if(!PGTraceSpend(remaining, 2, NULL) || (count && !PGTraceSpend(remaining, count - 1, NULL))) return NO;
        for(id child in value)
            if(!PGTraceStructureCost(child, depth + 1, remaining)) return NO;
        return YES;
    }
    if([value isKindOfClass:NSDictionary.class])
    {
        NSUInteger count = [value count];
        if(!PGTraceSpend(remaining, 2, NULL) || (count && !PGTraceSpend(remaining, count - 1, NULL)) ||
           !PGTraceSpend(remaining, count, NULL)) return NO;
        for(id key in value)
            if(![key isKindOfClass:NSString.class] || !PGTraceStructureCost(key, depth + 1, remaining) ||
               !PGTraceStructureCost(value[key], depth + 1, remaining)) return NO;
        return YES;
    }
    return NO;
}

// Transport treats raw structure as opaque JSON. Semantic structure validation
// stays in screenFromFrame/snapshotFromFields, not in reference expansion.
static NSData *PGTraceReusableStructureBytes(id parent)
{
    if(![parent isKindOfClass:NSDictionary.class] || !PGTraceBoolean(parent[@"complete"]) ||
       ![parent[@"complete"] boolValue] || PGTraceCodecRejection(parent)) return nil;
    id value = parent[@"snapshotStructure"];
    if(![value isKindOfClass:NSDictionary.class]) return nil;
    NSUInteger remaining = PGTraceStructureReuseLimit;
    if(!PGTraceStructureCost(value, 0, &remaining) ||
       PGTraceStructureReuseLimit - remaining < PGTraceReuseMinimum) return nil;
    return [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:NULL];
}

@interface PGObservationTrace ()
@property (nonatomic, copy, readwrite) NSString *filePath;
@property (nonatomic, assign, readwrite) BOOL complete;
@property (nonatomic, copy, readwrite, nullable) NSString *lastGateCallID;
@end

@implementation PGObservationTraceReader
{
    NSUInteger _sequence;
    NSUInteger _recordLimit;
    NSInteger _version;
    NSString *_taskID, *_runID;
    BOOL _ended, _failed;
    BOOL _structurePayload;
    NSMutableDictionary<NSString *, NSDictionary *> *_sources;
    NSDictionary *_structureSource;
}

+ (NSArray<NSDictionary *> *)recordsFromFile:(NSString *)path error:(NSError **)error
{
    NSError *failure = nil;
    @try {
        NSString *directory = path.stringByDeletingLastPathComponent;
        NSString *manifestPath = [directory stringByAppendingPathComponent:PGTraceManifestName];
        struct stat status;
        BOOL multipart = [path.lastPathComponent isEqual:PGTraceSegmentName(1)] &&
            lstat(manifestPath.fileSystemRepresentation, &status) == 0;
        NSDictionary *manifest = nil;
        if(multipart)
        {
            NSData *bytes = PGTraceReadFile(manifestPath, PGTraceManifestLimit, &failure);
            manifest = bytes ? PGTraceReadJSON(bytes, &failure) : nil;
            if(!PGTraceValidManifest(manifest) || ![path.lastPathComponent isEqual:PGTraceSegmentName(1)])
            { PGTraceError(&failure, @"invalid_segment_manifest"); return nil; }
        }
        NSArray *segments = multipart ? manifest[@"segments"] : @[@{@"name": path.lastPathComponent}];
        PGObservationTraceReader *decoder = [self new];
        decoder->_recordLimit = multipart ? PGTraceCountLimit * PGTraceSegmentLimit : PGTraceCountLimit;
        NSMutableArray *records = [NSMutableArray array];
        NSDictionary *footer = nil;
        for(NSDictionary *segment in segments)
        {
            @autoreleasepool {
            NSData *data = PGTraceReadFile([directory stringByAppendingPathComponent:segment[@"name"]], PGTraceFileLimit, &failure);
            if(!data) return nil;
            if(multipart)
            {
                CC_SHA256_CTX digest; CC_SHA256_Init(&digest); CC_SHA256_Update(&digest, data.bytes, (CC_LONG)data.length);
                if(data.length != [segment[@"bytes"] unsignedIntegerValue] || ![PGTraceDigest(digest) isEqual:segment[@"sha256"]])
                { PGTraceError(&failure, @"segment_size_or_digest_mismatch"); return nil; }
            }
            const unsigned char *bytes = data.bytes;
            NSUInteger start = 0, count = 0;
            for(NSUInteger cursor = 0; cursor < data.length; cursor++)
            {
                if(bytes[cursor] != '\n') continue;
                @autoreleasepool {
                NSUInteger length = cursor - start;
                if(length == 0 || length + 1 > PGTraceRecordLimit || ++count > PGTraceCountLimit)
                { PGTraceError(&failure, @"empty_record_or_segment_record_budget"); return nil; }
                NSData *line = [NSData dataWithBytes:bytes + start length:length]; start = cursor + 1;
                NSDictionary *wire = PGTraceReadJSON(line, &failure);
                NSDictionary *logical = [decoder decodeRecord:wire error:&failure];
                if(!logical) return nil;
                if(records.count == 0)
                {
                    NSDictionary *payload = wire[@"payload"];
                    BOOL declaration = payload[@"storage_version"] != nil || payload[@"segment_manifest"] != nil;
                    if(declaration != multipart || (multipart &&
                       (![wire[@"trace_version"] isEqual:@2] || !PGTraceInteger(payload[@"storage_version"]) ||
                        [payload[@"storage_version"] integerValue] != 1 || ![payload[@"segment_manifest"] isEqual:PGTraceManifestName])))
                    { PGTraceError(&failure, @"missing_manifest_or_storage_declaration"); return nil; }
                }
                if(multipart && (![wire[@"task_id"] isEqual:manifest[@"task_id"]] || ![wire[@"run_id"] isEqual:manifest[@"run_id"]] ||
                    [wire[@"sequence"] unsignedIntegerValue] != [segment[@"first_sequence"] unsignedIntegerValue] + count - 1))
                { PGTraceError(&failure, @"segment_run_task_or_sequence_mismatch"); return nil; }
                if([logical[@"kind"] isEqual:@"trace_end"]) footer = logical[@"payload"];
                [records addObject:logical];
                }
            }
            if(start != data.length || (multipart && count != [segment[@"records"] unsignedIntegerValue]))
            { PGTraceError(&failure, @"partial_record_or_segment_count_mismatch"); return nil; }
            }
        }
        if(!decoder->_ended) { PGTraceError(&failure, @"missing_footer"); return nil; }
        if(multipart && (!PGTraceBoolean(footer[@"complete"]) || ![footer[@"complete"] isEqual:manifest[@"complete"]] ||
            records.count != [manifest[@"records"] unsignedIntegerValue]))
        { PGTraceError(&failure, @"storage_completion_or_record_count_mismatch"); return nil; }
        return [records copy];
    } @catch(NSException *exception) { PGTraceError(&failure, @"trace_file_decoding_exception"); return nil; }
    @finally { if(error) *error = failure; }
}

- (NSDictionary *)decodeRecord:(id)record error:(NSError **)error
{
    @try {
        NSString *reason = nil;
        NSDictionary *frozen = PGTraceFreeze(record, &reason);
        if(_failed || _ended || !frozen || _sequence >= (_recordLimit ?: PGTraceCountLimit) ||
           !PGTraceInteger(frozen[@"sequence"]) || [frozen[@"sequence"] unsignedIntegerValue] != _sequence + 1 ||
           !PGTraceInteger(frozen[@"trace_version"]) ||
           !PGTraceString(frozen[@"task_id"]) || ![frozen[@"task_id"] length] ||
           !PGTraceString(frozen[@"kind"]) || ![frozen[@"kind"] length] ||
           !PGTraceNumber(frozen[@"uptime"]) || [frozen[@"uptime"] doubleValue] < 0 ||
           ![frozen[@"payload"] isKindOfClass:NSDictionary.class])
        { PGTraceError(error, @"invalid_transport_envelope_or_sequence"); _failed = YES; return nil; }
        NSInteger version = [frozen[@"trace_version"] integerValue];
        BOOL first = _sequence == 0;
        NSString *kind = frozen[@"kind"];
        NSDictionary *payload = frozen[@"payload"];
        if((payload[@"storage_version"] || payload[@"segment_manifest"]) &&
           (!first || version != 2 || !PGTraceInteger(payload[@"storage_version"]) ||
            [payload[@"storage_version"] integerValue] != 1 || ![payload[@"segment_manifest"] isEqual:PGTraceManifestName]))
        { PGTraceError(error, @"invalid_storage_declaration"); _failed = YES; return nil; }
        if(payload[@"structure_payload_version"] &&
           (!first || version != 2 || !PGTraceInteger(payload[@"structure_payload_version"]) ||
            [payload[@"structure_payload_version"] integerValue] != 1))
        { PGTraceError(error, @"invalid_structure_payload_declaration"); _failed = YES; return nil; }
        if((version != 1 && version != 2) || (!first && version != _version) ||
           (first ? ![kind isEqual:@"trace_header"] : [kind isEqual:@"trace_header"]) ||
           (!first && ![frozen[@"task_id"] isEqual:_taskID]))
        { PGTraceError(error, @"mixed_transport_version_task_or_header"); _failed = YES; return nil; }
        if(first && (!PGTraceInteger(payload[@"trace_version"]) || [payload[@"trace_version"] integerValue] != version ||
                     ![payload[@"taskID"] isEqual:frozen[@"task_id"]]))
        { PGTraceError(error, @"invalid_transport_header"); _failed = YES; return nil; }
        if([kind isEqual:@"trace_end"] && (!PGTraceBoolean(payload[@"complete"]) ||
           (payload[@"rejected_records"] && (!PGTraceInteger(payload[@"rejected_records"]) ||
            [payload[@"rejected_records"] integerValue] < 0))))
        { PGTraceError(error, @"invalid_transport_footer"); _failed = YES; return nil; }
        if(version == 1)
        {
            if(frozen[@"run_id"] || frozen[@"payload_references"] || frozen[@"structure_references"] || payload[@"payload_codec"])
            { PGTraceError(error, @"references_require_v2"); _failed = YES; return nil; }
        }
        else
        {
            NSArray *keys = @[@"sequence", @"trace_version", @"task_id", @"run_id", @"kind", @"uptime", @"payload"];
            if(frozen[@"payload_references"]) keys = [keys arrayByAddingObject:@"payload_references"];
            if(frozen[@"structure_references"]) keys = [keys arrayByAddingObject:@"structure_references"];
            if(!PGTraceKeys(frozen, keys) || !PGTraceString(frozen[@"run_id"]) ||
               ![frozen[@"run_id"] length] || [frozen[@"run_id"] length] > 128 ||
               (!first && ![frozen[@"run_id"] isEqual:_runID]) ||
               (first && ![payload[@"payload_codec"] isEqual:PGTracePayloadCodec]))
            { PGTraceError(error, @"invalid_transport_run_or_codec"); _failed = YES; return nil; }
            if([kind isEqual:@"trace_end"] && (!PGTraceInteger(payload[@"trace_version"]) ||
                [payload[@"trace_version"] integerValue] != 2))
            { PGTraceError(error, @"invalid_transport_footer_version"); _failed = YES; return nil; }
        }
        NSMutableDictionary *logicalPayload = [payload mutableCopy];
        id references = frozen[@"payload_references"];
        if(references && (![references isKindOfClass:NSDictionary.class] || [references count] == 0 ||
                          [references count] > 2 || first || [kind isEqual:@"trace_end"]))
        { PGTraceError(error, @"invalid_payload_references"); _failed = YES; return nil; }
        for(NSString *key in references)
        {
            NSDictionary *reference = references[key], *source = _sources[key];
            if(![@[@"frame", @"snapshot"] containsObject:key] || payload[key] ||
               !PGTraceKeys(reference, @[@"run_id", @"sequence"]) ||
               ![reference[@"run_id"] isEqual:frozen[@"run_id"]] ||
               !PGTraceInteger(reference[@"sequence"]) || [reference[@"sequence"] integerValue] <= 0 ||
               [reference[@"sequence"] unsignedIntegerValue] > _sequence || !source ||
               ![reference[@"sequence"] isEqual:source[@"sequence"]])
            { PGTraceError(error, @"missing_cross_run_or_stale_payload_source"); _failed = YES; return nil; }
            // Share immutable source graphs; materializing every reference in
            // ReadRecords would multiply a 32MiB file into tens of GiB.
            logicalPayload[key] = source[@"value"];
        }
        id structureReferences = frozen[@"structure_references"];
        if(structureReferences && (!_structurePayload || first || [kind isEqual:@"trace_end"] ||
           ![structureReferences isKindOfClass:NSDictionary.class] || [structureReferences count] == 0 ||
           [structureReferences count] > 2))
        { PGTraceError(error, @"invalid_structure_references_or_capability"); _failed = YES; return nil; }
        for(NSString *key in structureReferences)
        {
            NSDictionary *reference = structureReferences[key];
            id parent = payload[key];
            if(![@[@"frame", @"snapshot"] containsObject:key] || references[key] ||
               ![parent isKindOfClass:NSDictionary.class] || !PGTraceBoolean(parent[@"complete"]) ||
               ![parent[@"complete"] boolValue] || parent[@"snapshotStructure"] ||
               !PGTraceKeys(reference, @[@"run_id", @"sequence", @"field"]) ||
               ![reference[@"run_id"] isEqual:frozen[@"run_id"]] ||
               !PGTraceInteger(reference[@"sequence"]) || [reference[@"sequence"] integerValue] <= 0 ||
               [reference[@"sequence"] unsignedIntegerValue] > _sequence ||
               ![@[@"frame", @"snapshot"] containsObject:reference[@"field"]] || !_structureSource ||
               ![reference[@"sequence"] isEqual:_structureSource[@"sequence"]] ||
               ![reference[@"field"] isEqual:_structureSource[@"field"]])
            { PGTraceError(error, @"missing_cross_run_stale_or_invalid_structure_source"); _failed = YES; return nil; }
            NSMutableDictionary *restored = [parent mutableCopy];
            restored[@"snapshotStructure"] = _structureSource[@"value"];
            logicalPayload[key] = [restored copy];
        }
        // Even a tiny reference must not reconstruct an oversized original
        // record. Use the full v2 envelope for exactly the writer's bound.
        NSMutableDictionary *expanded = [frozen mutableCopy];
        expanded[@"payload"] = logicalPayload;
        [expanded removeObjectForKey:@"payload_references"];
        [expanded removeObjectForKey:@"structure_references"];
        if(!PGTraceFreeze(expanded, &reason))
        { PGTraceError(error, @"expanded_record_size_budget"); _failed = YES; return nil; }
        if(first)
        {
            _version = version; _taskID = frozen[@"task_id"]; _runID = frozen[@"run_id"];
            _structurePayload = payload[@"structure_payload_version"] != nil;
            _sources = [NSMutableDictionary dictionary];
        }
        // Inline containers may use a nested structure reference, but retain a
        // bounded, fully expanded value. Whole-payload references never seed.
        if(version == 2)
            for(NSString *key in @[@"frame", @"snapshot"])
            {
                NSData *bytes = payload[key] ? PGTraceReusableBytes(logicalPayload[key], _structurePayload) : nil;
                if(bytes) _sources[key] = @{@"bytes": bytes, @"value": logicalPayload[key], @"sequence": frozen[@"sequence"]};
                // Read only original inline structure, never either kind of
                // reference. Fixed frame/snapshot order selects the last one.
                NSData *structureBytes = _structurePayload ?
                    PGTraceReusableStructureBytes(payload[key]) : nil;
                if(structureBytes) _structureSource = @{@"bytes": structureBytes, @"value": payload[key][@"snapshotStructure"],
                    @"sequence": frozen[@"sequence"], @"field": key};
            }
        _sequence++;
        _ended = [kind isEqual:@"trace_end"];
        if(version == 2)
        {
            expanded[@"trace_version"] = @1;
            [expanded removeObjectForKey:@"run_id"];
            if(first || _ended) logicalPayload[@"trace_version"] = @1;
            if(first) [logicalPayload removeObjectsForKeys:@[@"payload_codec", @"storage_version", @"segment_manifest", @"structure_payload_version"]];
        }
        return [expanded copy];
    } @catch(NSException *exception) {
        _failed = YES; PGTraceError(error, @"transport_decoding_exception"); return nil;
    }
}
@end

@implementation PGObservationTrace
{
    int _descriptor;
    NSUInteger _bytes, _records, _sequence, _rejected;
    NSUInteger _segmentIndex, _segmentLimit, _segmentFirst;
    NSString *_directory;
    NSMutableArray<NSDictionary *> *_closedSegments;
    CC_SHA256_CTX _digest;
    BOOL _publishSegment;
    BOOL _finished, _exhausted;
    NSString *_gate, *_callID, *_taskID, *_runID;
    NSMutableDictionary<NSString *, NSDictionary *> *_payloadSources;
    NSDictionary *_structureSource;
    NSMapTable<PGStepSnapshot *, NSString *> *_snapshotIDs;
}

+ (NSDictionary *)frameForScreen:(PGStepScreen *)screen
{
    @try {
        if(![screen isKindOfClass:PGStepScreen.class]) return PGTraceRejected(@"invalid_screen");
        NSUInteger count = 0, remaining = PGTraceRecordLimit;
        NSString *reason = nil;
        NSMutableDictionary *frame = [NSMutableDictionary dictionary];
        NSArray *values = @[screen.observationID ?: NSNull.null, screen.source ?: NSNull.null, screen.activity ?: NSNull.null];
        NSArray *names = @[@"observationID", @"source", @"activity"];
        for(NSUInteger i = 0; i < names.count; i++)
        {
            id value = values[i] == NSNull.null ? NSNull.null : PGTraceStringField(values[i], &remaining, &reason);
            if(!value) return PGTraceRejected(reason);
            frame[names[i]] = value;
        }
        id nodes = PGTraceEncodeNodes(screen.nodes, 1, &count, &remaining, &reason);
        if(!nodes) return PGTraceRejected(reason);
        id pixelNodes = PGTraceEncodeNodes(screen.pixelNodes, 1, &count, &remaining, &reason);
        if(!pixelNodes) return PGTraceRejected(reason);
        if(screen.treeIntegrity != nil)
        {
            if(![screen.treeIntegrity isKindOfClass:PGTreeIntegrity.class])
                return PGTraceRejected(@"invalid_tree_integrity");
            NSDictionary *fields = screen.treeIntegrity.fields;
            if(![PGTreeIntegrity integrityFromFields:fields])
                return PGTraceRejected(@"invalid_tree_integrity");
            frame[@"treeIntegrity"] = fields;
        }
        if(screen.snapshotStructure != nil)
        {
            if(![screen.snapshotStructure isKindOfClass:PGSnapshotStructure.class]) return PGTraceRejected(@"invalid_snapshot_structure");
            frame[@"snapshotStructure"]=screen.snapshotStructure.fields;
        }
        frame[@"complete"] = @YES;
        frame[@"captureStartedAt"] = @(screen.captureStartedAt);
        frame[@"screenSize"] = @[@(screen.screenSize.width), @(screen.screenSize.height)];
        frame[@"pixelSize"] = @[@(screen.pixelSize.width), @(screen.pixelSize.height)];
        frame[@"nodes"] = nodes;
        frame[@"pixelNodes"] = pixelNodes;
        frame[@"fingerprint"] = [NSString stringWithFormat:@"%016llx", (unsigned long long)screen.fingerprint];
        frame[@"outside"] = @(screen.outside);
        frame[@"hierarchyInspected"] = @(screen.hierarchyInspected);
        frame[@"hierarchyUnread"] = @(screen.hierarchyUnread);
        frame[@"usePoints"] = @(screen.usePoints);
        frame[@"correctionDone"] = @(screen.correctionDone);
        NSDictionary *frozen = PGTraceFreeze(frame, &reason);
        // The encoder makes the same strict promise the decoder enforces.
        NSError *error = nil;
        if(!frozen || ![self screenFromFrame:frozen error:&error]) return PGTraceRejected(reason ?: error.localizedDescription);
        return frozen;
    } @catch(NSException *exception) {
        return PGTraceRejected(@"frame_encoding_exception");
    }
}

+ (PGStepScreen *)screenFromFrame:(id)input error:(NSError **)error
{
    if(error) *error = nil;
    @try {
        NSString *reason = nil;
        NSDictionary *frame = PGTraceFreeze(input, &reason);
        NSArray *keys = @[@"complete", @"observationID", @"captureStartedAt", @"source",
            @"screenSize", @"pixelSize", @"nodes", @"pixelNodes", @"activity", @"fingerprint", @"outside",
            @"hierarchyInspected", @"hierarchyUnread", @"usePoints", @"correctionDone"];
        BOOL reported = frame[@"treeIntegrity"] != nil;
        if(reported) keys = [keys arrayByAddingObject:@"treeIntegrity"];
        PGTreeIntegrity *integrity = reported ? [PGTreeIntegrity integrityFromFields:frame[@"treeIntegrity"]] : nil;
        BOOL rawReported=frame[@"snapshotStructure"]!=nil;
        if(rawReported) keys=[keys arrayByAddingObject:@"snapshotStructure"];
        PGSnapshotStructure *rawStructure=rawReported ? [PGSnapshotStructure structureFromFields:frame[@"snapshotStructure"]] : nil;
        BOOL valid = frame && PGTraceKeys(frame, keys) && (!reported || integrity != nil) && (!rawReported || rawStructure!=nil);
        if(valid)
        {
            valid = PGTraceBoolean(frame[@"complete"]) && [frame[@"complete"] boolValue] &&
                PGTraceNumber(frame[@"captureStartedAt"]) && PGTraceTuple(frame[@"screenSize"], 2, NO) &&
                PGTraceTuple(frame[@"pixelSize"], 2, NO);
            for(NSString *key in @[@"observationID", @"source", @"activity"])
                valid = valid && PGTraceNullableString(frame[key]);
            for(NSString *key in @[@"outside", @"hierarchyInspected", @"hierarchyUnread", @"usePoints", @"correctionDone"])
                valid = valid && PGTraceBoolean(frame[key]);
        }
        NSString *fingerprint = frame[@"fingerprint"];
        uint64_t hash = 0;
        if(!PGTraceString(fingerprint) || fingerprint.length != 16) valid = NO;
        if(valid) for(NSUInteger i = 0; i < 16; i++)
        {
            unichar ch = [fingerprint characterAtIndex:i];
            if(ch >= 'A' && ch <= 'F') ch += 'a' - 'A';
            if(!((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f'))) { valid = NO; break; }
            hash = (hash << 4) | (uint64_t)(ch <= '9' ? ch - '0' : ch - 'a' + 10);
        }
        NSUInteger count = 0;
        NSArray *nodes = nil, *pixelNodes = nil;
        if(!valid || !PGTraceDecodeNodes(frame[@"nodes"], 1, &count, &nodes, &reason) ||
           !PGTraceDecodeNodes(frame[@"pixelNodes"], 1, &count, &pixelNodes, &reason))
        {
            PGTraceError(error, reason ?: @"invalid_or_incomplete_frame");
            return nil;
        }
        PGStepScreen *screen = [[PGStepScreen alloc] init];
        screen.observationID = frame[@"observationID"] == NSNull.null ? nil : frame[@"observationID"];
        screen.source = frame[@"source"] == NSNull.null ? nil : frame[@"source"];
        screen.activity = frame[@"activity"] == NSNull.null ? nil : frame[@"activity"];
        screen.captureStartedAt = [frame[@"captureStartedAt"] doubleValue];
        NSArray *size = frame[@"screenSize"], *pixels = frame[@"pixelSize"];
        screen.screenSize = CGSizeMake([size[0] doubleValue], [size[1] doubleValue]);
        screen.pixelSize = CGSizeMake([pixels[0] doubleValue], [pixels[1] doubleValue]);
        screen.nodes = nodes;
        screen.pixelNodes = pixelNodes;
        screen.fingerprint = hash;
        screen.outside = [frame[@"outside"] boolValue];
        screen.hierarchyInspected = [frame[@"hierarchyInspected"] boolValue];
        screen.hierarchyUnread = [frame[@"hierarchyUnread"] boolValue];
        screen.usePoints = [frame[@"usePoints"] boolValue];
        screen.correctionDone = [frame[@"correctionDone"] boolValue];
        screen.treeIntegrity = integrity;
        screen.snapshotStructure=rawStructure;
        return screen;
    } @catch(NSException *exception) {
        PGTraceError(error, @"frame_decoding_exception");
        return nil;
    }
}

+ (NSDictionary *)fieldsForSnapshot:(PGStepSnapshot *)snapshot
{
    @try {
        if(![snapshot isKindOfClass:PGStepSnapshot.class]) return PGTraceRejected(@"invalid_snapshot");
        if(snapshot.navigationOnly == nil && (snapshot.sourceObservationID != nil || snapshot.bodyAvailable))
            return PGTraceRejected(@"partial_snapshot_structure");
        NSString *reason = nil;
        NSUInteger count = 0, remaining = PGTraceRecordLimit;
        id nodes = PGTraceEncodeNodes(snapshot.nodes, 1, &count, &remaining, &reason);
        id page = PGTraceStringField(snapshot.pageName, &remaining, &reason);
        id failure = PGTraceStringField(snapshot.failure, &remaining, &reason);
        if(!nodes || !page || !failure) return PGTraceRejected(reason);
        NSMutableDictionary *contents = [@{@"complete": @YES, @"nodes": nodes, @"pageName": page,
            @"outside": @(snapshot.outside), @"failure": failure, @"elapsedMillis": @(snapshot.elapsedMillis)} mutableCopy];
        if(snapshot.navigationOnly != nil)
        {
            contents[@"structureVersion"] = @1;
            contents[@"navigationOnly"] = snapshot.navigationOnly;
            contents[@"bodyAvailable"] = @(snapshot.bodyAvailable);
            contents[@"sourceObservationID"] = snapshot.sourceObservationID ?: NSNull.null;
        }
        if(snapshot.bodyTextPaths != nil)
        {
            contents[@"bodyTextVersion"] = @1;
            contents[@"bodyTextPaths"] = snapshot.bodyTextPaths;
        }
        if(snapshot.structure!=nil)
        {
            if(![snapshot.structure isKindOfClass:PGSnapshotStructure.class]) return PGTraceRejected(@"invalid_snapshot_structure");
            contents[@"snapshotStructure"]=snapshot.structure.fields;
        }
        NSDictionary *fields = PGTraceFreeze(contents, &reason);
        if(!fields || ![self snapshotFromFields:fields error:NULL]) return PGTraceRejected(reason ?: @"invalid_snapshot");
        return fields;
    } @catch(NSException *exception) {
        return PGTraceRejected(@"snapshot_encoding_exception");
    }
}

+ (PGStepSnapshot *)snapshotFromFields:(id)input error:(NSError **)error
{
    if(error) *error = nil;
    @try {
        NSString *reason = nil;
        NSDictionary *fields = PGTraceFreeze(input, &reason);
        NSArray *nodes = nil;
        NSUInteger count = 0;
        BOOL structured = fields[@"structureVersion"] != nil || fields[@"navigationOnly"] != nil || fields[@"sourceObservationID"] != nil || fields[@"bodyAvailable"] != nil;
        NSMutableArray *keys = [NSMutableArray arrayWithArray:structured ? @[@"complete", @"nodes", @"pageName", @"outside", @"failure", @"elapsedMillis", @"structureVersion", @"navigationOnly", @"sourceObservationID", @"bodyAvailable"] : @[@"complete", @"nodes", @"pageName", @"outside", @"failure", @"elapsedMillis"]];
        BOOL bodyText = fields[@"bodyTextVersion"] != nil || fields[@"bodyTextPaths"] != nil;
        if(bodyText) [keys addObjectsFromArray:@[@"bodyTextVersion", @"bodyTextPaths"]];
        BOOL validBodyTextVersion = !bodyText || (PGTraceInteger(fields[@"bodyTextVersion"]) &&
            [fields[@"bodyTextVersion"] integerValue] == 1);
        BOOL validStructure = !structured || (PGTraceInteger(fields[@"structureVersion"]) && [fields[@"structureVersion"] integerValue] == 1 && PGTraceBoolean(fields[@"navigationOnly"]) && PGTraceBoolean(fields[@"bodyAvailable"]) && PGTraceNullableString(fields[@"sourceObservationID"]));
        BOOL rawReported=fields[@"snapshotStructure"]!=nil;
        if(rawReported) [keys addObject:@"snapshotStructure"];
        PGSnapshotStructure *rawStructure=rawReported ? [PGSnapshotStructure structureFromFields:fields[@"snapshotStructure"]] : nil;
        if(!PGTraceKeys(fields, keys) || !validStructure || !validBodyTextVersion ||
           (rawReported && rawStructure==nil) ||
           !PGTraceBoolean(fields[@"complete"]) || ![fields[@"complete"] boolValue] ||
           !PGTraceNullableString(fields[@"pageName"]) || !PGTraceNullableString(fields[@"failure"]) ||
           !PGTraceBoolean(fields[@"outside"]) || !PGTraceInteger(fields[@"elapsedMillis"]) ||
           !PGTraceDecodeNodes(fields[@"nodes"], 1, &count, &nodes, &reason) ||
           (bodyText && !PGTraceBodyTextPaths(fields[@"bodyTextPaths"], nodes)) || !PGTraceStructureJoins(rawStructure,nodes))
        {
            PGTraceError(error, reason ?: @"invalid_or_incomplete_snapshot");
            return nil;
        }
        PGStepSnapshot *snapshot = [[PGStepSnapshot alloc] init];
        snapshot.nodes = nodes;
        snapshot.pageName = fields[@"pageName"] == NSNull.null ? nil : fields[@"pageName"];
        snapshot.failure = fields[@"failure"] == NSNull.null ? nil : fields[@"failure"];
        snapshot.outside = [fields[@"outside"] boolValue];
        snapshot.elapsedMillis = [fields[@"elapsedMillis"] integerValue];
        snapshot.structure=rawStructure;
        if(bodyText) snapshot.bodyTextPaths = fields[@"bodyTextPaths"];
        if(structured)
        {
            snapshot.navigationOnly = fields[@"navigationOnly"];
            snapshot.bodyAvailable = [fields[@"bodyAvailable"] boolValue];
            snapshot.sourceObservationID = fields[@"sourceObservationID"] == NSNull.null ? nil : fields[@"sourceObservationID"];
        }
        return snapshot;
    } @catch(NSException *exception) {
        PGTraceError(error, @"snapshot_decoding_exception");
        return nil;
    }
}

+ (NSDictionary *)fieldsForOperate:(PGOperate *)operate
{
    if(operate == nil) return @{@"present": @NO};
    @try {
        if(![operate isKindOfClass:PGOperate.class]) return PGTraceRejected(@"invalid_operate");
        NSMutableDictionary *fields = [[operate dictionary] mutableCopy];
        if(!fields) return PGTraceRejected(@"invalid_operate_dictionary");
        fields[@"present"] = @YES;
        fields[@"queryIdentifier"] = operate.queryIdentifier ?: NSNull.null;
        fields[@"queryText"] = operate.queryText ?: NSNull.null;
        fields[@"exactTarget"] = @(operate.exactTarget);
        if(operate.preparedTapOffset != nil) fields[@"preparedTapOffset"] = operate.preparedTapOffset;
        fields[@"path"] = operate.path ?: NSNull.null;
        // Diagnostic provenance only. No command decoding or authorization here.
        fields[@"restartSource"] = operate.restartSource ?: NSNull.null;
        fields[@"restartID"] = operate.restartID ?: NSNull.null;
        fields[@"recoverySource"] = operate.recoverySource ?: NSNull.null;
        NSString *reason = nil;
        return PGTraceFreeze(fields, &reason) ?: PGTraceRejected(reason);
    } @catch(NSException *exception) {
        return PGTraceRejected(@"operate_encoding_exception");
    }
}

+ (NSDictionary *)fieldsForDecision:(PGOverlayDecision *)decision
{
    @try {
        if(![decision isKindOfClass:PGOverlayDecision.class]) return PGTraceRejected(@"invalid_decision");
        NSDictionary *operate = [self fieldsForOperate:decision.operate];
        if(operate[@"complete"] && ![operate[@"complete"] boolValue]) return PGTraceRejected(@"invalid_decision_operate");
        NSString *reason = nil;
        return PGTraceFreeze(@{@"action": @(decision.action), @"outcomeScene": decision.outcomeScene ?: NSNull.null,
            @"operate": operate}, &reason) ?: PGTraceRejected(reason);
    } @catch(NSException *exception) {
        return PGTraceRejected(@"decision_encoding_exception");
    }
}

// Plain init is inert. There is no singleton, registration or default recorder.
- (instancetype)init
{
    if((self = [super init]))
    {
        _descriptor = -1; _filePath = @""; _taskID = @""; _complete = NO;
        _runID = NSUUID.UUID.UUIDString;
        _payloadSources = [NSMutableDictionary dictionary];
        _snapshotIDs = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
            valueOptions:NSPointerFunctionsStrongMemory];
    }
    return self;
}

- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID
{
    return [self initWithDirectory:directory taskID:taskID segmentLimit:PGTraceSegmentLimit];
}

- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID segmentLimit:(NSUInteger)segmentLimit
{
    if((self = [self init]))
    {
        @try {
            if(![directory isKindOfClass:NSString.class] || directory.length == 0 || segmentLimit == 0 || segmentLimit > PGTraceSegmentLimit) return self;
            _directory = [directory copy]; _segmentLimit = segmentLimit; _segmentIndex = 1; _segmentFirst = 1;
            _closedSegments = [NSMutableArray array]; CC_SHA256_Init(&_digest);
            BOOL validTask = PGTraceString(taskID);
            _taskID = validTask ? [taskID copy] : @"";
            _filePath = [[directory stringByAppendingPathComponent:@"peregrine-observations.jsonl"] copy];
            NSError *error = nil;
            if(![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error]) return self;
            _descriptor = open(_filePath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
            if(_descriptor < 0) return self;
            _complete = YES;
            [self appendKind:@"trace_header" payload:@{@"trace_version": @2, @"payload_codec": PGTracePayloadCodec,
                @"taskID": validTask ? _taskID : NSNull.null, @"scope": @"normalized_inputs",
                @"structure_payload_version": @1,
                @"paywall_exit_version": @1,
                @"ad_visual_close_version": @1, @"storage_version": @1, @"segment_manifest": PGTraceManifestName}
                uptime:NSProcessInfo.processInfo.systemUptime reserved:NO];
            if(!validTask) [self gap:@"invalid_task_id" uptime:NSProcessInfo.processInfo.systemUptime];
            if(![self writeManifestComplete:NO]) [self gap:@"manifest_write_failure" uptime:NSProcessInfo.processInfo.systemUptime];
        } @catch(NSException *exception) {
            [self gap:@"initialization_exception" uptime:0];
        }
    }
    return self;
}

- (NSDictionary *)currentSegment
{
    return @{@"name": PGTraceSegmentName(_segmentIndex), @"bytes": @(_bytes), @"records": @(_records),
        @"first_sequence": @(_segmentFirst), @"last_sequence": @(_sequence), @"sha256": PGTraceDigest(_digest)};
}

- (BOOL)writeManifestComplete:(BOOL)complete
{
    if(!_directory || !_closedSegments) return NO;
    NSArray *segments = [_closedSegments arrayByAddingObject:[self currentSegment]];
    NSDictionary *manifest = @{@"trace_storage_version": @1, @"task_id": _taskID, @"run_id": _runID,
        @"complete": @(complete), @"records": @(_sequence), @"segments": segments};
    NSData *data = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:NULL];
    if(!data || data.length > PGTraceManifestLimit) return NO;
    NSString *path = [_directory stringByAppendingPathComponent:PGTraceManifestName];
    NSString *temporary = [path stringByAppendingFormat:@".%@.tmp", NSUUID.UUID.UUIDString];
    int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if(descriptor < 0) return NO;
    NSUInteger offset = 0;
    while(offset < data.length)
    {
        ssize_t written = write(descriptor, (const char *)data.bytes + offset, data.length - offset);
        if(written < 0 && errno == EINTR) continue;
        if(written <= 0) break;
        offset += (NSUInteger)written;
    }
    BOOL synced = offset == data.length && fsync(descriptor) == 0;
    if(close(descriptor) != 0) synced = NO;
    BOOL published = synced && rename(temporary.fileSystemRepresentation, path.fileSystemRepresentation) == 0;
    if(!published) unlink(temporary.fileSystemRepresentation);
    return published;
}

- (BOOL)rotateSegment
{
    if(_descriptor < 0 || _segmentIndex >= _segmentLimit || _records == 0 || fsync(_descriptor) != 0) return NO;
    NSString *path = [_directory stringByAppendingPathComponent:PGTraceSegmentName(_segmentIndex + 1)];
    // A stale or conflicting part is evidence failure, never silently replaced.
    int next = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0600);
    if(next < 0) return NO;
    [_closedSegments addObject:[self currentSegment]];
    if(close(_descriptor) != 0) _complete = NO;
    _descriptor = next; _segmentIndex++; _segmentFirst = _sequence + 1;
    _bytes = 0; _records = 0; CC_SHA256_Init(&_digest);
    _publishSegment = YES;
    return YES;
}

- (void)dealloc
{
    // Abandonment must remain distinguishable from an explicit finish.
    if(_descriptor >= 0) close(_descriptor);
}

// A failed partial line is rolled back before any gap/footer is attempted.
- (BOOL)writeLine:(NSData *)data reserved:(BOOL)reserved
{
    NSUInteger byteLimit = PGTraceFileLimit - (reserved ? 0 : PGTraceTailReserve);
    if(_descriptor < 0 || data.length > PGTraceRecordLimit) return NO;
    BOOL capacity = _records >= PGTraceCountLimit - (reserved ? 0 : 2) ||
        _bytes > byteLimit || data.length > byteLimit - _bytes;
    if(capacity && (reserved || ![self rotateSegment])) return NO;
    NSUInteger offset = 0;
    while(offset < data.length)
    {
        ssize_t written = write(_descriptor, (const char *)data.bytes + offset, data.length - offset);
        if(written < 0 && errno == EINTR) continue;
        if(written <= 0)
        {
            _complete = NO;
            if(ftruncate(_descriptor, (off_t)_bytes) != 0 || lseek(_descriptor, (off_t)_bytes, SEEK_SET) < 0)
            {
                close(_descriptor); _descriptor = -1;
            }
            return NO;
        }
        offset += (NSUInteger)written;
    }
    _bytes += data.length;
    _records += 1;
    _sequence += 1;
    CC_SHA256_Update(&_digest, data.bytes, (CC_LONG)data.length);
    if(_publishSegment)
    {
        _publishSegment = NO;
        if(![self writeManifestComplete:NO]) { _complete = NO; return NO; }
    }
    return YES;
}

- (NSData *)lineForKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime
{
    return [self lineForKind:kind payload:payload references:nil structureReferences:nil uptime:uptime];
}

- (NSData *)lineForKind:(NSString *)kind payload:(NSDictionary *)payload references:(NSDictionary *)references
    structureReferences:(NSDictionary *)structureReferences uptime:(NSTimeInterval)uptime
{
    NSMutableDictionary *envelope = [@{@"sequence": @(_sequence + 1),
        @"trace_version": @2, @"task_id": _taskID, @"run_id": _runID,
        @"kind": kind, @"uptime": @(uptime), @"payload": payload} mutableCopy];
    if(references.count) envelope[@"payload_references"] = references;
    if(structureReferences.count) envelope[@"structure_references"] = structureReferences;
    NSData *json = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:NULL];
    if(!json || json.length + 1 > PGTraceRecordLimit) return nil;
    NSMutableData *line = [json mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

- (void)gap:(NSString *)reason uptime:(NSTimeInterval)uptime
{
    if(_finished) return;
    _complete = NO;
    _rejected += 1;
    if(_descriptor < 0 || _exhausted) return;
    @try {
        NSData *line = [self lineForKind:@"gap" payload:@{@"complete": @NO, @"reason": reason ?: @"invalid_input"}
            uptime:isfinite(uptime) ? uptime : 0];
        if(line && [self writeLine:line reserved:NO]) return;
        // Keep one final gap and a footer possible even after normal capacity.
        _exhausted = YES;
        if(line) [self writeLine:line reserved:YES];
    } @catch(NSException *exception) {
        _exhausted = YES;
    }
}

- (BOOL)appendKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime reserved:(BOOL)reserved
{
    if(_finished) return NO;
    if(_exhausted && !reserved) { _complete = NO; _rejected += 1; return NO; }
    if([kind isEqual:@"gap"] || [kind isEqual:@"capture_failure"]) _complete = NO;
    @try {
        NSString *reason = nil;
        NSDictionary *frozen = PGTraceFreeze(payload, &reason);
        if(!PGTraceString(kind) || kind.length == 0 || !isfinite(uptime) || !frozen)
        {
            [self gap:reason ?: @"invalid_record" uptime:uptime]; return NO;
        }
        NSString *rejection = PGTraceCodecRejection(frozen);
        if(rejection) [self gap:rejection uptime:uptime];
        // Validate the FULL original record before compression, so references
        // cannot bypass the original per-record limit or codec rejection.
        NSData *fullLine = [self lineForKind:kind payload:frozen uptime:uptime];
        if(!fullLine)
        { [self gap:@"record_size_budget" uptime:uptime]; return NO; }
        NSMutableDictionary *wire = [frozen mutableCopy], *references = [NSMutableDictionary dictionary];
        NSMutableDictionary *pending = [NSMutableDictionary dictionary];
        BOOL reusable = ![kind isEqual:@"trace_header"] && ![kind isEqual:@"trace_end"];
        for(NSString *key in @[@"frame", @"snapshot"])
        {
            NSData *bytes = reusable ? PGTraceReusableBytes(frozen[key], YES) : nil;
            if(!bytes) continue;
            NSDictionary *source = _payloadSources[key];
            if(source && bytes.length >= PGTraceReuseMinimum && [bytes isEqualToData:source[@"bytes"]])
            {
                references[key] = @{@"run_id": _runID, @"sequence": source[@"sequence"]};
                [wire removeObjectForKey:key];
            }
            else pending[key] = @{@"bytes": bytes};
        }
        NSMutableDictionary *structureReferences = [NSMutableDictionary dictionary];
        NSDictionary *pendingStructure = nil;
        for(NSString *key in @[@"frame", @"snapshot"])
        {
            // Whole references were removed first. Both fields compare with
            // the previously committed slot, never a source in this record.
            id parent = wire[key];
            NSData *bytes = reusable ? PGTraceReusableStructureBytes(parent) : nil;
            if(!bytes) continue;
            if(_structureSource && [bytes isEqualToData:_structureSource[@"bytes"]])
            {
                structureReferences[key] = @{@"run_id": _runID, @"sequence": _structureSource[@"sequence"],
                    @"field": _structureSource[@"field"]};
                NSMutableDictionary *compact = [parent mutableCopy];
                [compact removeObjectForKey:@"snapshotStructure"];
                wire[key] = [compact copy];
            }
            else pendingStructure = @{@"bytes": bytes, @"value": parent[@"snapshotStructure"], @"field": key};
        }
        NSData *line = references.count || structureReferences.count ?
            [self lineForKind:[kind copy] payload:wire references:references structureReferences:structureReferences uptime:uptime] : fullLine;
        if(!line || ![self writeLine:line reserved:reserved])
        {
            [self gap:line ? @"file_record_budget_or_write_failure" : @"record_size_budget" uptime:uptime];
            return NO;
        }
        // Never publish an unwritten or partially written source. Sequence is
        // assigned AFTER writeLine commits, including any intervening gap.
        for(NSString *key in pending)
            _payloadSources[key] = @{@"bytes": pending[key][@"bytes"], @"sequence": @(_sequence)};
        if(pendingStructure) _structureSource = @{@"bytes": pendingStructure[@"bytes"], @"value": pendingStructure[@"value"],
            @"sequence": @(_sequence), @"field": pendingStructure[@"field"]};
        return YES;
    } @catch(NSException *exception) {
        [self gap:@"recording_exception" uptime:uptime];
        return NO;
    }
}

- (void)recordKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        // Only this writer owns its completion markers. Other kinds are opaque.
        if([kind isEqual:@"trace_header"] || [kind isEqual:@"trace_end"])
        {
            [self gap:@"reserved_record_kind" uptime:uptime]; return;
        }
        [self appendKind:kind payload:payload uptime:uptime reserved:NO];
    }
}

- (void)recordScreen:(PGStepScreen *)screen stage:(NSString *)stage uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            [self appendKind:@"frame" payload:@{@"stage": stage ?: NSNull.null, @"frame": frame} uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"screen_recording_exception" uptime:uptime]; }
    }
}

- (void)beginGate:(NSString *)gate screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            if(_callID) [self gap:@"unclosed_gate_input" uptime:uptime];
            _callID = NSUUID.UUID.UUIDString;
            _lastGateCallID = [_callID copy];
            _gate = PGTraceString(gate) ? [gate copy] : @"";
            if(!PGTraceString(gate)) [self gap:@"invalid_gate" uptime:uptime];
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            [self appendKind:@"gate_input" payload:@{@"gate": _gate, @"call_id": _callID, @"frame": frame}
                uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"gate_input_exception" uptime:uptime]; }
    }
}

- (void)endGate:(PGOverlayDecision *)decision screen:(PGStepScreen *)screen uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            if(!_callID) [self gap:@"gate_result_without_input" uptime:uptime];
            NSDictionary *frame = [PGObservationTrace frameForScreen:screen];
            NSDictionary *fields = [PGObservationTrace fieldsForDecision:decision];
            [self appendKind:@"gate_result" payload:@{@"gate": _gate ?: @"", @"call_id": _callID ?: @"",
                @"decision": fields, @"outside_after": @(screen.outside), @"frame": frame} uptime:uptime reserved:NO];
        } @catch(NSException *exception) { [self gap:@"gate_result_exception" uptime:uptime]; }
        @finally { _gate = nil; _callID = nil; }
    }
}

- (void)recordSnapshot:(PGStepSnapshot *)snapshot screen:(PGStepScreen *)screen reused:(BOOL)reused uptime:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        @try {
            NSDictionary *fields = [PGObservationTrace fieldsForSnapshot:snapshot];
            BOOL valid = [fields[@"complete"] boolValue];
            NSString *identifier = snapshot ? [_snapshotIDs objectForKey:snapshot] : nil;
            if(reused && !identifier) [self gap:@"unrecorded_snapshot_reference" uptime:uptime];
            if(!reused && !identifier && valid) identifier = NSUUID.UUID.UUIDString;
            BOOL written = [self appendKind:@"snapshot" payload:@{@"snapshot": fields,
                @"snapshot_id": identifier ?: NSNull.null, @"observation_id": screen.observationID ?: NSNull.null,
                @"reused": @(reused), @"gate": _gate ?: @"", @"call_id": _callID ?: @""} uptime:uptime reserved:NO];
            // Only an actual, complete first-read record establishes a source.
            if(written && valid && !reused && identifier) [_snapshotIDs setObject:identifier forKey:snapshot];
        } @catch(NSException *exception) { [self gap:@"snapshot_recording_exception" uptime:uptime]; }
    }
}

- (void)finishAt:(NSTimeInterval)uptime
{
    @synchronized(self) {
        if(_finished) return;
        BOOL ended = NO;
        @try {
            if(_callID) [self gap:@"unfinished_gate" uptime:uptime];
            _gate = nil; _callID = nil;
            if(!isfinite(uptime)) { [self gap:@"invalid_finish_uptime" uptime:uptime]; uptime = 0; }
            // Synchronize before and after the completion marker. A failed final
            // synchronize removes that marker rather than leaving complete=true.
            if(_descriptor < 0 || fsync(_descriptor) != 0) [self gap:@"synchronize_failure" uptime:uptime];
            for(NSUInteger attempt = 0; attempt < 2 && _descriptor >= 0; attempt++)
            {
                NSUInteger before = _bytes, records = _records, sequence = _sequence;
                CC_SHA256_CTX beforeDigest = _digest;
                NSData *footer = [self lineForKind:@"trace_end" payload:@{@"trace_version": @2,
                    @"complete": @(_complete), @"rejected_records": @(_rejected)} uptime:uptime];
                if(!footer || ![self writeLine:footer reserved:YES])
                {
                    [self gap:@"footer_write_failure" uptime:uptime];
                    continue;
                }
                if(fsync(_descriptor) == 0) { ended = YES; break; }
                _complete = NO;
                if(ftruncate(_descriptor, (off_t)before) != 0 || lseek(_descriptor, (off_t)before, SEEK_SET) < 0) break;
                _bytes = before; _records = records; _sequence = sequence;
                _digest = beforeDigest;
                [self gap:@"final_synchronize_failure" uptime:uptime];
            }
            if(!ended) _complete = NO;
        } @catch(NSException *exception) { _complete = NO; }
        @finally {
            _finished = YES;
            if(_descriptor >= 0)
            {
                int descriptor = _descriptor; _descriptor = -1;
                if(close(descriptor) != 0)
                {
                    _complete = NO;
                    NSLog(@"observation trace final close failed errno %d", errno);
                }
            }
            // close() can report a delayed I/O failure even after fsync. Only
            // publish complete after closing the final data descriptor. If it
            // failed, a false manifest overrides any optimistic on-disk footer.
            @try { if(![self writeManifestComplete:ended && _complete]) _complete = NO; }
            @catch(NSException *exception) { _complete = NO; }
        }
    }
}
@end
