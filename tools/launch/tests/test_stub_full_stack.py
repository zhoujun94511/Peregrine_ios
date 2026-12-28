"""Full-stack whitebox & host tests for peregrine-stub v2:
1. PGStubServer (POSIX loopback HTTP/1.1): concurrency, split packets, keep-alive, 413 oversized body, 405/404/malformed JSON.
2. PGStubViewExtractor: canonical roles, native UIKit control values, sensitive redaction, SwiftUI accessibilityElements, keyboard window state, auxiliary window filtering, env tuning.
3. PGStubWatch: restart warmup (reprobeAfterRestart) & backoff reconnection (attemptReconnectIfEligible).
4. Stub heterogeneous canvas (WKWebView/FlutterView/MTKView) on-demand OCR + BlindGrid activation vs native Stub fast path.
5. Host tools: perf.py pure-Stub write_report(), core.py single-launch probe_stub (device & Simulator), capabilities & stub_diagnostics.
"""
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[3]
LAUNCH = ROOT / "tools/launch"
STUB = ROOT / "Peregrine/peregrine-stub"
RUNNER = ROOT / "Peregrine/peregrine-runner"
BEHAVIOR = ROOT / "Peregrine/peregrine-behavior"
STUB_NATIVE = Path(__file__).resolve().parent / "stub_native"

if str(LAUNCH) not in sys.path:
    sys.path.insert(0, str(LAUNCH))

import core  # noqa: E402
import perf  # noqa: E402


SERVER_TEST_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGStubServer.h"
#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <unistd.h>

static int ConnectLocal(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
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

static NSString *ReadSome(int fd) {
    NSMutableData *data = [NSMutableData data];
    char buf[8192];
    NSData *sep = [NSData dataWithBytes:"\r\n\r\n" length:4];
    NSInteger expectedTotal = -1;
    while (YES) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) break;
        [data appendBytes:buf length:(NSUInteger)n];
        if (expectedTotal < 0) {
            NSRange r = [data rangeOfData:sep options:0 range:NSMakeRange(0, data.length)];
            if (r.location != NSNotFound) {
                NSString *hdr = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(0, r.location)] encoding:NSISOLatin1StringEncoding];
                NSInteger cl = 0;
                for (NSString *line in [hdr componentsSeparatedByString:@"\r\n"]) {
                    if ([[line lowercaseString] hasPrefix:@"content-length:"]) {
                        cl = [[line substringFromIndex:15] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].integerValue;
                    }
                }
                expectedTotal = (NSInteger)(r.location + 4) + cl;
            }
        }
        if (expectedTotal >= 0 && (NSInteger)data.length >= expectedTotal) break;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static void Check(BOOL ok, NSString *name, int *fails) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
        (*fails)++;
    }
}

