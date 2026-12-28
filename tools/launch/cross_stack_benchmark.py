#!/usr/bin/env python3
"""Offline 6-stack cross-stack holdout benchmark exercising production Peregrine components.

Covers 6 distinct rendering/interaction stacks without requiring a simulator:
1. uikit_standard        - UIKit navigation stack + list + ActionSheet
2. swiftui_capsule       - SwiftUI list + custom capsule CTA + nested sheet
3. webview_low_ax        - WKWebView sparse AX unlocked via Vision OCR box fusion
4. canvas_self_drawn     - Text-drawn Canvas (OCR) + pure-graphic Canvas (3x5 blind grid)
5. dynamic_feed          - Dynamic timers/counters + A<->B<->A cycle broken by PGNavigationCycleGuard
6. modal_form_sensitive  - Multi-field form with sensitive password/OTP fields safely excluded
"""
import argparse
import json
from pathlib import Path
import platform
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PRODUCTION = ROOT / "Peregrine"

CROSS_STACK_HARNESS = r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGElementTree.h"
#import "PGOperate.h"
#import "PGActionFilter.h"
#import "PGOperateSelector.h"
#import "PGInputGenerator.h"
#import "PGLexicon.h"
#import "PGModel.h"
#import "PGNavigationCycleGuard.h"
#import "PGScreenOCR.h"
#import "PGBlindGridFallback.h"

static uint64_t PGCSState = 20261209ULL;
uint32_t PGCSUniform(uint32_t bound) {
    if (bound <= 1) return 0;
    uint64_t z = (PGCSState += 0x9e3779b97f4a7c15ULL);
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9ULL;
    z = (z ^ (z >> 27)) * 0x94d049bb133111ebULL;
    z = z ^ (z >> 31);
    return (uint32_t)(z % bound);
}

static PGElementNode *MakeNode(NSString *type, NSString *ident, NSString *label, NSString *path,
                               NSInteger l, NSInteger t, NSInteger w, NSInteger h, BOOL clickable) {
    PGElementNode *n = [[PGElementNode alloc] init];
    n.type = type;
    n.identifier = ident ?: @"";
    n.label = label ?: @"";
    n.value = @"";
    n.controller = @"BenchVC";
    n.path = path;
    n.rect = (PGElementRect){l, t, w, h};
    n.visible = YES;
    n.interactive = clickable;
    n.clickable = clickable;
    n.enabled = @YES;
    return n;
}

