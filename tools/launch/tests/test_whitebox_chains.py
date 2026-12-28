"""End-to-end whitebox chain tests covering Peregrine's full architecture:

W1. Real Loopback TCP Stub -> Runner Watch/Reconnect -> ElementTree -> PerfSampler -> EventLog -> Host Perf & Diagnostics
W2. Real Loopback PGCommandServer -> PGOperate -> PGCaseSchedule -> PGCommandPlayer -> PGActionSafety
W3. EntryWallRules + PGOverlayRules Arbitration + PGKeyboardEscape (Stub keyboard_state forwarding) + PGActionSafety
W4. Exploration Decision Loop (PGModel + PGGraph + PGNavigationCycleGuard + PGReuseModel persistence + PGExploreScore + PGAnomalyTrail)
W5. Heterogeneous Canvas (WKWebView/MTKView) On-Demand Visual Fallback & Dead-Zone Convergence (PGBlindGridFallback)
W6. Host Real Stub Subprocess Probe (Simulator direct & conflict recovery) + Crash (.ips) Correlation + Perf + Health Pipeline
W7. Host Web Launch Server (ThreadingHTTPServer API, auth token, validation) & Dual-Backend (xcode/goios) Command Contract
W8. Concurrency & Performance Audit Regression (PGStubServer 503 limit/stop, PGPerfSampler/PGStubWatch timeout race, PGCommandServer FD/stop, PGAppWatch pulse, PGEventLog atomic activity, server.py lock-free diagnostics & bounded deque log, perf.py parallel stop)
"""

import importlib.util
import json
import os
from pathlib import Path
import platform
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[3]
LAUNCH = ROOT / "tools/launch"
CRASH = ROOT / "tools/crash"
PEREGRINE = ROOT / "Peregrine"
STUB = PEREGRINE / "peregrine-stub"
RUNNER = PEREGRINE / "peregrine-runner"
BEHAVIOR = PEREGRINE / "peregrine-behavior"
NATIVE = Path(__file__).resolve().parent / "native"

if str(LAUNCH) not in sys.path:
    sys.path.insert(0, str(LAUNCH))

import core  # noqa: E402
import perf  # noqa: E402
import server as launch_server  # noqa: E402


