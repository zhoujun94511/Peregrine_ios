#pragma once
#import "PGPreparationBudget.h"

// Include after context_projection_scenarios.h. Only observations and an
// independent monotonic clock are fixtures; producer, Runner choice, Model,
// Feedback, Readiness and preparation policy are production implementations.
// These scenarios stop before Player/device execution.
static PGStepScreen *PCRObserve(PGExplorationFeedback *feedback, NSTimeInterval now)
{
    PGElementNode *large = IPNodes()[0];
    PGElementNode *thin = Node(@"Button", @"thin", @"Small action", (PGElementRect){10,100,40,18});
    NSArray *nodes = @[large, thin];
    [PGElementNode assignPaths:nodes parentPath:@""];
    PGStepScreen *screen = PCScreen(nodes);
    screen.captureStartedAt = now;
    Require(screen.nodes.count == 2 && screen.explorationNodes.count == 1 &&
            screen.explorationNodes.firstObject == large && [screen.nodes containsObject:thin],
        @"Actual producer must retain the 18pt control as evidence, outside ordinary choices");
    [feedback beginStep];
    [feedback observeScreen:screen];
    return screen;
}

// Establish cooldown through real selection and a real readiness timeout,
// rather than seeding counters, private targets or selector eligibility.
static void PCRExpirePreparation(PCModel *model, PGExplorationFeedback *feedback, NSTimeInterval *now)
{
    PGStepScreen *screen = PCRObserve(feedback, *now);
    PGOperate *operate = PCChoose(screen, model, feedback);
    Require([operate.act isEqual:@"CLICK"] && operate.rect.height >= 20 &&
            model.observed.count == 1 && model.chosen.count == 1,
        @"Runner and planning must choose the sole large control from the projection");
    Require([feedback prepareOperate:operate screen:screen] == PGTargetReadinessWait,
        @"The real selected target must first wait for another observation");
    [feedback finishStep];

    *now += 3.25; // Beyond the production 3s readiness limit, without sleeping.
    screen = PCRObserve(feedback, *now);
    Require(feedback.pendingOperate == operate,
        @"Unchanged same-source evidence must retain the original waiting plan");
    Require([feedback prepareOperate:operate screen:screen] == PGTargetReadinessCancelled &&
            [[feedback valueForKey:@"preparationCancelReason"] isEqual:@"wait_budget"],
        @"The public readiness timeout must create the preparation failure");
    PGPreparationBudget *budget = [feedback valueForKey:@"preparation"];
    Require(budget.hasFailures && [budget shouldAvoidNode:screen.explorationNodes.firstObject] &&
            ![budget shouldAvoidNode:screen.nodes.lastObject] && feedback.pendingOperate == nil,
        @"Only the failed large target must cool; the 18pt evidence remains uncooled");
    [feedback finishStep];
}

static NSArray *PGContextProjectionRecoveryScenarios(void)
{
    NSMutableArray *rows = [NSMutableArray new];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        PGResetTestTransport();
        PGHostStepSnapshotNodes = nil;
        NSMutableDictionary *row = [@{@"name": name} mutableCopy];
        @try { body(); row[@"passed"] = @YES; }
        @catch(NSException *exception) {
            row[@"passed"] = @NO;
            row[@"reason"] = exception.reason ?: exception.name;
        }
        [rows addObject:row];
    };

    scenario(@"projected_recovery_does_not_grant_thin_candidate_grace", ^{
        __block NSTimeInterval now = 100;
        PCModel *model = [PCModel new];
        model.skipRestart = YES;
        PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc]
            initWithModel:model log:nil clock:^NSTimeInterval { return now; }];
        PCRExpirePreparation(model, feedback, &now);
        now += 2.25; // Allow an actual retry after the first cooldown expires.
        PCRExpirePreparation(model, feedback, &now);
        // The continuous failure budget is now older than 4s, but the second
        // real timeout has just renewed this target's local cooldown.
        now += .1;
        PGStepScreen *screen = PCRObserve(feedback, now);
        PGPreparationBudget *budget = [feedback valueForKey:@"preparation"];
        Require([budget shouldAvoidNode:screen.explorationNodes.firstObject] &&
                ![[budget valueForKey:@"pageGraceUsed"] boolValue],
            @"At budget expiry the only real choice must still cool, with grace unused");
        Require([feedback valueForKey:@"candidateNodes"] == screen.nodes &&
                model.selector.nodePreparationRejection(screen.nodes.lastObject, @"CLICK") == nil,
            @"Readiness preview must keep full evidence and recognize the ordinary thin button");
        Require([model.selector hasPreparationOpportunityForNodes:screen.nodes activity:screen.activity] &&
                ![model.selector hasPreparationOpportunityForNodes:screen.explorationNodes activity:screen.activity],
            @"Full-tree enumeration would invent an opportunity absent from actual choices");
        PGOperate *recovery = [feedback recoveryForSignature:@"projection-recovery"
            guard:[PGBlockRecovery new] allowsRestart:NO];
        Require([recovery.act isEqual:@"BACK"] && [recovery.recoverySource isEqual:@"preparation_budget"] &&
                budget.exhaustionIssued && ![[budget valueForKey:@"pageGraceUsed"] boolValue],
            @"A filtered 18pt button cannot spend false grace or defer the due preparation escape");
        Require(PGTestTapCount == 0, @"Preparation and recovery selection must not inject a tap");
        [feedback finishStep];
    });

    scenario(@"projected_cooldown_holds_back_until_large_choice_returns", ^{
        __block NSTimeInterval now = 200; // Independent from the first scenario.
        PCModel *model = [PCModel new];
        model.skipRestart = YES;
        PGExplorationFeedback *feedback = [[PGExplorationFeedback alloc]
            initWithModel:model log:nil clock:^NSTimeInterval { return now; }];
        PCRExpirePreparation(model, feedback, &now);
        now += .1;
        PGStepScreen *screen = PCRObserve(feedback, now);
        Require([feedback recoveryForSignature:@"projection-cooling"
            guard:[PGBlockRecovery new] allowsRestart:NO] == nil,
            @"A fresh failure below the recovery budget must not request an escape");
        PGOperate *fallback = PCChoose(screen, model, feedback);
        Require([fallback.act isEqual:@"BACK"],
            @"The actual Runner/Model must fall back while its sole large choice cools");
        PGPreparationBudget *budget = [feedback valueForKey:@"preparation"];
        Require(![budget shouldHoldFallback:fallback] &&
                [budget shouldHoldFallback:fallback candidateNodes:screen.explorationNodes],
            @"Legacy full-context enumeration sees the uncooled thin control; projected choices all cool");
        Require([feedback prepareOperate:fallback screen:screen] == PGTargetReadinessWait &&
                budget.hasFailures && !budget.exhaustionIssued && feedback.pendingOperate == nil,
            @"Feedback must hold the premature BACK without clearing failure state or preparing a tap");
        [feedback finishStep];

        now += 2.1; // Expire cooldown by time, without consuming three observations.
        screen = PCRObserve(feedback, now);
        Require(![budget shouldAvoidNode:screen.explorationNodes.firstObject],
            @"The existing finite cooldown must release the large target");
        PGOperate *retry = PCChoose(screen, model, feedback);
        Require([retry.act isEqual:@"CLICK"] && retry.rect.height >= 20 && model.chosen.count == 1 &&
                [feedback prepareOperate:retry screen:screen] == PGTargetReadinessWait,
            @"Cooldown expiry restores a real projected choice, still requiring normal readiness");
        Require(PGTestTapCount == 0, @"Neither the held BACK nor the new waiting choice may inject");
        [feedback finishStep];
    });
    return rows;
}
