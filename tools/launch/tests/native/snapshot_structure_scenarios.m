// Constructed public trees exercise the real converter/codec. They cannot
// simulate UIKit hit routing or recover a pruned historical device tree.
#define main PGStructureUnusedPipelineMain
#include "snapshot_pipeline_scenarios.m"
#undef main
#import "PGVisibilityEvidence.h"

static NSUInteger PGStructureProbeReads;
@interface PGStructureProbeString : NSString
@end
@implementation PGStructureProbeString
- (NSUInteger)length { PGStructureProbeReads++; return 512; }
- (unichar)characterAtIndex:(NSUInteger)index { PGStructureProbeReads++; return 'x'; }
@end

@class PGSnapshotStructure;
@interface PGSnapshotTree (PGStructureCaptureContract)
+ (NSArray<PGElementNode *> *)nodesFromApplication:(XCUIApplication *)application
    pageName:(NSString **)pageName outsideApp:(BOOL *)outsideApp navigationOnly:(BOOL *)navigationOnly
    bodyAvailable:(BOOL *)bodyAvailable exclusion:(PGElementExclusion *)exclusion
    bodyTextPaths:(NSArray<NSString *> **)bodyTextPaths structure:(PGSnapshotStructure * __strong *)structure;
@end
@protocol PGStructureValueContract <NSObject>
+ (id)structureFromFields:(id)fields;
- (NSDictionary *)fields;
@end

static id StructureParse(id fields)
{
    Class cls=NSClassFromString(@"PGSnapshotStructure");
    return [cls respondsToSelector:@selector(structureFromFields:)] ? [(Class<PGStructureValueContract>)cls structureFromFields:fields] : nil;
}
static NSDictionary *StructureFields(id value)
{
    return [value respondsToSelector:@selector(fields)] ? [value fields] : nil;
}
static NSArray *StructureCapture(PGSnapshotApplication *app, PGElementExclusion *exclusion, id __strong *context)
{
    *context=nil;
    if([PGSnapshotTree respondsToSelector:@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:bodyTextPaths:structure:)])
        return [PGSnapshotTree nodesFromApplication:app pageName:NULL outsideApp:NULL navigationOnly:NULL
            bodyAvailable:NULL exclusion:exclusion bodyTextPaths:NULL structure:context];
    // A frozen old implementation still runs its real conversion. A red
    // result must be missing structure, never a missing-selector compile error.
    return [PGSnapshotTree nodesFromApplication:app pageName:NULL outsideApp:NULL navigationOnly:NULL
        bodyAvailable:NULL exclusion:exclusion bodyTextPaths:NULL];
}
static NSDictionary *StructureNode(NSString *path, id parent, NSUInteger childCount)
{
    return @{@"path":path,@"parent":parent,@"elementType":@0,@"frame":@[@0,@0,@390,@844],
        @"enabled":@YES,@"childCount":@(childCount)};
}
static NSDictionary *StructureFixture(void)
{
    return @{@"version":@1,@"basis":@"public_snapshot",@"generation":@"structure-test-generation",
        @"status":@"complete",@"reasons":@[],@"nodes":@[StructureNode(@"0",NSNull.null,1),StructureNode(@"0/0",@"0",0)]};
}
static id StructureClone(id fields)
{
    NSData *data=[NSJSONSerialization dataWithJSONObject:fields options:0 error:NULL];
    return [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL];
}
static void StructureSetSnapshot(PGStepSnapshot *snapshot, id context)
{
    Require([snapshot respondsToSelector:NSSelectorFromString(@"setStructure:")],@"snapshot discards pre-prune structure");
    [snapshot setValue:context forKey:@"structure"];
}

