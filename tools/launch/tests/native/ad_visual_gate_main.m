// Controlled normalized visual evidence, actual Gate/policy/Player decisions.
// Real OCR and pixels are tested separately; this does not recreate OCR.
#define main PGUnusedExplorationMain
#include "exploration_scenarios.m"
#undef main
#define Node PGAdFixtureNode
#include "ad_exit_scenarios.m"
#undef Node

@interface PGVisualFixtureGate : PGAdExitClockGate
@property PGElementNode *visual;
@property NSInteger probes;
@end
@implementation PGVisualFixtureGate
- (PGElementNode *)visualAdCloseForScreen:(PGStepScreen *)screen
{ self.probes++; return self.visual; }
@end

static PGVisualFixtureGate *VisualGate(PGAdExitRun *run)
{
    PGVisualFixtureGate *g=[PGVisualFixtureGate new];
    g.visual=Node(@"Button",@"",@"Visual ad close",(PGElementRect){356,74,18,15});
    g.visual.enabled=nil;
    run.gate=g; g.eventLog=run.log;
    return g;
}
static PGStepScreen *DisabledLeft(NSUInteger frame)
{
    PGStepScreen *s=Screen(@"left",frame);
    s.nodes.lastObject.enabled=@NO;
    return s;
}
int main(void)
{
    @autoreleasepool {
        NSMutableArray *results=[NSMutableArray array];
        void (^test)(NSString *,void (^)(PGAdExitRun *,PGVisualFixtureGate *))=^(NSString *name,void (^body)(PGAdExitRun *,PGVisualFixtureGate *)) {
            PGResetTestTransport(); PGAdExitRun *run=[PGAdExitRun new];
            PGVisualFixtureGate *gate=VisualGate(run);
            NSMutableDictionary *r=[@{@"name":name} mutableCopy];
            @try { body(run,gate); r[@"passed"]=@YES; }
            @catch(NSException *e) {r[@"passed"]=@NO;r[@"reason"]=e.reason ?: e.name;}
            r[@"steps"]=run.steps;r[@"events"]=run.log.rows ?: @[];
            r[@"metrics"]=[run.log.anomalies fields][@"anomalies"];
            [run.log finish];
            [[NSFileManager defaultManager] removeItemAtPath:run.log.filePath.stringByDeletingLastPathComponent error:NULL];
            [results addObject:r];
        };
        test(@"distinct_visual_close_exits_while_ax_close_remains_disabled",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            PGOverlayDecision *d=[run observe:DisabledLeft(0) at:0];
            Check(IsClick(d) && d.operate.rect.left>=350,@"A grounded, separate visual close must be used instead of the stale disabled AX control");
            Check([run execute:d]==PGOperateResultSuccess && PGTestTapCount==1,@"Visual close must use the real protected coordinate Player");
            Check([Events(run.log,@"close_requested").lastObject[@"close_basis"] isEqual:@"current_visual"],
                @"A visual authorization is logged separately from semantic close evidence");
            Check(IsWait([run observe:Screen(@"ordinary",1) at:.3]),@"First ordinary observation keeps the existing absence wait");
            Check([run observe:Screen(@"ordinary",2) at:.6].action==PGOverlayActionNone,@"Ordinary observations release the existing protection");
            Check(PGTestLaunchCount==0,@"A working separate visual exit must not restart");
        });
        test(@"visual_target_cannot_override_same_disabled_control",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            g.visual.rect=(PGElementRect){15,45,18,15};
            PGOverlayDecision *d=[run observe:DisabledLeft(0) at:0];
            Check(IsWait(d) && PGTestTapCount==0,@"Conflicting negative AX evidence cannot be discarded by relabeling the same point as visual");
        });
        test(@"visual_body_or_cta_is_not_a_close",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            g.visual.rect=(PGElementRect){160,735,18,15};
            Check(IsWait([run observe:DisabledLeft(0) at:0]),@"Body/CTA visual coordinates must never become ad close permits");
        });
        test(@"ordinary_page_never_requests_visual_ad_permit",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            Check([run observe:Screen(@"ordinary",0) at:0].action==PGOverlayActionNone && g.probes==0,@"Visual close recognition is scoped to positively classified advertisements");
        });
        test(@"no_visual_evidence_keeps_original_disabled_budget",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            g.visual=nil;
            Check(IsWait([run observe:DisabledLeft(0) at:0]),@"No visual evidence must preserve disabled waiting");
            PGOverlayDecision *d=[run observe:DisabledLeft(1) at:8.1];
            Check([d.operate.act isEqual:@"BACK"] && PGTestTapCount==0,@"Negative visual evidence must not renew the finite loading deadline");
        });
        test(@"ineffective_visual_close_has_at_most_one_retry",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            for(NSTimeInterval t=0;t<15;t+=.25) {
                PGOverlayDecision *d=[run observe:DisabledLeft((NSUInteger)(t*100)) at:t];
                [run execute:d];
                if([d.operate.act isEqual:@"RESTART"]) break;
            }
            Check(Clicks(run).count==2 && PGTestLaunchCount==1,@"Visual exit retries must be finite and preserve the dedicated restart fallback");
            for(NSDictionary *s in Clicks(run)) Check([s[@"left"] integerValue]>=350,@"Visual recovery must never click the disabled left candidate");
            BOOL returned=NO;
            for(NSDictionary *s in run.steps) {
                if([s[@"act"] isEqual:@"BACK"]) returned=YES;
                Check(!returned || ![s[@"act"] isEqual:@"CLICK"],@"Complete visual retries before BACK; no close click may follow return escalation");
            }
        });
        test(@"visual_evidence_loss_preserves_effect_window_without_reusing_coordinates",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            PGOverlayDecision *first=[run observe:DisabledLeft(0) at:0];
            Check(IsClick(first),@"The initial screenshot supplies a distinct close");
            [run execute:first]; g.visual=nil;
            for(NSTimeInterval t=.25;t<8;t+=.5) {
                PGStepScreen *s=DisabledLeft((NSUInteger)(t*100));
                s.nodes=[s.nodes subarrayWithRange:NSMakeRange(0,s.nodes.count-1)];
                Check(IsWait([run observe:s at:t]),@"Missing later pixels/AX must preserve the existing bounded effect window");
            }
            PGStepScreen *s=DisabledLeft(900); s.nodes=[s.nodes subarrayWithRange:NSMakeRange(0,s.nodes.count-1)];
            Check([[run observe:s at:8.1].operate.act isEqual:@"BACK"] && PGTestTapCount==1,
                @"Lost evidence must lead to bounded return without replaying an old screenshot coordinate");
        });
        test(@"malformed_visual_extent_is_rejected",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            g.visual.rect=(PGElementRect){20,40,350,50};
            Check(IsWait([run observe:DisabledLeft(0) at:0]),@"A full text strip is not a bounded visual close glyph");
        });
        test(@"visual_reappearing_after_back_cannot_reopen_close_attempts",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            [run execute:[run observe:DisabledLeft(0) at:0]];
            PGElementNode *cue=g.visual; g.visual=nil;
            [run observe:DisabledLeft(1) at:.25];
            PGOverlayDecision *back=[run observe:DisabledLeft(2) at:8.1];
            Check([back.operate.act isEqual:@"BACK"],@"Unavailable visual evidence must retain the bounded BACK fallback");
            [run execute:back]; [run observe:DisabledLeft(3) at:8.35]; g.visual=cue;
            PGOverlayDecision *next=[run observe:DisabledLeft(4) at:9.6];
            Check([next.operate.act isEqual:@"RESTART"] && Clicks(run).count==1,@"Reappearing visual evidence cannot cause BACK→CLICK oscillation");
        });
        test(@"disabled_visual_evidence_is_not_permission",^(PGAdExitRun *run,PGVisualFixtureGate *g) {
            g.visual.enabled=@NO;
            Check(IsWait([run observe:DisabledLeft(0) at:0]),@"Negative visual candidate state must also be respected");
        });
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:results options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *r in results) if(![r[@"passed"] boolValue]) return 1;
    }
    return 0;
}
