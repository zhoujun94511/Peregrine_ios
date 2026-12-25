// Reuse public transport fixtures and property carriers only; its old main is
// never executed. Conversion and snapshot encode/decode are real production.
#define main PGUnusedSnapshotPipelineMain
#include "snapshot_pipeline_scenarios.m"
#undef main

@interface PGSnapshotTree (PGBodyTextFixtureAPI)
+ (NSArray *)nodesFromApplication:(XCUIApplication *)app pageName:(NSString **)page outsideApp:(BOOL *)outside navigationOnly:(BOOL *)nav bodyAvailable:(BOOL *)body exclusion:(PGElementExclusion *)exclusion bodyTextPaths:(NSArray **)paths;
@end

static void BTCase(NSMutableArray *rows, NSString *name, void (^block)(void))
{
    @try { block(); [rows addObject:@{@"name":name,@"passed":@YES}]; }
    @catch(NSException *e) { [rows addObject:@{@"name":name,@"passed":@NO,@"reason":e.reason?:e.name}]; }
}
static PGHostPublicSnapshot *BTText(NSString *name)
{ return Snapshot(XCUIElementTypeStaticText,@"",name,CGRectMake(20,220,300,60),nil); }
static NSArray *BTRead(PGHostPublicSnapshot *root, PGElementExclusion *exclusion, NSArray **paths, BOOL *body)
{
    PGSnapshotApplication *app=[PGSnapshotApplication new]; app.root=root;
    NSString *page=nil;BOOL outside=NO,nav=NO;
    SEL api=@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:bodyTextPaths:);
    if([PGSnapshotTree respondsToSelector:api])
        return [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&nav bodyAvailable:body exclusion:exclusion bodyTextPaths:paths];
    // Frozen old source runs its real converter, exposing its missing evidence
    // as nil rather than a compilation failure or emulated new implementation.
    if(paths) *paths=nil;
    return [PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&nav bodyAvailable:body exclusion:exclusion];
}
static PGStepSnapshot *BTSnapshot(void)
{
    PGElementNode *text=[PGElementNode new];text.type=@"StaticText";text.label=@"Article title";
    text.identifier=@"";text.value=@"";text.path=@"StaticText[0]";text.controller=@"";
    text.visible=YES;text.enabled=@YES;text.children=@[];text.rect=(PGElementRect){20,220,300,60};
    PGElementNode *button=[PGElementNode new];button.type=@"Button";button.label=@"";
    button.identifier=@"";button.value=@"";button.path=@"Button[0]";button.controller=@"";
    button.visible=YES;button.enabled=@YES;button.clickable=YES;button.interactive=YES;
    button.children=@[];button.rect=(PGElementRect){20,400,100,44};
    PGStepSnapshot *s=[PGStepSnapshot new];s.nodes=@[text,button];s.navigationOnly=@NO;
    s.bodyAvailable=YES;s.sourceObservationID=@"capture-1";return s;
}
static void BTSet(PGStepSnapshot *snapshot,id paths)
{ if([snapshot respondsToSelector:NSSelectorFromString(@"setBodyTextPaths:")]) [snapshot setValue:paths forKey:@"bodyTextPaths"]; }
static id BTGet(PGStepSnapshot *snapshot)
{ return [snapshot respondsToSelector:NSSelectorFromString(@"bodyTextPaths")] ? [snapshot valueForKey:@"bodyTextPaths"] : nil; }

static void BTRecordedCase(NSMutableArray *rows, NSString *name, void (^block)(NSMutableDictionary *))
{
    NSMutableDictionary *evidence=[NSMutableDictionary new];
    BTCase(rows,name,^{block(evidence);});
    NSMutableDictionary *row=[rows.lastObject mutableCopy];row[@"evidence"]=evidence;
    rows[rows.count-1]=row;
}
static PGOverlayDecision *BTPreviewGate(CGRect imageFrame, CGRect closeFrame, NSMutableDictionary *evidence)
{
    PGHostPublicSnapshot *image=Snapshot(XCUIElementTypeImage,@"",@"Photo viewer",imageFrame,nil);
    PGHostPublicSnapshot *close=Snapshot(XCUIElementTypeButton,@"",@"Close",closeFrame,nil);
    PGHostPublicSnapshot *root=Snapshot(XCUIElementTypeApplication,@"host.target",@"",CGRectMake(0,0,402,874),@[image,close]);
    NSArray *paths=nil;BOOL body=NO;
    NSArray *nodes=BTRead(root,nil,&paths,&body);
    PGStepScreen *screen=[PGStepScreen new];screen.nodes=nodes;screen.screenSize=root.frame.size;
    screen.pixelSize=root.frame.size;screen.usePoints=YES;screen.source=@"snapshot";
    screen.hierarchyInspected=YES;screen.fingerprint=[PGElementNode fingerprintOfNodes:nodes];
    PGOverlayDecision *decision=[[PGImageGate new] decisionForScreen:screen application:[PGSnapshotApplication new]];
    NSUInteger images=0;NSMutableArray *fields=[NSMutableArray new];
    for(PGElementNode *node in nodes){if([node.type isEqual:@"Image"]) images++;[fields addObject:NodeFields(node)];}
    evidence[@"image_frame"]=@[@(imageFrame.origin.x),@(imageFrame.origin.y),@(imageFrame.size.width),@(imageFrame.size.height)];
    evidence[@"nodes"]=fields;evidence[@"image_node_count"]=@(images);evidence[@"body_available"]=@(body);
    evidence[@"gate_action"]=@(decision.action);evidence[@"operate_act"]=decision.operate.act?:@"";
    evidence[@"outcome_scene"]=decision.outcomeScene?:@"";
    evidence[@"close_decision_count"]=@([decision.operate.act isEqual:@"CLICK"]?1:0);
    return decision;
}