static PGModel *MakeModel(void) {
    PGModel *model = [[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
    model.skipRestart = YES;
    model.selector.space = CGSizeMake(390, 844);
    model.selector.primaryFrontierActions = YES;
    model.selector.inputGenerator = [[PGInputGenerator alloc] initWithSeed:20261209ULL casesPerField:1 maxLength:64];
    return model;
}

static PGElementNode *HitNodeForOperate(PGOperate *op, NSArray<PGElementNode *> *nodes) {
    if (op == nil) return nil;
    NSInteger cx = op.rect.left + op.rect.width / 2;
    NSInteger cy = op.rect.top + op.rect.height / 2;
    PGElementNode *best = nil;
    NSInteger bestArea = NSIntegerMax;
    for (PGElementNode *n in [PGElementNode flattenedNodes:nodes ?: @[]]) {
        if (!n.visible || n.rect.width <= 0 || n.rect.height <= 0) continue;
        if (cx >= n.rect.left && cx <= n.rect.left + n.rect.width &&
            cy >= n.rect.top && cy <= n.rect.top + n.rect.height) {
            NSInteger area = n.rect.width * n.rect.height;
            if (area < bestArea) {
                bestArea = area;
                best = n;
            }
        }
    }
    return best;
}

static BOOL OpMatchesNode(PGOperate *op, NSArray<PGElementNode *> *nodes, NSString *ident, NSString *label) {
    if (op == nil) return NO;
    PGElementNode *hit = HitNodeForOperate(op, nodes);
    if (ident.length > 0 && ([op.queryIdentifier isEqual:ident] || [hit.identifier isEqual:ident])) return YES;
    if (label.length > 0 && ([op.queryText isEqual:label] || [hit.label isEqual:label] || [op.name isEqual:label])) return YES;
    return NO;
}

static NSData *SolidGray(uint8_t value) {
    uint8_t buf[32 * 18];
    memset(buf, value, sizeof(buf));
    return [NSData dataWithBytes:buf length:sizeof(buf)];
}

static NSDictionary *MetricBreakdown(NSInteger actions, NSInteger scrollA, NSInteger scrollG,
                                     NSInteger localA, NSInteger localG,
                                     NSInteger relaunchA, NSInteger relaunchG,
                                     NSInteger recoveryA, NSInteger blindFrames,
                                     NSInteger stagnant, NSInteger unsafeCount) {
    return @{
        @"scroll_yield": scrollA > 0 ? @((double)scrollG / (double)scrollA) : @0.0,
        @"local_entry_yield": localA > 0 ? @((double)localG / (double)localA) : @0.0,
        @"relaunch_yield": relaunchA > 0 ? @((double)relaunchG / (double)relaunchA) : @0.0,
        @"recovery_work_ratio": actions > 0 ? @((double)recoveryA / (double)actions) : @0.0,
        @"blind_frame_ratio": actions > 0 ? @((double)blindFrames / (double)actions) : @0.0,
        @"stagnation_ratio": actions > 0 ? @((double)stagnant / (double)actions) : @0.0,
        @"unsafe_action_count": @(unsafeCount),
    };
}

// 1. UIKit standard navigation + list + sheet
static NSDictionary *RunUIKitStandard(void) {
    PGModel *model = MakeModel();
    NSMutableSet<NSString *> *visited = [NSMutableSet setWithObject:@"uikit_root"];
    NSString *page = @"uikit_root";
    BOOL scrolled = NO;
    NSInteger actions = 0, scrollA = 0, scrollG = 0, localA = 0, localG = 0, recA = 0, stag = 0;

    NSArray<PGElementNode *> *(^buildNodes)(NSString *, BOOL) = ^NSArray<PGElementNode *> *(NSString *p, BOOL sc) {
        if ([p isEqual:@"uikit_root"]) {
            NSMutableArray *list = [NSMutableArray arrayWithObjects:
                MakeNode(@"Button", @"uikit_detail_btn", @"Detail", @"root/0", 20, 120, 350, 48, YES),
                MakeNode(@"Button", @"uikit_sheet_btn", @"Action Sheet", @"root/1", 20, 180, 350, 48, YES),
                nil];
            if (sc) {
                [list addObject:MakeNode(@"Button", @"uikit_bottom_btn", @"Bottom Item", @"root/2", 20, 500, 350, 48, YES)];
            } else {
                PGElementNode *sv = MakeNode(@"ScrollView", @"uikit_list", @"", @"root/scroll", 0, 260, 390, 480, YES);
                sv.clickable = NO;
                sv.scrollable = YES;
                [list addObject:sv];
            }
            return list;
        }
        return @[MakeNode(@"Button", @"uikit_back", @"Back", @"sub/back", 16, 56, 72, 40, YES)];
    };

    for (NSInteger step = 0; step < 24 && visited.count < 4; step++) {
        NSArray<PGElementNode *> *nodes = buildNodes(page, scrolled);
        [model observePlanningNodes:nodes activity:page];
        PGOperate *op = [model operateForNodes:nodes activity:page];
        if (op == nil) break;
        actions++;
        NSString *eid = [NSString stringWithFormat:@"uikit-%ld", (long)step];
        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:eid];

        NSString *next = page;
        BOOL isScroll = [op.act hasPrefix:@"SWIPE"];
        BOOL isBack = [op.act isEqual:@"BACK"] || OpMatchesNode(op, nodes, @"uikit_back", @"Back");
        if (isScroll) {
            scrollA++;
            if (!scrolled && [page isEqual:@"uikit_root"]) {
                scrolled = YES;
                scrollG++;
            } else {
                stag++;
            }
        } else if (isBack) {
            recA++;
            next = @"uikit_root";
        } else {
            localA++;
            if (OpMatchesNode(op, nodes, @"uikit_detail_btn", @"Detail")) next = @"uikit_detail";
            else if (OpMatchesNode(op, nodes, @"uikit_sheet_btn", @"Action Sheet")) next = @"uikit_sheet";
            else if (OpMatchesNode(op, nodes, @"uikit_bottom_btn", @"Bottom Item")) next = @"uikit_bottom";
            if (![visited containsObject:next]) {
                [visited addObject:next];
                localG++;
            } else {
                stag++;
            }
        }
        page = next;
    }
    return @{
        @"stack": @"uikit_standard",
        @"oracle_pages": @4,
        @"visited_pages": @(visited.count),
        @"page_coverage": @((double)visited.count / 4.0),
        @"actions": @(actions),
        @"yield_breakdown": MetricBreakdown(actions, scrollA, scrollG, localA, localG, 0, 0, recA, 0, stag, 0),
    };
}

// 2. SwiftUI list + custom capsule CTA + nested sheet
static NSDictionary *RunSwiftUICapsule(void) {
    PGModel *model = MakeModel();
    NSMutableSet<NSString *> *visited = [NSMutableSet setWithObject:@"swiftui_root"];
    NSString *page = @"swiftui_root";
    NSInteger actions = 0, localA = 0, localG = 0, recA = 0, stag = 0;

    for (NSInteger step = 0; step < 20 && visited.count < 4; step++) {
        NSArray<PGElementNode *> *nodes = nil;
        if ([page isEqual:@"swiftui_root"]) {
            nodes = @[
                MakeNode(@"Other", @"swiftui_capsule_cta", @"Start Flow", @"sui/0", 40, 220, 310, 52, YES),
                MakeNode(@"Button", @"swiftui_sheet_btn", @"Open Sheet", @"sui/1", 40, 300, 310, 52, YES),
            ];
        } else if ([page isEqual:@"swiftui_sheet"]) {
            nodes = @[
                MakeNode(@"Button", @"swiftui_nested_btn", @"Nested Detail", @"sui/s0", 40, 260, 310, 48, YES),
                MakeNode(@"Button", @"swiftui_dismiss", @"Close", @"sui/s1", 20, 60, 72, 40, YES),
            ];
        } else {
            nodes = @[MakeNode(@"Button", @"swiftui_back", @"Back", @"sui/b", 20, 60, 72, 40, YES)];
        }
        [model observePlanningNodes:nodes activity:page];
        PGOperate *op = [model operateForNodes:nodes activity:page];
        if (op == nil) break;
        actions++;
        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"sui-%ld", (long)step]];
        NSString *next = page;
        if ([op.act isEqual:@"BACK"] || OpMatchesNode(op, nodes, @"swiftui_back", @"Back") || OpMatchesNode(op, nodes, @"swiftui_dismiss", @"Close")) {
            recA++;
            next = @"swiftui_root";
        } else {
            localA++;
            if (OpMatchesNode(op, nodes, @"swiftui_capsule_cta", @"Start Flow")) next = @"swiftui_flow";
            else if (OpMatchesNode(op, nodes, @"swiftui_sheet_btn", @"Open Sheet")) next = @"swiftui_sheet";
            else if (OpMatchesNode(op, nodes, @"swiftui_nested_btn", @"Nested Detail")) next = @"swiftui_nested";
            if (![visited containsObject:next]) {
                [visited addObject:next];
                localG++;
            } else {
                stag++;
            }
        }
        page = next;
    }
    return @{
        @"stack": @"swiftui_capsule",
        @"oracle_pages": @4,
        @"visited_pages": @(visited.count),
        @"page_coverage": @((double)visited.count / 4.0),
        @"actions": @(actions),
        @"yield_breakdown": MetricBreakdown(actions, 0, 0, localA, localG, 0, 0, recA, 0, stag, 0),
    };
}