def _load_crash_collect():
    spec = importlib.util.spec_from_file_location("peregrine_crash_collect", CRASH / "collect.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _compile_host_objc(build_dir: Path, name: str, main_code: str, sources, extra_includes=()):
    prefix = build_dir / f"{name}_prefix.h"
    prefix.write_text(
        "#import <Foundation/Foundation.h>\n"
        "#import <CoreGraphics/CoreGraphics.h>\n"
        "@class UIImage;\n"
        "@interface NSValue (PGHostCGPoint)\n"
        "+ (NSValue *)valueWithCGPoint:(CGPoint)point;\n"
        "- (CGPoint)CGPointValue;\n"
        "@end\n",
        encoding="utf-8",
    )
    main_path = build_dir / f"{name}_main.m"
    main_path.write_text(main_code, encoding="utf-8")
    binary = build_dir / name

    include_dirs = [
        NATIVE,
        build_dir,
        STUB,
        STUB / "transport",
        STUB / "screen",
        BEHAVIOR,
        BEHAVIOR / "session",
        BEHAVIOR / "screen",
        BEHAVIOR / "strategy",
        BEHAVIOR / "operate",
        BEHAVIOR / "flow",
        BEHAVIOR / "result",
        BEHAVIOR / "scene",
        RUNNER / "run",
        RUNNER / "screen",
        RUNNER / "gate",
        RUNNER / "record",
        RUNNER / "network",
    ] + [Path(p) for p in extra_includes]

    cmd = [
        "xcrun", "--sdk", "macosx", "clang",
        "-fobjc-arc",
        "-fmodules",
        f"-fmodules-cache-path={build_dir / 'modules'}",
        "-include", str(prefix),
        "-framework", "Foundation",
        "-framework", "CoreGraphics",
    ]
    for inc in include_dirs:
        cmd.extend(["-I", str(inc)])
    cmd.extend([str(s) for s in sources])
    cmd.extend([str(main_path), "-o", str(binary)])

    compiled = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
    if compiled.returncode != 0:
        raise AssertionError(f"clang compile failed for {name}:\n{compiled.stderr[-8000:]}")
    return binary


def _free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


# ---------------------------------------------------------------------------
# W1: Real Loopback TCP Stub -> Runner Watch/Reconnect -> ElementTree -> PerfSampler -> EventLog
# ---------------------------------------------------------------------------
W1_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGStubServer.h"
#import "PGStubClient.h"
#import "PGStubWatch.h"
#import "PGElementTree.h"
#import "PGTreeIntegrity.h"
#import "PGPerfSampler.h"
#import "PGEventLog.h"
#include <signal.h>
#include <unistd.h>

static void Assert(BOOL cond, NSString *name, NSMutableArray *failures) {
    if (!cond) {
        [failures addObject:name];
    }
}

#import "PGStepScreen.h"
#import "PGOverlayGate.h"
@implementation PGStepSnapshot @end
@implementation PGStepScreen @end
@implementation PGOverlayDecision @end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        if (argc < 2) {
            fprintf(stderr, "usage: w1 <log_dir>\n");
            return 2;
        }
        NSString *logDir = [NSString stringWithUTF8String:argv[1]];
        NSMutableArray<NSString *> *failures = [NSMutableArray array];

        __block NSInteger mode = 0; // 0=healthy, 1=empty_tree_alive, 2=offline_empty, 3=recovered_phase2
        __block NSInteger perfSeq = 0;

        PGStubServer *server = [[PGStubServer alloc] init];
        [server setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
            NSDictionary *req = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
            NSString *method = [req[@"method"] isKindOfClass:[NSString class]] ? req[@"method"] : @"";
            id reqID = req[@"id"] ?: @0;
            if (mode == 2) {
                reply(503, @{@"jsonrpc": @"2.0", @"id": reqID, @"error": @{@"code": @(-32000), @"message": @"temporarily down"}});
                return;
            }
            if ([method isEqualToString:@"kill_process"]) {
                reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"result": @{@"alive": @YES}});
                return;
            }
            if ([method isEqualToString:@"app_info"]) {
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": reqID,
                    @"result": @{
                        @"bundle_id": @"com.example.chain",
                        @"name": @"ChainApp",
                        @"version": @"2.0.0",
                        @"source_capabilities": @{
                            @"source": @"stub",
                            @"protocol_version": @2,
                            @"features": @[@"canonical_roles", @"swiftui_elements", @"keyboard_state", @"fps_metrics", @"app_state"],
                        },
                    },
                });
                return;
            }
            if ([method isEqualToString:@"app_state"]) {
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": reqID,
                    @"result": @{
                        @"bundle_id": @"com.example.chain",
                        @"top_controller": @"HomeViewController",
                        @"window_count": @1,
                        @"keyboard_visible": @NO,
                    },
                });
                return;
            }
            if ([method isEqualToString:@"app_perf"]) {
                perfSeq++;
                double fps = (perfSeq == 1) ? 58.2 : 32.0;
                NSInteger lowFrames = (perfSeq == 1) ? 2 : 7;
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": reqID,
                    @"result": @{
                        @"footprint_bytes": @(128ULL * 1024ULL * 1024ULL),
                        @"main_thread_ms": @(perfSeq == 1 ? 42 : 95),
                        @"memory_warnings": @0,
                        @"thermal_state": @"fair",
                        @"fps": @(fps),
                        @"low_fps_frames": @(lowFrames),
                    },
                });
                return;
            }
            if ([method isEqualToString:@"get_ui_tree"]) {
                if (mode == 1) {
                    reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"result": @[]});
                    return;
                }
                NSDictionary *tree = @{
                    @"elem_info": @{
                        @"role": @"Window",
                        @"type": @"Window",
                        @"raw_type": @"UIWindow",
                        @"rect": @{@"left": @0, @"top": @0, @"width": @390, @"height": @844},
                        @"visible": @YES,
                        @"interactive": @NO,
                        @"controller": @"HomeViewController",
                    },
                    @"keyboard_state": @{@"visible": @NO, @"top_y": @844, @"has_submit": @NO},
                    @"children": @[
                        @{
                            @"elem_info": @{
                                @"role": @"Button",
                                @"type": @"Button",
                                @"raw_type": @"UIButton",
                                @"identifier": @"home_explore_btn",
                                @"label": @"Explore Feed",
                                @"rect": @{@"left": @20, @"top": @200, @"width": @350, @"height": @52},
                                @"visible": @YES,
                                @"interactive": @YES,
                                @"clickable": @YES,
                            },
                            @"children": @[],
                        },
                        @{
                            @"elem_info": @{
                                @"role": @"TextField",
                                @"type": @"TextField",
                                @"raw_type": @"SwiftUI.AccessibilityNode",
                                @"identifier": @"search_input",
                                @"label": @"Search",
                                @"value": @"<redacted>",
                                @"rect": @{@"left": @20, @"top": @120, @"width": @350, @"height": @44},
                                @"visible": @YES,
                                @"interactive": @YES,
                                @"clickable": @YES,
                            },
                            @"children": @[],
                        },
                    ],
                };
                reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"result": @[tree]});
                return;
            }
            reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"error": @{@"code": @(-32601), @"message": @"method not found"}});
        }];

        NSError *startErr = nil;
        Assert([server startOnPort:0 error:&startErr], @"stub_server_start", failures);
        NSInteger port = (NSInteger)server.boundPort;
        Assert(port > 0, @"stub_server_bound_port", failures);

        PGStubClient *client = [[PGStubClient alloc] init];
        PGStubWatch *watch = [[PGStubWatch alloc] initWithClient:client port:port bundleID:@"com.example.chain"];
        watch.reconnectCooldownSeconds = 0.08;

        // 1. Launch probe over real loopback TCP
        Assert([watch probeAtLaunch], @"watch_probe_at_launch", failures);
        Assert(watch.alive, @"watch_alive_after_launch", failures);

        // 2. Fetch app_state + get_ui_tree over real TCP and parse into PGElementNode
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        __block NSDictionary *appState = nil;
        [client fetchAppStateOnPort:port completion:^(NSDictionary *state) {
            appState = state;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
        Assert([appState[@"top_controller"] isEqualToString:@"HomeViewController"], @"fetch_app_state_tcp", failures);

        __block NSArray *rawTree = nil;
        [client fetchTreeOnPort:port completion:^(NSArray *tree, NSError *error) {
            rawTree = tree;
            dispatch_semaphore_signal(sem);
        }];
        dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
        Assert(rawTree.count == 1, @"fetch_tree_tcp_count", failures);

        PGTreeIntegrity *integrity = nil;
        NSArray<PGElementNode *> *nodes = [PGElementNode nodesFromResult:rawTree integrity:&integrity];
        Assert(integrity == nil || integrity.isValid, @"tree_integrity_valid", failures);
        NSArray<PGElementNode *> *flat = [PGElementNode flattenedNodes:nodes];
        BOOL sawCanonicalButton = NO;
        BOOL sawSwiftUIField = NO;
        for (PGElementNode *n in flat) {
            if ([n.type isEqualToString:@"Button"] && [n.rawType isEqualToString:@"UIButton"] && [n.identifier isEqualToString:@"home_explore_btn"]) {
                sawCanonicalButton = YES;
            }
            if ([n.type isEqualToString:@"TextField"] && [n.rawType isEqualToString:@"SwiftUI.AccessibilityNode"] && [n.value isEqualToString:@"<redacted>"]) {
                sawSwiftUIField = YES;
            }
        }
        Assert(sawCanonicalButton, @"canonical_button_parsed", failures);
        Assert(sawSwiftUIField, @"swiftui_redacted_field_parsed", failures);
        Assert([watch noteTree:rawTree] == PGStubTreeKeep, @"watch_keep_healthy_tree", failures);

        // 3. Record stub screen observation + PerfSampler sample #1 over real TCP -> PGEventLog
        PGEventLog *eventLog = [[PGEventLog alloc] initWithDirectory:logDir];
        eventLog.activity = @"HomeViewController";
        [eventLog recordEventType:@"observation_source" fields:@{
            @"source": @"stub",
            @"source_diagnostics": @{
                @"requests": @10,
                @"target": @8,
                @"blocked": @1,
                @"truncated": @NO,
            },
        }];
        PGPerfSampler *sampler = [[PGPerfSampler alloc] initWithEnabled:YES client:client port:port log:eventLog];
        [sampler sampleWithStubAlive:watch.alive];

        // 4. Empty tree fault -> 1st retries while server responds, then 5th while down triggers PGStubTreeLost
        mode = 1;
        Assert([watch noteTree:@[]] == PGStubTreeRetry, @"watch_first_empty_retries", failures);
        Assert([watch noteTree:@[]] == PGStubTreeKeep, @"watch_second_empty_keep", failures);
        Assert([watch noteTree:@[]] == PGStubTreeKeep, @"watch_third_empty_keep", failures);
        Assert([watch noteTree:@[]] == PGStubTreeKeep, @"watch_fourth_empty_keep", failures);
        mode = 2; // probe fails now
        Assert([watch noteTree:@[]] == PGStubTreeLost, @"watch_fifth_empty_lost", failures);
        Assert(!watch.alive, @"watch_not_alive_after_lost", failures);
        [eventLog recordEventType:@"stub_watch" fields:@{@"event": @"tree_lost", @"reason": @"5_empty_trees"}];

        // 5. Server recovers -> immediate reconnect blocked by cooldown, succeeds after cooldown
        mode = 3;
        Assert(![watch attemptReconnectIfEligible], @"watch_reconnect_respects_cooldown", failures);
        usleep(120000);
        Assert([watch attemptReconnectIfEligible], @"watch_reconnect_after_cooldown", failures);
        Assert(watch.alive, @"watch_alive_after_reconnect", failures);
        [eventLog recordEventType:@"stub_watch" fields:@{@"event": @"reconnected"}];

        // 6. Post-restart warmup probe + PerfSampler sample #2 (after 1.05s interval)
        Assert([watch reprobeAfterRestart], @"watch_reprobe_after_restart", failures);
        [eventLog recordEventType:@"stub_watch" fields:@{@"event": @"reprobe_ok"}];
        usleep(1050000);
        [sampler sampleWithStubAlive:watch.alive];
        usleep(250000);

        NSMutableDictionary *endFields = [NSMutableDictionary dictionaryWithDictionary:[sampler fields]];
        endFields[@"stub_watch"] = [watch diagnostics];
        [eventLog recordEventType:@"task_end" fields:endFields];
        [eventLog finish];
        [server stop];

        NSDictionary *summary = @{
            @"passed": @(failures.count == 0),
            @"failures": failures,
            @"perf": [sampler fields],
            @"watch": [watch diagnostics],
            @"event_file": eventLog.filePath ?: @"",
        };
        NSData *out = [NSJSONSerialization dataWithJSONObject:summary options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        printf("\n");
        return failures.count == 0 ? 0 : 1;
    }
}
'''


# ---------------------------------------------------------------------------
# W2: PGCommandServer (real TCP) -> PGOperate -> PGCaseSchedule -> PGCommandPlayer -> PGActionSafety
# ---------------------------------------------------------------------------
W2_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGCommandServer.h"
#import "PGOperate.h"
#import "PGCaseSchedule.h"
#import "PGCommandPlayer.h"
#import "PGActionSafety.h"
#import "PGElementTree.h"
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

static void Assert(BOOL cond, NSString *name, NSMutableArray *failures) {
    if (!cond) [failures addObject:name];
}

static NSString *PostCommand(uint16_t port, NSData *body) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return @"";
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(port);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return @"";
    }
    NSString *hdr = [NSString stringWithFormat:@"POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n", (unsigned long)body.length];
    NSData *hdrData = [hdr dataUsingEncoding:NSUTF8StringEncoding];
    send(fd, hdrData.bytes, hdrData.length, 0);
    if (body.length > 0) send(fd, body.bytes, body.length, 0);
    NSMutableData *resp = [NSMutableData data];
    char buf[4096];
    ssize_t n = 0;
    while ((n = recv(fd, buf, sizeof(buf), 0)) > 0) {
        [resp appendBytes:buf length:(NSUInteger)n];
    }
    close(fd);
    return [[NSString alloc] initWithData:resp encoding:NSUTF8StringEncoding] ?: @"";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        uint16_t port = (uint16_t)(argc >= 2 ? atoi(argv[1]) : 0);
        NSMutableArray<NSString *> *failures = [NSMutableArray array];

        // 1. Invalid port bounds
        PGCommandServer *badZero = [[PGCommandServer alloc] initWithPort:0];
        PGCommandServer *badHigh = [[PGCommandServer alloc] initWithPort:70000];
        Assert(![badZero start], @"reject_port_0", failures);
        Assert(![badHigh start], @"reject_port_70000", failures);

        // 2. Real TCP server accept / reject / FIFO / queue limit
        PGCommandServer *server = [[PGCommandServer alloc] initWithPort:port];
        Assert([server start], @"command_server_start", failures);
        usleep(40000);

        NSString *badJson = PostCommand(port, [@"{not-json" dataUsingEncoding:NSUTF8StringEncoding]);
        Assert([badJson containsString:@"400"], @"reject_malformed_json", failures);

        NSMutableData *huge = [NSMutableData dataWithLength:70000];
        memset(huge.mutableBytes, 'A', huge.length);
        NSString *hugeResp = PostCommand(port, huge);
        Assert([hugeResp containsString:@"400"], @"reject_oversized_64kb", failures);

        NSString *r1 = PostCommand(port, [@"{\"act\":\"CLICK\",\"id\":\"feed_btn\"}" dataUsingEncoding:NSUTF8StringEncoding]);
        NSString *r2 = PostCommand(port, [@"{\"act\":\"SWIPE_UP\"}" dataUsingEncoding:NSUTF8StringEncoding]);
        NSString *r3 = PostCommand(port, [@"{\"act\":\"DRAG\",\"path\":[{\"x\":100,\"y\":300},{\"x\":260,\"y\":300}],\"waitTime\":500}" dataUsingEncoding:NSUTF8StringEncoding]);
        Assert([r1 containsString:@"200"] && [r2 containsString:@"200"] && [r3 containsString:@"200"], @"accept_valid_commands", failures);

        // Fill remaining 61 slots -> total 64, then 65th must get 400
        BOOL fillOk = YES;
        for (int i = 0; i < 61; i++) {
            NSString *payload = [NSString stringWithFormat:@"{\"act\":\"CLICK\",\"text\":\"Item %d\"}", i];
            NSString *resp = PostCommand(port, [payload dataUsingEncoding:NSUTF8StringEncoding]);
            if (![resp containsString:@"200"]) fillOk = NO;
        }
        Assert(fillOk, @"queue_accepts_up_to_64", failures);
        NSString *overflow = PostCommand(port, [@"{\"act\":\"HOME\"}" dataUsingEncoding:NSUTF8StringEncoding]);
        Assert([overflow containsString:@"400"], @"queue_rejects_65th", failures);

        NSDictionary *cmd1 = [server takeCommand];
        NSDictionary *cmd2 = [server takeCommand];
        NSDictionary *cmd3 = [server takeCommand];
        Assert([cmd1[@"act"] isEqualToString:@"CLICK"] && [cmd1[@"id"] isEqualToString:@"feed_btn"], @"fifo_cmd1", failures);
        Assert([cmd2[@"act"] isEqualToString:@"SWIPE_UP"], @"fifo_cmd2", failures);
        Assert([cmd3[@"act"] isEqualToString:@"DRAG"], @"fifo_cmd3", failures);
        [server stop];

        // 3. PGCaseSchedule: SCHEMA -> steps -> 3 failures skip -> timeout restart policy
        NSArray *cases = @[
            @{
                @"name": @"case_fail_skip",
                @"schema": @"myapp://tab/a",
                @"timeout": @10,
                @"restart": @YES,
                @"steps": @[cmd1, cmd2, cmd3, @{@"act": @"HOME"}],
            },
            @{
                @"name": @"case_timeout",
                @"timeout": @5,
                @"restart": @YES,
                @"steps": @[],
            },
        ];
        PGCaseSchedule *schedule = [[PGCaseSchedule alloc] initWithCases:cases];
        NSDate *t0 = [NSDate date];
        PGOperate *op0 = [schedule dueOperateAt:t0 allowsRestart:YES];
        Assert([op0.act isEqualToString:@"SCHEMA"] && [op0.name isEqualToString:@"myapp://tab/a"], @"schedule_emits_schema_first", failures);
        PGOperate *op1 = [schedule dueOperateAt:t0 allowsRestart:YES];
        Assert([op1.act isEqualToString:@"CLICK"] && [op1.queryIdentifier isEqualToString:@"feed_btn"], @"schedule_emits_step1", failures);
        [schedule noteStepFailed];
        [schedule noteStepFailed];
        [schedule noteStepFailed];
        // After 3 failures, case_fail_skip advances to case_timeout
        NSDate *tLate = [t0 dateByAddingTimeInterval:12];
        PGOperate *noRestart = [schedule dueOperateAt:tLate allowsRestart:NO];
        Assert(noRestart == nil, @"schedule_timeout_respects_allowsRestart_NO", failures);

        PGCaseSchedule *schedule2 = [[PGCaseSchedule alloc] initWithCases:@[@{@"name": @"t", @"timeout": @2, @"restart": @YES, @"steps": @[]}]];
        PGOperate *doRestart = [schedule2 dueOperateAt:[[NSDate date] dateByAddingTimeInterval:10] allowsRestart:YES];
        Assert([doRestart.act isEqualToString:@"RESTART"], @"schedule_timeout_emits_RESTART", failures);

        // 4. PGCommandPlayer + PGActionSafety
        PGElementNode *safeBtn = [PGElementNode new];
        safeBtn.type = @"Button"; safeBtn.identifier = @"feed_btn"; safeBtn.label = @"Open Feed";
        safeBtn.rect = (PGElementRect){20, 200, 350, 50}; safeBtn.visible = YES; safeBtn.clickable = YES;

        PGElementNode *deleteBtn = [PGElementNode new];
        deleteBtn.type = @"Button"; deleteBtn.identifier = @"del_btn"; deleteBtn.label = @"Delete Account";
        deleteBtn.rect = (PGElementRect){20, 320, 350, 50}; deleteBtn.visible = YES; deleteBtn.clickable = YES;

        PGElementNode *statusBtn = [PGElementNode new];
        statusBtn.type = @"Button"; statusBtn.identifier = @"status_btn"; statusBtn.label = @"Battery";
        statusBtn.rect = (PGElementRect){160, 4, 80, 18}; statusBtn.visible = YES; statusBtn.clickable = YES;

        PGElementNode *topLeftBtn = [PGElementNode new];
        topLeftBtn.type = @"Button"; topLeftBtn.identifier = @"back_btn"; topLeftBtn.label = @"Back";
        topLeftBtn.rect = (PGElementRect){12, 8, 36, 18}; topLeftBtn.visible = YES; topLeftBtn.clickable = YES;

        NSArray *nodes = @[safeBtn, deleteBtn, statusBtn, topLeftBtn];
        CGSize screen = CGSizeMake(390, 844);

        PGGesture *gClick = [PGCommandPlayer gestureForOperate:op1 inNodes:nodes screen:screen];
        Assert(gClick.kind == PGGestureKindTap && gClick.start.top >= 200 && gClick.start.top <= 250, @"player_resolves_click_by_id", failures);

        PGOperate *statusOp = [PGOperate clickOnNode:statusBtn];
        NSInteger droppedCount = 0;
        for (int i = 0; i < 40; i++) {
            PGGesture *gStatus = [PGCommandPlayer gestureForOperate:statusOp inNodes:nodes screen:screen];
            if (gStatus.kind == PGGestureKindNone) droppedCount++;
        }
        Assert(droppedCount > 0, @"player_drops_status_bar_tap", failures);
        PGGesture *gTopLeft = [PGCommandPlayer gestureForOperate:[PGOperate clickOnNode:topLeftBtn] inNodes:nodes screen:screen];
        Assert(gTopLeft.kind == PGGestureKindTap, @"player_preserves_top_left_tap", failures);

        PGOperate *swipeOp = [PGOperate operateFromDictionary:cmd2];
        PGGesture *gSwipe = [PGCommandPlayer gestureForOperate:swipeOp inNodes:nodes screen:screen];
        Assert(gSwipe.kind == PGGestureKindSwipe && gSwipe.end.top < gSwipe.start.top, @"player_synthesizes_swipe_up", failures);

        PGOperate *dragOp = [PGOperate operateFromDictionary:cmd3];
        PGGesture *gDrag = [PGCommandPlayer gestureForOperate:dragOp inNodes:nodes screen:screen];
        Assert(gDrag.kind == PGGestureKindDrag, @"player_synthesizes_drag", failures);

        PGOperate *fbOp = [PGOperate operateFromCommand:@"FORCE_BACK"];
        PGGesture *gFB = [PGCommandPlayer gestureForOperate:fbOp inNodes:nodes screen:screen];
        Assert(gFB.kind == PGGestureKindForceBack, @"player_synthesizes_force_back", failures);

        // Safety checks
        Assert([PGActionSafety denialForOperate:[PGOperate clickOnNode:safeBtn] nodes:nodes foreground:YES] == nil, @"safety_allows_safe_foreground", failures);
        Assert([PGActionSafety denialForOperate:[PGOperate clickOnNode:safeBtn] nodes:nodes foreground:NO] != nil, @"safety_blocks_background", failures);
        Assert([PGActionSafety denialForOperate:[PGOperate clickOnNode:deleteBtn] nodes:nodes foreground:YES] != nil, @"safety_blocks_destructive_node", failures);
        Assert([PGActionSafety denialForInjectionPoint:CGPointMake(100, 340) nodes:nodes] != nil, @"safety_blocks_destructive_point", failures);

        NSDictionary *summary = @{@"passed": @(failures.count == 0), @"failures": failures};
        NSData *out = [NSJSONSerialization dataWithJSONObject:summary options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        printf("\n");
        return failures.count == 0 ? 0 : 1;
    }
}
'''


# ---------------------------------------------------------------------------
# W3: PGEntryWallRules + PGOverlayRules arbitration + PGKeyboardEscape + PGActionSafety
# ---------------------------------------------------------------------------
W3_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGElementTree.h"
#import "PGOverlayRules.h"
#import "PGEntryWallRules.h"
#import "PGKeyboardEscape.h"
#import "PGActionSafety.h"
#import "PGActionFilter.h"
#import "PGPaywallExit.h"

static PGElementNode *MakeNode(NSString *type, NSString *label, NSInteger l, NSInteger t, NSInteger w, NSInteger h, BOOL clickable) {
    PGElementNode *n = [PGElementNode new];
    n.type = type; n.label = label; n.identifier = label;
    n.rect = (PGElementRect){l, t, w, h};
    n.visible = YES; n.interactive = clickable; n.clickable = clickable;
    return n;
}

static void Assert(BOOL cond, NSString *name, NSMutableArray *failures) {
    if (!cond) [failures addObject:name];
}

int main(void) {
    @autoreleasepool {
        NSMutableArray<NSString *> *failures = [NSMutableArray array];
        CGSize screen = CGSizeMake(390, 844);

        // 1. Consent wall -> agrees
        NSArray *consentNodes = @[
            MakeNode(@"StaticText", @"Privacy Policy & Terms of Service", 20, 180, 350, 60, NO),
            MakeNode(@"StaticText", @"Please read and agree to our privacy policy before continuing.", 20, 260, 350, 80, NO),
            MakeNode(@"Button", @"Agree and Continue", 40, 420, 310, 50, YES),
            MakeNode(@"Button", @"Disagree", 40, 490, 310, 44, YES),
        ];
        PGEntryWallDecision *dConsent = [PGEntryWallRules decisionForNodes:consentNodes screenSize:screen];
        Assert(dConsent.kind == PGEntryWallKindConsent && dConsent.action == PGEntryWallActionClickNode && [dConsent.targetNode.label isEqualToString:@"Agree and Continue"], @"entry_wall_consent", failures);

        // 2. Update prompt -> dismisses later
        NSArray *updateNodes = @[
            MakeNode(@"StaticText", @"New Version Available", 20, 220, 350, 40, NO),
            MakeNode(@"StaticText", @"Update to version 3.2 for bug fixes.", 20, 270, 350, 40, NO),
            MakeNode(@"Button", @"Update Now", 40, 360, 310, 48, YES),
            MakeNode(@"Button", @"Not Now", 40, 420, 310, 44, YES),
        ];
        PGEntryWallDecision *dUpdate = [PGEntryWallRules decisionForNodes:updateNodes screenSize:screen];
        Assert(dUpdate.kind == PGEntryWallKindUpdatePrompt && [dUpdate.targetNode.label isEqualToString:@"Not Now"], @"entry_wall_update_prompt", failures);

        // 3. Load retry -> clicks retry
        NSArray *retryNodes = @[
            MakeNode(@"StaticText", @"Network error, failed to load", 20, 280, 350, 40, NO),
            MakeNode(@"Button", @"Retry", 110, 360, 170, 48, YES),
        ];
        PGEntryWallDecision *dRetry = [PGEntryWallRules decisionForNodes:retryNodes screenSize:screen];
        Assert(dRetry.kind == PGEntryWallKindLoadRetry && [dRetry.targetNode.label isEqualToString:@"Retry"], @"entry_wall_load_retry", failures);

        // 4. Paywall arbitration: PGOverlayRules classifies Paywall AND PGEntryWallRules strictly yields!
        NSArray *paywallNodes = @[
            MakeNode(@"Other", @"Upgrade to Premium", 0, 0, 390, 844, NO),
            MakeNode(@"StaticText", @"Unlock Unlimited VIP Access", 20, 140, 350, 40, NO),
            MakeNode(@"StaticText", @"$9.99/month after 7-day free trial", 20, 200, 350, 40, NO),
            MakeNode(@"Button", @"Start Free Trial", 40, 620, 310, 52, YES),
            MakeNode(@"Button", @"Restore Purchases", 90, 690, 210, 36, YES),
            MakeNode(@"Button", @"Continue", 40, 740, 310, 44, YES),
        ];
        PGOverlayKind ovPaywall = [PGOverlayRules kindForTexts:@[@"Upgrade to Premium", @"Unlock Unlimited VIP Access", @"$9.99/month after 7-day free trial", @"Start Free Trial", @"Restore Purchases"]
                                                   actionTexts:@[@"Start Free Trial", @"Restore Purchases", @"Continue"]
                                                     clickable:3
                                                   largestArea:1.0];
        PGEntryWallDecision *dPaywall = [PGEntryWallRules decisionForNodes:paywallNodes screenSize:screen];
        Assert(ovPaywall == PGOverlayKindPaywall, @"overlay_detects_paywall", failures);
        Assert(dPaywall.kind == PGEntryWallKindNone, @"entry_wall_yields_to_paywall", failures);

        // 5. Ad arbitration: PGOverlayRules classifies Ad AND PGEntryWallRules strictly yields!
        NSArray *adNodes = @[
            MakeNode(@"StaticText", @"Sponsored Ad", 20, 40, 120, 24, NO),
            MakeNode(@"StaticText", @"5s", 300, 40, 30, 24, NO),
            MakeNode(@"Button", @"Skip Ad", 310, 40, 70, 32, YES),
            MakeNode(@"Button", @"Install Now", 40, 720, 310, 50, YES),
        ];
        PGOverlayKind ovAd = [PGOverlayRules kindForTexts:@[@"Sponsored Ad", @"5s", @"Skip Ad", @"Install Now"] clickable:2 largestArea:0.5];
        PGEntryWallDecision *dAd = [PGEntryWallRules decisionForNodes:adNodes screenSize:screen];
        Assert(ovAd == PGOverlayKindAd, @"overlay_detects_ad", failures);
        Assert(dAd.kind == PGEntryWallKindNone, @"entry_wall_yields_to_ad", failures);

        // 6. Soft keyboard escape (Stub keyboard_state forwarding)
        PGKeyboardEscape *kb = [[PGKeyboardEscape alloc] init];
        NSArray *kbWithToolbar = @[
            MakeNode(@"TextField", @"Email", 20, 200, 350, 44, YES),
            MakeNode(@"Button", @"Done", 310, 495, 70, 36, YES),
        ];
        uint64_t fp1 = [PGElementNode fingerprintOfNodes:kbWithToolbar];
        PGOperate *step1 = [kb operateForNodes:kbWithToolbar fingerprint:fp1 keyboardVisible:YES keyboardTopY:540 keyboardHasSubmit:NO screenSize:screen];
        Assert(step1 == nil && kb.consecutiveKeyboardSteps == 1, @"kb_step1_defers_for_input", failures);
        PGOperate *step2 = [kb operateForNodes:kbWithToolbar fingerprint:fp1 keyboardVisible:YES keyboardTopY:540 keyboardHasSubmit:NO screenSize:screen];
        Assert(step2 != nil && [step2.act isEqualToString:@"CLICK"] && step2.rect.top == 495, @"kb_step2_clicks_toolbar_done", failures);

        // Without toolbar button -> blank safe area above keyboardTopY, never hitting destructive button
        [kb reset];
        NSArray *kbNoToolbar = @[
            MakeNode(@"TextField", @"Bio", 20, 260, 350, 44, YES),
            MakeNode(@"Button", @"Delete Account", 20, 360, 350, 50, YES),
        ];
        uint64_t fp2 = [PGElementNode fingerprintOfNodes:kbNoToolbar];
        (void)[kb operateForNodes:kbNoToolbar fingerprint:fp2 keyboardVisible:YES keyboardTopY:540 keyboardHasSubmit:NO screenSize:screen];
        PGOperate *blankTap = [kb operateForNodes:kbNoToolbar fingerprint:fp2 keyboardVisible:YES keyboardTopY:540 keyboardHasSubmit:NO screenSize:screen];
        Assert(blankTap != nil && [blankTap.act isEqualToString:@"CLICK"], @"kb_step2_blank_tap_produced", failures);
        CGPoint tapPt = CGPointMake(blankTap.rect.left + blankTap.rect.width / 2.0, blankTap.rect.top + blankTap.rect.height / 2.0);
        Assert(tapPt.y < 540.0, @"kb_blank_tap_above_keyboard", failures);
        Assert([PGActionSafety denialForInjectionPoint:tapPt nodes:kbNoToolbar] == nil, @"kb_blank_tap_safe_from_destructive", failures);

        // Page change resets consecutive count
        (void)[kb operateForNodes:kbWithToolbar fingerprint:fp1 keyboardVisible:NO keyboardTopY:844 keyboardHasSubmit:NO screenSize:screen];
        Assert(kb.consecutiveKeyboardSteps == 0, @"kb_resets_when_hidden", failures);

        // Membership controls stay out of ordinary exploration. Value text does not.
        PGElementNode *vipImage = MakeNode(@"Image", @"", 18, 121, 393, 103, YES);
        vipImage.identifier = @"settings_vip_bg";
        Assert(![PGActionFilter includeNode:vipImage kind:PGActionFilterEnabled visits:0], @"membership_identifier_excluded", failures);
        PGElementNode *vipLabel = MakeNode(@"Button", @"VIP", 20, 200, 120, 44, YES);
        Assert(![PGActionFilter includeNode:vipLabel kind:PGActionFilterEnabled visits:0], @"membership_label_excluded", failures);
        PGElementNode *premium = MakeNode(@"Button", @"Premium", 20, 260, 120, 44, YES);
        Assert(![PGActionFilter includeNode:premium kind:PGActionFilterEnabled visits:0], @"premium_label_excluded", failures);
        PGElementNode *price = MakeNode(@"Button", @"$9.99", 20, 320, 120, 44, YES);
        Assert(![PGActionFilter includeNode:price kind:PGActionFilterEnabled visits:0], @"price_label_excluded", failures);
        PGElementNode *subscribe = MakeNode(@"Button", @"Subscribe", 20, 380, 160, 44, YES);
        Assert(![PGActionFilter includeNode:subscribe kind:PGActionFilterEnabled visits:0], @"purchase_label_excluded", failures);
        PGElementNode *continueButton = MakeNode(@"Button", @"Continue", 40, 740, 310, 44, YES);
        continueButton.value = @"A story about a vip guest";
        Assert([PGActionFilter includeNode:continueButton kind:PGActionFilterEnabled visits:0], @"ordinary_continue_included", failures);

        // Content skip links are document jumps, not ad closes. A bare Skip still is.
        Assert(![PGOverlayRules textIsShortClose:@"Skip to main content"], @"content_skip_is_not_short_close", failures);
        Assert([PGOverlayRules textIsContentSkipLink:@"Skip to main content"], @"content_skip_phrase", failures);
        Assert([PGOverlayRules textIsShortClose:@"Skip"], @"bare_skip_is_short_close", failures);
        Assert([PGOverlayRules textIsShortClose:@"Skip Ad"], @"skip_ad_is_short_close", failures);
        PGOverlayKind skipDocument = [PGOverlayRules kindForTexts:@[@"Skip to main content"] clickable:2 largestArea:0.5];
        Assert(skipDocument == PGOverlayKindNone, @"content_skip_page_is_not_ad", failures);
        PGOverlayKind skipAd = [PGOverlayRules kindForTexts:@[@"Sponsored Ad", @"5s", @"Skip Ad", @"Install Now"] clickable:2 largestArea:0.5];
        Assert(skipAd == PGOverlayKindAd, @"skip_ad_page_remains_ad", failures);

        // Slide chrome is not a form exit. Real back labels still are.
        Assert([PGOverlayRules textIsSlideChrome:@"Previous Slide"], @"previous_slide_is_chrome", failures);
        Assert([PGOverlayRules textBlocksExitSelection:@"Previous Slide"], @"previous_slide_blocks_exit", failures);
        Assert(![PGOverlayRules textBlocksExitSelection:@"Back"], @"back_remains_exit", failures);
        Assert([PGOverlayRules textIsBack:@"Back"], @"back_label", failures);
        Assert([PGOverlayRules textIsBack:@"返回"], @"back_label_zh", failures);
        PGElementNode *skipLink = MakeNode(@"Link", @"Skip to main content", 0, 105, 149, 20, YES);
        Assert([PGOverlayRules nodesDescribeContentDocument:@[skipLink]], @"skip_link_is_content_document", failures);
        PGElementNode *webView = MakeNode(@"WebView", @"", 0, 0, 390, 844, NO);
        Assert([PGOverlayRules nodesDescribeContentDocument:@[webView]], @"webview_is_content_document", failures);
        NSArray *entryForm = @[
            MakeNode(@"TextField", @"", 20, 200, 350, 44, YES),
            MakeNode(@"Button", @"Submit", 40, 280, 310, 44, YES),
        ];
        Assert(![PGOverlayRules nodesDescribeContentDocument:entryForm], @"entry_submit_is_not_content_document", failures);

        // A no-exit paywall restart survives the absence reset. Only an issued
        // ordinary action, or a real close, clears it. Another absence reset does not.
        PGPaywallExit *returned = [PGPaywallExit new];
        [returned noteRestartIssuedWithoutExit];
        [returned reset];
        [returned reset];
        Assert([returned returnedWithoutExitAfterRestart], @"restart_without_exit_survives_reset", failures);
        [returned exhaustReturnedVisit];
        Assert([returned.endReason isEqualToString:@"paywall_exit_exhausted"], @"returned_paywall_exhausts", failures);
        Assert(![returned returnedWithoutExitAfterRestart], @"exhaust_clears_return_memory", failures);
        PGPaywallExit *explored = [PGPaywallExit new];
        [explored noteRestartIssuedWithoutExit];
        [explored clearReturnedWithoutExit];
        [explored reset];
        Assert(![explored returnedWithoutExitAfterRestart], @"ordinary_exploration_clears_return_memory", failures);

        NSDictionary *summary = @{@"passed": @(failures.count == 0), @"failures": failures};
        NSData *out = [NSJSONSerialization dataWithJSONObject:summary options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        printf("\n");
        return failures.count == 0 ? 0 : 1;
    }
}
'''


# ---------------------------------------------------------------------------
# W4: PGModel + PGGraph + PGNavigationCycleGuard + PGReuseModel + PGExploreScore + PGAnomalyTrail
# ---------------------------------------------------------------------------
W4_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGModel.h"
#import "PGNavigationCycleGuard.h"
#import "PGReuseModel.h"
#import "PGExploreScore.h"
#import "PGAnomalyTrail.h"
#import "PGEventLog.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"

@implementation PGStepSnapshot @end
@implementation PGStepScreen @end
@implementation PGOverlayDecision @end

static PGElementNode *MakeNode(NSString *type, NSString *ident, NSString *label, NSInteger l, NSInteger t, NSInteger w, NSInteger h, BOOL clickable) {
    PGElementNode *n = [PGElementNode new];
    n.type = type; n.identifier = ident; n.label = label;
    n.rect = (PGElementRect){l, t, w, h};
    n.visible = YES; n.interactive = clickable; n.clickable = clickable;
    return n;
}

static void Assert(BOOL cond, NSString *name, NSMutableArray *failures) {
    if (!cond) [failures addObject:name];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) return 2;
        NSString *workDir = [NSString stringWithUTF8String:argv[1]];
        NSMutableArray<NSString *> *failures = [NSMutableArray array];

        NSArray *homeNodes = @[
            MakeNode(@"StaticText", @"home_title", @"Home", 20, 60, 200, 32, NO),
            MakeNode(@"Button", @"btn_feed", @"Open Feed", 20, 160, 350, 50, YES),
            MakeNode(@"Button", @"btn_profile", @"Open Profile", 20, 240, 350, 50, YES),
        ];
        NSArray *feedNodes = @[
            MakeNode(@"StaticText", @"feed_title", @"Feed", 20, 60, 200, 32, NO),
            MakeNode(@"Button", @"btn_detail", @"Read Article", 20, 160, 350, 50, YES),
        ];
        [PGElementNode assignPaths:homeNodes parentPath:nil];
        [PGElementNode assignPaths:feedNodes parentPath:nil];

        // 1. Real PGModel planning + stable-destination confirmation + execution receipt + graph + PGReuseModel save/reload
        PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
        __block NSTimeInterval clockNow = 100.0;
        model.planningClock = ^NSTimeInterval{ return clockNow; };
        [model loadReuseFromDirectory:workDir bundleID:@"com.example.e2e"];

        [model observePlanningNodes:homeNodes activity:@"HomeVC"];
        NSString *homePageKey = model.planningState.pageKey ?: @"HomeVC";
        PGOperate *op1 = [model operateForNodes:homeNodes activity:@"HomeVC"];
        Assert(op1 != nil && [op1.act isEqualToString:@"CLICK"], @"model_chooses_home_action", failures);
        NSString *exec1 = model.pendingPlanningExecutionID ?: @"exec-1";
        [model notePlanningExecution:op1 succeeded:YES attempted:YES executionID:exec1];

        // Stable destination confirmation: 2 observations of FeedVC confirm arrival and record PGReuseModel transition
        clockNow += 0.5;
        [model observePlanningNodes:feedNodes activity:@"FeedVC"];
        clockNow += 0.5;
        [model observePlanningNodes:feedNodes activity:@"FeedVC"];
        NSString *feedPageKey = model.planningState.pageKey ?: @"FeedVC";
        PGOperate *op2 = [model operateForNodes:feedNodes activity:@"FeedVC"];
        Assert(op2 != nil && [op2.act isEqualToString:@"CLICK"], @"model_chooses_feed_action", failures);
        [model notePlanningExecution:op2 succeeded:YES attempted:YES executionID:(model.pendingPlanningExecutionID ?: @"exec-2")];
        clockNow += 0.5;
        [model observePlanningNodes:homeNodes activity:@"HomeVC"];
        clockNow += 0.5;
        [model observePlanningNodes:homeNodes activity:@"HomeVC"];

        Assert(model.graph.states.count >= 2, @"graph_tracks_multiple_screens", failures);
        [model saveReuse];

        // Reload PGReuseModel from disk and verify persisted transition knowledge
        PGReuseModel *reloaded = [[PGReuseModel alloc] init];
        [reloaded loadFromDirectory:workDir bundleID:@"com.example.e2e"];
        Assert(reloaded.filePath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:reloaded.filePath], @"reuse_file_persisted", failures);
        Assert([reloaded containsAction:op1.actionID], @"reuse_contains_action_after_reload", failures);
        double unseenBefore = [reloaded fractionOfUnseenActivitiesForAction:op1.actionID seen:[NSSet setWithObject:homePageKey]];
        double unseenAfter = [reloaded fractionOfUnseenActivitiesForAction:op1.actionID seen:[NSSet setWithObjects:homePageKey, feedPageKey, nil]];
        Assert(unseenBefore > 0.0 && unseenAfter == 0.0, @"reuse_unseen_fraction_guides_novelty", failures);

        // 2. PGNavigationCycleGuard detects period-2 A<->B loop on 3rd repetition
        PGNavigationCycleGuard *guard = [[PGNavigationCycleGuard alloc] init];
        NSString *loopA = [PGNavigationCycleGuard navigationLoopKeyForNodes:homeNodes activity:@"HomeVC"];
        NSString *loopB = [PGNavigationCycleGuard navigationLoopKeyForNodes:feedNodes activity:@"FeedVC"];
        NSString *semAB = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:loopA toLoop:loopB actionTag:@"Open Feed"];
        NSString *semBA = [PGNavigationCycleGuard semanticEdgeKeyFromLoop:loopB toLoop:loopA actionTag:@"Back"];
        PGNavigationCycleVerdict *lastVerdict = nil;
        for (int i = 0; i < 4; i++) {
            lastVerdict = [guard recordTransitionFromLoop:loopA toLoop:loopB physicalEdge:@"A->B" semanticEdge:semAB];
            if (lastVerdict.detected) break;
            lastVerdict = [guard recordTransitionFromLoop:loopB toLoop:loopA physicalEdge:@"B->A" semanticEdge:semBA];
            if (lastVerdict.detected) break;
        }
        Assert(lastVerdict.detected && lastVerdict.period == 2, @"cycle_guard_detects_period2_loop", failures);
        Assert([guard isPhysicalEdgeBlocked:@"A->B" semanticEdge:semAB], @"cycle_guard_blocks_loop_edge", failures);

        // 3. PGExploreScore + PGAnomalyTrail + PGEventLog
        PGExploreScore *score = [[PGExploreScore alloc] init];
        [score noteSource:@"stub" activity:@"HomeVC" fingerprint:[PGElementNode fingerprintOfNodes:homeNodes] operate:op1 bundleID:@"com.example.e2e"];
        [score noteSource:@"stub" activity:@"FeedVC" fingerprint:[PGElementNode fingerprintOfNodes:feedNodes] operate:op2 bundleID:@"com.example.e2e"];
        NSDictionary *scoreFields = [score fields];
        Assert([scoreFields[@"distinct_screens"] integerValue] >= 2 && [scoreFields[@"clicks"] integerValue] >= 2, @"score_counts_screens_and_clicks", failures);

        PGEventLog *eventLog = [[PGEventLog alloc] initWithDirectory:workDir];
        eventLog.activity = @"FeedVC";
        [eventLog recordEventType:@"action_end" fields:@{@"action": @"CLICK", @"action_id": op2.actionID ?: @"a2"}];
        [eventLog recordEventType:@"app_state_changed" fields:@{@"bundle_id": @"com.example.e2e", @"result": @"suspected_crash"}];
        [eventLog recordEventType:@"action_timeout" fields:@{@"action": @"CLICK", @"timeout_ms": @9000}];
        [eventLog finish];

        NSDictionary *anom = eventLog.anomalies.fields[@"anomalies"];
        Assert([anom[@"suspected_crash"] integerValue] == 1 && [anom[@"action_timeout"] integerValue] == 1, @"anomaly_trail_counts_crash_and_timeout", failures);

        NSDictionary *summary = @{
            @"passed": @(failures.count == 0),
            @"failures": failures,
            @"score": scoreFields,
            @"anomalies": anom ?: @{},
            @"reuse_path": reloaded.filePath ?: @"",
        };
        NSData *out = [NSJSONSerialization dataWithJSONObject:summary options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        printf("\n");
        return failures.count == 0 ? 0 : 1;
    }
}
'''


# ---------------------------------------------------------------------------
# W5: Heterogeneous Canvas (Stub WKWebView/MTKView) -> PGBlindGridFallback -> Dead-Zone Convergence
# ---------------------------------------------------------------------------
W5_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGBlindGridFallback.h"
#import "PGElementTree.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"

@implementation PGStepSnapshot @end
@implementation PGStepScreen @end
@implementation PGOverlayDecision @end

static NSData *UniformGray(uint8_t value, NSInteger w, NSInteger h) {
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)(w * h)];
    memset(d.mutableBytes, value, d.length);
    return d;
}

