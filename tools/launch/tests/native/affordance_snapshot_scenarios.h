#import "PGExplorationState.h"
#import "PGVisibilityEvidence.h"
@protocol PGAffordanceSnapshotContrast <NSObject>
@property (nonatomic, readonly) id schedulingContrast;
- (NSSet *)newlyObservedActionIDsComparedWithContrast:(id)before;
@end
// Actual public snapshot conversion, then pure scheduling contrast and the
// actual static candidate filter. Other suites exercise real result ownership.
static NSUInteger AffordanceSnapshotScenarios(NSMutableArray *results)
{
    NSUInteger start=results.count;
    for(NSString *mode in @[@"expanded",@"reordered",@"caption_only",@"generation_only",@"duplicate_named",@"row_owned",@"disabled",
        @"duplicate_id_different_labels",@"inherited_id_changed_label"])
    {
        NSMutableDictionary *row=[@{@"name":[@"affordance_snapshot_" stringByAppendingString:mode]} mutableCopy];
        @try
        {
            NSMutableArray *base=[NSMutableArray new];
            for(NSUInteger i=0;i<7;i++) [base addObject:Snapshot(XCUIElementTypeButton,
                [NSString stringWithFormat:@"existing.%lu",(unsigned long)i],
                [NSString stringWithFormat:@"Open library section number %lu",(unsigned long)i],
                CGRectMake(20+(i%3)*120,180+(i/3)*80,80,44),nil)];
            PGSnapshotApplication *app=[PGSnapshotApplication new];app.root=Root(base);
            NSArray *beforeNodes=[PGSnapshotTree nodesFromApplication:app pageName:nil outsideApp:nil];
            PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
            PGExplorationState *before=[memory observeNodes:beforeNodes activity:@"Generic.Public"];
            PGHostPublicSnapshot *a=Snapshot(XCUIElementTypeButton,@"panel.first",@"Apply selection and return",CGRectMake(20,600,100,44),nil);
            PGHostPublicSnapshot *b=Snapshot(XCUIElementTypeButton,@"panel.second",@"Inspect additional information",CGRectMake(220,600,100,44),nil);
            NSMutableArray *after=[base mutableCopy];
            if([mode isEqual:@"caption_only"])
                [after addObject:Snapshot(XCUIElementTypeStaticText,@"status.message",@"A temporary status message",CGRectMake(50,500,290,40),nil)];
            else if(![mode isEqual:@"generation_only"])
            {
                if([mode isEqual:@"duplicate_named"]) {b.identifier=a.identifier;b.label=a.label;}
                if([mode isEqual:@"duplicate_id_different_labels"]) b.identifier=a.identifier;
                if([mode isEqual:@"inherited_id_changed_label"]) a.identifier=((PGHostPublicSnapshot *)base[1]).identifier;
                if([mode isEqual:@"disabled"]) a.enabled=b.enabled=NO;
                if([mode isEqual:@"row_owned"]) [after addObject:Snapshot(XCUIElementTypeCell,@"content.row",@"",CGRectMake(0,560,390,150),@[a,b])];
                else [after addObjectsFromArray:@[a,b]];
            }
            if([mode isEqual:@"reordered"]) after=[after.reverseObjectEnumerator.allObjects mutableCopy];
            app.root=Root(after);NSArray *nodes=[PGSnapshotTree nodesFromApplication:app pageName:nil outsideApp:nil];
            PGExplorationState *current=[memory observeNodes:nodes activity:@"Generic.Public"];
            id<PGAffordanceSnapshotContrast> old=(id)before,now=(id)current;
            NSSet *contrast=[now respondsToSelector:@selector(newlyObservedActionIDsComparedWithContrast:)] ?
                [now newlyObservedActionIDsComparedWithContrast:old.schedulingContrast] : nil;
            PGOperateSelector *selector=[[PGOperateSelector alloc] initWithKind:PGAgentKindSataRL];selector.space=CGSizeMake(390,844);
            selector.nodeActionIdentity=^NSString *(PGElementNode *n) {return [current actionKeyForNode:n];};
            NSMutableSet *eligible=[contrast mutableCopy] ?: [NSMutableSet new];
            [eligible intersectSet:[selector availableActionIDsForNodes:nodes activity:@"Generic.Public"]];
            NSUInteger expected=[mode isEqual:@"inherited_id_changed_label"]?1:([@[@"expanded",@"reordered"] containsObject:mode]?2:0);
            Require(eligible.count==expected,@"Public conversion must preserve contrast without making captions, rows, duplicates or disabled controls preferred");
            if(expected)
            {
                Require(before!=nil && current!=nil && ![before.pageKey isEqual:current.pageKey],@"Contrast test requires a genuine structural-family change");
                for(PGElementNode *n in nodes) if([eligible containsObject:[current actionKeyForNode:n]])
                    Require([n.identifier hasPrefix:@"panel."] && n.ownership!=nil && n.hitTest==nil &&
                        ![PGVisibilityEvidence denialForNode:n],@"New preference retains fresh producer ownership and unknown point reachability");
            }
            row[@"preferred_eligible"]=@(eligible.count);row[@"snapshot_reads"]=@(app.reads);row[@"passed"]=@YES;
        }
        @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason?:e.name;}
        [results addObject:row];
    }
    return results.count-start;
}
