// Included after the observation-trace fixture helpers. These exercise the real
// codec; no visibility production header/class is needed to compile the old tree.
#import <objc/runtime.h>

// Only an input carrier for the OLD model, which has no visibility accessor.
// It never validates fields and is never registered as PGVisibilityEvidence.
@interface PGTraceOldVisibilityInput : NSObject
@property (nonatomic, copy) NSDictionary *fields;
@end
@implementation PGTraceOldVisibilityInput
@end

static char PGTraceTestVisibilityKey;
static id TraceTestVisibility(id node, SEL selector)
{
    return objc_getAssociatedObject(node, &PGTraceTestVisibilityKey);
}
static void TraceTestSetVisibility(id node, SEL selector, id evidence)
{
    objc_setAssociatedObject(node, &PGTraceTestVisibilityKey, evidence, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static id TraceVisibility(PGElementNode *node)
{
    return [node respondsToSelector:NSSelectorFromString(@"visibility")] ? [node valueForKey:@"visibility"] : nil;
}
static void TracePutVisibility(PGElementNode *node, id evidence)
{
    if(![node respondsToSelector:NSSelectorFromString(@"setVisibility:")])
    {
        // Add accessors to this fixture instance only, preserving its codec
        // provenance and instance layout. Do not alter any production class.
        Class carrier = NSClassFromString(@"PGTraceLegacyVisibilityCarrierNode");
        if(!carrier)
        {
            carrier = objc_allocateClassPair(PGElementNode.class, "PGTraceLegacyVisibilityCarrierNode", 0);
            Require(carrier != Nil, @"test input carrier allocation failed");
            class_addMethod(carrier, NSSelectorFromString(@"visibility"), (IMP)TraceTestVisibility, "@@:");
            class_addMethod(carrier, NSSelectorFromString(@"setVisibility:"), (IMP)TraceTestSetVisibility, "v@:@");
            objc_registerClassPair(carrier);
        }
        object_setClass(node, carrier);
    }
    [node setValue:evidence forKey:@"visibility"];
}
static NSDictionary *TraceVisibilityFields(NSString *basis, NSString *state)
{
    return @{@"version": @1, @"basis": basis, @"state": state};
}
static id TraceVisibilityInput(NSDictionary *fields)
{
    Class evidenceClass = NSClassFromString(@"PGVisibilityEvidence");
    SEL factory = NSSelectorFromString(@"evidenceFromFields:");
    if([evidenceClass respondsToSelector:factory])
        return ((id (*)(id, SEL, id))[evidenceClass methodForSelector:factory])(evidenceClass, factory, fields);
    PGTraceOldVisibilityInput *input = [PGTraceOldVisibilityInput new];
    input.fields = fields;
    return input;
}
static NSDictionary *TraceGeometry(void)
{
    return @{@"frame": @[@10, @40, @100, @60], @"clip": @[@0, @0, @390, @844]};
}
static NSDictionary *TraceHit(BOOL reachable)
{
    return @{@"basis": @"uikit_hit_test", @"point": @[@60, @70], @"reachable": reachable ? @YES : @NO};
}
static NSMutableDictionary *TraceWireNode(NSInteger version)
{
    // Build wire data independently of the encoder so a missing v5 decoder is
    // a real codec assertion failure, never a missing-symbol/compiler failure.
    NSMutableDictionary *node = [@{@"type": @"Button", @"identifier": @"trace.target", @"label": @"Continue",
        @"value": NSNull.null, @"controller": @"Trace.Page", @"path": @"0/0", @"rect": @[@10, @40, @100, @60],
        @"visible": @YES, @"interactive": @YES, @"clickable": @YES, @"scrollable": @NO, @"sheet": @NO,
        @"children": @[]} mutableCopy];
    if(version >= 2) { node[@"nodeVersion"] = @(version); node[@"enabled"] = NSNull.null; }
    if(version == 3 || version == 4) node[@"geometry"] = TraceGeometry();
    if(version == 4) node[@"hit_test"] = TraceHit(NO);
    if(version == 5)
    {
        node[@"visibility"] = TraceVisibilityFields(@"public_snapshot", @"unknown");
        node[@"geometry"] = NSNull.null;
        node[@"hit_test"] = NSNull.null;
    }
    return node;
}
static NSMutableDictionary *TraceWireFrame(NSDictionary *node)
{
    NSMutableDictionary *frame = Clone([PGObservationTrace frameForScreen:Screen(@[], @"Trace.Page", 11)]);
    frame[@"nodes"] = @[node];
    frame[@"pixelNodes"] = NSNull.null;
    return frame;
}
static void TraceRejectNode(NSDictionary *node, NSString *assertion)
{
    NSError *error = nil;
    Require([PGObservationTrace screenFromFrame:TraceWireFrame(node) error:&error] == nil && error != nil, assertion);
}
static PGStepScreen *TraceDecodeV5(NSDictionary *frame)
{
    NSError *error = nil;
    PGStepScreen *screen = [PGObservationTrace screenFromFrame:frame error:&error];
    Require(screen != nil && error == nil, [NSString stringWithFormat:@"valid v5 wire must decode, not lose visibility: %@", error.localizedDescription]);
    return screen;
}
static void AddVisibilityTraceScenarios(void (^scenario)(NSString *, void (^)(void)))
{
    NSArray *legal = @[@[@"public_snapshot", @"unknown"], @[@"uikit_hierarchy", @"unknown"],
        @[@"uikit_hierarchy", @"not_present"], @[@"pixels", @"unknown"]];
    for(NSArray *pair in legal)
        scenario([NSString stringWithFormat:@"visibility_v5_decode_roundtrip_%@_%@", pair[0], pair[1]], ^{
            NSMutableDictionary *node = TraceWireNode(5); node[@"visibility"] = TraceVisibilityFields(pair[0], pair[1]);
            NSDictionary *frame = TraceWireFrame(node); PGStepScreen *decoded = TraceDecodeV5(frame);
            id actual = TraceVisibility(decoded.nodes[0]);
            Require([actual respondsToSelector:NSSelectorFromString(@"fields")] && [[actual valueForKey:@"fields"] isEqual:node[@"visibility"]],
                @"v5 decoder must preserve typed visibility fields, including explicit unknown");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"v5 roundtrip must retain exact null geometry/hit_test and all v2 fields");
        });
    for(NSNumber *hit in @[@YES, @NO])
        scenario([NSString stringWithFormat:@"visibility_v5_geometry_hit_roundtrip_%@", hit], ^{
            NSMutableDictionary *node = TraceWireNode(5); node[@"visibility"] = TraceVisibilityFields(@"uikit_hierarchy", @"unknown");
            node[@"geometry"] = TraceGeometry(); node[@"hit_test"] = TraceHit(hit.boolValue); node[@"enabled"] = @NO;
            NSDictionary *frame = TraceWireFrame(node); PGStepScreen *decoded = TraceDecodeV5(frame);
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"v5 must preserve geometry, positive/negative point evidence and disabled independently");
        });
    scenario(@"visibility_v5_geometry_without_hit_roundtrips", ^{
        NSMutableDictionary *node = TraceWireNode(5); node[@"geometry"] = TraceGeometry();
        NSDictionary *frame = TraceWireFrame(node);
        Require([[PGObservationTrace frameForScreen:TraceDecodeV5(frame)] isEqual:frame], @"v5 geometry with hit_test=null must remain distinct from missing keys");
    });
    for(NSNumber *visible in @[@YES, @NO])
        scenario([NSString stringWithFormat:@"visibility_v5_legacy_visible_independent_%@", visible], ^{
            NSMutableDictionary *node = TraceWireNode(5); node[@"visible"] = visible;
            NSDictionary *frame = TraceWireFrame(node); PGStepScreen *decoded = TraceDecodeV5(frame);
            Require(decoded.nodes.count == 1 && decoded.nodes[0].visible == visible.boolValue &&
                [[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"unknown visibility must neither drop hidden nodes nor rewrite the legacy visible flag");
        });
    for(NSInteger version = 1; version <= 4; version++)
    {
        scenario([NSString stringWithFormat:@"visibility_legacy_v%ld_exact_roundtrip", (long)version], ^{
            NSDictionary *frame = TraceWireFrame(TraceWireNode(version));
            PGStepScreen *decoded = [PGObservationTrace screenFromFrame:frame error:NULL];
            Require(decoded != nil && TraceVisibility(decoded.nodes[0]) == nil, @"legacy v1-v4 absence must decode as nil legacyunknown");
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"nil visibility must not silently upgrade legacy v1-v4 wire data");
        });
        scenario([NSString stringWithFormat:@"visibility_legacy_v%ld_rejects_new_field", (long)version], ^{
            NSMutableDictionary *node = TraceWireNode(version); node[@"visibility"] = TraceVisibilityFields(@"public_snapshot", @"unknown");
            TraceRejectNode(node, @"legacy v1-v4 must reject, not silently accept or discard, a visibility field");
        });
        scenario([NSString stringWithFormat:@"visibility_encoder_upgrades_v%ld_only_with_non_nil_evidence", (long)version], ^{
            NSDictionary *legacy = TraceWireFrame(TraceWireNode(version));
            PGStepScreen *decoded = [PGObservationTrace screenFromFrame:legacy error:NULL];
            Require(decoded != nil, @"legacy encoder-upgrade input must decode before adding visibility");
            NSDictionary *fields = TraceVisibilityFields(@"uikit_hierarchy", @"unknown");
            id evidence = TraceVisibilityInput(fields); Require(evidence != nil, @"valid encoder input evidence must be constructible");
            TracePutVisibility(decoded.nodes[0], evidence);
            NSDictionary *encoded = [PGObservationTrace frameForScreen:decoded];
            Require([encoded[@"complete"] isEqual:@YES], @"valid model visibility must encode as a complete frame");
            NSDictionary *actual = encoded[@"nodes"][0];
            Require([actual[@"nodeVersion"] isEqual:@5] && [actual[@"visibility"] isEqual:fields], @"encoder silently dropped supplied visibility instead of emitting nodeVersion 5");
            Require(actual[@"geometry"] != nil && actual[@"hit_test"] != nil && actual[@"enabled"] != nil,
                @"v5 encoder must emit explicit geometry/hit_test nulls and enabled");
            Require([actual[@"geometry"] isEqual:version >= 3 ? TraceGeometry() : NSNull.null] &&
                [actual[@"hit_test"] isEqual:version == 4 ? TraceHit(NO) : NSNull.null], @"v5 upgrade must retain legacy geometry/hit evidence without inventing evidence");
            TracePutVisibility(decoded.nodes[0], nil);
            Require([[PGObservationTrace frameForScreen:decoded] isEqual:legacy], @"clearing visibility must restore the exact original v1-v4 schema");
        });
    }
    for(NSString *key in [TraceWireNode(5) allKeys])
        scenario([@"visibility_v5_rejects_missing_" stringByAppendingString:key], ^{
            NSMutableDictionary *node = TraceWireNode(5); [node removeObjectForKey:key];
            TraceRejectNode(node, [@"v5 must reject a missing required node field: " stringByAppendingString:key]);
        });
    scenario(@"visibility_v5_rejects_extra_node_key", ^{
        NSMutableDictionary *node = TraceWireNode(5); node[@"futureEvidence"] = @YES;
        TraceRejectNode(node, @"v5 exact node key set must reject unknown fields");
    });
    NSDictionary *badNodeValues = @{
        @"nodeVersion": @[@YES, @5.0, @"5", @6, NSNull.null, @[], @{}],
        @"enabled": @[@0, @1, @"false", @[], @{}],
        @"visibility": @[NSNull.null, @YES, @"unknown", @[], @{}],
        @"geometry": @[@YES, @"unknown", @[], @{}],
        @"hit_test": @[@YES, @"unknown", @[], @{}],
        @"visible": @[@0, @1, NSNull.null, @"true"],
        @"interactive": @[@1], @"clickable": @[@0], @"scrollable": @[@1], @"sheet": @[@0],
        @"rect": @[@[@10, @40, @100], @[@10, @40, @100.0, @60], @[@10, @40, @YES, @60]],
        @"children": @[@YES, @{}, @"none"], @"type": @[@1], @"identifier": @[@YES],
        @"label": @[@[]], @"value": @[@{}], @"controller": @[@1], @"path": @[@YES]};
    for(NSString *key in badNodeValues) for(NSUInteger index = 0; index < [badNodeValues[key] count]; index++)
        scenario([NSString stringWithFormat:@"visibility_v5_rejects_%@_type_%lu", key, (unsigned long)index], ^{
            NSMutableDictionary *node = TraceWireNode(5); node[key] = badNodeValues[key][index];
            TraceRejectNode(node, [@"v5 must enforce inherited and evidence field types: " stringByAppendingString:key]);
        });
    for(NSString *key in @[@"version", @"basis", @"state"])
        scenario([@"visibility_v5_rejects_missing_evidence_" stringByAppendingString:key], ^{
            NSMutableDictionary *node = TraceWireNode(5), *fields = [node[@"visibility"] mutableCopy];
            [fields removeObjectForKey:key]; node[@"visibility"] = fields;
            TraceRejectNode(node, @"visibility evidence requires exactly version, basis and state");
        });
    NSDictionary *badEvidenceValues = @{
        @"version": @[@YES, @0, @2, @1.0, @"1", NSNull.null, @[], @{}],
        @"basis": @[@"snapshot", @"PUBLIC_SNAPSHOT", @"", @YES, NSNull.null, @[], @{}],
        @"state": @[@"visible", @"present", @"reachable", @"", @YES, @NO, @1, NSNull.null, @[], @{}]};
    for(NSString *key in badEvidenceValues) for(NSUInteger index = 0; index < [badEvidenceValues[key] count]; index++)
        scenario([NSString stringWithFormat:@"visibility_v5_rejects_evidence_%@_%lu", key, (unsigned long)index], ^{
            NSMutableDictionary *node = TraceWireNode(5), *fields = [node[@"visibility"] mutableCopy];
            fields[key] = badEvidenceValues[key][index]; node[@"visibility"] = fields;
            TraceRejectNode(node, @"visibility evidence must reject wrong types, versions and unsupported affirmative states");
        });
    scenario(@"visibility_v5_rejects_extra_evidence_key", ^{
        NSMutableDictionary *node = TraceWireNode(5), *fields = [node[@"visibility"] mutableCopy];
        fields[@"visible"] = @YES; node[@"visibility"] = fields;
        TraceRejectNode(node, @"visibility evidence must reject an extra affirmative visible flag");
    });
    for(NSString *basis in @[@"public_snapshot", @"pixels"])
        scenario([@"visibility_v5_rejects_not_present_for_" stringByAppendingString:basis], ^{
            NSMutableDictionary *node = TraceWireNode(5); node[@"visibility"] = TraceVisibilityFields(basis, @"not_present");
            TraceRejectNode(node, @"public snapshots and pixels cannot supply negative hierarchy visibility proof");
        });
    scenario(@"visibility_v5_rejects_hit_without_geometry", ^{
        NSMutableDictionary *node = TraceWireNode(5); node[@"hit_test"] = TraceHit(YES);
        TraceRejectNode(node, @"non-null hit_test requires non-null valid geometry");
    });
    scenario(@"visibility_v5_rejects_geometry_rect_mismatch", ^{
        NSMutableDictionary *node = TraceWireNode(5); node[@"geometry"] = TraceGeometry(); node[@"rect"] = @[@11, @40, @100, @60];
        TraceRejectNode(node, @"v5 geometry must match the node rect even when hit_test is null");
    });
    scenario(@"visibility_v5_rejects_hit_geometry_mismatch", ^{
        NSMutableDictionary *node = TraceWireNode(5); node[@"geometry"] = TraceGeometry();
        NSMutableDictionary *hit = [TraceHit(NO) mutableCopy]; hit[@"point"] = @[@61, @70]; node[@"hit_test"] = hit;
        TraceRejectNode(node, @"v5 hit evidence must match the geometry action center");
    });
    for(id bad in @[NSNull.null, @"unknown", @{}, TraceVisibilityFields(@"public_snapshot", @"unknown")])
        scenario([NSString stringWithFormat:@"visibility_encoder_rejects_untyped_%@_%@", [bad class], bad], ^{
            PGElementNode *node = Node(@"Button", @"trace.target", @"Continue", (PGElementRect){10, 40, 100, 60});
            TracePutVisibility(node, bad);
            NSDictionary *encoded = [PGObservationTrace frameForScreen:Screen(@[node], @"Trace.Page", 1)];
            Require([encoded[@"complete"] isEqual:@NO] && [encoded[@"reason"] isEqual:@"invalid_node_visibility"],
                @"encoder must reject non-evidence visibility objects instead of discarding or coercing them");
        });
    scenario(@"visibility_encoder_rejects_invalid_evidence_instance", ^{
        Class evidenceClass = NSClassFromString(@"PGVisibilityEvidence");
        id invalid = evidenceClass ? [evidenceClass new] : [PGTraceOldVisibilityInput new];
        PGElementNode *node = Node(@"Button", @"trace.target", @"Continue", (PGElementRect){10, 40, 100, 60});
        TracePutVisibility(node, invalid);
        NSDictionary *encoded = [PGObservationTrace frameForScreen:Screen(@[node], @"Trace.Page", 1)];
        Require([encoded[@"complete"] isEqual:@NO] && [encoded[@"reason"] isEqual:@"invalid_node_visibility"],
            @"encoder must reject an allocated but invalid evidence instance before serializing its fields");
    });
    for(NSString *variant in @[@"geometry_class", @"geometry_rect", @"hit_without_geometry", @"hit_class"])
        scenario([@"visibility_encoder_rejects_invalid_" stringByAppendingString:variant], ^{
            PGStepScreen *screen = [PGObservationTrace screenFromFrame:TraceWireFrame(TraceWireNode(4)) error:NULL];
            Require(screen != nil, @"invalid-model fixture must start from valid legacy geometry/hit evidence");
            PGElementNode *node = screen.nodes[0];
            TracePutVisibility(node, TraceVisibilityInput(TraceVisibilityFields(@"uikit_hierarchy", @"unknown")));
            if([variant isEqual:@"geometry_class"]) [node setValue:NSNull.null forKey:@"geometry"];
            else if([variant isEqual:@"geometry_rect"]) node.rect = (PGElementRect){11, 40, 100, 60};
            else if([variant isEqual:@"hit_without_geometry"]) [node setValue:nil forKey:@"geometry"];
            else [node setValue:NSNull.null forKey:@"hitTest"];
            NSDictionary *encoded = [PGObservationTrace frameForScreen:screen];
            NSString *reason = [variant hasPrefix:@"geometry"] ? @"invalid_node_geometry" : @"invalid_node_hit_test";
            Require([encoded[@"complete"] isEqual:@NO] && [encoded[@"reason"] isEqual:reason],
                @"v5 upgrade must not launder invalid geometry or hit evidence into null/unknown");
        });
    scenario(@"visibility_v5_mixed_nested_pixels_preserve_tree_and_frame_identity", ^{
        NSMutableDictionary *root = TraceWireNode(1), *child = TraceWireNode(5), *pixel = TraceWireNode(5);
        child[@"visibility"] = TraceVisibilityFields(@"uikit_hierarchy", @"not_present"); child[@"visible"] = @NO;
        child[@"children"] = NSNull.null; child[@"label"] = NSNull.null; child[@"value"] = @"";
        root[@"children"] = @[child]; pixel[@"visibility"] = TraceVisibilityFields(@"pixels", @"unknown");
        NSMutableDictionary *frame = TraceWireFrame(root);
        frame[@"nodes"] = @[root, TraceWireNode(2), TraceWireNode(3), TraceWireNode(4)]; frame[@"pixelNodes"] = @[pixel];
        PGStepScreen *decoded = TraceDecodeV5(frame);
        Require(decoded.nodes.count == 4 && decoded.nodes[0].children.count == 1 && decoded.pixelNodes.count == 1,
            @"visibility codec must preserve complete semantic and visual trees, order and nested nodes");
        Require([[PGObservationTrace frameForScreen:decoded] isEqual:frame], @"mixed v1-v5 nesting must preserve exact frame fields, nil/empty strings, legacy versions and pixel evidence");
    });
    for(NSNumber *structured in @[@NO, @YES])
        scenario([NSString stringWithFormat:@"visibility_v5_snapshot_outer_shape_%@", structured], ^{
            PGStepSnapshot *snapshot = [PGStepSnapshot new]; snapshot.nodes = @[];
            if(structured.boolValue) { snapshot.navigationOnly = @NO; snapshot.bodyAvailable = YES; snapshot.sourceObservationID = @"trace-v5"; }
            NSMutableDictionary *fields = Clone([PGObservationTrace fieldsForSnapshot:snapshot]); fields[@"nodes"] = @[TraceWireNode(5)];
            NSError *error = nil; PGStepSnapshot *decoded = [PGObservationTrace snapshotFromFields:fields error:&error];
            Require(decoded != nil && error == nil && fields.count == (structured.boolValue ? 10 : 6), @"v5 nodes must decode in both existing snapshot envelopes");
            Require([[PGObservationTrace fieldsForSnapshot:decoded] isEqual:fields], @"v5 nodes must not change legacy or structured snapshot outer fields");
        });
    scenario(@"visibility_encoder_freezes_fields_before_model_mutation", ^{
        PGElementNode *node = Node(@"Button", @"trace.target", @"Continue", (PGElementRect){10, 40, 100, 60});
        NSDictionary *unknown = TraceVisibilityFields(@"uikit_hierarchy", @"unknown");
        TracePutVisibility(node, TraceVisibilityInput(unknown)); PGStepScreen *screen = Screen(@[node], @"Trace.Page", 1);
        WriterCheck(^(PGObservationTrace *trace) {
            [trace recordScreen:screen stage:@"visibility_frozen" uptime:100];
            TracePutVisibility(node, TraceVisibilityInput(TraceVisibilityFields(@"uikit_hierarchy", @"not_present")));
        }, ^(NSArray *records, NSUInteger bytes) {
            NSDictionary *saved = records[1][@"payload"][@"frame"][@"nodes"][0];
            Require([saved[@"nodeVersion"] isEqual:@5] && [saved[@"visibility"] isEqual:unknown], @"trace writer must freeze v5 visibility before a later model evidence replacement");
        });
    });
}