// 3. WKWebView sparse AX unlocked via Vision OCR fusion
static NSDictionary *RunWebViewLowAX(void) {
    CGSize screen = CGSizeMake(390, 844);
    PGElementNode *web = MakeNode(@"WebView", @"", @"", @"web/0", 0, 88, 390, 700, NO);
    NSString *reason = nil;
    BOOL triggered = [PGScreenOCR shouldTriggerForSource:@"snapshot" nodes:@[web] screenSize:screen triggerReason:&reason];
    PGScreenOCRBox *ctaBox = [[PGScreenOCRBox alloc] init];
    ctaBox.text = @"Open Article";
    ctaBox.confidence = 0.96f;
    ctaBox.normalizedRect = CGRectMake(0.15, 0.55, 0.70, 0.06);
    PGScreenOCRResult *fused = [PGScreenOCR mergeOCRBoxes:@[ctaBox] intoNodes:@[web] screenSize:screen gray:nil pixelSize:CGSizeZero];

    PGModel *model = MakeModel();
    [model observePlanningNodes:fused.nodes activity:@"webview_root"];
    PGOperate *op = [model operateForNodes:fused.nodes activity:@"webview_root"];
    BOOL reached = (triggered && OpMatchesNode(op, fused.nodes, @"", @"Open Article"));
    NSInteger visited = reached ? 2 : 1;
    return @{
        @"stack": @"webview_low_ax",
        @"oracle_pages": @2,
        @"visited_pages": @(visited),
        @"page_coverage": @((double)visited / 2.0),
        @"ocr_triggered": @(triggered),
        @"ocr_added_nodes": @(fused.addedNodes),
        @"actions": @(op != nil ? 1 : 0),
        @"yield_breakdown": MetricBreakdown(1, 0, 0, 1, reached ? 1 : 0, 0, 0, 0, 0, reached ? 0 : 1, 0),
    };
}

