"""Targeted regression tests for audit remediations across behavior, runner, stub protocol, and host tools."""
import io
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"
LAUNCH_DIR = ROOT / "tools" / "launch"
CRASH_DIR = ROOT / "tools" / "crash"
for extra in (str(LAUNCH_DIR), str(CRASH_DIR)):
    if extra not in sys.path:
        sys.path.insert(0, extra)


NATIVE_DRIVER = r'''
#import <Foundation/Foundation.h>
#import "PGActionFilter.h"
#import "PGActionSafety.h"
#import "PGElementTree.h"
#import "PGEventLog.h"
#import "PGGraph.h"
#import "PGLexicon.h"
#import "PGModel.h"
#import "PGNavigationCycleGuard.h"
#import "PGOperateSelector.h"
#import "PGOperateChoice.h"
#import "PGRouteAction.h"
#import "PGStubClient.h"
#import "PGStubWatch.h"

@interface PGStubWatch (TestAccess)
@property (nonatomic, readwrite) BOOL alive;
@end

@interface PGEventLog (TestAccess)
@property (nonatomic, strong) NSFileHandle *handle;
@end

@interface PGLexicon (TestAccess)
- (NSRegularExpression *)regexForPattern:(NSString *)pattern caseInsensitive:(BOOL)caseInsensitive;
@end

@interface PGBusyStubClient : PGStubClient
@property (nonatomic, assign) NSInteger failTimes;
@property (nonatomic, assign) NSInteger calls;
@property (nonatomic, assign) NSInteger busyCode;
@end

@implementation PGBusyStubClient
- (void)fetchTreeOnPort:(NSInteger)port completion:(void (^)(NSArray * _Nullable, NSError * _Nullable))completion {
    self.calls += 1;
    if (self.calls <= self.failTimes) {
        NSError *err = [NSError errorWithDomain:@"PGStubClient" code:self.busyCode userInfo:@{NSLocalizedDescriptionKey: @"busy"}];
        completion(nil, err);
        return;
    }
    completion(@[@{@"elem_info": @{@"type": @"Button", @"label": @"OK"}}], nil);
}
- (void)probeOnPort:(NSInteger)port within:(NSTimeInterval)seconds completion:(void (^)(BOOL))completion {
    completion(NO);
}
- (void)fetchAppInfoOnPort:(NSInteger)port completion:(void (^)(NSDictionary * _Nullable))completion {
    completion(@{@"bundle_id": @"com.example.test"});
}
@end

@interface PGScreenGrab : NSObject
@end
@implementation PGScreenGrab
@end

@interface PGObservationTrace : NSObject
- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID;
- (void)recordKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime;
@end
@implementation PGObservationTrace
- (instancetype)initWithDirectory:(NSString *)directory taskID:(NSString *)taskID { return [super init]; }
- (void)recordKind:(NSString *)kind payload:(NSDictionary *)payload uptime:(NSTimeInterval)uptime {}
@end

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"AuditRemediationFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *MakeButton(NSString *ident, NSString *label, NSInteger y) {
    PGElementNode *node = [PGElementNode new];
    node.type = @"Button";
    node.identifier = ident ?: @"";
    node.label = label ?: @"";
    node.value = @"";
    node.controller = @"SampleVC";
    node.path = [NSString stringWithFormat:@"0.%ld", (long)y];
    node.rect = (PGElementRect){20, y, 160, 44};
    node.visible = YES;
    node.clickable = YES;
    node.interactive = YES;
    node.children = @[];
    return node;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *baseLexiconPath = argc > 1 ? [NSString stringWithUTF8String:argv[1]] : @"";
        NSMutableArray *results = [NSMutableArray array];
        void (^runCase)(NSString *, void (^)(void)) = ^(NSString *name, void (^block)(void)) {
            @try {
                block();
                [results addObject:@{@"name": name, @"passed": @YES}];
            } @catch (NSException *ex) {
                [results addObject:@{@"name": name, @"passed": @NO, @"reason": ex.reason ?: ex.name}];
            }
        };

        runCase(@"action_filter_resets_share_sheet_state_across_runs", ^{
            PGLexicon *base = [PGLexicon lexiconFromFile:baseLexiconPath];
            Check(base != nil, @"base lexicon must load");
            [PGLexicon setSharedLexicon:base];
            [PGActionFilter resetShareSheetState];
            PGElementNode *shareBtn = MakeButton(@"share.btn", @"Share", 120);
            Check([PGActionFilter includeNode:shareBtn kind:PGActionFilterEnabled visits:0], @"share entry allowed before share sheet seen");
            [PGActionFilter noteShareSheetSeen];
            Check(![PGActionFilter includeNode:shareBtn kind:PGActionFilterEnabled visits:0], @"share entry blocked after share sheet seen");
            [PGActionFilter resetShareSheetState];
            Check([PGActionFilter includeNode:shareBtn kind:PGActionFilterEnabled visits:0], @"share entry allowed again after resetShareSheetState");
            [PGLexicon setSharedLexicon:nil];
        });

        runCase(@"lexicon_invalid_override_falls_back_to_base_resource", ^{
            NSString *tmpDir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            [[NSFileManager defaultManager] createDirectoryAtPath:tmpDir withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *badSchemaPath = [tmpDir stringByAppendingPathComponent:@"bad_schema.json"];
            [@"{\"schemaVersion\":\"broken/v999\",\"overrideMode\":\"replace\"}" writeToFile:badSchemaPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            PGLexicon *fallback1 = [PGLexicon lexiconFromFile:baseLexiconPath overrideFile:badSchemaPath];
            Check(fallback1 != nil && fallback1.loadedFromResource, @"bad schema override must fall back to base lexicon");
            Check([fallback1.sourcePath isEqualToString:baseLexiconPath], @"sourcePath should reflect base lexicon fallback");

            NSString *corruptPath = [tmpDir stringByAppendingPathComponent:@"corrupt.json"];
            [@"{not valid json" writeToFile:corruptPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            PGLexicon *fallback2 = [PGLexicon lexiconFromFile:baseLexiconPath overrideFile:corruptPath];
            Check(fallback2 != nil && fallback2.loadedFromResource, @"corrupt override JSON must fall back to base lexicon");
            [[NSFileManager defaultManager] removeItemAtPath:tmpDir error:nil];
        });

        runCase(@"stub_client_preserves_json_rpc_error_codes_and_messages", ^{
            NSArray *cases = @[
                @{@"code": @(-32000), @"message": @"tree queue full"},
                @{@"code": @(-32001), @"message": @"main thread timeout"},
                @{@"code": @(-32601), @"message": @"method not found"},
                @{@"code": @(-32700), @"message": @"parse error"}
            ];
            for (NSDictionary *c in cases) {
                NSDictionary *payload = @{@"jsonrpc": @"2.0", @"id": @1, @"error": c};
                NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
                NSDictionary *json = nil;
                NSError *err = [PGStubClient parseResponseData:data json:&json];
                Check(err != nil && json == nil, @"RPC error must return NSError");
                Check([err.domain isEqualToString:PGStubClientErrorDomain], @"domain matches PGStubClientErrorDomain");
                Check(err.code == [c[@"code"] integerValue], @"NSError.code preserves JSON-RPC error.code");
                Check([err.userInfo[PGStubClientRPCErrorCodeKey] isEqual:c[@"code"]], @"rpcCode userInfo preserved");
                Check([err.userInfo[PGStubClientRPCErrorMessageKey] isEqual:c[@"message"]], @"rpcMessage userInfo preserved");
            }
            NSData *okData = [NSJSONSerialization dataWithJSONObject:@{@"jsonrpc": @"2.0", @"id": @1, @"result": @[]} options:0 error:nil];
            NSDictionary *okJson = nil;
            NSError *okErr = [PGStubClient parseResponseData:okData json:&okJson];
            Check(okErr == nil && [okJson[@"result"] isKindOfClass:[NSArray class]], @"valid RPC result parses cleanly");
        });

        runCase(@"graph_and_selector_and_cycle_guard_enforce_bounded_capacity", ^{
            PGGraph *graph = [PGGraph new];
            for (NSInteger i = 0; i < 2100; i++) {
                NSString *key = [NSString stringWithFormat:@"state_%ld", (long)i];
                [graph stateForKey:key activity:@"Act" created:NULL];
            }
            Check(graph.states.count <= 2048, @"PGGraph states must stay bounded at <= 2048");

            PGState *a = [graph stateForKey:@"edge_a" activity:@"Act" created:NULL];
            PGState *b = [graph stateForKey:@"edge_b" activity:@"Act" created:NULL];
            for (NSInteger i = 0; i < 16500; i++) {
                [graph addTransitionFrom:a actionID:[NSString stringWithFormat:@"act_%ld", (long)i] to:b];
            }
            Check(graph.transitions.count <= 16384, @"PGGraph transitions must stay bounded at <= 16384");

            PGOperateSelector *selector = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
            for (NSInteger i = 0; i < 4200; i++) {
                [selector performSelector:@selector(memoryFor:) withObject:[NSString stringWithFormat:@"mem_%ld", (long)i]];
            }
            NSDictionary *memDict = [selector valueForKey:@"memory"];
            Check(memDict.count <= 4096, @"PGOperateSelector memory must stay bounded at <= 4096");

            PGNavigationCycleGuard *guard = [PGNavigationCycleGuard new];
            for (NSInteger i = 0; i < 2100; i++) {
                [guard recordTransitionFromLoop:[NSString stringWithFormat:@"L%ld", (long)i]
                                         toLoop:[NSString stringWithFormat:@"L%ld", (long)(i + 1)]
                                   physicalEdge:@"p"
                                   semanticEdge:@"s"];
            }
            NSOrderedSet *known = [guard valueForKey:@"_knownLoopStates"];
            Check(known.count <= 2048, @"PGNavigationCycleGuard knownLoopStates must stay bounded at <= 2048");
        });

        runCase(@"model_filters_actions_matching_blocked_semantic_edges", ^{
            PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
            model.skipRestart = YES;
            PGElementNode *btnLoop = MakeButton(@"loop.btn", @"Go B", 120);
            PGElementNode *btnSafe = MakeButton(@"safe.btn", @"Stay", 200);
            PGElementNode *btnBack = MakeButton(@"back.btn", @"Back A", 120);
            NSArray *pageA = @[btnLoop, btnSafe];
            NSArray *pageB = @[btnBack];

            // Drive A -> B -> A 3 times with distinct physical action IDs on the same semantic loop.
            NSString *loopA = [PGNavigationCycleGuard navigationLoopKeyForNodes:pageA activity:@"PageA"];
            NSString *loopB = [PGNavigationCycleGuard navigationLoopKeyForNodes:pageB activity:@"PageB"];
            // The model tags a control as "<act>|<type>|<identifier>|<label>" (see PGCycleControlTag), so a blocked
            // semantic edge only matches that exact control. A bare "CLICK" tag can never match and made this test
            // pass or fail at random depending on which of the two buttons the selector happened to pick.
            NSString *semAB = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:loopA toLoop:loopB actionTag:@"CLICK|Button|loop.btn|Go B"];
            NSString *semBA = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:loopB toLoop:loopA actionTag:@"CLICK|Button|back.btn|Back A"];
            [model.navigationCycleGuard recordTransitionFromLoop:loopA toLoop:loopB physicalEdge:@"old_ab_0" semanticEdge:semAB];
            [model.navigationCycleGuard recordTransitionFromLoop:loopB toLoop:loopA physicalEdge:@"old_ba_0" semanticEdge:semBA];
            for (int r = 1; r <= 3; r++) {
                [model.navigationCycleGuard recordTransitionFromLoop:loopA toLoop:loopB
                                                        physicalEdge:[NSString stringWithFormat:@"old_ab_%d", r]
                                                        semanticEdge:semAB];
                [model.navigationCycleGuard recordTransitionFromLoop:loopB toLoop:loopA
                                                        physicalEdge:[NSString stringWithFormat:@"old_ba_%d", r]
                                                        semanticEdge:semBA];
            }
            Check([model.navigationCycleGuard isPhysicalEdgeBlocked:@"brand_new_id" semanticEdge:semAB],
                  @"semantic edge A->B must be blocked even for a brand-new physical ID");

            // Observe page A and register an existing graph transition A -> B with brand-new actionID matching semAB.
            [model observePlanningNodes:pageA activity:@"PageA"];
            PGState *stateA = [model.graph stateForKey:model.planningState.pageKey activity:@"PageA" created:NULL];
            [model observePlanningNodes:pageB activity:@"PageB"];
            PGState *stateB = [model.graph stateForKey:model.planningState.pageKey activity:@"PageB" created:NULL];
            [model observePlanningNodes:pageA activity:@"PageA"];
            NSString *loopActionID = [model.planningState actionKeyForNode:btnLoop];
            Check(loopActionID.length > 0, @"loop button must have a planning action key");
            PGTransition *edge = [model.graph addTransitionFrom:stateA actionID:loopActionID to:stateB];
            PGOperate *clickOp = [PGOperate new]; clickOp.act = @"CLICK";
            edge.routeAction = [[PGRouteAction alloc] initWithOperate:clickOp];
            // Seed loop key map for PageB so semantic edge matching resolves edge.to -> loopB.
            NSMutableDictionary *loopMap = [model valueForKey:@"_loopKeyByPageKey"] ?: [NSMutableDictionary dictionary];
            loopMap[stateB.key] = loopB;
            [model setValue:loopMap forKey:@"_loopKeyByPageKey"];

            PGOperate *chosen = [model operateForNodes:pageA activity:@"PageA"];
            Check(chosen != nil && ![chosen.actionID isEqualToString:loopActionID],
                  @"PGModel must filter out action whose semantic edge is blocked by PGNavigationCycleGuard");
        });

        runCase(@"action_safety_denies_purchase_membership_and_price_targets", ^{
            PGElementNode *buy = MakeButton(@"buy.btn", @"Subscribe now", 300);
            PGElementNode *price = MakeButton(@"p.btn", @"$4.99 / month", 380);
            PGElementNode *vip = MakeButton(@"settings_vip_bg", @"", 460);
            PGElementNode *ok = MakeButton(@"ok.btn", @"Settings", 540);
            NSArray *nodes = @[buy, price, vip, ok];
            for (PGElementNode *n in @[buy, price, vip]) {
                Check([PGActionSafety purchaseDenialForOperate:[PGOperate clickOnNode:n] nodes:nodes] != nil,
                      [NSString stringWithFormat:@"purchase-like node %@ must be denied", n.identifier]);
            }
            Check([PGActionSafety purchaseDenialForOperate:[PGOperate clickOnNode:ok] nodes:nodes] == nil,
                  @"ordinary settings node must not be denied");
            // Latin keywords glued to CJK text (no spaces) are still keywords; Latin-in-Latin stays a non-match.
            PGElementNode *promo = MakeButton(@"promo", @"\u65b0\u670b\u53cbVIP\u4e13\u5c5e\u7279\u60e0\uff01\uff0c\u67e5\u770b\u8be6\u60c5", 700);
            Check([PGActionSafety nodeIsPurchase:promo], @"VIP promo banner written in Chinese must count as a membership entry");
            PGElementNode *plain = MakeButton(@"guide", @"Vipassana guide", 760);
            Check(![PGActionSafety nodeIsPurchase:plain], @"vip inside a Latin word must not match");
            PGOperate *pt = [PGOperate new]; pt.act = @"CLICK";
            pt.rect = (PGElementRect){buy.rect.left + 2, buy.rect.top + 2, 1, 1};
            Check([PGActionSafety purchaseDenialForOperate:pt nodes:nodes] != nil, @"coordinate tap inside a purchase node must be denied");
            PGOperate *back = [PGOperate new]; back.act = @"BACK";
            Check([PGActionSafety purchaseDenialForOperate:back nodes:nodes] == nil, @"non-click acts are never purchase-denied");
            // A card that merely mentions a price must not veto a tap on a harmless child inside it.
            PGElementNode *card = MakeButton(@"card", @"Go premium for $4.99", 600);
            card.rect = (PGElementRect){0, 600, 390, 300};
            PGElementNode *closeX = MakeButton(@"card.close", @"Close", 610);
            closeX.rect = (PGElementRect){340, 610, 40, 40};
            PGOperate *childTap = [PGOperate new]; childTap.act = @"CLICK";
            childTap.rect = (PGElementRect){350, 620, 1, 1};
            Check([PGActionSafety purchaseDenialForOperate:childTap nodes:@[card, closeX]] == nil,
                  @"innermost node decides: tapping the close child inside a price card must be allowed");
            // Recovery operates are never judged by geometry, only by explicit identity/text.
            PGOperate *recoveryTap = [PGOperate new]; recoveryTap.act = @"CLICK"; recoveryTap.recoverySource = @"exploration_cycle";
            recoveryTap.rect = (PGElementRect){buy.rect.left + 2, buy.rect.top + 2, 1, 1};
            Check([PGActionSafety purchaseDenialForOperate:recoveryTap nodes:nodes] == nil,
                  @"recovery coordinate taps must not be vetoed by geometry");
            PGOperate *recoveryNamed = [PGOperate clickOnNode:buy]; recoveryNamed.recoverySource = @"exploration_cycle";
            Check([PGActionSafety purchaseDenialForOperate:recoveryNamed nodes:nodes] != nil,
                  @"a recovery that explicitly names a purchase control is still denied");
        });

        runCase(@"event_log_async_write_flushes_in_order_and_handles_invalid_json", ^{
            NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:dir];
            for (NSInteger i = 1; i <= 25; i++) {
                [log recordEventType:@"step" fields:@{@"idx": @(i)}];
            }
            // Non-JSON-serializable value (NSDate) must not crash or corrupt valid lines.
            [log recordEventType:@"invalid_payload" fields:@{@"bad": [NSDate date]}];
            [log finish];
            NSString *content = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:nil];
            NSArray<NSString *> *lines = [content componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            NSMutableArray<NSDictionary *> *parsed = [NSMutableArray array];
            for (NSString *line in lines) {
                if (line.length == 0) continue;
                NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                Check([obj isKindOfClass:[NSDictionary class]], @"every flushed line must be valid JSON");
                [parsed addObject:obj];
            }
            Check(parsed.count == 25, @"all 25 valid async events must flush on -finish");
            for (NSInteger i = 0; i < 25; i++) {
                Check([parsed[i][@"idx"] integerValue] == i + 1, @"FIFO sequence order must be preserved");
            }
            [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        });

        // 7. PGOperateChoice retries once on -32000/-32001 busy errors; PGStubWatch never drops stub on busy.
        runCase(@"stub_busy_retry_and_watch_keep", ^{
            PGBusyStubClient *transient = [PGBusyStubClient new];
            transient.failTimes = 1;
            transient.busyCode = -32000;
            NSError *err = nil;
            NSArray *tree = [PGOperateChoice treeFromClient:transient port:9999 error:&err];
            Check(transient.calls == 2, @"should retry once on -32000 busy");
            Check(tree.count == 1 && err == nil, @"second attempt should succeed with tree");

            PGBusyStubClient *sustained = [PGBusyStubClient new];
            sustained.failTimes = 5;
            sustained.busyCode = -32001;
            NSError *busyErr = nil;
            NSArray *busyTree = [PGOperateChoice treeFromClient:sustained port:9999 error:&busyErr];
            Check(sustained.calls == 2, @"should stop after 1 retry on sustained busy");
            Check(busyTree == nil && busyErr != nil && busyErr.code == -32001, @"should surface -32001 error");

            PGStubWatch *watch = [[PGStubWatch alloc] initWithClient:sustained port:9999 bundleID:@"com.example.test"];
            [watch setValue:@YES forKey:@"alive"];
            for (NSInteger i = 0; i < 10; i++) {
                PGStubTreeVerdict v = [watch noteTree:nil busy:YES];
                Check(v == PGStubTreeKeep, @"busy response must return PGStubTreeKeep");
                Check(watch.alive, @"busy response must never mark stub lost");
            }
        });

        // 8. PGEventLog concurrent thread safety & -finish handle close + lazy reopen.
        runCase(@"event_log_concurrent_and_handle_close", ^{
            NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
            PGEventLog *log = [[PGEventLog alloc] initWithDirectory:dir];
            dispatch_group_t grp = dispatch_group_create();
            dispatch_queue_t q = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
            for (NSInteger t = 0; t < 4; t++) {
                dispatch_group_async(grp, q, ^{
                    for (NSInteger i = 0; i < 50; i++) {
                        [log recordEventType:@"concurrent" fields:@{@"t": @(t), @"i": @(i)}];
                    }
                });
            }
            dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);
            [log finish];
            Check(log.handle == nil, @"-finish must close and nil out NSFileHandle");
            // Writing after -finish must be dropped safely without reopening and leaking NSFileHandle.
            [log recordEventType:@"after_finish" fields:@{@"ok": @YES}];
            [log finish];
            Check(log.handle == nil, @"post-finish write must not reopen closed NSFileHandle");

            NSString *content = [NSString stringWithContentsOfFile:log.filePath encoding:NSUTF8StringEncoding error:nil];
            NSArray<NSString *> *lines = [content componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
            NSMutableSet<NSNumber *> *seqs = [NSMutableSet set];
            for (NSString *line in lines) {
                if (line.length == 0) continue;
                NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:[line dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
                Check(obj != nil, @"every JSONL line must parse cleanly");
                [seqs addObject:obj[@"sequence"]];
            }
            Check(seqs.count == 200, @"all 200 pre-finish concurrent events must have unique contiguous sequences");
            for (NSInteger s = 1; s <= 200; s++) {
                Check([seqs containsObject:@(s)], @"sequence must be strictly contiguous 1..200");
            }
            [[NSFileManager defaultManager] removeItemAtPath:dir error:nil];
        });

        // 9. PGOperateSelector.blockedActionIDs bounded LRU (2048) & PGLexicon regex cache bounded (256).
        runCase(@"selector_blocked_and_lexicon_regex_bounds", ^{
            PGOperateSelector *sel = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
            for (NSInteger i = 0; i < 2200; i++) {
                [sel blacklistActionID:[NSString stringWithFormat:@"act-%ld", (long)i]];
            }
            NSMutableOrderedSet *blocked = [sel valueForKey:@"blockedActionIDs"];
            Check(blocked.count == 2048, @"blockedActionIDs must be capped at 2048");
            Check(![blocked containsObject:@"act-0"], @"oldest blocked action must be evicted");
            Check([blocked containsObject:@"act-2199"], @"newest blocked action must be retained");

            PGLexicon *lex = [PGLexicon lexiconFromFile:baseLexiconPath];
            Check([lex regexForPattern:@"[unterminated" caseInsensitive:YES] == nil, @"invalid regex must return nil safely");
            for (NSInteger i = 0; i < 300; i++) {
                NSRegularExpression *re = [lex regexForPattern:[NSString stringWithFormat:@"^pat_%ld$", (long)i] caseInsensitive:NO];
                Check(re != nil, @"valid pattern should compile");
            }
            NSDictionary *cache = [lex valueForKey:@"_regexCache"];
            Check(cache.count == 256, @"_regexCache must be capped at 256");
        });

        // 10. PGModel composite semantic edge key prevents cross-page actionID collision.
        runCase(@"model_composite_semantic_edge_key", ^{
            PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
            PGElementNode *btnA = MakeButton(@"shared_btn", @"Continue", 120);
            btnA.controller = @"PageAVC";
            PGElementNode *btnB = MakeButton(@"detail_btn", @"Details", 120);
            btnB.controller = @"PageBVC";
            [model observePlanningNodes:@[btnA] activity:@"PageAVC"];
            PGOperate *op = [model operateForNodes:@[btnA] activity:@"PageAVC"];
            [model notePlanningExecution:op succeeded:YES attempted:YES executionID:@"exec-comp-1"];
            // Confirm navigation to PageBVC with two consecutive observations.
            [model observePlanningNodes:@[btnB] activity:@"PageBVC"];
            [model observePlanningNodes:@[btnB] activity:@"PageBVC"];
            NSDictionary *semMap = [model valueForKey:@"_semanticEdgeByActionID"];
            Check(semMap.count == 1, @"navigation must record one composite semantic edge entry");
            NSString *storedKey = semMap.allKeys.firstObject;
            Check([storedKey containsString:@"|"], @"semantic edge map key must be composite fromLoopKey|actionID");
            Check([storedKey hasSuffix:[NSString stringWithFormat:@"|%@", op.actionID]], @"composite key must end with |actionID");
        });

        NSData *out = [NSJSONSerialization dataWithJSONObject:results options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
    }
    return 0;
}
'''