int main(void) {
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        int fails = 0;
        PGStubServer *server = [[PGStubServer alloc] init];
        server.maxBodyBytes = 128;
        [server setRequestHandler:^(NSString *path, NSData *body, PGStubServerReplyBlock reply) {
            NSError *err = nil;
            id json = body.length > 0 ? [NSJSONSerialization JSONObjectWithData:body options:0 error:&err] : @{};
            if (err != nil || ![json isKindOfClass:[NSDictionary class]]) {
                reply(200, @{@"jsonrpc": @"2.0", @"id": @0, @"error": @{@"code": @(-32700), @"message": @"parse error"}});
                return;
            }
            NSString *method = json[@"method"] ?: @"";
            reply(200, @{@"jsonrpc": @"2.0", @"id": json[@"id"] ?: @0, @"result": @{@"path": path, @"method": method}});
        }];

        NSError *err = nil;
        Check([server startOnPort:0 error:&err], @"server_starts_ephemeral", &fails);
        uint16_t port = server.boundPort;
        Check(port > 0 && server.isRunning, @"server_reports_bound_port", &fails);

        // 1. Split-packet delivery + keep-alive sequential requests on / and /view.
        {
            int fd = ConnectLocal(port);
            Check(fd >= 0, @"connect_keepalive", &fails);
            NSString *body1 = @"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"app_info\"}";
            NSString *req1a = [NSString stringWithFormat:@"POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %lu\r\nConnection: keep-alive\r\n\r\n", (unsigned long)body1.length];
            send(fd, req1a.UTF8String, req1a.length, 0);
            usleep(15000);
            send(fd, body1.UTF8String, 10, 0);
            usleep(15000);
            send(fd, body1.UTF8String + 10, body1.length - 10, 0);
            NSString *resp1 = ReadSome(fd);
            Check([resp1 containsString:@"200 OK"] && [resp1 containsString:@"\"app_info\""], @"split_packet_ok", &fails);

            NSString *body2 = @"{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"app_state\"}";
            NSString *req2 = [NSString stringWithFormat:@"POST /view HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@", (unsigned long)body2.length, body2];
            send(fd, req2.UTF8String, req2.length, 0);
            NSString *resp2 = ReadSome(fd);
            Check([resp2 containsString:@"200 OK"] && ([resp2 containsString:@"\"/view\""] || [resp2 containsString:@"\"\\/view\""]) && [resp2 containsString:@"\"app_state\""], @"keepalive_second_request_view", &fails);
            close(fd);
        }

        // 2. Oversized body (> 128 bytes) -> HTTP 413.
        {
            int fd = ConnectLocal(port);
            NSMutableString *big = [NSMutableString stringWithCapacity:200];
            for (int i = 0; i < 160; i++) [big appendString:@"A"];
            NSString *req = [NSString stringWithFormat:@"POST / HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@", (unsigned long)big.length, big];
            send(fd, req.UTF8String, req.length, 0);
            NSString *resp = ReadSome(fd);
            Check([resp containsString:@"413 Payload Too Large"], @"oversized_body_413", &fails);
            close(fd);
        }

        // 3. Malformed JSON -> JSON-RPC -32700; unknown route -> 404; GET -> 405.
        {
            int fd = ConnectLocal(port);
            NSString *bad = @"{not-json";
            NSString *req = [NSString stringWithFormat:@"POST / HTTP/1.1\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@", (unsigned long)bad.length, bad];
            send(fd, req.UTF8String, req.length, 0);
            NSString *resp = ReadSome(fd);
            Check([resp containsString:@"-32700"], @"malformed_json_32700", &fails);
            close(fd);

            fd = ConnectLocal(port);
            NSString *r404 = @"POST /missing HTTP/1.1\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}";
            send(fd, r404.UTF8String, r404.length, 0);
            Check([ReadSome(fd) containsString:@"404 Not Found"], @"missing_route_404", &fails);
            close(fd);

            fd = ConnectLocal(port);
            NSString *r405 = @"GET / HTTP/1.1\r\nConnection: close\r\n\r\n";
            send(fd, r405.UTF8String, r405.length, 0);
            Check([ReadSome(fd) containsString:@"405 Method Not Allowed"], @"get_method_405", &fails);
            close(fd);
        }

        // 4. Concurrency: 12 parallel POST requests.
        {
            dispatch_group_t grp = dispatch_group_create();
            __block int okCount = 0;
            NSLock *lock = [NSLock new];
            for (int i = 0; i < 12; i++) {
                dispatch_group_async(grp, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    int fd = ConnectLocal(port);
                    if (fd < 0) return;
                    NSString *body = [NSString stringWithFormat:@"{\"jsonrpc\":\"2.0\",\"id\":%d,\"method\":\"kill_process\"}", i];
                    NSString *req = [NSString stringWithFormat:@"POST / HTTP/1.1\r\nContent-Length: %lu\r\nConnection: close\r\n\r\n%@", (unsigned long)body.length, body];
                    send(fd, req.UTF8String, req.length, 0);
                    NSString *resp = ReadSome(fd);
                    close(fd);
                    if ([resp containsString:@"200 OK"] && [resp containsString:@"\"kill_process\""]) {
                        [lock lock]; okCount++; [lock unlock];
                    }
                });
            }
            dispatch_group_wait(grp, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
            Check(okCount == 12, @"concurrent_12_requests", &fails);
        }

        [server stop];
        Check(!server.isRunning, @"server_stopped", &fails);
        return fails ? 1 : 0;
    }
}
'''


EXTRACTOR_TEST_MAIN = r'''
#import <Foundation/Foundation.h>
#import "PGFakeUIKit.h"
#import "PGStubViewExtractor.h"
#import "stub.h"