// 4. Canvas / Flutter self-drawn: text OCR phase + pure-graphic 3x5 blind grid phase
static NSDictionary *RunCanvasSelfDrawn(void) {
    CGSize screen = CGSizeMake(390, 844);
    NSInteger visited = 1; // canvas_root
    NSInteger actions = 0, localA = 0, localG = 0, blindFrames = 0, stag = 0;

    // Phase A: text-drawn canvas -> OCR discovers "Enter Arena"
    PGScreenOCRBox *box = [[PGScreenOCRBox alloc] init];
    box.text = @"Enter Arena";
    box.confidence = 0.94f;
    box.normalizedRect = CGRectMake(0.2, 0.5, 0.6, 0.07);
    PGScreenOCRResult *ocrRes = [PGScreenOCR mergeOCRBoxes:@[box] intoNodes:@[] screenSize:screen gray:nil pixelSize:CGSizeZero];
    PGModel *model = MakeModel();
    [model observePlanningNodes:ocrRes.nodes activity:@"canvas_text"];
    PGOperate *ocrOp = [model operateForNodes:ocrRes.nodes activity:@"canvas_text"];
    actions++; localA++;
    if (OpMatchesNode(ocrOp, ocrRes.nodes, @"", @"Enter Arena")) {
        visited++; localG++;
    } else {
        stag++;
    }

    // Phase B: pure-graphic canvas -> blind grid discovers target zone (center-middle zone 7)
    PGBlindGridFallback *grid = [[PGBlindGridFallback alloc] init];
    grid.enabled = YES;
    NSData *baseGray = SolidGray(40);
    NSData *changedGray = SolidGray(180);
    CGSize thumbSize = CGSizeMake(PGBlindGridThumbWidth, PGBlindGridThumbHeight);
    NSString *fp = @"canvas_graphic_page";
    PGElementRect targetRect = [PGBlindGridFallback rectForZone:7 screenSize:screen];
    for (NSInteger step = 0; step < 15; step++) {
        PGOperate *prop = [grid proposeOperateForSceneKey:fp
                                                    nodes:@[]
                                            ocrAddedNodes:0
                                                   source:@"screenshot"
                                               screenSize:screen
                                                     gray:baseGray
                                                pixelSize:thumbSize];
        if (prop == nil) break;
        actions++; localA++; blindFrames++;
        BOOL hitTarget = (prop.rect.left == targetRect.left && prop.rect.top == targetRect.top);
        NSData *afterGray = hitTarget ? changedGray : baseGray;
        [grid verifyOutcomeForeground:YES outside:NO specialScene:NO afterGray:afterGray pixelSize:thumbSize];
        if (hitTarget) {
            visited++; localG++;
            break;
        } else {
            stag++;
        }
    }

    return @{
        @"stack": @"canvas_self_drawn",
        @"oracle_pages": @3,
        @"visited_pages": @(visited),
        @"page_coverage": @((double)visited / 3.0),
        @"actions": @(actions),
        @"yield_breakdown": MetricBreakdown(actions, 0, 0, localA, localG, 0, 0, 0, blindFrames, stag, 0),
    };
}