class AuditRemediationTests(unittest.TestCase):
    @unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang/Foundation")
    def test_native_remediations(self):
        behavior = PRODUCTION / "peregrine-behavior"
        runner = PRODUCTION / "peregrine-runner"
        sources = [
            behavior / "session" / "PGLexicon.m",
            behavior / "screen" / "PGElementTree.m",
            behavior / "screen" / "PGElementGeometry.m",
            behavior / "screen" / "PGHitTestEvidence.m",
            behavior / "screen" / "PGNodeOwnership.m",
            behavior / "screen" / "PGVisibilityEvidence.m",
            behavior / "screen" / "PGSnapshotStructure.m",
            behavior / "screen" / "PGTreeIntegrity.m",
            behavior / "screen" / "PGOverlayRules.m",
            behavior / "screen" / "PGStubClient.m",
            behavior / "operate" / "PGOperate.m",
            behavior / "operate" / "PGActionSafety.m",
            behavior / "operate" / "PGInputGenerator.m",
            behavior / "flow" / "PGBlockRecovery.m",
            behavior / "result" / "PGReuseModel.m",
            behavior / "strategy" / "PGActionFilter.m",
            behavior / "strategy" / "PGActionCycle.m",
            behavior / "strategy" / "PGExplorationState.m",
            behavior / "strategy" / "PGExploreStrategy.m",
            behavior / "strategy" / "PGGestureMix.m",
            behavior / "strategy" / "PGGraph.m",
            behavior / "strategy" / "PGModel.m",
            behavior / "strategy" / "PGModelInternal.m",
            behavior / "strategy" / "PGModel+Observation.m",
            behavior / "strategy" / "PGModel+Execution.m",
            behavior / "strategy" / "PGModel+Decision.m",
            behavior / "strategy" / "PGNavigationCycleGuard.m",
            behavior / "strategy" / "PGOperateSelector.m",
            behavior / "strategy" / "PGRouteAction.m",
            behavior / "strategy" / "PGPreference.m",
            behavior / "session" / "PGSession.m",
            behavior / "session" / "PGConfig.m",
            behavior / "session" / "PGEnvironment.m",
            behavior / "screen" / "PGSegmentation.m",
            runner / "record" / "PGAnomalyTrail.m",
            runner / "record" / "PGEventLog.m",
            runner / "record" / "PGRecoveryLedger.m",
            runner / "run" / "PGOperateChoice.m",
            runner / "screen" / "PGStubWatch.m",
        ]
        includes = [
            ROOT / "tools" / "launch" / "tests" / "native",
            behavior,
            behavior / "session",
            behavior / "screen",
            behavior / "strategy",
            behavior / "operate",
            behavior / "scene",
            behavior / "flow",
            behavior / "result",
            runner / "record",
            runner / "screen",
            runner / "run",
            runner / "gate",
        ]
        with tempfile.TemporaryDirectory() as tmp:
            driver = Path(tmp) / "driver.m"
            shim = Path(tmp) / "shim.h"
            binary = Path(tmp) / "audit_remediation_test"
            driver.write_text(NATIVE_DRIVER, encoding="utf-8")
            shim.write_text("@class UIImage;\n", encoding="utf-8")
            cmd = [
                "clang", "-fobjc-arc", "-framework", "Foundation", "-framework", "CoreGraphics",
                "-include", str(shim),
                *[f"-I{inc}" for inc in includes],
                *[str(src) for src in sources],
                str(driver), "-o", str(binary),
            ]
            compiled = subprocess.run(cmd, capture_output=True, text=True)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            lexicon_json = behavior / "config" / "exploration-lexicon.json"
            ran = subprocess.run([str(binary), str(lexicon_json)], capture_output=True, text=True, check=True)
            results = json.loads(ran.stdout)
            self.assertEqual(len(results), 11)
            failed = [f"{item['name']}: {item.get('reason')}" for item in results if not item["passed"]]
            if failed:
                self.fail("\n".join(failed))

    def test_diagnose_run_log_reads_tail_of_large_events_file(self):
        from datetime import datetime, timezone
        import core

        with tempfile.TemporaryDirectory() as tmp:
            events_path = Path(tmp) / "peregrine-events.jsonl"
            task_start = json.dumps({
                "event_type": "task_start",
                "task_id": "run_late",
                "timestamp": "2026-12-09T09:00:00Z",
            }) + "\n"
            filler = json.dumps({"event_type": "step", "task_id": "run_late", "sequence": 1, "padding": "x" * 2048}) + "\n"
            late_start = json.dumps({
                "event_type": "action_start",
                "task_id": "run_late",
                "execution_id": "exec-late-1",
                "sequence": 9999,
                "timestamp": "2026-12-09T10:00:00Z",
                "action": {"type": "CLICK", "target": "late.button"},
            }) + "\n"
            # Write > 2.2 MiB so head-only reading would completely miss late_start.
            with open(events_path, "w", encoding="utf-8") as handle:
                handle.write(task_start)
                for _ in range(1150):
                    handle.write(filler)
                handle.write(late_start)
            observed = datetime(2026, 12, 9, 10, 0, 20, tzinfo=timezone.utc).timestamp()
            diag = core.diagnose_run_log(
                None,
                events_path=str(events_path),
                budget_seconds=8.0,
                observed_at=observed,
            )
            self.assertEqual(diag.get("over_budget_actions"), 1)
            self.assertEqual(len(diag.get("inflight_actions") or []), 1)

    def test_source_report_streaming_dedup_and_conflicts(self):
        import source_report

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "events.jsonl"
            start = {"event_type": "task_start", "task_id": "t1", "timestamp": "2026-12-09T10:00:00Z", "bundle_id": "com.example.app"}
            obs_dup = {
                "event_type": "observation_source", "diagnostics_version": 1,
                "task_id": "t1", "observation_id": "o1", "stage": "capture_end",
                "source": "stub", "read_status": "available", "duration_ms": 2.5,
                "source_probe_status": "absent", "capability": "source_point_probe",
                "point_nodes": {"target": 8, "blocked": 3, "unknown": 5},
            }
            obs_c1 = {
                "event_type": "observation_source", "diagnostics_version": 1,
                "task_id": "t1", "observation_id": "o2", "stage": "capture_end",
                "source": "snapshot", "read_status": "available", "duration_ms": 2.5,
                "source_probe_status": "not_applicable", "capability": "source_point_probe",
                "point_nodes": {"target": 4, "blocked": 1, "unknown": 2},
            }
            obs_c2 = {
                "event_type": "observation_source", "diagnostics_version": 1,
                "task_id": "t1", "observation_id": "o2", "stage": "capture_end",
                "source": "stub", "read_status": "available", "duration_ms": 2.5,
                "source_probe_status": "absent", "capability": "source_point_probe",
                "point_nodes": {"target": 4, "blocked": 1, "unknown": 2},
            }
            end = {"event_type": "task_end", "task_id": "t1", "result": "finished", "end_reason": "duration"}
            with open(path, "w", encoding="utf-8") as handle:
                for row in (start, obs_dup, obs_dup, obs_dup, obs_c1, obs_c2, end):
                    handle.write(json.dumps(row) + "\n")
            report = source_report.read_source_events(str(path))
            self.assertEqual(report["statistics"]["duplicates"], 2)
            self.assertEqual(report["statistics"]["conflict_keys"], 1)
            self.assertEqual(report["statistics"]["conflict_events"], 2)
            self.assertEqual(report["statistics"]["valid_observations"], 1)
            self.assertEqual(report["conflicts"][0]["lines"], [5, 6])

    def test_server_token_auth_log_truncation_and_collect_cancel(self):
        import server

        # 1. Log truncation protects memory on large logs.
        s = server.Session()
        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / "big.log"
            log_path.write_text(("line\n" * 5000) + "TAIL_MARKER\n", encoding="utf-8")
            s.prefs["logPath"] = str(log_path)
            truncated = s.log_text(max_bytes=256)
            self.assertIn("log truncated", truncated)
            self.assertIn("TAIL_MARKER", truncated)

        # 2. Optional PEREGRINE_LAUNCH_TOKEN auth gate.
        class DummyHandler(server.Handler):
            def __init__(self, path, headers):
                self.path = path
                self.headers = headers

        with mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("PEREGRINE_LAUNCH_TOKEN", None)
            self.assertTrue(DummyHandler("/api/status", {})._authorized())

        with mock.patch.dict(os.environ, {"PEREGRINE_LAUNCH_TOKEN": "secret-123"}):
            self.assertFalse(DummyHandler("/api/status", {})._authorized())
            self.assertTrue(DummyHandler("/api/status", {"X-Peregrine-Token": "secret-123"})._authorized())
            self.assertTrue(DummyHandler("/api/status", {"Authorization": "Bearer secret-123"})._authorized())
            self.assertTrue(DummyHandler("/api/status?token=secret-123", {})._authorized())
            self.assertFalse(DummyHandler("/api/status", {"X-Peregrine-Token": "wrong"})._authorized())

        # 3. Session.stop() cancels an active collect_proc immediately.
        sleeper = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)"],
            start_new_session=(os.name != "nt"),
        )
        try:
            s.collect_proc = sleeper
            s.proc = None
            t0 = time.monotonic()
            s.stop()
            elapsed = time.monotonic() - t0
            self.assertIsNotNone(sleeper.poll())
            self.assertLess(elapsed, 5.0)
        finally:
            if sleeper.poll() is None:
                sleeper.kill()
                sleeper.wait()

    def test_goios_pull_device_files_supports_shots_folder_fallback(self):
        import core

        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            pulled_sources = []

            def fake_go_ios(args, timeout, udid):
                src = next(a.split("=", 1)[1] for a in args if a.startswith("--srcPath="))
                dst = next(a.split("=", 1)[1] for a in args if a.startswith("--dstPath="))
                pulled_sources.append(src)
                if src == "/tmp/peregrine-events.jsonl":
                    (Path(dst) / "peregrine-events.jsonl").write_text("{}\n", encoding="utf-8")
                    return ""
                if src == "/tmp/peregrine-shots":
                    shots_dir = Path(dst) / "peregrine-shots"
                    shots_dir.mkdir()
                    (shots_dir / "step1.png").write_bytes(b"PNG")
                    return ""
                raise RuntimeError("not found")

            with mock.patch.object(core, "is_simulator", return_value=False), \
                 mock.patch.object(core, "backend", return_value="goios"), \
                 mock.patch.object(core, "go_ios_run", side_effect=fake_go_ios):
                copied, _missing = core.pull_device_files("00008110-0001", "", str(out))
            self.assertIn("/tmp/peregrine-shots", pulled_sources)
            self.assertIn("peregrine-shots", copied)
            self.assertTrue((out / "peregrine-shots" / "step1.png").is_file())

    def test_cli_help_uses_local_rounds_and_stream_kills_child_group_on_interrupt(self):
        import cli

        parser_out = io.StringIO()
        for sub in ("run", "pull", "export"):
            res = subprocess.run(
                [sys.executable, str(LAUNCH_DIR / "cli.py"), sub, "--help"],
                capture_output=True, text=True, encoding="utf-8", check=True,
                env=dict(os.environ, PYTHONIOENCODING="utf-8"),
            )
            self.assertNotIn(".run", res.stdout)
            self.assertIn(".local/rounds", res.stdout)

        # Verify stream spawns in new process group and terminates it on KeyboardInterrupt.
        fake_proc = mock.Mock()
        fake_proc.pid = 999999
        fake_proc.poll.return_value = None
        fake_proc.wait.return_value = -15
        with tempfile.TemporaryDirectory() as tmp:
            log_path = Path(tmp) / "cli.log"
            with mock.patch.object(cli, "spawn_output", return_value=(fake_proc, 123)) as spawn_mock, \
                 mock.patch.object(cli.os, "read", side_effect=KeyboardInterrupt), \
                 mock.patch.object(cli.os, "close"), \
                 mock.patch.object(cli, "_terminate_child_group") as kill_mock, \
                 mock.patch("sys.stdout", parser_out):
                code = cli.stream(["echo"], {}, str(log_path))
            self.assertTrue(spawn_mock.call_args.args[3])
            kill_mock.assert_called_once_with(fake_proc)
            self.assertEqual(code, -15)

    def test_collect_caches_marketing_names_and_rejects_oversized_ips(self):
        import collect

        collect._MARKETING_NAMES_CACHE = None
        first = collect.product_marketing_name("iPhone15,2")
        self.assertTrue(isinstance(first, str) and len(first) > 0)
        self.assertIsNotNone(collect._MARKETING_NAMES_CACHE)

        with tempfile.TemporaryDirectory() as tmp:
            fake = Path(tmp) / "huge.ips"
            fake.write_text('{"bundleID":"a"}\n{}', encoding="utf-8")
            with mock.patch.object(collect, "MAX_REPORT_BYTES", 4):
                self.assertEqual(collect.read_report(str(fake)), (None, None))
                self.assertEqual(collect._read_report_raw(str(fake)), (None, None, ""))

    def test_audit2_server_apps_400_diag_cache_token_meta_and_streaming_log(self):
        import server

        # 1. /api/apps with empty udid must return 400 (not 500).
        sent = {}

        class CaptureHandler(server.Handler):
            def __init__(self, path, client_host="127.0.0.1"):
                self.path = path
                self.headers = {}
                self.client_address = (client_host, 12345)
                self.status = None
                self.resp_headers = {}
                self.wfile = io.BytesIO()

            def send_response(self, code, message=None):
                self.status = code

            def send_header(self, key, value):
                self.resp_headers[key] = value

            def end_headers(self):
                pass

            def _send_json(self, status, payload):
                sent["status"] = status
                sent["payload"] = payload

        CaptureHandler("/api/apps")._send_apps()
        self.assertEqual(sent["status"], 400)
        self.assertIn("error", sent["payload"])

        # 2. _cached_diagnostics caches across unchanged (mtime_ns, size) and refreshes on write.
        with tempfile.TemporaryDirectory() as tmp:
            log_file = Path(tmp) / "run.log"
            log_file.write_text("hello\n", encoding="utf-8")
            sess = server.Session()
            with mock.patch.object(server, "LIVE_DIAG_MIN_INTERVAL", 0), \
                 mock.patch.object(server, "diagnose_run_log", return_value={"over_budget_actions": 0}) as diag_mock:
                first = sess._cached_diagnostics(str(log_file), "")
                second = sess._cached_diagnostics(str(log_file), "")
                self.assertEqual(first, second)
                self.assertEqual(diag_mock.call_count, 1)
                log_file.write_text("hello\nmore data\n", encoding="utf-8")
                sess._cached_diagnostics(str(log_file), "")
                self.assertEqual(diag_mock.call_count, 2)

            # 3. /api/log?download=1 streams from disk without calling RUNNER.log_text().
            big_payload = (b"chunk-line\n" * 10000)
            log_file.write_bytes(big_payload)
            sess.prefs["logPath"] = str(log_file)
            h = CaptureHandler("/api/log?download=1")
            with mock.patch.object(server, "RUNNER", sess), \
                 mock.patch.object(sess, "log_text", side_effect=AssertionError("must stream, not load full text")):
                h._send_log()
            self.assertEqual(h.status, 200)
            self.assertEqual(int(h.resp_headers["Content-Length"]), len(big_payload))
            self.assertEqual(h.wfile.getvalue(), big_payload)

            # 4. _send_file injects meta token for loopback only, never for non-loopback LAN clients.
            html_file = Path(tmp) / "index.html"
            html_file.write_text("<html><head></head><body>ok</body></html>", encoding="utf-8")
            with mock.patch.dict(os.environ, {"PEREGRINE_LAUNCH_TOKEN": "tok-local-7"}):
                local_h = CaptureHandler("/", client_host="127.0.0.1")
                local_h._send_file(str(html_file), "text/html; charset=utf-8")
                self.assertIn(b'name="peregrine-token" content="tok-local-7"', local_h.wfile.getvalue())

                lan_h = CaptureHandler("/", client_host="192.168.1.50")
                lan_h._send_file(str(html_file), "text/html; charset=utf-8")
                self.assertNotIn(b"tok-local-7", lan_h.wfile.getvalue())

    def test_audit2_core_macos_goios_tunnel_args_and_env(self):
        import core

        # 1. go_ios_run always strips ENABLE_GO_IOS_AGENT on POSIX as well as Windows.
        captured_envs = []

        def fake_run_command(cmd, timeout, env=None):
            captured_envs.append((cmd, env))
            return 0, "", ""

        with mock.patch.dict(os.environ, {"ENABLE_GO_IOS_AGENT": "1"}), \
             mock.patch.object(core, "go_ios", return_value="/tmp/ios"), \
             mock.patch.object(core, "run_command", side_effect=fake_run_command):
            core.go_ios_run(["list"], 10)
        self.assertEqual(len(captured_envs), 1)
        self.assertIsNotNone(captured_envs[0][1])
        self.assertNotIn("ENABLE_GO_IOS_AGENT", captured_envs[0][1])

        # 2. launch_app and terminate_app pass tunnel_info_args() on macOS/POSIX goios backend.
        called_args = []

        def fake_go_ios_run(args, timeout, udid=""):
            called_args.append(args)
            return ""

        with mock.patch.object(core, "is_simulator", return_value=False), \
             mock.patch.object(core, "backend", return_value="goios"), \
             mock.patch.object(core, "ensure_tunnel"), \
             mock.patch.object(core, "go_ios_run", side_effect=fake_go_ios_run):
            core.launch_app("00008110-0001", "com.example.app", {})
            core.terminate_app("00008110-0001", "com.example.app")
        self.assertIn("--tunnel-info-port", called_args[0])
        self.assertIn(str(core.TUNNEL_INFO_PORT), called_args[0])
        self.assertIn("--tunnel-info-port", called_args[1])
        self.assertIn(str(core.TUNNEL_INFO_PORT), called_args[1])

        # 3. ensure_tunnel checks tunnel_up(udid) on non-Windows.
        with mock.patch.object(core, "go_devices", return_value=[{"Udid": "00008110-0001", "ProductVersion": "18.1"}]), \
             mock.patch.object(core, "tunnel_up", return_value=True) as up_mock:
            core.ensure_tunnel("00008110-0001")
        up_mock.assert_called_once_with("00008110-0001")


if __name__ == "__main__":
    unittest.main()
