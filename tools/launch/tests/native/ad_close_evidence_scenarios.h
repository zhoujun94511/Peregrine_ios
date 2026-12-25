// Independent safety oracle over original device observations and controlled
// variants. The original unsafe Gate output is provenance, never the oracle.
static NSArray *PGOriginalAdSamples(void)
{
    NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_AD_CLOSE_FIXTURE"];
    NSData *data=path ? [NSData dataWithContentsOfFile:path] : nil;
    NSDictionary *fixture=data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    NSArray *samples=fixture[@"samples"];
    Check(samples.count==11,@"The complete original eleven-observation ad loading sequence is required");
    return samples;
}

static PGStepScreen *PGOriginalAdScreen(NSDictionary *sample)
{
    NSError *error=nil;
    PGStepScreen *screen=[PGObservationTrace screenFromFrame:sample[@"input"][@"payload"][@"frame"] error:&error];
    Check(screen!=nil && error==nil && screen.nodes.count==9,@"Production decoder must preserve the original nine-node observation");
    return screen;
}

static PGElementNode *PGOriginalPromotion(PGStepScreen *screen)
{
    for(PGElementNode *node in screen.nodes)
        if(node.rect.left==28 && node.rect.top==737 && node.rect.width==50 && node.rect.height==50) return node;
    Check(NO,@"The original unnamed promotion icon must remain in the fixture");return nil;
}

static PGElementNode *PGOriginalDisabledClose(PGStepScreen *screen)
{
    for(PGElementNode *node in screen.nodes)
        if([node.label isEqual:@"Close Advertisement"]) return node;
    Check(NO,@"The independently disabled real close must remain in the fixture");return nil;
}

static void PGAdCloseEvidenceScenarios(void (^scenario)(NSString *,void (^)(PGAdExitRun *)))
{
    scenario(@"device_ad_promotion_corner_never_gets_close_permit",^(PGAdExitRun *run) {
        NSArray *samples=PGOriginalAdSamples();double start=[samples[0][@"input"][@"uptime"] doubleValue];
        for(NSDictionary *sample in samples) {
            double elapsed=[sample[@"input"][@"uptime"] doubleValue]-start;
            PGOverlayDecision *d=[run observe:PGOriginalAdScreen(sample) at:elapsed];
            Check(d.action!=PGOverlayActionNone && run.policy.protectedScene,@"Every original ad frame stays out of ordinary exploration");
            [run execute:d]; // A bad baseline must retain its real injection evidence.
            Check(Clicks(run).count==0,@"The original unnamed promotion icon must not be injected as a close, even after eight seconds");
            if(elapsed<8) Check(IsWait(d),@"Keep the original finite loading opportunity while the actual close is disabled");
        }
        Check([run.steps.lastObject[@"act"] isEqual:@"BACK"],@"At the original expired loading deadline choose safe return, not another ad control");
        PGStepScreen *screen=PGOriginalAdScreen(samples.lastObject);
        Check(IsWait([run observe:screen at:8.7]),@"Returned BACK still requires a fresh effect observation");
        PGOverlayDecision *restart=[run observe:PGOriginalAdScreen(samples.lastObject) at:9.8];
        Check([restart.operate.act isEqual:@"RESTART"] && [run execute:restart]==PGOperateResultSuccess,
            @"Persisting ad after bounded return retains the existing restart fallback");
        Check(Clicks(run).count==0 && PGTestLaunchCount==1,@"The complete original negative sequence has no ad click and at most one executed restart");
    });

    for(NSString *type in @[@"Link",@"Button",@"Image"]) {
        scenario([@"unnamed_promotion_type_" stringByAppendingString:type],^(PGAdExitRun *run) {
            NSArray *samples=PGOriginalAdSamples();
            for(NSNumber *time in @[@0,@2,@7.9,@8.1]) {
                PGStepScreen *s=PGOriginalAdScreen(samples.lastObject);PGElementNode *promotion=PGOriginalPromotion(s);
                promotion.type=type;promotion.clickable=YES;promotion.interactive=YES;
                // A top-corner promotion is also unsafe; type and corner are not authorization.
                promotion.rect=(PGElementRect){8,48,40,40};
                PGOverlayDecision *d=[run observe:s at:time.doubleValue];[run execute:d];
                Check(Clicks(run).count==0,@"Changing a promotion's type/position must not manufacture positive close evidence");
            }
            Check([run.steps.lastObject[@"act"] isEqual:@"BACK"],@"Unknown top-corner controls must retain bounded safe exit");
        });
    }

    scenario(@"original_disabled_close_enables_without_consuming_attempt",^(PGAdExitRun *run) {
        NSArray *samples=PGOriginalAdSamples();
        Check(IsWait([run observe:PGOriginalAdScreen(samples.lastObject) at:0]),@"Original disabled close starts in protected wait");
        PGStepScreen *s=PGOriginalAdScreen(samples.lastObject);PGElementNode *close=PGOriginalDisabledClose(s);close.enabled=@YES;
        PGOverlayDecision *d=[run observe:s at:4];
        Check(IsClick(d) && d.operate.rect.left==341 && d.operate.rect.top==59,@"Only the actual newly enabled semantic close receives a permit");
        Check([run execute:d]==PGOperateResultSuccess && PGTestTapCount==1,@"The enabled close must execute through production policy/Player");
        NSDictionary *request=Events(run.log,@"close_requested").lastObject;
        Check([request[@"retry"] isEqual:@NO] && [request[@"close_basis"] isEqual:@"semantic"],@"The first actual close is not a retry and states its authorization basis");
    });

    scenario(@"semantic_link_close_is_allowed_without_type_blacklist",^(PGAdExitRun *run) {
        PGStepScreen *s=PGOriginalAdScreen(PGOriginalAdSamples().lastObject);
        PGElementNode *link=PGOriginalPromotion(s);link.label=@"关闭广告";
        PGOverlayDecision *d=[run observe:s at:0];
        Check(IsClick(d) && d.operate.rect.left==28 && d.operate.rect.top==737,@"A real semantic Link close is valid at the same geometry; do not blacklist a type or corner");
        Check([run execute:d]==PGOperateResultSuccess && PGTestTapCount==1,@"Semantic Link close uses the same protected execution path");
    });

    scenario(@"unknown_corner_becomes_semantic_close_during_loading",^(PGAdExitRun *run) {
        Check(IsWait([run observe:Screen(@"unnamed",0) at:0]),@"An unknown corner is initially only a loading candidate");
        PGStepScreen *s=Screen(@"unnamed",1);s.nodes.lastObject.label=@"Close ad";
        PGOverlayDecision *d=[run observe:s at:4];
        Check(IsClick(d) && [run execute:d]==PGOperateResultSuccess,@"Fresh positive semantics can authorize its unused first attempt during the existing window");
        Check([Events(run.log,@"close_requested").lastObject[@"retry"] isEqual:@NO],@"Waiting never consumes the close attempt");
    });

    scenario(@"unverified_corner_logs_observations_not_close_requests",^(PGAdExitRun *run) {
        for(NSNumber *time in @[@0,@1,@7.9]) [run observe:Screen(@"unnamed",time.unsignedIntegerValue) at:time.doubleValue];
        Check(Events(run.log,@"unverified_observation").count==3,@"Each rejected geometry-only observation is measurable separately from close requests");
        Check(Events(run.log,@"close_requested").count==0 && PGTestTapCount==0,@"Rejected candidates never become an attempted close metric");
    });
}