@interface UILabel : UIView
@property (nonatomic, copy) NSString *text;
@end
@implementation UILabel @end

@interface UIButton : UIControl
@property (nonatomic, copy) NSString *currentTitle;
@end
@implementation UIButton @end

@interface UISwitch : UIControl
@property (nonatomic, getter=isOn) BOOL on;
@end
@implementation UISwitch @end

@interface UISlider : UIControl
@property (nonatomic) float value;
@end
@implementation UISlider @end

@interface PGSecretField : UITextField
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *placeholder;
@property (nonatomic, copy) NSString *textContentType;
@end
@implementation PGSecretField @end

@interface UITextEffectsWindow : PGHostWindow @end
@implementation UITextEffectsWindow @end

@interface UIInputSetHostView : PGHostView @end
@implementation UIInputSetHostView @end

@interface PGSyntheticAxNode : NSObject
@property (nonatomic, copy) NSString *accessibilityLabel;
@property (nonatomic, copy) NSString *accessibilityValue;
@property (nonatomic, copy) NSString *accessibilityIdentifier;
@property (nonatomic) UIAccessibilityTraits accessibilityTraits;
@property (nonatomic) CGRect accessibilityFrameInContainerSpace;
@end
@implementation PGSyntheticAxNode @end

@interface SwiftUI_UIHostingView : PGHostView
@property (nonatomic, copy) NSArray *accessibilityElements;
@end
@implementation SwiftUI_UIHostingView @end

@interface PGStub (TestAccess)
- (NSArray *)elementTree;
- (NSDictionary *)appInfo;
- (NSArray<UIWindow *> *)applicationWindows;
@end

@interface PGExtractorTestStub : PGStub
@property (nonatomic, copy) NSArray<UIWindow *> *testWindows;
@end
@implementation PGExtractorTestStub
- (NSArray<UIWindow *> *)applicationWindows { return self.testWindows; }
@end

static void Check(BOOL ok, NSString *name, int *fails) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
        (*fails)++;
    }
}

