#import "PGObservationTraceCodec.h"

NSString *PGTraceSegmentName(NSUInteger index)
{
    return index == 1 ? @"peregrine-observations.jsonl" :
        [NSString stringWithFormat:@"peregrine-observations-%04lu.jsonl", (unsigned long)index];
}
NSString *PGTraceDigest(CC_SHA256_CTX context)
{
    unsigned char bytes[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(bytes, &context);
    NSMutableString *digest = [NSMutableString stringWithCapacity:64];
    for(NSUInteger i = 0; i < sizeof(bytes); i++) [digest appendFormat:@"%02x", bytes[i]];
    return digest;
}
// Two task_id strings and one gap reason can each need six JSON bytes per
// UTF-16 unit. Reserve their worst case as well as the fixed tail envelopes.
// Two independent full-value slots, each <= the unchanged 2 MiB record limit,
// plus one raw structure slot <= 256 KiB. All retain expanded immutable values;
// a reference never creates another link to follow.
// Payload references stay within the run; the storage manifest contains no
// payload data and cannot supply a missing inline source.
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
BOOL PGTraceStructureJoins(PGSnapshotStructure *structure,NSArray<PGElementNode *> *nodes)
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
BOOL PGTraceBodyTextPaths(id paths, NSArray<PGElementNode *> *nodes)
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

BOOL PGTraceBoolean(id value)
{
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

BOOL PGTraceNumber(id value)
{
    return [value isKindOfClass:NSNumber.class] && !PGTraceBoolean(value) && isfinite([value doubleValue]);
}

BOOL PGTraceInteger(id value)
{
    if(!PGTraceNumber(value)) return NO;
    const char *type = [value objCType];
    return type && type[0] && strchr("cCsSiIlLqQ", type[0]) &&
        [value compare:@(NSIntegerMin)] != NSOrderedAscending &&
        [value compare:@(NSIntegerMax)] != NSOrderedDescending;
}

BOOL PGTraceString(id value)
{
    return [value isKindOfClass:NSString.class] && [value length] <= PGTraceStringLimit;
}

BOOL PGTraceNullableString(id value)
{
    return value == NSNull.null || PGTraceString(value);
}

NSDictionary *PGTraceRejected(NSString *reason)
{
    return @{@"complete": @NO, @"reason": reason ?: @"invalid_input"};
}

BOOL PGTraceSpend(NSUInteger *remaining, NSUInteger count, NSString **reason)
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
id PGTraceCopyJSON(id value, NSUInteger depth, NSUInteger *remaining, NSString **reason)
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

NSDictionary *PGTraceFreeze(id value, NSString **reason)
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
NSString *PGTraceCodecRejection(id value)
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

BOOL PGTraceKeys(id value, NSArray<NSString *> *keys)
{
    if(![value isKindOfClass:NSDictionary.class] || [value count] != keys.count) return NO;
    for(NSString *key in keys) if(value[key] == nil) return NO;
    return YES;
}

BOOL PGTraceTuple(id value, NSUInteger count, BOOL integers)
{
    if(![value isKindOfClass:NSArray.class] || [value count] != count) return NO;
    for(id number in value)
        if(integers ? !PGTraceInteger(number) : !PGTraceNumber(number)) return NO;
    return YES;
}

id PGTraceStringField(id value, NSUInteger *remaining, NSString **reason)
{
    if(value == nil) return NSNull.null;
    if(!PGTraceString(value))
    {
        if(reason) *reason = @"invalid_string_or_string_budget";
        return nil;
    }
    return PGTraceCopyJSON(value, 0, remaining, reason);
}

id PGTraceEncodeNodes(id nodes, NSUInteger depth, NSUInteger *count,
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

BOOL PGTraceDecodeNodes(id fields, NSUInteger depth, NSUInteger *count,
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

void PGTraceError(NSError **error, NSString *reason)
{
    if(error) *error = [NSError errorWithDomain:@"PGObservationTrace" code:1
        userInfo:@{NSLocalizedDescriptionKey: reason ?: @"Invalid or incomplete diagnostic input"}];
}

// File budgets are checked before allocation. Do not follow links or accept
// devices/FIFOs; manifests can only name the eight fixed siblings below.
NSData *PGTraceReadFile(NSString *path, NSUInteger limit, NSError **error)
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
id PGTraceReadJSON(NSData *data, NSError **error)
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

BOOL PGTraceValidManifest(id manifest)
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
NSData *PGTraceReusableBytes(id value, BOOL allInlineSources)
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
BOOL PGTraceStructureCost(id value, NSUInteger depth, NSUInteger *remaining)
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
NSData *PGTraceReusableStructureBytes(id parent)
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
