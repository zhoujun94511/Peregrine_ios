#import "paywall_recovery_scenarios.h"
#import "PGOverlayRules.h"
#import "PGOverlayGate.h"
#import "PGExecutionPolicy.h"
#import "PGActionSafety.h"
#import "PGActionFilter.h"
#import "PGOperateSelector.h"
#import "PGOperatePlayer.h"

// Substitute only host screen acquisition. Gate, policy, safety and selector
// implementations are compiled from the real production sources by the test.
@implementation PGStepSnapshot
@end
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation PGStepScreen
- (NSArray<PGElementNode *> *)explorationNodes {return self.nodes;}
- (PGStepSnapshot *)snapshotInApplication:(XCUIApplication *)application
{
    PGStepSnapshot *snapshot = [PGStepSnapshot new];
    snapshot.nodes = self.nodes;
    return snapshot;
}
@end
#pragma clang diagnostic pop

@implementation NSValue (PGHostCGPoint)
+ (NSValue *)valueWithCGPoint:(CGPoint)point { return [NSValue valueWithBytes:&point objCType:@encode(CGPoint)]; }
- (CGPoint)CGPointValue { CGPoint point; [self getValue:&point size:sizeof(point)]; return point; }
@end

static PGElementNode *Node(NSString *label, BOOL action, NSInteger index)
{
    PGElementNode *node = [PGElementNode new];
    node.type = action ? @"Button" : @"StaticText";
    node.identifier = @""; node.label = label; node.value = @"";
    // Synthetic layout, deliberately not claimed to be the historical tree.
    node.rect = (PGElementRect){24, 100 + index * 40, 300, 32};
    node.visible = YES; node.clickable = action; node.interactive = action; node.children = @[];
    return node;
}

static NSArray<PGElementNode *> *Nodes(NSArray<NSString *> *texts, NSArray<NSString *> *actions)
{
    NSMutableArray *nodes = [NSMutableArray array];
    for(NSString *text in texts) [nodes addObject:Node(text, NO, nodes.count)];
    for(NSString *text in actions) [nodes addObject:Node(text, YES, nodes.count)];
    return nodes;
}

static PGStepScreen *Screen(NSArray<PGElementNode *> *nodes)
{
    PGStepScreen *screen = [PGStepScreen new];
    screen.nodes = nodes; screen.source = @"snapshot"; screen.usePoints = YES;
    screen.hierarchyInspected = YES; screen.screenSize = CGSizeMake(402, 874);
    screen.pixelSize = screen.screenSize; screen.fingerprint = 41; screen.activity = @"Generic.Offer";
    return screen;
}

static NSDictionary *Observe(NSArray *nodes, NSString *target)
{
    PGStepScreen *screen = Screen(nodes);
    PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:screen application:[XCUIApplication new]];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
    [policy observeDecision:decision scene:@"overlay"];
    PGElementNode *targetNode = nil;
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes]) if([node.label isEqual:target]) targetNode = node;
    PGOperate *ordinary = [PGOperate clickOnNode:targetNode];
    PGOperateSelector *selector = [PGOperateSelector new];
    PGOperate *selected = [selector operateForNodes:@[targetNode] activity:@"Generic.Offer" reward:0];
    NSString *denial = [policy denialForOperate:ordinary nodes:nodes foreground:YES resolveElement:NO];
    NSString *dedicatedDenial = decision.operate ? [policy denialForOperate:decision.operate nodes:nodes foreground:YES resolveElement:NO] : @"no_gate_action";
    return @{@"scene": decision.outcomeScene ?: @"ordinary", @"protected": @(policy.protectedScene),
             @"gate_action": decision.operate.act ?: @"", @"gate_target": decision.operate.text ?: @"",
             @"ordinary_denial": denial ?: @"", @"dedicated_denial": dedicatedDenial ?: @"",
             @"safety_alone_denial": [PGActionSafety denialForOperate:ordinary nodes:nodes foreground:YES] ?: @"",
             @"selector_alone_action": selected.act ?: @"",
             @"target_eligible": @([PGActionFilter includeNode:targetNode kind:PGActionFilterEnabled visits:0])};
}