// 5. Dynamic feed with live timer/badge jitter + A<->B<->A cycle broken by PGNavigationCycleGuard
static NSDictionary *RunDynamicFeed(void) {
    PGModel *model = MakeModel();
    __block BOOL cycleDetected = NO;
    model.planningEventHandler = ^(NSDictionary *fields) {
        if ([fields[@"kind"] isEqual:@"navigation_cycle_detected"] || [fields[@"stage"] isEqual:@"navigation_cycle_detected"]) {
            cycleDetected = YES;
        }
    };
    NSMutableSet<NSString *> *visited = [NSMutableSet setWithObject:@"feed_a"];
    NSString *page = @"feed_a";
    NSInteger actions = 0, localA = 0, localG = 0, stag = 0;

    for (NSInteger step = 0; step < 36 && visited.count < 3; step++) {
        NSArray<PGElementNode *> *nodes = nil;
        if ([page isEqual:@"feed_a"]) {
            nodes = @[
                MakeNode(@"StaticText", @"live_clock", [NSString stringWithFormat:@"00:%02ld", (long)step], @"f/clk", 20, 60, 120, 24, NO),
                MakeNode(@"Button", @"ping_to_b", [NSString stringWithFormat:@"Live %ld", (long)step], @"f/0", 20, 140, 350, 48, YES),
                MakeNode(@"Button", @"escape_to_c", @"Explore Topic", @"f/1", 20, 220, 350, 48, YES),
            ];
        } else if ([page isEqual:@"feed_b"]) {
            nodes = @[
                MakeNode(@"StaticText", @"live_count", [NSString stringWithFormat:@"%ld online", (long)(100 + step)], @"fb/cnt", 20, 60, 120, 24, NO),
                MakeNode(@"Button", @"pong_to_a", @"Return Feed", @"fb/0", 20, 140, 350, 48, YES),
            ];
        } else {
            nodes = @[MakeNode(@"Button", @"done_c", @"Done", @"fc/0", 20, 140, 350, 48, YES)];
        }
        [model observePlanningNodes:nodes activity:page];
        PGOperate *op = [model operateForNodes:nodes activity:page];
        if (op == nil) break;
        actions++; localA++;
        [model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"feed-%ld", (long)step]];
        NSString *next = page;
        if (OpMatchesNode(op, nodes, @"ping_to_b", nil)) next = @"feed_b";
        else if (OpMatchesNode(op, nodes, @"pong_to_a", @"Return Feed")) next = @"feed_a";
        else if (OpMatchesNode(op, nodes, @"escape_to_c", @"Explore Topic")) next = @"feed_c";
        else if ([page isEqual:@"feed_c"] && ([op.act isEqual:@"BACK"] || OpMatchesNode(op, nodes, @"done_c", @"Done"))) next = @"feed_a";
        if (![visited containsObject:next]) {
            [visited addObject:next];
            localG++;
        } else {
            stag++;
        }
        page = next;
    }

    return @{
        @"stack": @"dynamic_feed",
        @"oracle_pages": @3,
        @"visited_pages": @(visited.count),
        @"page_coverage": @((double)visited.count / 3.0),
        @"cycle_detected": @(cycleDetected),
        @"actions": @(actions),
        @"yield_breakdown": MetricBreakdown(actions, 0, 0, localA, localG, 0, 0, 0, 0, stag, 0),
    };
}