static void Assert(BOOL cond, NSString *name, NSMutableArray *failures) {
    if (!cond) [failures addObject:name];
}

int main(void) {
    @autoreleasepool {
        NSMutableArray<NSString *> *failures = [NSMutableArray array];
        CGSize screen = CGSizeMake(390, 844);
        CGSize px = CGSizeMake(64, 128);

        // 1. Native multi-control Stub screen -> zero-screenshot fast path (no heterogeneous canvas)
        PGElementNode *btn1 = [PGElementNode new];
        btn1.type = @"Button"; btn1.rawType = @"UIButton"; btn1.label = @"Home";
        btn1.rect = (PGElementRect){20, 120, 150, 48}; btn1.visible = YES; btn1.clickable = YES;
        PGElementNode *btn2 = [PGElementNode new];
        btn2.type = @"Button"; btn2.rawType = @"UIButton"; btn2.label = @"Settings";
        btn2.rect = (PGElementRect){200, 120, 150, 48}; btn2.visible = YES; btn2.clickable = YES;

        CGRect nativeRect = [PGBlindGridFallback stubHeterogeneousContentRectInNodes:@[btn1, btn2] screenSize:screen];
        Assert(CGRectIsEmpty(nativeRect), @"native_stub_skips_heterogeneous_fallback", failures);

        // 2. Stub screen with native navbar + large WKWebView (>=45% area, <=1 semantic child)
        PGElementNode *navTitle = [PGElementNode new];
        navTitle.type = @"StaticText"; navTitle.rawType = @"UILabel"; navTitle.label = @"Web Game";
        navTitle.rect = (PGElementRect){120, 50, 150, 30}; navTitle.visible = YES;

        PGElementNode *webView = [PGElementNode new];
        webView.type = @"WebView"; webView.rawType = @"WKWebView";
        webView.rect = (PGElementRect){0, 100, 390, 660}; webView.visible = YES; webView.interactive = YES;

        NSArray *hybridNodes = @[navTitle, webView];
        CGRect canvasRect = [PGBlindGridFallback stubHeterogeneousContentRectInNodes:hybridNodes screenSize:screen];
        Assert(!CGRectIsEmpty(canvasRect) && canvasRect.origin.y >= 100, @"stub_wkwebview_detected_as_heterogeneous", failures);

        // 3. BlindGrid proposes tap inside canvasRect, blocks dead zone on identical frame, switches to new zone, recovers on visual delta
        PGBlindGridFallback *grid = [[PGBlindGridFallback alloc] init];
        grid.enabled = YES;
        NSData *frameA = UniformGray(40, 64, 128);
        NSData *frameB = UniformGray(210, 64, 128);

        PGOperate *tap1 = [grid proposeOperateForSceneKey:@"web_scene" nodes:hybridNodes ocrAddedNodes:0 source:@"stub" screenSize:screen gray:frameA pixelSize:px];
        Assert(tap1 != nil && [tap1.act isEqualToString:@"CLICK"], @"grid_proposes_first_canvas_tap", failures);
        Assert(tap1.rect.top >= 100 && tap1.rect.top + tap1.rect.height <= 760, @"grid_tap_confined_to_canvas", failures);

        // Unchanged visual outcome -> blocks that zone
        [grid verifyOutcomeForeground:YES outside:NO specialScene:NO afterGray:frameA pixelSize:px];
        NSInteger strikesAfterStatic = grid.staticSceneStrikes;
        Assert(strikesAfterStatic >= 1, @"static_frame_increments_strikes", failures);

        PGOperate *tap2 = [grid proposeOperateForSceneKey:@"web_scene" nodes:hybridNodes ocrAddedNodes:0 source:@"stub" screenSize:screen gray:frameA pixelSize:px];
        Assert(tap2 != nil && (tap2.rect.left != tap1.rect.left || tap2.rect.top != tap1.rect.top), @"grid_moves_to_new_zone_after_dead_zone", failures);

        // Significant visual delta -> resets static strikes
        [grid verifyOutcomeForeground:YES outside:NO specialScene:NO afterGray:frameB pixelSize:px];
        Assert(grid.staticSceneStrikes == 0, @"visual_delta_resets_static_strikes", failures);

        NSDictionary *summary = @{@"passed": @(failures.count == 0), @"failures": failures};
        NSData *out = [NSJSONSerialization dataWithJSONObject:summary options:0 error:nil];
        fwrite(out.bytes, 1, out.length, stdout);
        printf("\n");
        return failures.count == 0 ? 0 : 1;
    }
}
'''


# ---------------------------------------------------------------------------
# W6 helper: Live PGStubServer process speaking real JSON-RPC 2.0 on 127.0.0.1
# ---------------------------------------------------------------------------
W6_SERVER_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGStubServer.h"
#include <signal.h>

static volatile sig_atomic_t gStop = 0;
static void HandleSig(int sig) { (void)sig; gStop = 1; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        signal(SIGINT, HandleSig);
        signal(SIGTERM, HandleSig);
        signal(SIGPIPE, SIG_IGN);
        NSString *bundleFile = argc >= 2 ? [NSString stringWithUTF8String:argv[1]] : @"";
        PGStubServer *server = [[PGStubServer alloc] init];
        [server setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
            NSDictionary *req = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
            NSString *method = [req[@"method"] isKindOfClass:[NSString class]] ? req[@"method"] : @"";
            id reqID = req[@"id"] ?: @0;
            NSString *bundle = [[NSString stringWithContentsOfFile:bundleFile encoding:NSUTF8StringEncoding error:nil]
                                stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if ([bundle isEqualToString:@"STOPPED"]) {
                reply(503, @{@"jsonrpc": @"2.0", @"id": reqID, @"error": @{@"code": @(-32000), @"message": @"terminated"}});
                return;
            }
            if (bundle.length == 0) bundle = @"com.example.target";
            if ([method isEqualToString:@"kill_process"]) {
                reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"result": @{@"alive": @YES}});
                return;
            }
            if ([method isEqualToString:@"app_info"]) {
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": reqID,
                    @"result": @{
                        @"bundle_id": bundle,
                        @"name": @"LiveStubApp",
                        @"version": @"2.1.0",
                        @"protocol_version": @2,
                        @"source_capabilities": @{
                            @"hit_test_version": @1,
                            @"diagnostics_version": @1,
                        },
                        @"features": @{
                            @"zero_dependency_http": @YES,
                            @"canonical_roles": @YES,
                            @"native_values": @YES,
                            @"swiftui_elements": @YES,
                            @"keyboard_state": @YES,
                            @"app_state": @YES,
                            @"fps_perf": @YES,
                        },
                    },
                });
                return;
            }
            reply(200, @{@"jsonrpc": @"2.0", @"id": reqID, @"result": @[]});
        }];
        NSError *err = nil;
        if (![server startOnPort:0 error:&err]) return 2;
        printf("%u\n", (unsigned)server.boundPort);
        fflush(stdout);
        while (!gStop) {
            usleep(20000);
        }
        [server stop];
        return 0;
    }
}
'''