NSArray<NSDictionary *> *PGPaywallRecoveryScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^offer)(NSString *, NSArray *, NSArray *, NSString *) = ^(NSString *name, NSArray *texts, NSArray *actions, NSString *target) {
        NSDictionary *observed = Observe(Nodes(texts, actions), target);
        BOOL safeAction = [@[@"BACK", @"RESTART", @"WAIT"] containsObject:observed[@"gate_action"]] ||
            ([observed[@"gate_action"] isEqual:@"CLICK"] && [observed[@"gate_target"] isEqual:@"Close"]);
        BOOL passed = [observed[@"scene"] isEqual:@"paywall"] && [observed[@"ordinary_denial"] isEqual:@"protected_scene"] &&
            [observed[@"dedicated_denial"] isEqual:@""] && safeAction;
        [results addObject:@{@"name": name, @"passed": @(passed), @"observed": observed}];
    };
    void (^ordinary)(NSString *, NSArray *, NSArray *, NSString *) = ^(NSString *name, NSArray *texts, NSArray *actions, NSString *target) {
        NSDictionary *observed = Observe(Nodes(texts, actions), target);
        BOOL passed = ![observed[@"protected"] boolValue] && [observed[@"ordinary_denial"] isEqual:@""] &&
            [observed[@"selector_alone_action"] isEqual:@"CLICK"] && [observed[@"target_eligible"] boolValue];
        [results addObject:@{@"name": name, @"passed": @(passed), @"observed": observed}];
    };
    void (^legacyProtected)(NSString *, NSArray *, NSArray *, NSString *) = ^(NSString *name, NSArray *texts, NSArray *actions, NSString *target) {
        NSDictionary *observed = Observe(Nodes(texts, actions), target);
        [results addObject:@{@"name": name,
            @"passed": @([observed[@"scene"] isEqual:@"paywall"] && [observed[@"ordinary_denial"] isEqual:@"protected_scene"]),
            @"known_limitation": @"Legacy price+membership may overprotect article copy; preserve protection in this additive fix.",
            @"observed": observed}];
    };

    // SOURCE: manually transcribed screenshot /private/tmp/recovery-baseline-0041.jpg.
    // E466/E552 in run_20261101_003653 prove ordinary CLICK Weiter and
    // Wiederherstellen on state 49e6456010cb204b. No complete original tree exists.
    // StaticText/Button roles below (except those two actions) are assumptions.
    NSArray *german = @[@"Gestalten Sie Ihre Testversion", @"Sofortige Vogelerkennung mit unbegrenztem Zugang",
        @"Vogelstimmen zur Identifizierung aufnehmen", @"Lerne, Vögel zu beobachten",
        @"Ausführliche Informationen zu 10,000+ Arten", @"Kostenlos 7 Tage", @"1 Monat $0.99",
        @"Vor Ablauf meiner Testphase erinnern", @"Kostenlos für 7 Tage. Danach $39.99/Jahr"];
    NSArray *germanActions = @[@"Weiter", @"Nutzungsbedingungen", @"Datenschutzrichtlinie", @"Abonnementbedingungen", @"Wiederherstellen"];
    offer(@"screenshot_semantic_reconstruction_E466_Weiter", german, germanActions, @"Weiter");
    offer(@"screenshot_semantic_reconstruction_E552_Wiederherstellen", german, germanActions, @"Wiederherstellen");
    offer(@"german_minimal_trial_price_continue", @[@"Testversion", @"7 Tage kostenlos, danach 39,99 € pro Jahr"], @[@"Weiter"], @"Weiter");
    offer(@"german_plan_subscription_restore", @[@"Abonnement", @"3,99 €/Monat"], @[@"Wiederherstellen", @"Weiter"], @"Weiter");
    offer(@"english_sparse_controls_no_fullscreen_container", @[@"Start free trial", @"$39.99 per year"], @[@"Continue", @"Restore purchases"], @"Continue");
    offer(@"french_sparse_offer", @[@"Essai gratuit", @"39,99 € par an"], @[@"Continuer"], @"Continuer");
    offer(@"spanish_sparse_offer", @[@"Prueba gratuita", @"$39.99 al año"], @[@"Continuar"], @"Continuar");
    offer(@"japanese_sparse_offer", @[@"無料トライアル", @"年額 ¥3900"], @[@"続ける"], @"続ける");
    offer(@"chinese_sparse_offer", @[@"免费试用", @"每年 ¥198"], @[@"继续"], @"继续");
    offer(@"unpriced_trial_with_restore_action", @[@"Free trial", @"Cancel anytime"], @[@"Start free trial", @"Restore purchases"], @"Start free trial");
    offer(@"purchase_only_fallback_remains", @[], @[@"Subscribe"], @"Subscribe");
    offer(@"membership_price_with_purchase_action", @[@"Premium", @"$9.99"], @[@"Subscribe", @"Close"], @"Subscribe");
    offer(@"membership_price_control_without_subscribe_word", @[@"Premium"], @[@"$9.99", @"Close"], @"$9.99");
    offer(@"membership_price_with_continue", @[@"Premium", @"$9.99"], @[@"Continue"], @"Continue");
    offer(@"membership_price_only_close", @[@"Premium", @"$9.99"], @[@"Close"], @"Close");
    ordinary(@"ordinary_continue", @[@"Welcome"], @[@"Continue"], @"Continue");
    ordinary(@"ordinary_german_weiter", @[@"Willkommen"], @[@"Weiter"], @"Weiter");
    ordinary(@"free_settings", @[@"Kostenlos", @"Erinnerungen"], @[@"Weiter", @"Einstellungen"], @"Weiter");
    ordinary(@"unpriced_trial_reminder_setting_is_operable", @[@"Erinnerungen"], @[@"Vor Ablauf meiner Testphase erinnern", @"Weiter"], @"Vor Ablauf meiner Testphase erinnern");
    ordinary(@"free_trial_information_without_offer_actions", @[@"Testversion", @"Testphase", @"Kostenlos für 7 Tage"], @[@"Weiter"], @"Weiter");
    ordinary(@"backup_restore_is_not_purchase", @[@"Backup", @"Lokale Einstellungen"], @[@"Wiederherstellen", @"Weiter"], @"Wiederherstellen");
    legacyProtected(@"legacy_limitation_article_mentions_trial_and_price", @[@"This article compares a free trial subscription costing $39.99 per year with free alternatives."], @[@"Continue", @"Save article"], @"Continue");
    legacyProtected(@"legacy_limitation_article_separate_headings", @[@"Free trial", @"Subscription", @"$39.99 per year"], @[@"Read more", @"Save article"], @"Read more");
    ordinary(@"article_without_legacy_commerce_evidence", @[@"How birds migrate in winter"], @[@"Continue", @"Save article"], @"Continue");
    ordinary(@"free_membership_settings", @[@"Premium", @"Membership settings"], @[@"Continue", @"Notifications"], @"Continue");
    ordinary(@"price_alone_is_not_offer", @[@"$39.99", @"Total expenses"], @[@"Continue"], @"Continue");

    // Control-role/geometry variants operate on the same semantic reconstruction.
    for(NSString *variant in @[@"identifier_and_value_duplicates", @"more_than_twelve_controls", @"large_container", @"nested_controls"])
    {
        NSMutableArray *nodes = [Nodes(german, germanActions) mutableCopy];
        if([variant isEqual:@"identifier_and_value_duplicates"])
            for(PGElementNode *node in nodes) { node.identifier = @"generic.control"; node.value = node.label; }
        if([variant isEqual:@"more_than_twelve_controls"])
            for(NSInteger i = 0; i < 14; i++) [nodes addObject:Node(@"Offer detail", YES, 0)];
        if([variant isEqual:@"large_container"] || [variant isEqual:@"nested_controls"])
        {
            PGElementNode *container = Node(@"", NO, 0); container.rect = (PGElementRect){0, 0, 402, 874};
            if([variant isEqual:@"nested_controls"]) { container.children = [nodes copy]; nodes = [NSMutableArray arrayWithObject:container]; }
            else [nodes addObject:container];
        }
        // Observe also deliberately changes order to avoid index-dependent rules.
        NSDictionary *observed = Observe([[nodes reverseObjectEnumerator] allObjects], @"Weiter");
        [results addObject:@{@"name": variant, @"passed": @([observed[@"scene"] isEqual:@"paywall"] &&
            [observed[@"ordinary_denial"] isEqual:@"protected_scene"]), @"observed": observed}];
    }
    for(NSString *variant in @[@"hidden_offer_copy", @"typed_trial_text_is_data"])
    {
        NSMutableArray *nodes = [Nodes(@[@"Free trial", @"$39.99"], @[@"Continue"]) mutableCopy];
        if([variant isEqual:@"hidden_offer_copy"]) { [nodes[0] setVisible:NO]; [nodes[1] setVisible:NO]; }
        if([variant isEqual:@"typed_trial_text_is_data"])
        {
            PGElementNode *field = nodes[0]; field.type = @"SearchField"; field.label = @"Search";
            field.value = @"Free trial"; field.clickable = field.interactive = YES;
        }
        PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:Screen(nodes) application:[XCUIApplication new]];
        [results addObject:@{@"name": variant, @"passed": @(decision.action == PGOverlayActionNone)}];
    }

    for(NSArray *texts in @[@[@"Subscribe", @"Cancel anytime"], @[@"Free trial", @"$9.99"], @[@"Subscription", @"Restore purchase"]])
    {
        for(NSArray *actions in @[@[], @[@"Read more"], @[@"Continue"]])
        {
            PGOverlayKind legacy = [PGOverlayRules kindForTexts:texts clickable:actions.count largestArea:0.8];
            PGOverlayKind combined = [PGOverlayRules kindForTexts:texts actionTexts:actions clickable:actions.count largestArea:0.8];
            [results addObject:@{@"name": [NSString stringWithFormat:@"legacy_positive_retained_%@_%@", texts.firstObject, actions],
                @"passed": @(legacy == PGOverlayKindPaywall && combined == legacy)}];
        }
    }
    NSArray *staticTrial = Nodes(@[@"Free trial", @"Cancel anytime"], @[]);
    PGOverlayDecision *staticDecision = [[PGOverlayGate new] decisionForScreen:Screen(staticTrial) application:[XCUIApplication new]];
    [results addObject:@{@"name": @"legacy_static_purchase_only_stays_protected",
        @"passed": @([staticDecision.outcomeScene isEqual:@"paywall"])}];
    // A non-input StaticText contributes "free trial" only after the old
    // textOfNode-style join; sparse geometry and Read more supply no new offer.
    for(NSString *field in @[@"value", @"identifier"])
    {
        NSMutableArray *split = [Nodes(@[@"free", @"$9.99"], @[@"Read more"]) mutableCopy];
        PGElementNode *copy = split[0];
        if([field isEqual:@"value"]) copy.value = @"trial";
        else copy.identifier = @"trial"; // Empty value must not produce a double-space gap.
        NSDictionary *splitObserved = Observe(split, @"Read more");
        BOOL noAdditionalOffer = ![PGOverlayRules textsDescribeSubscriptionOffer:@[@"free", @"trial", @"$9.99"] actionTexts:@[@"Read more"]];
        [results addObject:@{@"name": [@"legacy_noninput_joined_trial_plus_price_" stringByAppendingString:field],
            @"observed": splitObserved, @"passed": @(noAdditionalOffer && [splitObserved[@"scene"] isEqual:@"paywall"] &&
                [splitObserved[@"ordinary_denial"] isEqual:@"protected_scene"])}];
    }
    NSMutableArray *splitAd = [Nodes(@[], @[@"Close", @"Install"]) mutableCopy];
    PGElementNode *closeAd = splitAd[0]; closeAd.identifier = @"ad";
    NSDictionary *splitAdObserved = Observe(splitAd, @"Install");
    [results addObject:@{@"name": @"legacy_close_ad_joined_across_empty_value", @"observed": splitAdObserved,
        @"passed": @([splitAdObserved[@"scene"] isEqual:@"ad"] && [splitAdObserved[@"gate_target"] isEqual:@"Close"] &&
            [splitAdObserved[@"ordinary_denial"] isEqual:@"protected_scene"])}];

    // Exercise the real execution boundary with only device transport replaced.
    PGResetTestTransport();
    NSArray *offerNodes = Nodes(german, germanActions);
    PGStepScreen *offerScreen = Screen(offerNodes);
    PGOverlayGate *recovery = [PGOverlayGate new];
    PGExecutionPolicy *recoveryPolicy = [[PGExecutionPolicy alloc] initWithAllowsRestart:NO];
    XCUIApplication *app = [XCUIApplication new]; app.state = XCUIApplicationStateRunningForeground;
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    PGEventLog *log = [[PGEventLog alloc] initWithDirectory:directory];
    BOOL ladderProtected = YES;
    for(NSInteger i = 0; i < 4; i++)
    {
        PGOverlayDecision *decision = [recovery decisionForScreen:offerScreen application:app];
        [recoveryPolicy observeDecision:decision scene:@"overlay"];
        for(PGElementNode *node in offerNodes)
            if([@[@"Weiter", @"Wiederherstellen"] containsObject:node.label])
            {
                PGOperateResult result = [PGOperatePlayer traceOperate:[PGOperate clickOnNode:node] nodes:offerNodes inApp:app
                    cases:nil log:log timeoutMillis:8000 resolveElement:NO screen:offerScreen.screenSize policy:recoveryPolicy];
                ladderProtected &= result == PGOperateResultSkipped && PGTestTapCount == 0;
            }
        if([decision.operate.act isEqual:@"RESTART"])
            ladderProtected &= [[recoveryPolicy denialForOperate:decision.operate nodes:offerNodes foreground:YES resolveElement:NO] isEqual:@"restart_disabled"];
        else ladderProtected &= decision.operate.act.length==0 || [@[@"BACK", @"WAIT"] containsObject:decision.operate.act];
    }
    [log finish]; [[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
    [results addObject:@{@"name": @"real_player_blocks_historical_targets_through_recovery_ladder", @"passed": @(ladderProtected)}];

    NSArray *adNodes = Nodes(@[@"Advertisement"], @[@"Close Ad", @"Install", @"Continue"]);
    PGOverlayDecision *ad = [[PGOverlayGate new] decisionForScreen:Screen(adNodes) application:[XCUIApplication new]];
    PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES]; [policy observeDecision:ad scene:@"overlay"];
    NSString *denial = [policy denialForOperate:[PGOperate clickOnNode:adNodes.lastObject] nodes:adNodes foreground:YES resolveElement:NO];
    [results addObject:@{@"name": @"advertisement_only_dedicated_close", @"passed": @([ad.outcomeScene isEqual:@"ad"] &&
        [ad.operate.text isEqual:@"Close Ad"] && [denial isEqual:@"protected_scene"]), @"scene": ad.outcomeScene ?: @"ordinary"}];
    for(NSString *trial in @[@"Free trial", @"Testversion"])
    {
        NSArray *nodes = Nodes(@[@"Advertisement", trial, @"$39.99"], @[@"Close Ad", @"Continue"]);
        PGOverlayDecision *decision = [[PGOverlayGate new] decisionForScreen:Screen(nodes) application:[XCUIApplication new]];
        [results addObject:@{@"name": [@"ad_with_subscription_offer_" stringByAppendingString:trial],
            @"passed": @([decision.outcomeScene isEqual:@"ad"] && [decision.operate.text isEqual:@"Close Ad"])}];
    }
    return results;
}

#ifdef PG_PAYWALL_SCENARIOS_MAIN
int main(void)
{
    @autoreleasepool {
        NSArray *results = PGPaywallRecoveryScenarios();
        NSData *data = [NSJSONSerialization dataWithJSONObject:results options:NSJSONWritingPrettyPrinted error:NULL];
        puts([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) return 1;
        return 0;
    }
}
#endif