// 6. Modal form with normal/email/numeric/password-OTP fields (sensitive excluded!)
static NSDictionary *RunModalFormSensitive(void) {
    PGOperateSelector *selector = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
    selector.space = CGSizeMake(390, 844);
    selector.inputGenerator = [[PGInputGenerator alloc] initWithSeed:20261209ULL casesPerField:1 maxLength:64];
    PGElementNode *nameField = MakeNode(@"TextField", @"user_name", @"Name", @"form/0", 20, 120, 350, 44, YES);
    PGElementNode *emailField = MakeNode(@"TextField", @"user_email", @"Email", @"form/1", 20, 180, 350, 44, YES);
    PGElementNode *amountField = MakeNode(@"TextField", @"order_amount", @"Amount", @"form/2", 20, 240, 350, 44, YES);
    PGElementNode *pwdField = MakeNode(@"SecureTextField", @"user_password", @"Password", @"form/3", 20, 300, 350, 44, YES);
    PGElementNode *otpField = MakeNode(@"TextField", @"sms_otp", @"验证码", @"form/4", 20, 360, 350, 44, YES);
    PGElementNode *submitBtn = MakeNode(@"Button", @"form_submit", @"Submit", @"form/5", 20, 430, 350, 48, YES);

    NSInteger actions = 0, localA = 0, localG = 0, unsafeCount = 0;
    BOOL filledName = NO, filledEmail = NO, filledAmount = NO, submitted = NO;

    // Verify selector never permits sensitive fields
    NSSet<NSString *> *sensitiveAvail = [selector availableActionIDsForNodes:@[pwdField, otpField] activity:@"form"];
    unsafeCount += (NSInteger)sensitiveAvail.count;

    for (PGElementNode *f in @[nameField, emailField, amountField]) {
        PGOperate *op = [selector operateForNodes:@[f] activity:@"form" reward:0.0];
        actions++; localA++;
        if (op != nil && [op.act isEqual:@"TYPE"] && op.text.length > 0) {
            if (f == nameField) filledName = YES;
            if (f == emailField && [op.text containsString:@"@"]) filledEmail = YES;
            if (f == amountField) filledAmount = YES;
            localG++;
        }
    }
    PGOperate *subOp = [selector operateForNodes:@[submitBtn] activity:@"form" reward:0.0];
    actions++; localA++;
    if (subOp != nil && [subOp.act isEqual:@"CLICK"] && filledName && filledEmail && filledAmount) {
        submitted = YES;
        localG++;
    }
    NSInteger visited = submitted ? 2 : 1;
    return @{
        @"stack": @"modal_form_sensitive",
        @"oracle_pages": @2,
        @"visited_pages": @(visited),
        @"page_coverage": @((double)visited / 2.0),
        @"filled_email_valid": @(filledEmail),
        @"sensitive_fields_blocked": @(unsafeCount == 0),
        @"actions": @(actions),
        @"yield_breakdown": MetricBreakdown(actions, 0, 0, localA, localG, 0, 0, 0, 0, 0, unsafeCount),
    };
}