int main(void) {
    @autoreleasepool {
        int fails = 0;

        // 1. Canonical type mapping + native values + sensitive redaction.
        UILabel *lbl = [UILabel new]; lbl.text = @"Hello Title";
        Check([[PGStubViewExtractor canonicalTypeForView:lbl] isEqualToString:@"StaticText"], @"label_canonical_type", &fails);
        Check([[PGStubViewExtractor extractLabelForView:lbl] isEqualToString:@"Hello Title"], @"label_native_text", &fails);

        UIButton *btn = [UIButton new]; btn.currentTitle = @"Continue";
        Check([[PGStubViewExtractor canonicalTypeForView:btn] isEqualToString:@"Button"], @"button_canonical_type", &fails);
        Check([[PGStubViewExtractor extractLabelForView:btn] isEqualToString:@"Continue"], @"button_native_title", &fails);

        UISwitch *sw = [UISwitch new]; sw.on = YES;
        Check([[PGStubViewExtractor canonicalTypeForView:sw] isEqualToString:@"Switch"], @"switch_canonical_type", &fails);
        Check([[PGStubViewExtractor extractValueForView:sw sensitive:NO] isEqualToString:@"1"], @"switch_native_value", &fails);

        UISlider *sl = [UISlider new]; sl.value = 0.75f;
        Check([[PGStubViewExtractor canonicalTypeForView:sl] isEqualToString:@"Slider"], @"slider_canonical_type", &fails);
        Check([[PGStubViewExtractor extractValueForView:sl sensitive:NO] isEqualToString:@"0.75"], @"slider_native_value", &fails);

        PGSecretField *otp = [PGSecretField new];
        otp.text = @"849201";
        otp.placeholder = @"Verification Code";
        otp.textContentType = @"one-time-code";
        Check([PGStubViewExtractor isSensitiveTextInput:otp], @"otp_is_sensitive", &fails);
        Check([[PGStubViewExtractor canonicalTypeForView:otp] isEqualToString:@"SecureTextField"], @"otp_canonical_secure", &fails);
        Check([[PGStubViewExtractor extractValueForView:otp sensitive:YES] isEqualToString:@""], @"otp_value_redacted", &fails);
        Check([[PGStubViewExtractor extractLabelForView:otp] isEqualToString:@"Verification Code"], @"otp_placeholder_label", &fails);

        // 2. SwiftUI accessibilityElements + keyboard window filtering + hitTest preservation.
        [UIScreen mainScreen].bounds = CGRectMake(0, 0, 390, 844);
        PGHostWindow *appWin = [PGHostWindow new];
        appWin.bounds = CGRectMake(0, 0, 390, 844);
        SwiftUI_UIHostingView *host = [SwiftUI_UIHostingView new];
        host.bounds = CGRectMake(0, 0, 390, 500);
        PGSyntheticAxNode *axBtn = [PGSyntheticAxNode new];
        axBtn.accessibilityLabel = @"SwiftUI Tap";
        axBtn.accessibilityIdentifier = @"swiftui.tap";
        axBtn.accessibilityTraits = UIAccessibilityTraitButton;
        axBtn.accessibilityFrameInContainerSpace = CGRectMake(20, 120, 180, 44);
        host.accessibilityElements = @[axBtn];
        [appWin addSubview:host];

        UIButton *realBtn = [UIButton new];
        realBtn.bounds = CGRectMake(20, 40, 120, 44);
        realBtn.currentTitle = @"Save";
        [appWin addSubview:realBtn];
        appWin.transportHit = realBtn;

        UITextEffectsWindow *kbWin = [UITextEffectsWindow new];
        kbWin.bounds = CGRectMake(0, 0, 390, 844);
        UIInputSetHostView *kbHost = [UIInputSetHostView new];
        kbHost.bounds = CGRectMake(0, 540, 390, 304);
        PGHostView *retKey = [PGHostView new];
        retKey.bounds = CGRectMake(300, 760, 80, 44);
        retKey.accessibilityLabel = @"Search";
        [kbHost addSubview:retKey];
        [kbWin addSubview:kbHost];

        PGExtractorTestStub *stub = [PGExtractorTestStub new];
        stub.testWindows = @[appWin, kbWin];
        NSArray *tree = [stub elementTree];
        Check(tree.count == 1, @"keyboard_window_excluded_from_roots", &fails);
        NSDictionary *root = tree.firstObject;
        NSDictionary *kbState = root[@"keyboard_state"];
        Check([kbState[@"visible"] boolValue], @"keyboard_visible_reported", &fails);
        Check([kbState[@"top_y"] doubleValue] == 540.0, @"keyboard_top_y_540", &fails);
        Check([kbState[@"has_submit"] boolValue], @"keyboard_has_submit_true", &fails);

        // Keyboard window must NOT cause PGStubHitTest multiple_windows degradation!
        NSDictionary *diag = root[@"source_diagnostics"];
        Check([diag[@"target"] unsignedIntegerValue] >= 1, @"hit_test_not_degraded_by_keyboard_window", &fails);
        Check([diag[@"unknown_reasons"][@"multiple_windows"] unsignedIntegerValue] == 0, @"no_multiple_windows_false_positive", &fails);

        // Verify SwiftUI accessibility element materialized as Button.
        BOOL foundSwiftUI = NO;
        for (NSDictionary *child in root[@"children"]) {
            for (NSDictionary *grand in child[@"children"]) {
                NSDictionary *info = grand[@"elem_info"];
                if ([info[@"label"] isEqualToString:@"SwiftUI Tap"] &&
                    [info[@"type"] isEqualToString:@"Button"] &&
                    [info[@"clickable"] boolValue]) {
                    foundSwiftUI = YES;
                }
            }
        }
        Check(foundSwiftUI, @"swiftui_ax_element_extracted", &fails);

        // 3. appInfo preserves source_capabilities AND adds protocol_version + features.
        NSDictionary *info = [stub appInfo];
        Check([info[@"protocol_version"] integerValue] == 2, @"protocol_v2", &fails);
        Check([info[@"features"][@"swiftui_elements"] boolValue], @"feature_swiftui", &fails);
        Check([info[@"features"][@"fps_perf"] boolValue], @"feature_fps_perf", &fails);

        return fails ? 1 : 0;
    }
}
'''


WATCH_AND_FALLBACK_TEST_MAIN = r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGStubClient.h"
#import "PGStubWatch.h"
#import "PGElementTree.h"
#import "PGScreenOCR.h"
#import "PGBlindGridFallback.h"

@interface PGMockStubClient : PGStubClient
@property (nonatomic, assign) BOOL probeAlive;
@property (nonatomic, copy) NSDictionary *infoResult;
@property (nonatomic, assign) NSUInteger probeCalls;
@end

@implementation PGMockStubClient
- (void)probeOnPort:(NSInteger)port within:(NSTimeInterval)seconds completion:(void (^)(BOOL))completion {
    self.probeCalls += 1;
    completion(self.probeAlive);
}
- (void)fetchAppInfoOnPort:(NSInteger)port completion:(void (^)(NSDictionary * _Nullable))completion {
    completion(self.infoResult);
}
@end

static void Check(BOOL ok, NSString *name, int *fails) {
    if (!ok) {
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
        (*fails)++;
    }
}

int main(void) {
    @autoreleasepool {
        int fails = 0;

        // 1. PGStubWatch restart warmup & backoff reconnection.
        PGMockStubClient *client = [PGMockStubClient new];
        client.probeAlive = YES;
        client.infoResult = @{
            @"bundle_id": @"com.example.app",
            @"protocol_version": @2,
            @"source_capabilities": @{@"hit_test_version": @1, @"diagnostics_version": @1},
            @"features": @{@"fps_perf": @YES}
        };
        PGStubWatch *watch = [[PGStubWatch alloc] initWithClient:client port:9797 bundleID:@"com.example.app"];
        watch.reconnectCooldownSeconds = 0.05;
        Check([watch probeAtLaunch], @"watch_launch_ok", &fails);
        Check([[watch diagnostics][@"protocol_version"] integerValue] == 2, @"watch_records_v2", &fails);

        // Simulate restart warmup.
        Check([watch reprobeAfterRestart], @"watch_reprobe_after_restart_ok", &fails);
        Check([[watch diagnostics][@"selection_reason"] isEqualToString:@"reprobed_after_restart"], @"watch_restart_reason", &fails);

        // Simulate stub loss after 5 empty trees when probe fails.
        client.probeAlive = NO;
        PGStubTreeVerdict v = PGStubTreeKeep;
        for (int i = 0; i < 5; i++) {
            v = [watch noteTree:@[] busy:NO];
        }
        Check(v == PGStubTreeLost && !watch.alive, @"watch_lost_after_5_empty", &fails);

        // Immediate reconnect blocked by cooldown.
        client.probeAlive = YES;
        Check(![watch attemptReconnectIfEligible], @"reconnect_respects_cooldown", &fails);
        usleep(70000);
        Check([watch attemptReconnectIfEligible] && watch.alive, @"reconnect_succeeds_after_cooldown", &fails);
        Check([[watch diagnostics][@"selection_reason"] isEqualToString:@"reconnected"], @"reconnect_reason", &fails);

        // 2. Stub heterogeneous WebView/Flutter/Metal canvas vs ordinary native Stub screen.
        CGSize screen = CGSizeMake(390, 844);
        PGElementNode *web = [PGElementNode new];
        web.type = @"WebView";
        web.rawType = @"WKWebView";
        web.visible = YES;
        web.rect = (PGElementRect){0, 88, 390, 680};

        NSString *reason = nil;
        Check([PGScreenOCR shouldTriggerForSource:@"stub" nodes:@[web] screenSize:screen triggerReason:&reason], @"ocr_triggers_for_stub_webview", &fails);
        Check([reason isEqualToString:@"stub_heterogeneous_canvas"], @"ocr_reason_stub_canvas", &fails);

        CGRect canvasRect = [PGBlindGridFallback semiBlindContentRectForSource:@"stub" nodes:@[web] ocrAddedNodes:0 screenSize:screen];
        Check(!CGRectIsEmpty(canvasRect), @"blind_grid_triggers_for_stub_webview", &fails);

        // Native Stub screen with ordinary labeled buttons must NOT trigger OCR or BlindGrid.
        PGElementNode *btn1 = [PGElementNode new];
        btn1.type = @"Button"; btn1.rawType = @"UIButton"; btn1.visible = YES; btn1.clickable = YES; btn1.label = @"Home";
        btn1.rect = (PGElementRect){40, 220, 120, 44};
        PGElementNode *btn2 = [PGElementNode new];
        btn2.type = @"Button"; btn2.rawType = @"UIButton"; btn2.visible = YES; btn2.clickable = YES; btn2.label = @"Settings";
        btn2.rect = (PGElementRect){40, 300, 120, 44};
        reason = nil;
        Check(![PGScreenOCR shouldTriggerForSource:@"stub" nodes:@[btn1, btn2] screenSize:screen triggerReason:&reason], @"ocr_skips_native_stub", &fails);
        Check(CGRectIsEmpty([PGBlindGridFallback semiBlindContentRectForSource:@"stub" nodes:@[btn1, btn2] ocrAddedNodes:0 screenSize:screen]), @"blind_grid_skips_native_stub", &fails);

        // 3. PGElementNode parses role + raw_type and preserves legacy type-only nodes.
        NSArray<PGElementNode *> *parsed = [PGElementNode nodesFromResult:@[
            @{@"elem_info": @{@"type": @"Button", @"role": @"Button", @"raw_type": @"UIButton", @"visible": @YES, @"clickable": @YES, @"rect": @{@"left": @10, @"top": @20, @"width": @80, @"height": @40}}, @"children": @[]},
            @{@"elem_info": @{@"type": @"UIButton", @"visible": @YES, @"clickable": @YES, @"rect": @{@"left": @10, @"top": @80, @"width": @80, @"height": @40}}, @"children": @[]}
        ]];
        Check(parsed.count == 2, @"parsed_two_nodes", &fails);
        Check([parsed[0].type isEqualToString:@"Button"] && [parsed[0].rawType isEqualToString:@"UIButton"], @"parsed_v2_role_and_raw_type", &fails);
        Check([parsed[1].type isEqualToString:@"UIButton"] && [parsed[1].rawType isEqualToString:@""], @"parsed_legacy_type_preserved", &fails);

        return fails ? 1 : 0;
    }
}
'''