int main(void)
{
    @autoreleasepool {
        NSMutableArray *results=[NSMutableArray new];
        void (^run)(NSString *,void(^)(NSMutableDictionary *))=^(NSString *name,void(^body)(NSMutableDictionary *)) {
            NSMutableDictionary *row=[@{@"name":name,@"passed":@NO} mutableCopy];
            @try {body(row);row[@"passed"]=@YES;} @catch(NSException *e) {row[@"reason"]=e.reason?:e.name;}
            [results addObject:row];
        };
        run(@"structure_capture_before_type_size_exclusion_pruning",^(NSMutableDictionary *a) {
            PGSnapshotApplication *app=[PGSnapshotApplication new];
            app.root=Root(@[Snapshot(XCUIElementTypeOther,@"debug-wrapper",@"private text not copied",CGRectMake(0,0,390,844),
                @[Snapshot(XCUIElementTypeSheet,@"",@"",CGRectMake(20,300,350,300),@[Button(@"Confirm")])]),
                Snapshot(XCUIElementTypeStaticText,@"",@"tiny",CGRectMake(0,0,1,1),nil)]);
            id context=nil;
            NSArray *nodes=StructureCapture(app,[[PGElementExclusion alloc] initWithNames:@[@"debug-wrapper"]],&context);
            NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require([f[@"status"] isEqual:@"complete"] && [f[@"nodes"] count]==5,@"full containers/filtered descendants lost before action pruning");
            Require(app.reads==1 && nodes.count==0,@"structure must not add UI reads or restore excluded action nodes");
            Require([f[@"nodes"][2][@"elementType"] integerValue]==XCUIElementTypeSheet &&
                [f[@"nodes"][3][@"parent"] isEqual:@"0/0/0"],@"native type and original parent lost");
            Require([NSJSONSerialization dataWithJSONObject:f options:0 error:NULL]!=nil,@"structure must be JSON");
            NSString *encoded=[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:f options:0 error:NULL] encoding:NSUTF8StringEncoding];
            Require(![encoded containsString:@"private text"] && ![encoded containsString:@"Confirm"] && ![encoded containsString:@"debug-wrapper"],@"raw structure need not duplicate UI text/IDs");
        });
        run(@"structure_same_read_generation_and_raw_path_join",^(NSMutableDictionary *a) {
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,844),@[Button(@"Open")])]);
            id first=nil,second=nil;NSArray *nodes=StructureCapture(app,nil,&first);StructureCapture(app,nil,&second);
            NSDictionary *f=StructureFields(first);a[@"structure"]=f?:NSNull.null;
            Require(f!=nil && [nodes.firstObject ownership]!=nil,@"missing capture generation");
            NSDictionary *ownership=[nodes.firstObject ownership].fields;
            Require([ownership[@"generation"] isEqual:f[@"generation"]] && [ownership[@"path"] isEqual:@"0/0/0"],@"structure is not joined to same raw read");
            Require(![f[@"generation"] isEqual:StructureFields(second)[@"generation"]] && app.reads==2,@"a fresh capture must not reuse the old generation");
        });
        run(@"structure_preserves_after_200_action_cap",^(NSMutableDictionary *a) {
            NSMutableArray *children=[NSMutableArray new];for(NSUInteger i=0;i<210;i++) [children addObject:Button(@"Open")];
            [children addObject:Snapshot(XCUIElementTypeDialog,@"",@"",CGRectMake(0,0,390,844),nil)];
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(children);id context=nil;
            NSArray *nodes=StructureCapture(app,nil,&context);NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require(nodes.count==200 && [f[@"nodes"] count]==212 && [f[@"status"] isEqual:@"complete"],@"action cap erased independent raw containers");
            Require([f[@"nodes"][211][@"elementType"] integerValue]==XCUIElementTypeDialog,@"last native container was lost");
        });
        run(@"structure_node_limit_is_truncated_not_no_modal",^(NSMutableDictionary *a) {
            NSMutableArray *children=[NSMutableArray new];for(NSUInteger i=0;i<520;i++) [children addObject:Button(@"Open")];
            [children addObject:Snapshot(XCUIElementTypeSheet,@"",@"",CGRectMake(0,0,390,844),nil)];
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(children);id context=nil;StructureCapture(app,nil,&context);
            NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require([f[@"status"] isEqual:@"truncated"] && [f[@"reasons"] containsObject:@"node_limit"] &&
                [f[@"nodes"] count]<=512,@"omitted suffix must not be a complete empty-modal claim");
            Require([f[@"nodes"][0][@"childCount"] unsignedIntegerValue]==521,@"original child count must survive truncation");
            Require(StructureParse(f)!=nil,@"captured truncated prefix violates its own contract");
        });
        run(@"structure_depth_limit_is_explicit",^(NSMutableDictionary *a) {
            PGHostPublicSnapshot *child=Button(@"Open");for(NSUInteger i=0;i<34;i++) child=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,844),@[child]);
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[child]);id context=nil;StructureCapture(app,nil,&context);
            NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require([f[@"status"] isEqual:@"truncated"] && [f[@"reasons"] containsObject:@"depth_limit"],@"depth clipping cannot declare complete");
            Require(StructureParse(f)!=nil && [f[@"nodes"] count]<=31,@"depth-bound prefix must remain valid");
        });
        run(@"structure_invalid_raw_geometry_is_unavailable_without_inventing_frame",^(NSMutableDictionary *a) {
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(NAN,0,10,10),nil)]);id context=nil;
            StructureCapture(app,nil,&context);NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require([f[@"status"] isEqual:@"unavailable"] && [f[@"reasons"] isEqual:@[@"invalid_structure"]] && [f[@"nodes"] count]==0,@"invalid raw geometry must not be sanitized into complete evidence");
        });
        run(@"structure_byte_limit_stops_a_valid_prefix",^(NSMutableDictionary *a) {
            NSMutableArray *leaves=[NSMutableArray new];for(NSUInteger i=0;i<510;i++) [leaves addObject:Button(@"Open")];
            PGHostPublicSnapshot *branch=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,844),leaves);
            for(NSUInteger i=0;i<28;i++) branch=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,844),@[branch]);
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[branch]);id context=nil;StructureCapture(app,nil,&context);
            NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
            Require([f[@"status"] isEqual:@"truncated"] && [f[@"reasons"] containsObject:@"byte_limit"],@"large paths must hit a byte bound before an oversized record");
            Require(StructureParse(f)!=nil && [NSJSONSerialization dataWithJSONObject:f options:0 error:NULL].length<=131072,@"byte-truncated context is not a valid bounded prefix");
        });
        for(NSString *variant in @[@"nil",@"error",@"exception",@"no_application"])
            run([@"structure_transport_" stringByAppendingString:variant],^(NSMutableDictionary *a) {
                PGSnapshotApplication *app=[PGSnapshotApplication new];app.throwsOnRead=[variant isEqual:@"exception"];
                if([variant isEqual:@"error"]) app.readError=[NSError errorWithDomain:@"Fixture" code:1 userInfo:nil];
                id context=nil;BOOL threw=NO;
                @try {StructureCapture([variant isEqual:@"no_application"]?nil:app,nil,&context);} @catch(NSException *e) {threw=YES;}
                NSDictionary *f=StructureFields(context);a[@"structure"]=f?:NSNull.null;
                Require([f[@"status"] isEqual:@"unavailable"] && [f[@"reasons"] isEqual:@[@"transport_error"]],@"transport loss must report unavailable");
                Require(threw!=[variant isEqual:@"no_application"],@"original nil/exception conversion behavior must be preserved");
            });
        run(@"structure_container_order_is_not_interaction_authority",^(NSMutableDictionary *a) {
            NSMutableArray *probes=[NSMutableArray new];a[@"probes"]=probes;
            for(NSNumber *reverse in @[@NO,@YES])
            {
                PGHostPublicSnapshot *first=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,844),@[Button(@"A")]);
                PGHostPublicSnapshot *second=Snapshot(XCUIElementTypeDialog,@"",@"",CGRectMake(20,300,350,300),@[Button(@"B")]);
                PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(reverse.boolValue?@[second,first]:@[first,second]);id context=nil;
                NSArray *nodes=StructureCapture(app,nil,&context);NSDictionary *f=StructureFields(context);[probes addObject:f?:NSNull.null];
                Require([f[@"status"] isEqual:@"complete"] && [f[@"nodes"] count]==5,@"nested context not preserved");
                for(PGElementNode *n in nodes) Require([PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0] &&
                    [n.visibility.fields[@"state"] isEqual:@"unknown"],@"raw type/order must not manufacture known blocked/foreground");
                for(NSDictionary *n in f[@"nodes"]) Require([n count]==6,@"structure must not carry unproved modal/z-order/receiver claims");
            }
        });
        run(@"structure_value_freezes_nested_mutable_input",^(NSMutableDictionary *a) {
            NSMutableDictionary *input=StructureClone(StructureFixture());id value=StructureParse(input);Require(value!=nil,@"valid value not supported");
            input[@"nodes"][0][@"frame"][2]=@1;input[@"nodes"][1][@"path"]=@"changed";
            Require([StructureFields(value) isEqual:StructureFixture()],@"mutable caller changed accepted facts");
            a[@"structure"]=StructureFields(value);
        });
        run(@"structure_rejects_malformed_shape_before_copying_nested_strings",^(NSMutableDictionary *a) {
            Require(StructureParse(StructureFixture())!=nil,@"valid control must parse");
            NSMutableDictionary *input=StructureClone(StructureFixture());
            NSString *probe=[PGStructureProbeString new];
            NSArray *nested=@[probe,probe,probe,probe];
            input[@"status"]=@"truncated";input[@"reasons"]=@[nested,nested,nested,nested];
            PGStructureProbeReads=0;
            Require(StructureParse(input)==nil,@"nested reason arrays must be rejected");
            a[@"string_reads"]=@(PGStructureProbeReads);
            Require(PGStructureProbeReads==0,@"malformed shape copied string payload before rejection");
        });
        NSArray *invalids=@[@"extra",@"boolean_version",@"floating_version",@"unknown_basis",@"empty_generation",@"unknown_status",@"complete_with_reason",
            @"truncated_without_reason",@"unavailable_with_nodes",@"duplicate_path",@"orphan",@"child_gap",@"parent_count",@"depth_first_order",
            @"boolean_type",@"fractional_type",@"integer_enabled",@"negative_size",@"bad_frame",@"unknown_reason",@"noncanonical_path"];
        for(NSString *variant in invalids) run([@"structure_reject_" stringByAppendingString:variant],^(NSMutableDictionary *a) {
            Require(StructureParse(StructureFixture())!=nil,@"validator absent; malformed rejection alone proves nothing");
            NSMutableDictionary *f=StructureClone(StructureFixture());
            if([variant isEqual:@"extra"]) f[@"frontmost"]=@YES;
            if([variant isEqual:@"boolean_version"]) f[@"version"]=@YES;
            if([variant isEqual:@"floating_version"]) f[@"version"]=@1.0;
            if([variant isEqual:@"unknown_basis"]) f[@"basis"]=@"pixels";
            if([variant isEqual:@"empty_generation"]) f[@"generation"]=@"";
            if([variant isEqual:@"unknown_status"]) f[@"status"]=@"no_modal";
            if([variant isEqual:@"complete_with_reason"]) f[@"reasons"]=@[@"node_limit"];
            if([variant isEqual:@"truncated_without_reason"]) f[@"status"]=@"truncated";
            if([variant isEqual:@"unavailable_with_nodes"]) {f[@"status"]=@"unavailable";f[@"reasons"]=@[@"transport_error"];}
            if([variant isEqual:@"duplicate_path"]) [f[@"nodes"] addObject:f[@"nodes"][1]];
            if([variant isEqual:@"orphan"]) f[@"nodes"][1][@"parent"]=@"0/2";
            if([variant isEqual:@"child_gap"]) f[@"nodes"][1][@"path"]=@"0/1";
            if([variant isEqual:@"parent_count"]) f[@"nodes"][0][@"childCount"]=@0;
            if([variant isEqual:@"depth_first_order"]) f[@"nodes"]=@[StructureNode(@"0",NSNull.null,2),StructureNode(@"0/0",@"0",1),StructureNode(@"0/1",@"0",0),StructureNode(@"0/0/0",@"0/0",0)];
            if([variant isEqual:@"boolean_type"]) f[@"nodes"][0][@"elementType"]=@YES;
            if([variant isEqual:@"fractional_type"]) f[@"nodes"][0][@"elementType"]=@2.5;
            if([variant isEqual:@"integer_enabled"]) f[@"nodes"][0][@"enabled"]=@1;
            if([variant isEqual:@"negative_size"]) f[@"nodes"][0][@"frame"][2]=@-1;
            if([variant isEqual:@"bad_frame"]) f[@"nodes"][0][@"frame"]=@[@0,@0,@YES,@844];
            if([variant isEqual:@"unknown_reason"]) {f[@"status"]=@"truncated";f[@"reasons"]=@[@"no_modal"];}
            if([variant isEqual:@"noncanonical_path"]) f[@"nodes"][1][@"path"]=@"0/00";
            Require(StructureParse(f)==nil,@"malformed structure accepted");
        });
        run(@"structure_snapshot_and_screen_codec_roundtrip",^(NSMutableDictionary *a) {
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[Button(@"Open")]);id context=nil;NSArray *nodes=StructureCapture(app,nil,&context);
            Require(context!=nil,@"missing captured structure");
            PGStepSnapshot *snapshot=[PGStepSnapshot new];snapshot.nodes=nodes;StructureSetSnapshot(snapshot,context);
            NSDictionary *fields=[PGObservationTrace fieldsForSnapshot:snapshot];a[@"snapshot"]=fields;
            Require([fields[@"snapshotStructure"] isEqual:StructureFields(context)],@"snapshot codec discarded independent facts");
            PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:fields error:NULL];
            Require([StructureFields([decoded valueForKey:@"structure"]) isEqual:StructureFields(context)],@"snapshot roundtrip lost structure");
            PGStepScreen *screen=[PGStepScreen new];screen.source=@"snapshot";screen.nodes=nodes;screen.pixelNodes=nil;
            Require([screen respondsToSelector:NSSelectorFromString(@"setSnapshotStructure:")],@"screen lacks same-read structure carrier");
            [screen setValue:context forKey:@"snapshotStructure"];
            NSDictionary *frame=[PGObservationTrace frameForScreen:screen];a[@"frame"]=frame;
            Require([frame[@"snapshotStructure"] isEqual:StructureFields(context)],@"frame codec lost structure");
            PGStepScreen *restored=[PGObservationTrace screenFromFrame:frame error:NULL];
            Require([StructureFields([restored valueForKey:@"snapshotStructure"]) isEqual:StructureFields(context)],@"frame roundtrip lost structure");
            NSMutableDictionary *wrong=[fields mutableCopy];NSMutableDictionary *changed=[fields[@"snapshotStructure"] mutableCopy];changed[@"generation"]=@"other-generation";wrong[@"snapshotStructure"]=changed;
            Require([PGObservationTrace snapshotFromFields:wrong error:NULL]==nil,@"cross-generation structure joined retained ownership");
            [wrong removeObjectForKey:@"snapshotStructure"];
            Require([PGObservationTrace snapshotFromFields:wrong error:NULL]!=nil,@"historical snapshots without evidence must remain readable");
        });
        run(@"structure_legacy_snapshot_and_frame_remain_unknown",^(NSMutableDictionary *a) {
            PGStepSnapshot *snapshot=[PGStepSnapshot new];snapshot.nodes=@[];
            NSDictionary *fields=[PGObservationTrace fieldsForSnapshot:snapshot];PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:fields error:NULL];
            Require(decoded!=nil && fields[@"snapshotStructure"]==nil,@"missing structure must stay legacy unknown");
            PGStepScreen *screen=[PGStepScreen new];screen.nodes=@[];NSDictionary *frame=[PGObservationTrace frameForScreen:screen];
            Require([PGObservationTrace screenFromFrame:frame error:NULL]!=nil && frame[@"snapshotStructure"]==nil,@"legacy frame rejected or upgraded");
        });
        run(@"structure_mixed_screen_nodes_do_not_gain_same_read_authority",^(NSMutableDictionary *a) {
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[Button(@"Open")]);id before=nil,after=nil;
            NSArray *oldNodes=StructureCapture(app,nil,&before);StructureCapture(app,nil,&after);
            PGStepScreen *screen=[PGStepScreen new];screen.nodes=oldNodes;screen.source=@"combined";
            Require([screen respondsToSelector:NSSelectorFromString(@"setSnapshotStructure:")],@"missing independent screen carrier");
            [screen setValue:after forKey:@"snapshotStructure"];
            NSDictionary *frame=[PGObservationTrace frameForScreen:screen];a[@"frame"]=frame;
            Require([PGObservationTrace screenFromFrame:frame error:NULL]!=nil,@"a mixed/cache screen must preserve independent raw facts without faking a same-read node join");
            PGStepSnapshot *snapshot=[PGStepSnapshot new];snapshot.nodes=oldNodes;StructureSetSnapshot(snapshot,after);
            Require([PGObservationTrace fieldsForSnapshot:snapshot][@"complete"]==nil || ![[PGObservationTrace fieldsForSnapshot:snapshot][@"complete"] boolValue],@"an actual snapshot must reject cross-generation action nodes");
        });
        BOOL passed=YES;for(NSDictionary *row in results) if(![row[@"passed"] boolValue]) passed=NO;
        NSDictionary *report=@{@"passed":@(passed),@"scenarios":results,@"limits":@[@"Host-constructed public snapshot trees; no physical touch interception or device cache executed.",@"Raw tree structure is neither modal nor foreground authorization."]};
        NSData *data=[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:NULL];
        fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);return passed?0:1;
    }
}