int main(void)
{
    @autoreleasepool {
        NSMutableArray *rows=[NSMutableArray new];
        BTRecordedCase(rows,@"device_preview_original_fullscreen_has_zero_first_close",^(NSMutableDictionary *evidence){
            CGFloat w=402,h=874;
            // Explicit old-input control, not a claim that it is usable.
            PGOverlayDecision *decision=BTPreviewGate(CGRectMake(0,0,w,h),PG_DEVICE_CLOSE_RECT,evidence);
            Require([evidence[@"image_node_count"] integerValue]==0,@"original fullscreen image was expected to be filtered");
            Require(decision.action==PGOverlayActionNone && !decision.operate,@"old fixture unexpectedly supplied a first-frame close");
        });
        BTRecordedCase(rows,@"device_preview_actual_fixture_first_frame_must_close",^(NSMutableDictionary *evidence){
            CGFloat w=402,h=874;
            PGOverlayDecision *decision=BTPreviewGate(PG_DEVICE_PREVIEW_RECT,PG_DEVICE_CLOSE_RECT,evidence);
            Require(decision.action==PGOverlayActionOperate && [decision.operate.act isEqual:@"CLICK"] &&
                    [decision.outcomeScene isEqual:@"image_preview"],@"actual fixture cannot produce an ImageGate close on its first observation");
            CGRect closeFrame=PG_DEVICE_CLOSE_RECT;PGElementRect rect=decision.operate.rect;
            Require(rect.left==closeFrame.origin.x && rect.top==closeFrame.origin.y &&
                    rect.width==closeFrame.size.width && rect.height==closeFrame.size.height,@"ImageGate close was not the fixture Close control");
            Require([evidence[@"image_node_count"] integerValue]==1,@"fixture preview label did not survive the real producer");
        });
        BTRecordedCase(rows,@"device_chrome_preconditions_two_navigation_texts_anonymous_body_button",^(NSMutableDictionary *evidence){
            PGHostPublicSnapshot *heading=Snapshot(XCUIElementTypeStaticText,@"",@"Navigation heading",CGRectMake(80,65,240,30),nil);
            PGHostPublicSnapshot *subtitle=Snapshot(XCUIElementTypeStaticText,@"",@"Navigation subtitle",CGRectMake(80,100,240,30),nil);
            PGHostPublicSnapshot *title=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(80,60,240,75),@[heading,subtitle]);
            PGHostPublicSnapshot *bar=Snapshot(XCUIElementTypeNavigationBar,@"",@"",CGRectMake(0,60,402,100),@[title]);
            PGHostPublicSnapshot *button=Snapshot(XCUIElementTypeButton,@"",@"",CGRectMake(25,380,140,150),nil);
            Require(bar.elementType==XCUIElementTypeNavigationBar && title.children.count==2 &&
                    heading.elementType==XCUIElementTypeStaticText && subtitle.elementType==XCUIElementTypeStaticText &&
                    button.enabled && !button.identifier.length && !button.label.length,@"chrome negative lacks its raw hierarchy preconditions");
            PGSnapshotApplication *app=[PGSnapshotApplication new];
            app.root=Snapshot(XCUIElementTypeApplication,@"host.target",@"",CGRectMake(0,0,402,874),@[bar,button]);
            NSArray *paths=nil;NSString *page=nil;BOOL outside=NO,nav=YES,body=NO;
            NSArray *nodes=[PGSnapshotTree nodesFromApplication:app pageName:&page outsideApp:&outside navigationOnly:&nav bodyAvailable:&body exclusion:nil bodyTextPaths:&paths];
            NSUInteger textCount=0,anonymousButtons=0;
            for(PGElementNode *node in nodes){
                if([node.type isEqual:@"StaticText"] && !node.clickable && !node.interactive)textCount++;
                if([node.type isEqual:@"Button"] && !node.identifier.length && !node.label.length && !node.value.length && node.clickable)anonymousButtons++;
            }
            evidence[@"raw_navigation_static_text_count"]=@2;evidence[@"retained_static_text_count"]=@(textCount);
            evidence[@"anonymous_button_count"]=@(anonymousButtons);evidence[@"body_available"]=@(body);
            evidence[@"navigation_only"]=@(nav);evidence[@"outside"]=@(outside);evidence[@"body_text_paths"]=paths?:NSNull.null;
            Require(textCount==2 && anonymousButtons==1 && body && !nav && !outside,@"chrome negative lost texts/control/bodyAvailable and would pass vacuously");
            Require([paths isEqual:@[]],@"navigation title/subtitle supplied body text qualification");
        });
        BTCase(rows,@"producer_body_static_text_paths",^{
            NSArray *paths=nil;BOOL body=NO;
            NSArray *nodes=BTRead(Root(@[BTText(@"Article title"),BTText(@"Article paragraph"),Button(@"")]),nil,&paths,&body);
            Require([paths isEqual:@[@"StaticText[0]",@"StaticText[1]"]],@"body paths not emitted after assignPaths");
            Require(nodes.count==3 && body,@"existing nodes/body strategy changed");
        });
        NSArray *chrome=@[@(XCUIElementTypeNavigationBar),@(XCUIElementTypeTabBar),@(XCUIElementTypeToolbar),@(XCUIElementTypeStatusBar),@(XCUIElementTypeKeyboard),@(XCUIElementTypeTextField),@(XCUIElementTypeSecureTextField),@(XCUIElementTypeTextView),@(XCUIElementTypeSearchField)];
        for(NSUInteger i=0;i<chrome.count;i++)
            BTCase(rows,[NSString stringWithFormat:@"producer_chrome_ancestor_%lu",(unsigned long)i],^{
                PGHostPublicSnapshot *nested=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,400),@[BTText(@"Chrome title"),BTText(@"Chrome subtitle")]);
                PGHostPublicSnapshot *parent=Snapshot([chrome[i] integerValue],@"",@"",CGRectMake(0,0,390,400),@[nested]);
                NSArray *paths=nil;BOOL body=NO;
                BTRead(Root(@[parent,BTText(@"Real body"),Button(@"")]),nil,&paths,&body);
                Require(paths!=nil && paths.count==1,@"chrome descendants leaked or body provenance missing");
            });
        for(NSString *variant in @[@"self",@"other",@"button",@"enabled_grandchild"])
            BTCase(rows,[@"producer_disabled_" stringByAppendingString:variant],^{
                PGHostPublicSnapshot *bad=BTText(@"Disabled text");
                if([variant isEqual:@"self"]) bad.enabled=NO;
                else {
                    if([variant isEqual:@"enabled_grandchild"]) bad=Snapshot(XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,400),@[bad]);
                    bad=Snapshot([variant isEqual:@"button"]?XCUIElementTypeButton:XCUIElementTypeOther,@"",@"",CGRectMake(0,0,390,400),@[bad]);bad.enabled=NO;
                }
                NSArray *paths=nil;BOOL body=NO;BTRead(Root(@[bad,BTText(@"Body")]),nil,&paths,&body);
                Require(paths!=nil && paths.count==1,@"disabled ancestry did not exclude text");
            });
        BTCase(rows,@"producer_excluded_ancestor",^{
            PGHostPublicSnapshot *container=Snapshot(XCUIElementTypeOther,@"debug.container",@"",CGRectMake(0,0,10,10),@[BTText(@"Excluded outside parent bounds")]);
            NSArray *paths=nil;BOOL body=NO;NSArray *nodes=BTRead(Root(@[container,BTText(@"Body")]),[[PGElementExclusion alloc] initWithNames:@[@"debug.container"]],&paths,&body);
            Require(paths!=nil && paths.count==1 && nodes.count==1,@"excluded ancestor text retained");
        });
        BTCase(rows,@"producer_covered_text",^{
            PGHostPublicSnapshot *cover=Snapshot(XCUIElementTypeButton,@"debug.cover",@"",CGRectMake(0,180,390,200),nil);
            NSArray *paths=nil;BOOL body=NO;BTRead(Root(@[BTText(@"Covered"),cover]),[[PGElementExclusion alloc] initWithNames:@[@"debug.cover"]],&paths,&body);
            Require([paths isEqual:@[]],@"covered text supplied a body path");
        });
        BTCase(rows,@"producer_node_cap_drops_text_paths",^{
            NSMutableArray *children=[NSMutableArray new];for(NSUInteger i=0;i<201;i++) [children addObject:BTText(@"Body")];
            NSArray *paths=nil;BOOL body=NO;NSArray *nodes=BTRead(Root(children),nil,&paths,&body);
            Require(nodes.count==0 && [paths isEqual:@[]],@"pre-cap references survived node pruning");
        });
        BTCase(rows,@"producer_duplicate_identifiers_unique_paths",^{
            PGHostPublicSnapshot *a=BTText(@"One"),*b=BTText(@"Two");a.identifier=b.identifier=@"body.text";
            NSArray *paths=nil;BOOL body=NO;BTRead(Root(@[a,b]),nil,&paths,&body);
            Require([paths isEqual:@[@"body.text",@"body.text[1]"]],@"output was not joined after final paths");
        });
        BTCase(rows,@"producer_ambiguous_final_path_is_not_qualification",^{
            PGHostPublicSnapshot *a=BTText(@"One"),*b=BTText(@"Two"),*c=BTText(@"Three");
            a.identifier=c.identifier=@"body.text";b.identifier=@"body.text[1]";
            NSArray *paths=nil;BOOL body=NO;BTRead(Root(@[a,b,c]),nil,&paths,&body);
            Require([paths isEqual:@[@"body.text"]],@"ambiguous final path made a qualification claim");
        });
        BTCase(rows,@"producer_empty_tree_reports_known_empty",^{NSArray *p=nil;BOOL b=NO;BTRead(Root(@[]),nil,&p,&b);Require([p isEqual:@[]],@"empty successful read conflated with unavailable ancestry");});
        BTCase(rows,@"producer_failed_read_keeps_unreported",^{
            NSArray *p=nil;BOOL b=NO;BOOL threw=NO;
            @try {BTRead(nil,nil,&p,&b);}@catch(NSException *e){threw=YES;}
            Require(threw && p==nil,@"failed read retained body paths");
        });
        BTCase(rows,@"producer_nil_application_keeps_unreported",^{
            NSArray *p=@[@"sentinel"];BOOL b=NO,n=NO,o=NO;NSString *page=nil;
            SEL api=@selector(nodesFromApplication:pageName:outsideApp:navigationOnly:bodyAvailable:exclusion:bodyTextPaths:);
            if([PGSnapshotTree respondsToSelector:api]) [PGSnapshotTree nodesFromApplication:nil pageName:&page outsideApp:&o navigationOnly:&n bodyAvailable:&b exclusion:nil bodyTextPaths:&p];
            else p=nil;
            Require(p==nil,@"nil application claimed acquired ancestry");
        });
        BTCase(rows,@"producer_legacy_overload_same_nodes_and_body",^{
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(@[BTText(@"Body"),Button(@"")]);
            BOOL b0=NO,n0=NO,o0=NO;NSString *p0=nil;
            NSArray *old=[PGSnapshotTree nodesFromApplication:app pageName:&p0 outsideApp:&o0 navigationOnly:&n0 bodyAvailable:&b0 exclusion:nil];
            NSArray *paths=nil;BOOL b1=NO;NSArray *new=BTRead(app.root,nil,&paths,&b1);
            Require(old.count==new.count && b0==b1,@"legacy output changed");
            for(NSUInteger i=0;i<old.count;i++) Require([NodeFields(old[i]) isEqual:NodeFields(new[i])],@"old API node fields changed");
        });
        for(NSNumber *structured in @[@NO,@YES]) BTCase(rows,[NSString stringWithFormat:@"codec_legacy_%@_exact",structured],^{
            PGStepSnapshot *s=BTSnapshot();if(!structured.boolValue){s.navigationOnly=nil;s.bodyAvailable=NO;s.sourceObservationID=nil;}
            NSDictionary *wire=[PGObservationTrace fieldsForSnapshot:s];NSError *e=nil;PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:wire error:&e];
            Require(decoded && !e && !BTGet(decoded),@"legacy snapshot acquired body provenance");
            Require([wire isEqual:[PGObservationTrace fieldsForSnapshot:decoded]] && !wire[@"bodyTextVersion"] && !wire[@"bodyTextPaths"],@"legacy wire fields changed");
        });
        for(NSArray *paths in @[@[],@[@"StaticText[0]"]]) BTCase(rows,[NSString stringWithFormat:@"codec_new_roundtrip_%lu",(unsigned long)paths.count],^{
            PGStepSnapshot *s=BTSnapshot();BTSet(s,paths);NSDictionary *wire=[PGObservationTrace fieldsForSnapshot:s];
            Require([wire[@"bodyTextVersion"] isEqual:@1] && [wire[@"bodyTextPaths"] isEqual:paths],@"new ancestry fields not encoded");
            PGStepSnapshot *decoded=[PGObservationTrace snapshotFromFields:wire error:NULL];
            Require(decoded && [BTGet(decoded) isEqual:paths] && [[PGObservationTrace fieldsForSnapshot:decoded] isEqual:wire],@"new snapshot did not roundtrip");
        });
        NSDictionary *base=[PGObservationTrace fieldsForSnapshot:BTSnapshot()];
        BTCase(rows,@"codec_valid_incoming_fields",^{
            NSMutableDictionary *w=[base mutableCopy];w[@"bodyTextVersion"]=@1;w[@"bodyTextPaths"]=@[@"StaticText[0]"];
            PGStepSnapshot *s=[PGObservationTrace snapshotFromFields:w error:NULL];Require(s && [BTGet(s) isEqual:w[@"bodyTextPaths"]],@"valid body paths rejected");
        });
        NSArray *versions=@[@0,@2,@YES,@1.0,NSNull.null,@"1"];
        for(NSUInteger i=0;i<versions.count;i++) BTCase(rows,[NSString stringWithFormat:@"codec_invalid_version_%lu",(unsigned long)i],^{
            NSMutableDictionary *w=[base mutableCopy];w[@"bodyTextVersion"]=versions[i];w[@"bodyTextPaths"]=@[];
            Require([PGObservationTrace snapshotFromFields:w error:NULL]==nil,@"invalid body version accepted");
        });
        NSArray *invalid=@[NSNull.null,@"StaticText[0]",@[@1],@[@""],@[@"missing"],@[@"Button[0]"],@[@"StaticText[0]",@"StaticText[0]"]];
        for(NSUInteger i=0;i<invalid.count;i++) BTCase(rows,[NSString stringWithFormat:@"codec_invalid_paths_%lu",(unsigned long)i],^{
            NSMutableDictionary *w=[base mutableCopy];w[@"bodyTextVersion"]=@1;w[@"bodyTextPaths"]=invalid[i];
            Require([PGObservationTrace snapshotFromFields:w error:NULL]==nil,@"invalid path claim accepted");
        });
        for(NSArray *paths in @[@[@"Button[0]"],@[@"StaticText[0]",@"StaticText[0]"],@[@"missing"]])
            BTCase(rows,[NSString stringWithFormat:@"codec_encode_invalid_%@",[paths componentsJoinedByString:@"_"]],^{
                PGStepSnapshot *s=BTSnapshot();BTSet(s,paths);
                Require(![[PGObservationTrace fieldsForSnapshot:s][@"complete"] boolValue],@"runtime invalid paths were encoded as complete");
            });
        for(NSString *field in @[@"bodyTextVersion",@"bodyTextPaths"]) BTCase(rows,[@"codec_partial_" stringByAppendingString:field],^{
            NSMutableDictionary *w=[base mutableCopy];w[field]=[field isEqual:@"bodyTextVersion"]?(id)@1:(id)@[];
            Require([PGObservationTrace snapshotFromFields:w error:NULL]==nil,@"partial pair accepted");
        });
        for(NSString *mode in @[@"clickable",@"interactive",@"ambiguous_path"])
            BTCase(rows,[@"codec_invalid_current_node_" stringByAppendingString:mode],^{
                PGStepSnapshot *s=BTSnapshot();PGElementNode *n=s.nodes[0];
                if([mode isEqual:@"ambiguous_path"]) s.nodes[1].path=n.path;
                else if([mode isEqual:@"clickable"]) n.clickable=YES;
                else n.interactive=YES;
                NSMutableDictionary *w=[[PGObservationTrace fieldsForSnapshot:s] mutableCopy];w[@"bodyTextVersion"]=@1;w[@"bodyTextPaths"]=@[@"StaticText[0]"];
                Require([PGObservationTrace snapshotFromFields:w error:NULL]==nil,@"path resolved to ambiguous or interactive node");
            });
        BOOL passed=YES;for(NSDictionary *r in rows) if(![r[@"passed"] boolValue]) passed=NO;
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"passed":@(passed),@"scenarios":rows,@"fixture_provenance":@"host constructed public snapshot tree; real converter and codec; no device or historical acceptance claim"} options:0 error:NULL];
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);return passed?0:1;
    }
}