class WhiteboxChainTests(unittest.TestCase):
    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W1_stub_tcp_runner_watch_perf_report_chain(self):
        """W1: Real loopback PGStubServer <-> PGStubClient -> PGStubWatch -> PGElementTree -> PGPerfSampler -> PGEventLog -> perf.py & core.diagnose_run_log."""
        with tempfile.TemporaryDirectory(prefix="peregrine-w1-") as tmp:
            build = Path(tmp)
            log_dir = build / "run"
            log_dir.mkdir()
            sources = [
                STUB / "transport/PGStubServer.m",
                BEHAVIOR / "screen/PGStubClient.m",
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGSnapshotStructure.m",
                BEHAVIOR / "operate/PGOperate.m",
                RUNNER / "screen/PGStubWatch.m",
                RUNNER / "record/PGPerfSampler.m",
                RUNNER / "record/PGEventLog.m",
                RUNNER / "record/PGAnomalyTrail.m",
                RUNNER / "record/PGRecoveryLedger.m",
                RUNNER / "record/PGObservationTrace.m",
                RUNNER / "record/PGObservationTraceCodec.m",
                RUNNER / "record/PGObservationTraceReader.m",
                RUNNER / "record/PGActionTiming.m",
            ]
            binary = _compile_host_objc(build, "w1_chain", W1_MAIN, sources)
            proc = subprocess.run([str(binary), str(log_dir)], capture_output=True, text=True, timeout=30)
            self.assertEqual(proc.returncode, 0, f"W1 failed:\nstdout={proc.stdout}\nstderr={proc.stderr}")
            result = json.loads(proc.stdout.strip().splitlines()[-1])
            self.assertTrue(result["passed"], result)

            # Verify PGPerfSampler + PGEventLog -> tools/launch/perf.py pure-Stub report
            events_file = Path(result["event_file"])
            self.assertTrue(events_file.is_file())
            report_line = perf.write_report(str(log_dir))
            report_path = log_dir / perf.REPORT_FILE
            self.assertTrue(report_path.is_file(), report_line)
            report_text = report_path.read_text(encoding="utf-8")
            self.assertIn("45.1", report_text)   # avg(58.2, 32.0)
            self.assertIn("32.0", report_text)   # min fps
            self.assertIn("9", report_text)      # low_fps_frames 2 + 7
            self.assertIn("128.0 MiB", report_text)
            self.assertIn("fair", report_text)

            # Verify core.diagnose_run_log picks up stub_diagnostics from real events
            run_log = log_dir / "run.log"
            run_log.write_text("peregrine run complete\n", encoding="utf-8")
            diag = core.diagnose_run_log(str(run_log), events_path=str(events_file))
            stub_diag = diag.get("stub_diagnostics") or {}
            self.assertEqual(stub_diag.get("observations"), 1)
            self.assertEqual(stub_diag.get("truncated"), 0)
            self.assertEqual(stub_diag.get("hit_test_requests"), 10)
            self.assertEqual(stub_diag.get("hit_test_known"), 9)
            self.assertEqual(stub_diag.get("hit_test_rate"), 0.9)

    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W2_command_server_schedule_gesture_safety_chain(self):
        """W2: Real loopback PGCommandServer -> PGOperate -> PGCaseSchedule -> PGCommandPlayer -> PGActionSafety."""
        with tempfile.TemporaryDirectory(prefix="peregrine-w2-") as tmp:
            build = Path(tmp)
            sources = [
                RUNNER / "run/PGCommandServer.m",
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGOverlayRules.m",
                BEHAVIOR / "session/PGLexicon.m",
                BEHAVIOR / "session/PGSession.m",
                BEHAVIOR / "operate/PGOperate.m",
                BEHAVIOR / "operate/PGCommandPlayer.m",
                BEHAVIOR / "operate/PGActionSafety.m",
                BEHAVIOR / "flow/PGCaseSchedule.m",
            ]
            binary = _compile_host_objc(build, "w2_chain", W2_MAIN, sources)
            port = _free_port()
            proc = subprocess.run([str(binary), str(port)], capture_output=True, text=True, timeout=30)
            self.assertEqual(proc.returncode, 0, f"W2 failed:\nstdout={proc.stdout}\nstderr={proc.stderr}")
            result = json.loads(proc.stdout.strip().splitlines()[-1])
            self.assertTrue(result["passed"], result)

    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W3_entry_wall_keyboard_escape_overlay_arbitration_chain(self):
        """W3: PGEntryWallRules + PGOverlayRules priority arbitration + PGKeyboardEscape + PGActionSafety."""
        with tempfile.TemporaryDirectory(prefix="peregrine-w3-") as tmp:
            build = Path(tmp)
            sources = [
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGOverlayRules.m",
                BEHAVIOR / "session/PGLexicon.m",
                BEHAVIOR / "operate/PGOperate.m",
                BEHAVIOR / "operate/PGActionSafety.m",
                BEHAVIOR / "strategy/PGActionFilter.m",
                BEHAVIOR / "flow/PGPaywallExit.m",
                BEHAVIOR / "flow/PGEntryWallRules.m",
                BEHAVIOR / "flow/PGKeyboardEscape.m",
            ]
            binary = _compile_host_objc(build, "w3_chain", W3_MAIN, sources)
            proc = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(proc.returncode, 0, f"W3 failed:\nstdout={proc.stdout}\nstderr={proc.stderr}")
            result = json.loads(proc.stdout.strip().splitlines()[-1])
            self.assertTrue(result["passed"], result)

    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W4_exploration_model_cycle_guard_reuse_score_anomaly_chain(self):
        """W4: PGModel + PGGraph + PGNavigationCycleGuard + PGReuseModel save/reload + PGExploreScore + PGAnomalyTrail."""
        with tempfile.TemporaryDirectory(prefix="peregrine-w4-") as tmp:
            build = Path(tmp)
            work = build / "work"
            work.mkdir()
            sources = [
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGSnapshotStructure.m",
                BEHAVIOR / "screen/PGSystemPicker.m",
                BEHAVIOR / "screen/PGOverlayRules.m",
                BEHAVIOR / "screen/PGElementExclusion.m",
                BEHAVIOR / "screen/PGVisualControlEvidence.m",
                BEHAVIOR / "session/PGLexicon.m",
                BEHAVIOR / "session/PGSession.m",
                BEHAVIOR / "operate/PGOperate.m",
                BEHAVIOR / "operate/PGActionSafety.m",
                BEHAVIOR / "operate/PGCommandPlayer.m",
                BEHAVIOR / "operate/PGInputGenerator.m",
                BEHAVIOR / "flow/PGBlockRecovery.m",
                BEHAVIOR / "flow/PGFormRecovery.m",
                BEHAVIOR / "flow/PGFormExit.m",
                BEHAVIOR / "flow/PGAlertChoice.m",
                BEHAVIOR / "flow/PGReviewPrompt.m",
                BEHAVIOR / "flow/PGTargetReadiness.m",
                BEHAVIOR / "flow/PGVisualAttemptGuard.m",
                BEHAVIOR / "flow/PGActionOutcomeMemory.m",
                BEHAVIOR / "flow/PGProtectedExcursion.m",
                BEHAVIOR / "flow/PGPreparationBudget.m",
                BEHAVIOR / "flow/PGPaywallExit.m",
                BEHAVIOR / "strategy/PGActionFilter.m",
                BEHAVIOR / "strategy/PGOperateSelector.m",
                BEHAVIOR / "strategy/PGPreference.m",
                BEHAVIOR / "strategy/PGExploreStrategy.m",
                BEHAVIOR / "strategy/PGGestureMix.m",
                BEHAVIOR / "strategy/PGGraph.m",
                BEHAVIOR / "strategy/PGNavigationCycleGuard.m",
                BEHAVIOR / "strategy/PGExplorationState.m",
                BEHAVIOR / "strategy/PGRouteAction.m",
                BEHAVIOR / "strategy/PGModel.m",
                BEHAVIOR / "strategy/PGModelInternal.m",
                BEHAVIOR / "strategy/PGModel+Observation.m",
                BEHAVIOR / "strategy/PGModel+Execution.m",
                BEHAVIOR / "strategy/PGModel+Decision.m",
                BEHAVIOR / "strategy/PGActionCycle.m",
                BEHAVIOR / "result/PGReuseModel.m",
                RUNNER / "record/PGExploreScore.m",
                RUNNER / "record/PGAnomalyTrail.m",
                RUNNER / "record/PGEventLog.m",
                RUNNER / "record/PGRecoveryLedger.m",
                RUNNER / "record/PGObservationTrace.m",
                RUNNER / "record/PGObservationTraceCodec.m",
                RUNNER / "record/PGObservationTraceReader.m",
                RUNNER / "record/PGActionTiming.m",
            ]
            binary = _compile_host_objc(build, "w4_chain", W4_MAIN, sources)
            proc = subprocess.run([str(binary), str(work)], capture_output=True, text=True, timeout=45)
            self.assertEqual(proc.returncode, 0, f"W4 failed:\nstdout={proc.stdout}\nstderr={proc.stderr}")
            result = json.loads(proc.stdout.strip().splitlines()[-1])
            self.assertTrue(result["passed"], result)
            self.assertTrue(Path(result["reuse_path"]).is_file())

    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W5_heterogeneous_canvas_blind_grid_convergence_chain(self):
        """W5: Native Stub fast path vs WKWebView heterogeneous canvas -> PGBlindGridFallback dead-zone convergence."""
        with tempfile.TemporaryDirectory(prefix="peregrine-w5-") as tmp:
            build = Path(tmp)
            sources = [
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGSnapshotStructure.m",
                BEHAVIOR / "operate/PGOperate.m",
                RUNNER / "screen/PGBlindGridFallback.m",
                RUNNER / "record/PGEventLog.m",
                RUNNER / "record/PGAnomalyTrail.m",
                RUNNER / "record/PGRecoveryLedger.m",
                RUNNER / "record/PGObservationTrace.m",
                RUNNER / "record/PGObservationTraceCodec.m",
                RUNNER / "record/PGObservationTraceReader.m",
                RUNNER / "record/PGActionTiming.m",
            ]
            binary = _compile_host_objc(build, "w5_chain", W5_MAIN, sources)
            proc = subprocess.run([str(binary)], capture_output=True, text=True, timeout=30)
            self.assertEqual(proc.returncode, 0, f"W5 failed:\nstdout={proc.stdout}\nstderr={proc.stderr}")
            result = json.loads(proc.stdout.strip().splitlines()[-1])
            self.assertTrue(result["passed"], result)

    @unittest.skipUnless(platform.system() == "Darwin", "ObjC host compilation requires macOS")
    def test_W6_host_real_stub_probe_crash_perf_health_pipeline(self):
        """W6: Live PGStubServer subprocess <-> core.probe_stub (direct & conflict) + crash/collect.py (.ips) + perf + health pipeline."""
        collect = _load_crash_collect()
        with tempfile.TemporaryDirectory(prefix="peregrine-w6-") as tmp:
            build = Path(tmp)
            bundle_file = build / "bundle.txt"
            bundle_file.write_text("com.example.target\n", encoding="utf-8")

            server_bin = _compile_host_objc(build, "w6_stub_srv", W6_SERVER_MAIN, [STUB / "transport/PGStubServer.m"])
            srv = subprocess.Popen(
                [str(server_bin), str(bundle_file)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            try:
                port_line = srv.stdout.readline().strip()
                self.assertTrue(port_line.isdigit(), f"failed to start live stub server: {port_line}")
                port = int(port_line)
                sim_udid = "11111111-2222-3333-4444-555555555555"

                # Scenario A: target already listening on Simulator -> 0 launches, real HTTP v2 capabilities
                launch_calls = []
                with mock.patch.object(core, "is_simulator", return_value=True), \
                     mock.patch.object(core, "launch_app", side_effect=lambda *a, **kw: launch_calls.append(a)), \
                     mock.patch.object(core, "terminate_app") as term_mock:
                    res = core.probe_stub(sim_udid, "com.example.target", port)
                self.assertEqual(res["state"], "ok", res)
                self.assertEqual(len(launch_calls), 0)
                term_mock.assert_not_called()
                self.assertEqual(res["capabilities"]["protocol_version"], 2)
                self.assertTrue(res["capabilities"]["fps_perf"])
                self.assertTrue(res["capabilities"]["zero_dependency_http"])
                self.assertTrue(res["capabilities"]["hit_test"])

                # Scenario B: another bundle occupies port -> terminate_app + single launch_app switches to target
                bundle_file.write_text("com.other.holder\n", encoding="utf-8")
                terminated = []

                def _fake_terminate(udid, bundle):
                    terminated.append(bundle)
                    bundle_file.write_text("STOPPED\n", encoding="utf-8")

                def _fake_launch(udid, bundle, env=None):
                    bundle_file.write_text(f"{bundle}\n", encoding="utf-8")
                    launch_calls.append((udid, bundle))

                with mock.patch.object(core, "is_simulator", return_value=True), \
                     mock.patch.object(core, "terminate_app", side_effect=_fake_terminate), \
                     mock.patch.object(core, "launch_app", side_effect=_fake_launch):
                    res_b = core.probe_stub(sim_udid, "com.example.target", port)
                self.assertEqual(res_b["state"], "ok", res_b)
                self.assertEqual(terminated, ["com.other.holder"])
                self.assertEqual(res_b["closed"], "com.other.holder")
                self.assertEqual(len(launch_calls), 1)
            finally:
                srv.terminate()
                try:
                    srv.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    srv.kill()
                if srv.stdout:
                    srv.stdout.close()
                if srv.stderr:
                    srv.stderr.close()

            # Scenario C: End-to-end crash (.ips) + runner anomaly step correlation + perf + health pipeline
            crash_dir = build / "crashes"
            out_dir = build / "report"
            crash_dir.mkdir()
            out_dir.mkdir()

            ips_header = {
                "app_name": "TargetApp",
                "timestamp": "2026-12-10 12:00:15.00 +0800",
                "app_version": "2.1.0",
                "slice_uuid": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
                "build_version": "42",
                "bundleID": "com.example.target",
                "bug_type": "309",
            }
            ips_body = {
                "captureTime": "2026-12-10 12:00:15.0000 +0800",
                "procName": "TargetApp",
                "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP"},
                "faultingThread": 0,
                "usedImages": [
                    {"name": "TargetApp", "base": 4096},
                    {"name": "libswiftCore.dylib", "base": 8192},
                ],
                "threads": [
                    {
                        "triggered": True,
                        "frames": [
                            {"imageIndex": 1, "symbol": "_assertionFailure", "imageOffset": 12},
                            {"imageIndex": 0, "symbol": "FeedViewController.didTapArticle()", "imageOffset": 128},
                            {"imageIndex": 0, "symbol": "AppCoordinator.openArticle()", "imageOffset": 256},
                        ],
                    }
                ],
            }
            ips_path = crash_dir / "TargetApp-2026-12-10-120015.ips"
            ips_path.write_text(json.dumps(ips_header) + "\n" + json.dumps(ips_body) + "\n", encoding="utf-8")

            run_log = build / "run.log"
            run_log.write_text(
                'peregrine anomaly {"kind":"suspected_crash","time":"2026-12-10T04:00:12Z","activity":"FeedVC"}\n'
                'peregrine anomaly step {"seq":11,"time":"2026-12-10T04:00:11Z","act":"CLICK","activity":"FeedVC","target":"btn_detail"}\n'
                'anomaly summary suspected_crash 1\n',
                encoding="utf-8",
            )
            since = collect.parse_time("2026-12-10 11:59:00 +0800")
            until = collect.parse_time("2026-12-10 12:05:00 +0800")
            crashes = collect.collect_reports(str(crash_dir), "com.example.target", "TargetApp", since, until)
            self.assertEqual(len(crashes), 1, crashes)
            anomalies, summary = collect.read_runner_log(str(run_log))
            unmatched = collect.match_steps(crashes, anomalies)
            self.assertEqual(len(unmatched), 0)
            self.assertEqual(len(crashes[0]["steps"]), 1)
            self.assertEqual(crashes[0]["steps"][0]["target"], "btn_detail")
            groups = collect.group(crashes)
            collect.write_report(
                str(out_dir),
                "com.example.target",
                since,
                until,
                crashes,
                groups,
                unmatched,
                summary,
                [],
                {"name": "iPhone 16 Pro", "os": "18.2"},
                {"name": "TargetApp", "version": "2.1.0", "build": "42"},
            )
            crash_json = json.loads((out_dir / "crash-report.json").read_text(encoding="utf-8"))
            crash_md = (out_dir / "crash-report.md").read_text(encoding="utf-8")
            self.assertEqual(crash_json["crash_count"], 1)
            self.assertIn("FeedViewController.didTapArticle()", crash_md)
            self.assertIn("btn_detail", crash_md)

    def test_W7_launch_web_server_and_dual_backend_contract_chain(self):
        """W7: Real ThreadingHTTPServer API routing/auth/validation + xcode/goios dual-backend command contract."""
        httpd = launch_server.ThreadingHTTPServer(("127.0.0.1", 0), launch_server.Handler)
        port = httpd.server_address[1]
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            # 1. Static assets serve 200
            with urlopen(f"http://127.0.0.1:{port}/", timeout=5) as resp:
                self.assertEqual(resp.status, 200)
                self.assertIn("Peregrine", resp.read().decode("utf-8"))
            with urlopen(f"http://127.0.0.1:{port}/launch.js", timeout=5) as resp:
                self.assertEqual(resp.status, 200)
                js_body = resp.read().decode("utf-8")
                self.assertIn("stub_diagnostics", js_body)

            # 2. API auth enforcement via PEREGRINE_LAUNCH_TOKEN
            with mock.patch.dict(os.environ, {"PEREGRINE_LAUNCH_TOKEN": "secret-chain-token"}):
                with self.assertRaises(HTTPError) as ctx:
                    urlopen(f"http://127.0.0.1:{port}/api/status", timeout=5)
                self.assertEqual(ctx.exception.code, 401)

                req = Request(
                    f"http://127.0.0.1:{port}/api/status",
                    headers={"X-Peregrine-Token": "secret-chain-token"},
                )
                with urlopen(req, timeout=5) as resp:
                    self.assertEqual(resp.status, 200)
                    status_json = json.loads(resp.read().decode("utf-8"))
                    self.assertIn("running", status_json)

                # Invalid bundleId rejected cleanly with 400
                bad_start = Request(
                    f"http://127.0.0.1:{port}/api/start",
                    data=json.dumps({"udid": "11111111-2222-3333-4444-555555555555", "bundleId": "bad bundle!!"}).encode("utf-8"),
                    headers={"X-Peregrine-Token": "secret-chain-token", "Content-Type": "application/json"},
                    method="POST",
                )
                with self.assertRaises(HTTPError) as ctx2:
                    urlopen(bad_start, timeout=5)
                self.assertEqual(ctx2.exception.code, 400)

            # 3. Dual-backend contract (xcode vs goios) via core.test_command
            with mock.patch.dict(os.environ, {"PEREGRINE_BACKEND": "xcode"}):
                self.assertEqual(core.backend(), "xcode")
                xcode_cmd = core.test_command("00008110-0011223344556677", "explore", "/tmp/w7.xcresult", "TEAM123456")
                self.assertEqual(xcode_cmd[0], "xcodebuild")
                self.assertTrue(any("testPeregrine" in arg for arg in xcode_cmd))

            with mock.patch.dict(os.environ, {"PEREGRINE_BACKEND": "goios"}):
                self.assertEqual(core.backend(), "goios")
                goios_cmd = core.test_command("00008110-0011223344556677", "explore", "/tmp/w7.xcresult", "")
                self.assertTrue(any("runtest.py" in arg for arg in goios_cmd))
                self.assertIn("--udid", goios_cmd)
                self.assertIn("00008110-0011223344556677", goios_cmd)
        finally:
            httpd.shutdown()
            httpd.server_close()
            thread.join(timeout=3)

    @unittest.skipUnless(platform.system() == "Darwin", "macOS clang required for native whitebox tests")
    def test_W8_concurrency_and_performance_audit_regression(self):
        """W8: Regression suite for P0/P1/P2 concurrency & performance audit fixes across Stub, Runner, and Host."""
        w8_main = r'''
#import <Foundation/Foundation.h>
#import <stdatomic.h>
#import <arpa/inet.h>
#import <netinet/in.h>
#import <signal.h>
#import <sys/socket.h>
#import <unistd.h>
#import "PGStubServer.h"
#import "PGStubClient.h"
#import "PGStubWatch.h"
#import "PGPerfSampler.h"
#import "PGCommandServer.h"
#import "PGAppWatch.h"
#import "PGExecutionPolicy.h"
#import "PGEventLog.h"
#import "PGStepScreen.h"
#import "PGOverlayGate.h"
#import "PGAppRestart.h"

@implementation PGStepSnapshot @end
@implementation PGStepScreen @end
@implementation PGOverlayDecision @end
@implementation PGAppRestart @end

static int ConnectLoopback(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(port);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

static NSString *PostAndRead(uint16_t port, NSString *body) {
    int fd = ConnectLoopback(port);
    if (fd < 0) return @"";
    NSData *payload = [body dataUsingEncoding:NSUTF8StringEncoding];
    NSString *req = [NSString stringWithFormat:
        @"POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Type: application/json\r\n"
         "Content-Length: %lu\r\nConnection: close\r\n\r\n%@",
        (unsigned long)payload.length, body];
    NSData *raw = [req dataUsingEncoding:NSUTF8StringEncoding];
    send(fd, raw.bytes, raw.length, 0);
    NSMutableData *resp = [NSMutableData data];
    char buf[4096];
    ssize_t n;
    while ((n = recv(fd, buf, sizeof(buf), 0)) > 0) {
        [resp appendBytes:buf length:(NSUInteger)n];
    }
    close(fd);
    return [[NSString alloc] initWithData:resp encoding:NSUTF8StringEncoding] ?: @"";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        NSString *outDir = [NSString stringWithUTF8String:argv[1]];
        uint16_t cmdPort = (uint16_t)atoi(argv[2]);
        NSMutableDictionary *report = [NSMutableDictionary dictionary];

        // 1. PGStubServer: concurrency cap (503 fast-reject) + counter recovery + re-entrant stop safety
        {
            PGStubServer *server = [[PGStubServer alloc] init];
            server.maxConcurrentClients = 2;
            dispatch_semaphore_t entered = dispatch_semaphore_create(0);
            dispatch_semaphore_t releaseHeld = dispatch_semaphore_create(0);
            __block _Atomic int holdRemaining = 2;
            [server setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
                if (atomic_fetch_sub(&holdRemaining, 1) > 0) {
                    dispatch_semaphore_signal(entered);
                    dispatch_semaphore_wait(releaseHeld, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));
                }
                reply(200, @{@"jsonrpc": @"2.0", @"id": @1, @"result": @{@"ok": @YES}});
            }];
            NSError *err = nil;
            BOOL started = [server startOnPort:0 error:&err];
            uint16_t port = server.boundPort;

            dispatch_group_t heldGroup = dispatch_group_create();
            __block NSString *r1 = @"";
            __block NSString *r2 = @"";
            dispatch_group_async(heldGroup, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                r1 = PostAndRead(port, @"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ping\"}");
            });
            dispatch_group_async(heldGroup, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                r2 = PostAndRead(port, @"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}");
            });
            dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)));
            dispatch_semaphore_wait(entered, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)));

            NSDate *t0 = [NSDate date];
            NSString *r3 = PostAndRead(port, @"{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"ping\"}");
            NSTimeInterval rejectSec = [[NSDate date] timeIntervalSinceDate:t0];

            dispatch_semaphore_signal(releaseHeld);
            dispatch_semaphore_signal(releaseHeld);
            dispatch_group_wait(heldGroup, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));

            // After active clients drain, next request must succeed with 200 OK
            usleep(30000);
            NSString *r4 = PostAndRead(port, @"{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"ping\"}");
            [server stop];
            [server stop]; // idempotent

            report[@"stub_server"] = @{
                @"started": @(started),
                @"r1_200": @([r1 containsString:@"200 OK"]),
                @"r2_200": @([r2 containsString:@"200 OK"]),
                @"r3_503": @([r3 containsString:@"503 Service Unavailable"]),
                @"r3_fast": @(rejectSec < 0.5),
                @"r4_200": @([r4 containsString:@"200 OK"]),
                @"stopped": @(!server.isRunning),
            };
        }

        // 2. PGPerfSampler: timeout vs late completion ARC safety + recovery on fast response
        {
            PGStubServer *perfServer = [[PGStubServer alloc] init];
            __block _Atomic int perfCalls = 0;
            [perfServer setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
                int idx = atomic_fetch_add(&perfCalls, 1);
                if (idx == 0) {
                    // Sleep longer than PGPerfWaitSeconds (1.25s) to trigger timeout-vs-completion race
                    usleep(1400000);
                }
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": @1,
                    @"result": @{
                        @"phys_footprint_bytes": @(100 * 1024 * 1024),
                        @"thermal_state": @"nominal",
                        @"main_stall_max_ms": @12,
                        @"main_stall_count": @0,
                        @"memory_warnings": @0,
                    },
                });
            }];
            NSError *err = nil;
            [perfServer startOnPort:0 error:&err];
            PGEventLog *evLog = [[PGEventLog alloc] initWithDirectory:outDir];
            PGStubClient *client = [[PGStubClient alloc] init];
            PGPerfSampler *sampler = [[PGPerfSampler alloc] initWithEnabled:YES client:client port:perfServer.boundPort log:evLog];

            // First call times out safely while server replies ~150ms later
            [sampler sampleWithStubAlive:YES];
            // Wait past late reply AND past 1s sample interval so second call runs and succeeds
            usleep(1100000);
            [sampler sampleWithStubAlive:YES];
            usleep(250000);
            NSDictionary *perfFields = sampler.fields[@"perf"] ?: @{};
            [evLog finish];
            [perfServer stop];
            report[@"perf_sampler"] = @{
                @"missed": perfFields[@"missed"] ?: @0,
                @"samples": perfFields[@"samples"] ?: @0,
            };
        }

        // 2b. PGStubWatch: slow app_info timeout vs late reply safety + clean subsequent probe
        {
            PGStubServer *watchServer = [[PGStubServer alloc] init];
            __block _Atomic int watchCalls = 0;
            [watchServer setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
                int idx = atomic_fetch_add(&watchCalls, 1);
                if (idx == 0) {
                    // Delay first reply past short probe timeout
                    usleep(400000);
                }
                reply(200, @{
                    @"jsonrpc": @"2.0",
                    @"id": @1,
                    @"result": @{
                        @"bundle_id": @"com.example.w8",
                        @"pid": @1234,
                        @"stub_version": @"2",
                        @"capabilities": @{@"view_tree": @YES, @"perf_sample": @YES},
                    },
                });
            }];
            NSError *err = nil;
            [watchServer startOnPort:0 error:&err];
            PGStubClient *client = [[PGStubClient alloc] init];
            PGStubWatch *watch = [[PGStubWatch alloc] initWithClient:client port:watchServer.boundPort bundleID:@"com.example.w8"];
            BOOL alive = [watch probeAtLaunch];
            [watchServer stop];
            report[@"stub_watch"] = @{@"alive": @(alive)};
        }

        // 3. PGCommandServer: rapid sequential POSTs + concurrent stop without FD race
        {
            PGCommandServer *cmdServer = [[PGCommandServer alloc] initWithPort:cmdPort];
            BOOL started = [cmdServer start];
            int accepted = 0;
            for (int i = 0; i < 12; i++) {
                NSString *resp = PostAndRead(cmdPort, @"{\"act\":\"CLICK\",\"pos\":[10,20]}");
                if ([resp containsString:@"200 OK"]) accepted++;
            }
            int drained = 0;
            while ([cmdServer takeCommand] != nil) {
                drained++;
            }
            dispatch_group_t stopGroup = dispatch_group_create();
            dispatch_group_async(stopGroup, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                for (int i = 0; i < 5; i++) {
                    PostAndRead(cmdPort, @"{\"act\":\"CLICK\",\"pos\":[1,2]}");
                }
            });
            usleep(5000);
            [cmdServer stop];
            [cmdServer stop];
            dispatch_group_wait(stopGroup, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)));
            report[@"command_server"] = @{
                @"started": @(started),
                @"accepted": @(accepted),
                @"drained": @(drained),
            };
        }

        // 4. PGAppWatch pulse loop + PGEventLog atomic activity concurrent R/W
        {
            PGExecutionPolicy *policy = [[PGExecutionPolicy alloc] initWithAllowsRestart:YES];
            PGAppWatch *watch = [[PGAppWatch alloc] initWithPolicy:policy];
            PGEventLog *evLog = [[PGEventLog alloc] initWithDirectory:outDir];
            watch.eventLog = evLog;
            [watch startPulse];
            dispatch_group_t g = dispatch_group_create();
            dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (int i = 0; i < 100; i++) {
                    evLog.activity = [NSString stringWithFormat:@"VC_%d", i];
                    [watch beat];
                    usleep(1000);
                }
            });
            dispatch_group_async(g, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (int i = 0; i < 100; i++) {
                    NSString *a = evLog.activity;
                    (void)a.length;
                    usleep(1000);
                }
            });
            dispatch_group_wait(g, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)));
            [watch stopPulse];
            [evLog finish];
            report[@"watch_and_log"] = @{
                @"pulse_ok": @YES,
                @"final_activity_non_empty": @(evLog.activity.length > 0),
            };
        }

        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        printf("%s\n", [[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] UTF8String]);
        return 0;
    }
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            build = Path(tmp)
            out_dir = build / "out"
            out_dir.mkdir()
            binary = _compile_host_objc(
                build,
                "w8_concurrency",
                w8_main,
                [
                    STUB / "transport/PGStubServer.m",
                    BEHAVIOR / "screen/PGStubClient.m",
                    BEHAVIOR / "screen/PGElementGeometry.m",
                    BEHAVIOR / "screen/PGElementTree.m",
                    BEHAVIOR / "screen/PGHitTestEvidence.m",
                    BEHAVIOR / "screen/PGNodeOwnership.m",
                    BEHAVIOR / "screen/PGOverlayRules.m",
                    BEHAVIOR / "screen/PGTreeIntegrity.m",
                    BEHAVIOR / "screen/PGSnapshotStructure.m",
                    BEHAVIOR / "screen/PGVisibilityEvidence.m",
                    BEHAVIOR / "operate/PGOperate.m",
                    BEHAVIOR / "operate/PGActionSafety.m",
                    BEHAVIOR / "session/PGLexicon.m",
                    RUNNER / "run/PGExecutionPolicy.m",
                    RUNNER / "screen/PGStubWatch.m",
                    RUNNER / "record/PGPerfSampler.m",
                    RUNNER / "record/PGEventLog.m",
                    RUNNER / "record/PGAnomalyTrail.m",
                    RUNNER / "record/PGRecoveryLedger.m",
                    RUNNER / "record/PGObservationTrace.m",
                RUNNER / "record/PGObservationTraceCodec.m",
                RUNNER / "record/PGObservationTraceReader.m",
                    RUNNER / "record/PGActionTiming.m",
                    RUNNER / "run/PGCommandServer.m",
                    RUNNER / "gate/PGAppWatch.m",
                ],
            )
            cmd_port = _free_port()
            proc = subprocess.run([str(binary), str(out_dir), str(cmd_port)], capture_output=True, text=True, timeout=20)
            self.assertEqual(proc.returncode, 0, f"W8 native failed:\n{proc.stderr}\n{proc.stdout}")
            data = json.loads(proc.stdout.strip().splitlines()[-1])

            ss = data["stub_server"]
            self.assertTrue(ss["started"])
            self.assertTrue(ss["r1_200"])
            self.assertTrue(ss["r2_200"])
            self.assertTrue(ss["r3_503"], f"Expected 503 reject when at concurrency cap: {ss}")
            self.assertTrue(ss["r3_fast"], f"503 reject should not block: {ss}")
            self.assertTrue(ss["r4_200"], f"Expected recovery after clients drained: {ss}")
            self.assertTrue(ss["stopped"])

            ps = data["perf_sampler"]
            self.assertGreaterEqual(ps["missed"], 1, f"Expected timeout counted as missed: {ps}")
            self.assertGreaterEqual(ps["samples"], 1, f"Expected subsequent fast sample recorded: {ps}")
            self.assertTrue(data["stub_watch"]["alive"], f"Expected PGStubWatch launch probe recovery: {data['stub_watch']}")

            cs = data["command_server"]
            self.assertTrue(cs["started"])
            self.assertEqual(cs["accepted"], 12)
            self.assertEqual(cs["drained"], 12)

            wl = data["watch_and_log"]
            self.assertTrue(wl["pulse_ok"])
            self.assertTrue(wl["final_activity_non_empty"])

            # 5. Host server.py: status() runs diagnose_run_log outside self.lock + bounded deque log buffer
            with mock.patch.object(launch_server, "load_state", return_value={}):
                sess = launch_server.Session()
            log_file = build / "run.log"
            log_file.write_text("initial\n", encoding="utf-8")
            with sess.lock:
                sess.preparing = True
                sess.prefs["logPath"] = str(log_file)

            diag_entered = threading.Event()
            diag_release = threading.Event()

            def slow_diag(path, events_path=None):
                diag_entered.set()
                diag_release.wait(timeout=3.0)
                return {"stub_ready": True}

            status_result = {}

            def run_status():
                status_result["payload"] = sess.status()

            with mock.patch.object(launch_server, "diagnose_run_log", side_effect=slow_diag):
                t = threading.Thread(target=run_status)
                t.start()
                self.assertTrue(diag_entered.wait(timeout=2.0), "diagnose_run_log was not entered")
                # While status() is blocked in diagnostics IO, self.lock must NOT be held!
                t_lock_start = time.monotonic()
                sess._append_log(str(log_file), "concurrent-line\n")
                lock_wait = time.monotonic() - t_lock_start
                self.assertLess(lock_wait, 0.3, f"_append_log blocked on status() diagnostics IO ({lock_wait:.3f}s)")
                diag_release.set()
                t.join(timeout=3.0)

            self.assertEqual(status_result["payload"]["diagnostics"], {"stub_ready": True})

            # Bounded deque log buffer accuracy across LOG_LIMIT overflow
            sess.log = ""
            chunk_size = 1000
            total_chunks = (launch_server.LOG_LIMIT // chunk_size) + 25
            expected_all = []
            with sess.lock:
                for i in range(total_chunks):
                    chunk = f"{i:06d}" + ("x" * (chunk_size - 6))
                    expected_all.append(chunk)
                    sess._append_log_buffer_locked(chunk)
                tail_12k = sess._log_tail_locked(12000)
            full_expected = "".join(expected_all)[-launch_server.LOG_LIMIT:]
            self.assertEqual(len(sess.log), launch_server.LOG_LIMIT)
            self.assertEqual(sess.log, full_expected)
            self.assertEqual(tail_12k, full_expected[-12000:])

            # 6. Host perf.py: HostPerf.stop() shuts down 3 hanging subprocesses in parallel (shared deadline)
            hp = perf.HostPerf("00008110-0011223344556677", "com.example.w8", str(build / "perf_out"))
            sinks = []
            procs = []
            for idx in range(3):
                sink = open(build / f"sink_{idx}.log", "w", encoding="utf-8")
                sinks.append(sink)
                p = subprocess.Popen(
                    [sys.executable, "-c", "import time; time.sleep(10)"],
                    stdin=subprocess.PIPE,
                    stdout=sink,
                    stderr=subprocess.DEVNULL,
                )
                procs.append(p)
                hp.handles.append((f"mon_{idx}", p, sink))

            t_stop = time.monotonic()
            hp.stop(timeout=0.5)
            elapsed = time.monotonic() - t_stop
            self.assertLess(elapsed, 1.3, f"HostPerf.stop() appears serial instead of parallel ({elapsed:.3f}s)")
            for p, sink in zip(procs, sinks):
                self.assertIsNotNone(p.poll(), "Subprocess was not terminated by HostPerf.stop()")
                self.assertTrue(sink.closed, "Sink file was not closed by HostPerf.stop()")
            self.assertEqual(hp.handles, [])


if __name__ == "__main__":
    unittest.main()