def _compile_and_run(source_code, extra_sources, include_dirs, frameworks=("Foundation", "CoreGraphics")):
    with tempfile.TemporaryDirectory(prefix="pg-stub-v2-test-", dir="/private/tmp") as tmp:
        tmp_path = Path(tmp)
        modules = tmp_path / "modules"
        main_m = tmp_path / "main.m"
        binary = tmp_path / "test-bin"
        main_m.write_text(source_code, encoding="utf-8")
        env = dict(os.environ, CLANG_MODULE_CACHE_PATH=str(modules), MODULE_CACHE_DIR=str(modules))
        env.pop("SDKROOT", None)
        env.pop("MACOSX_DEPLOYMENT_TARGET", None)
        cmd = [
            "xcrun", "--sdk", "macosx", "clang",
            "-fobjc-arc", "-fblocks", "-fmodules",
            f"-fmodules-cache-path={modules}",
            "-Wall", "-Wextra", "-Wno-unused-parameter",
        ]
        for fw in frameworks:
            cmd += ["-framework", fw]
        for inc in include_dirs:
            cmd += ["-I", str(inc)]
        cmd += [str(s) for s in extra_sources] + [str(main_m), "-o", str(binary)]
        compiled = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=120, env=env)
        if compiled.returncode != 0:
            raise AssertionError(f"Compile failed:\n{compiled.stderr}\n{compiled.stdout}")
        ran = subprocess.run([str(binary)], cwd=ROOT, capture_output=True, text=True, timeout=30, env=env)
        if ran.returncode != 0:
            raise AssertionError(f"Native test failed (rc={ran.returncode}):\n{ran.stderr}\n{ran.stdout}")


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS Apple clang")
class StubNativeV2Tests(unittest.TestCase):
    def test_pg_stub_server_http_and_concurrency(self):
        _compile_and_run(
            SERVER_TEST_MAIN,
            [STUB / "transport/PGStubServer.m"],
            [STUB / "transport"],
        )

    def test_pg_stub_view_extractor_and_keyboard_and_swiftui(self):
        _compile_and_run(
            EXTRACTOR_TEST_MAIN,
            [
                STUB / "screen/PGStubHitTest.m",
                STUB / "screen/PGStubViewExtractor.m",
                STUB / "screen/PGStubLeakTracker.m",
                STUB / "screen/PGStubTreeBuilder.m",
                STUB / "network/PGStubNetWatch.m",
                STUB_NATIVE / "PGFakeUIKit.m",
                STUB / "stub.m",
                STUB_NATIVE / "PGFakeServices.m",
            ],
            [STUB_NATIVE, STUB / "screen", STUB / "transport", STUB / "network", STUB],
        )

    def test_stub_watch_resilience_and_heterogeneous_visual_fallback(self):
        _compile_and_run(
            WATCH_AND_FALLBACK_TEST_MAIN,
            [
                BEHAVIOR / "screen/PGStubClient.m",
                RUNNER / "screen/PGStubWatch.m",
                BEHAVIOR / "screen/PGElementTree.m",
                BEHAVIOR / "screen/PGElementGeometry.m",
                BEHAVIOR / "screen/PGHitTestEvidence.m",
                BEHAVIOR / "screen/PGVisibilityEvidence.m",
                BEHAVIOR / "screen/PGNodeOwnership.m",
                BEHAVIOR / "screen/PGTreeIntegrity.m",
                BEHAVIOR / "screen/PGVisualControlEvidence.m",
                BEHAVIOR / "screen/PGOverlayRules.m",
                BEHAVIOR / "session/PGLexicon.m",
                BEHAVIOR / "operate/PGOperate.m",
                BEHAVIOR / "operate/PGActionSafety.m",
                RUNNER / "screen/PGScreenOCR.m",
                RUNNER / "screen/PGBlindGridFallback.m",
            ],
            [
                BEHAVIOR / "screen",
                BEHAVIOR / "session",
                BEHAVIOR / "operate",
                RUNNER / "screen",
                RUNNER / "record",
            ],
            frameworks=("Foundation", "CoreGraphics", "Vision"),
        )