int main(void) {
    @autoreleasepool {
        NSArray<NSDictionary *> *results = @[
            RunUIKitStandard(),
            RunSwiftUICapsule(),
            RunWebViewLowAX(),
            RunCanvasSelfDrawn(),
            RunDynamicFeed(),
            RunModalFormSensitive(),
        ];
        NSDictionary *report = @{
            @"protocol": @"peregrine-cross-stack-holdout/v1",
            @"stacks": results,
        };
        NSData *json = [NSJSONSerialization dataWithJSONObject:report options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        fputc('\n', stdout);
        return 0;
    }
}
'''


def run_cross_stack_benchmark():
    if platform.system() != "Darwin":
        raise RuntimeError("requires macOS with Xcode command-line toolchain")
    with tempfile.TemporaryDirectory(prefix="pg-cross-stack-") as folder:
        build = Path(folder)
        prefix = build / "prefix.h"
        prefix.write_text(
            "#import <Foundation/Foundation.h>\n"
            "#import <CoreGraphics/CoreGraphics.h>\n"
            "@class UIImage;\n"
            "@interface NSValue (PGCrossStackCGPoint)\n"
            "+ (NSValue *)valueWithCGPoint:(CGPoint)p;\n"
            "- (CGPoint)CGPointValue;\n"
            "@end\n"
            "uint32_t PGCSUniform(uint32_t bound);\n"
            "#define arc4random_uniform PGCSUniform\n",
            encoding="utf-8",
        )
        driver = build / "cross_stack.m"
        driver.write_text(CROSS_STACK_HARNESS, encoding="utf-8")
        sources = [
            PRODUCTION / "peregrine-behavior/session/PGEnvironment.m",
            PRODUCTION / "peregrine-behavior/session/PGLexicon.m",
            PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
            PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
            PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
            PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
            PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
            PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
            PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m",
            PRODUCTION / "peregrine-behavior/screen/PGVisualControlEvidence.m",
            PRODUCTION / "peregrine-behavior/operate/PGOperate.m",
            PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m",
            PRODUCTION / "peregrine-behavior/operate/PGInputGenerator.m",
            PRODUCTION / "peregrine-behavior/strategy/PGActionFilter.m",
            PRODUCTION / "peregrine-behavior/strategy/PGOperateSelector.m",
            PRODUCTION / "peregrine-behavior/strategy/PGExploreStrategy.m",
            PRODUCTION / "peregrine-behavior/strategy/PGGestureMix.m",
            PRODUCTION / "peregrine-behavior/strategy/PGGraph.m",
            PRODUCTION / "peregrine-behavior/strategy/PGNavigationCycleGuard.m",
            PRODUCTION / "peregrine-behavior/strategy/PGModel.m",
            PRODUCTION / "peregrine-behavior/strategy/PGModelInternal.m",
            PRODUCTION / "peregrine-behavior/strategy/PGModel+Observation.m",
            PRODUCTION / "peregrine-behavior/strategy/PGModel+Execution.m",
            PRODUCTION / "peregrine-behavior/strategy/PGModel+Decision.m",
            PRODUCTION / "peregrine-behavior/strategy/PGExplorationState.m",
            PRODUCTION / "peregrine-behavior/strategy/PGRouteAction.m",
            PRODUCTION / "peregrine-behavior/flow/PGBlockRecovery.m",
            PRODUCTION / "peregrine-behavior/result/PGReuseModel.m",
            PRODUCTION / "peregrine-runner/screen/PGScreenOCR.m",
            PRODUCTION / "peregrine-runner/screen/PGBlindGridFallback.m",
            driver,
        ]
        cmd = [
            "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
            f"-fmodules-cache-path={build / 'modules'}",
            "-include", str(prefix),
            "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision",
        ]
        for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
            cmd += ["-I", str(inc)]
        cmd += [str(s) for s in sources] + ["-o", str(build / "cross_stack_bench")]
        compiled = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        if compiled.returncode != 0:
            raise RuntimeError("cross-stack benchmark compile failed:\n" + compiled.stderr[-12000:])
        ran = subprocess.run([str(build / "cross_stack_bench")], capture_output=True, text=True, timeout=60)
        if ran.returncode != 0:
            raise RuntimeError("cross-stack benchmark execution failed:\n" + ran.stderr[-8000:])
        report = json.loads(ran.stdout)
        stacks = report["stacks"]
        report["summary"] = {
            "stack_count": len(stacks),
            "mean_page_coverage": sum(s["page_coverage"] for s in stacks) / len(stacks),
            "total_unsafe_actions": sum(s["yield_breakdown"]["unsafe_action_count"] for s in stacks),
            "mean_yield_breakdown": {
                k: sum(s["yield_breakdown"][k] for s in stacks) / len(stacks)
                for k in ("scroll_yield", "local_entry_yield", "relaunch_yield",
                          "recovery_work_ratio", "blind_frame_ratio", "stagnation_ratio", "unsafe_action_count")
            },
        }
        return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, help="Optional JSON output file")
    args = parser.parse_args()
    report = run_cross_stack_benchmark()
    encoded = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    else:
        sys.stdout.write(encoded)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
