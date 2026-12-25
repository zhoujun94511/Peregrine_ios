#import "visual_control_scenarios.h"
#import "PGVisualControlEvidence.h"
#import "PGActionFilter.h"
#import "PGTargetReadiness.h"
#import "PGStartupGate.h"
#import "PGOverlayGate.h"

static PGElementNode *Text(NSString *label, PGElementRect rect)
{
    PGElementNode *node = [PGElementNode new];
    node.type = @"StaticText"; node.label = label; node.value = @"";
    node.identifier = @"custom.control"; node.path = @"0/2/3";
    node.visible = YES; node.rect = rect; node.children = @[];
    return node;
}
static void Check(BOOL passed, NSString *reason)
{
    if(!passed) @throw [NSException exceptionWithName:@"ScenarioFailure" reason:reason userInfo:nil];
}
static NSData *Pixels(PGElementRect r, NSInteger scale, NSInteger inset, uint8_t fill)
{
    NSInteger width = 402 * scale, height = 874 * scale;
    NSMutableData *data = [NSMutableData dataWithLength:width * height];
    uint8_t *bytes = data.mutableBytes; memset(bytes, 255, data.length);
    for(NSInteger y = (r.top + inset) * scale; y < (r.top + r.height) * scale; y++)
        for(NSInteger x = r.left * scale; x < (r.left + r.width) * scale; x++) bytes[y * width + x] = fill;
    return data;
}
static NSArray *Enrich(NSArray *nodes, NSData *gray, NSInteger scale, NSUInteger *count)
{
    return [PGVisualControlEvidence nodes:nodes gray:gray width:402 * scale height:874 * scale screenSize:CGSizeMake(402, 874) promoted:count];
}
NSArray<NSDictionary *> *PGVisualControlScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @""}]; }
    };
    PGElementRect rect = {32, 748, 338, 70};
    scenario(@"visual_static_control_releases_startup_with_background_logo_retained", ^{
        PGElementNode *text = Text(@"Continue", rect);
        PGElementNode *logo = Text(@"Logo", (PGElementRect){160, 310, 77, 77});
        logo.type = @"Image"; logo.clickable = YES; logo.interactive = YES;
        NSUInteger count = 0;
        NSArray *nodes = Enrich(@[logo, text], Pixels(rect, 3, 18, 157), 3, &count);
        PGElementNode *control = nodes.lastObject;
        Check(count == 1 && [PGActionFilter includeNode:control kind:PGActionFilterEnabled visits:0], @"a filled custom control must become eligible");
        Check(!text.clickable && !text.interactive && [control.type isEqual:@"StaticText"] && [control.path isEqual:text.path], @"keep source and query identity intact");
        PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.fingerprint = 1; screen.usePoints = YES;
        PGStartupGate *gate = [[PGStartupGate alloc] initWithClock:^NSTimeInterval { return 0; }];
        Check(![gate shouldWaitForScreen:screen application:(id)[NSObject new]], @"current custom control must release startup rather than waiting on a retained background logo");
    });
    scenario(@"visual_static_control_keeps_two_observation_readiness", ^{
        PGElementNode *text = Text(@"Next", rect);
        NSArray *nodes = Enrich(@[text], Pixels(rect, 1, 0, 120), 1, NULL);
        PGOperate *operate = [PGOperate clickOnNode:nodes.firstObject];
        PGTargetReadiness *ready = [PGTargetReadiness new];
        Check([ready prepareOperate:operate sourceNodes:nodes observedNodes:nodes activity:@"Example.Page" readable:YES now:1] == PGTargetReadinessWait, @"visual evidence cannot skip target stabilization");
        Check([ready prepareOperate:operate sourceNodes:nodes observedNodes:nodes activity:@"Example.Page" readable:YES now:1.1] == PGTargetReadinessReady, @"a stable custom control should be executable");
        NSArray *fresh = Enrich(@[Text(@"Next", rect)], Pixels(rect, 1, 0, 255), 1, NULL);
        PGTargetReadiness *lost = [PGTargetReadiness new];
        [lost prepareOperate:operate sourceNodes:nodes observedNodes:nodes activity:@"Example.Page" readable:YES now:2];
        [lost prepareOperate:operate sourceNodes:nodes observedNodes:fresh activity:@"Example.Page" readable:YES now:2.1];
        Check([lost prepareOperate:operate sourceNodes:nodes observedNodes:fresh activity:@"Example.Page" readable:YES now:2.2] == PGTargetReadinessCancelled, @"disappearing visual evidence must not reuse a previous clickable flag");
    });
    scenario(@"visual_flat_background_and_plain_titles_are_not_controls", ^{
        PGElementNode *text = Text(@"Article title", rect);
        Check(![Enrich(@[text], Pixels(rect, 1, 0, 255), 1, NULL).firstObject interactive], @"plain text on a flat background is not a control");
        text.rect = (PGElementRect){32, 138, 220, 25};
        Check(![Enrich(@[text], Pixels(text.rect, 1, 0, 120), 1, NULL).firstObject interactive], @"small filled text is not a button-sized target");
    });
    scenario(@"visual_controls_use_current_frame_and_current_position", ^{
        PGElementNode *moved = Text(@"Continue", (PGElementRect){32, 600, 338, 70});
        Check(![Enrich(@[moved], Pixels(rect, 1, 0, 120), 1, NULL).firstObject interactive], @"old colored pixels cannot make a moved target eligible");
        Check([Enrich(@[moved], Pixels(moved.rect, 1, 0, 120), 1, NULL).firstObject interactive], @"new coordinates can independently acquire current evidence");
    });
    scenario(@"visual_purchase_install_destructive_and_reward_actions_remain_protected", ^{
        for(NSString *label in @[@"Subscribe", @"Buy now", @"9,99 €", @"Install", @"Delete", @"Log out", @"放弃奖励"])
            Check(![Enrich(@[Text(label, rect)], Pixels(rect, 1, 0, 120), 1, NULL).firstObject interactive], [@"protected action promoted: " stringByAppendingString:label]);
    });
    scenario(@"visual_invalid_gray_and_rotated_coordinates_fail_closed", ^{
        NSArray *nodes = @[Text(@"Next", rect)];
        for(id data in @[[NSData data], [NSMutableData dataWithLength:5]])
            Check(![Enrich(nodes, data, 1, NULL).firstObject interactive], @"truncated images cannot prove a control");
        Check(![Enrich(nodes, nil, 1, NULL).firstObject interactive], @"no screenshot cannot promote a control");
        NSArray *rotated = [PGVisualControlEvidence nodes:nodes gray:Pixels(rect, 1, 0, 120) width:402 height:874 screenSize:CGSizeMake(874, 402) promoted:NULL];
        Check(![rotated.firstObject interactive], @"coordinate systems must agree");
    });
    scenario(@"visual_low_contrast_noisy_and_edge_frames_are_not_controls", ^{
        Check(![Enrich(@[Text(@"Next", rect)], Pixels(rect, 1, 0, 240), 1, NULL).firstObject interactive], @"weak color contrast cannot prove a boundary");
        NSMutableData *noise = [Pixels(rect, 1, 0, 120) mutableCopy]; uint8_t *bytes = noise.mutableBytes;
        for(NSInteger y = rect.top; y < rect.top + rect.height; y++)
            for(NSInteger x = rect.left; x < rect.left + rect.width; x++) bytes[y * 402 + x] = (uint8_t)((x * 31 + y * 17) % 256);
        Check(![Enrich(@[Text(@"Next", rect)], noise, 1, NULL).firstObject interactive], @"textured artwork is not a flat filled control");
        PGElementRect edge = {0, 748, 338, 70};
        Check(![Enrich(@[Text(@"Next", edge)], Pixels(edge, 1, 0, 120), 1, NULL).firstObject interactive], @"offscreen surround must never be sampled");
    });
    scenario(@"visual_controls_are_language_independent_and_do_not_duplicate_typed_buttons", ^{
        for(NSString *label in @[@"继续", @"次へ", @"계속", @"Weiter", @"Continuar", @"متابعة", @"आगे"])
        {
            NSUInteger count = 0; PGElementNode *text = Text(label, rect);
            NSArray *nodes = Enrich(@[text], Pixels(rect, 1, 0, 120), 1, &count);
            Check(count == 1 && [nodes.firstObject interactive], @"language alone cannot block visual evidence");
            Check(Enrich(nodes, Pixels(rect, 1, 0, 120), 1, &count).count == 1 && count == 0, @"existing interactive targets must not be duplicated");
        }
    });
    scenario(@"visual_continue_cannot_bypass_ad_and_paywall_gates", ^{
        for(NSString *protectedLabel in @[@"Install", @"Subscribe $9.99"])
        {
            PGElementNode *close = Text(@"Skip ad", (PGElementRect){320, 60, 70, 40});
            if([protectedLabel hasPrefix:@"Subscribe"]) close.label = @"Back";
            close.type = @"Button"; close.clickable = YES; close.interactive = YES; close.identifier = @"close";
            PGElementNode *purchase = Text(protectedLabel, (PGElementRect){32, 650, 338, 50});
            purchase.type = @"Button"; purchase.clickable = YES; purchase.interactive = YES; purchase.identifier = @"cta";
            NSArray *nodes = Enrich(@[Text(@"Continue", rect), purchase, close], Pixels(rect, 1, 0, 120), 1, NULL);
            PGStepScreen *screen = [PGStepScreen new]; screen.nodes = nodes; screen.screenSize = CGSizeMake(402, 874); screen.pixelSize = screen.screenSize;
            screen.usePoints = YES; screen.fingerprint = 1; screen.activity = @"Example.Page";
            PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:screen application:(id)[NSObject new]];
            Check(decision.action == PGOverlayActionOperate && [decision.operate.act isEqual:@"CLICK"] && decision.operate.rect.top == 60, @"a visual Continue must not receive control while a protected scene is present");
        }
    });
    return results;
}