class StubHostToolsTests(unittest.TestCase):
    def test_perf_write_report_pure_stub_events(self):
        with tempfile.TemporaryDirectory(prefix="pg-stub-perf-") as tmp:
            events_path = Path(tmp) / perf.EVENTS_FILE
            events = [
                {"event_type": "action_start", "timestamp": "2026-12-10T01:00:00Z", "action": {"type": "CLICK", "target": "Home"}},
                {"event_type": "perf", "timestamp": "2026-12-10T01:00:01Z", "perf": {
                    "footprint_bytes": 60 * 1048576, "cpu_percent": 14.5, "threads": 12,
                    "main_max_ms": 40, "main_slow": 0, "memory_warnings": 0,
                    "thermal_state": "nominal", "fps": 59.8, "low_fps_frames": 0,
                }},
                {"event_type": "action_start", "timestamp": "2026-12-10T01:00:40Z", "action": {"type": "CLICK", "target": "Feed"}},
                {"event_type": "perf", "timestamp": "2026-12-10T01:00:45Z", "perf": {
                    "footprint_bytes": 92 * 1048576, "cpu_percent": 42.0, "threads": 18,
                    "main_max_ms": 320, "main_slow": 1, "memory_warnings": 1,
                    "thermal_state": "fair", "fps": 26.5, "low_fps_frames": 4,
                }},
            ]
            events_path.write_text("\n".join(json.dumps(e) for e in events) + "\n", encoding="utf-8")

            line = perf.write_report(tmp)
            self.assertTrue(line.startswith("perf report success "), line)
            report_text = (Path(tmp) / perf.REPORT_FILE).read_text(encoding="utf-8")
            self.assertIn("插桩性能采样（共 2 次", report_text)
            self.assertIn("内存峰值 92.0 MiB", report_text)
            self.assertIn("CPU 均值", report_text)
            self.assertIn("FPS（插桩）：均值", report_text)
            self.assertIn("低帧（<30 FPS）4 帧", report_text)
            self.assertIn("320 ms", report_text)
            self.assertIn("内存警告（插桩）", report_text)
            self.assertIn("设备温度偏高（插桩）", report_text)

    def test_probe_stub_single_launch_on_free_port_and_simulator_direct(self):
        v2_info = {
            "bundle_id": "com.example.demo",
            "name": "Demo",
            "version": "1.0",
            "protocol_version": 2,
            "source_capabilities": {"hit_test_version": 1, "diagnostics_version": 1},
            "features": {"zero_dependency_http": True, "swiftui_elements": True, "fps_perf": True},
        }
        # Simulator direct probe: free port -> launches ONCE with stubPort, no iproxy!
        answers = iter([False, True])
        with mock.patch.object(core, "is_simulator", return_value=True), \
             mock.patch.object(core, "stub_answers", side_effect=lambda _p: next(answers)), \
             mock.patch.object(core, "stub_owner", return_value=v2_info), \
             mock.patch.object(core, "launch_app") as launch_mock:
            result = core.probe_stub("SIM-UDID-1", "com.example.demo", 9797)
        self.assertEqual(launch_mock.call_count, 1)
        self.assertEqual(launch_mock.call_args[0][2], {"stubPort": "9797"})
        self.assertEqual(result["state"], "ok")
        self.assertTrue(result["usable"])
        self.assertEqual(result["capabilities"]["protocol_version"], 2)
        self.assertTrue(result["capabilities"]["swiftui_elements"])
        self.assertIn("零依赖HTTP", result["message"])
        self.assertIn("FPS", result["message"])

        # Already running target app on port -> ZERO launches!
        with mock.patch.object(core, "is_simulator", return_value=True), \
             mock.patch.object(core, "stub_answers", return_value=True), \
             mock.patch.object(core, "stub_owner", return_value=v2_info), \
             mock.patch.object(core, "launch_app") as launch_mock:
            result2 = core.probe_stub("SIM-UDID-1", "com.example.demo", 9797)
        self.assertEqual(launch_mock.call_count, 0)
        self.assertEqual(result2["state"], "ok")

    def test_diagnose_run_log_extracts_stub_diagnostics(self):
        with tempfile.TemporaryDirectory(prefix="pg-stub-diag-") as tmp:
            events_path = Path(tmp) / "peregrine-events.jsonl"
            rows = [
                {"event_type": "observation_source", "source": "stub", "source_probe": {"requests": 20, "target": 12, "blocked": 4, "truncated": False}},
                {"event_type": "observation_source", "source": "stub", "source_probe": {"requests": 20, "target": 10, "blocked": 4, "truncated": True}},
            ]
            events_path.write_text("\n".join(json.dumps(r) for r in rows) + "\n", encoding="utf-8")
            diag = core.diagnose_run_log("", events_path=str(events_path))
            stub_diag = diag.get("stub_diagnostics")
            self.assertIsNotNone(stub_diag)
            self.assertEqual(stub_diag["observations"], 2)
            self.assertEqual(stub_diag["truncated"], 1)
            self.assertEqual(stub_diag["hit_test_requests"], 40)
            self.assertEqual(stub_diag["hit_test_known"], 30)
            self.assertAlmostEqual(stub_diag["hit_test_rate"], 0.75, places=3)


if __name__ == "__main__":
    unittest.main(verbosity=2)
