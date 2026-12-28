"""Unit tests for M1-1 (PGScreenOCR) and M1-2 (PGBlindGridFallback)."""
import json
from pathlib import Path
import platform
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"


DRIVER = r'''
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGScreenOCR.h"
#import "PGBlindGridFallback.h"
#import "PGVisualFingerprint.h"
#import "PGVisualIconDetector.h"
#import "PGAdVisualClose.h"
#import "PGActionFilter.h"
#import "PGActionSafety.h"

@interface PGEventLog : NSObject
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *captured;
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields;
@end
@implementation PGEventLog
- (instancetype)init { self = [super init]; if (self) _captured = [NSMutableArray array]; return self; }
- (void)recordEventType:(NSString *)type fields:(NSDictionary *)fields {
    NSMutableDictionary *row = [fields mutableCopy] ?: [NSMutableDictionary dictionary];
    row[@"event_type"] = type ?: @"";
    [_captured addObject:row];
}
@end

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"VisualFallbackTestFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *MakeNode(NSString *type, NSString *ident, NSString *label, PGElementRect rect, BOOL clickable) {
    PGElementNode *n = [PGElementNode new];
    n.type = type; n.identifier = ident ?: @""; n.label = label ?: @""; n.value = @"";
    n.controller = @""; n.path = @"0"; n.rect = rect;
    n.visible = YES; n.clickable = clickable; n.interactive = clickable; n.children = @[];
    return n;
}

int main(void) {
    @autoreleasepool {
        NSMutableArray *results = [NSMutableArray array];
        void (^runCase)(NSString *, void (^)(void)) = ^(NSString *name, void (^block)(void)) {
            @try {
                block();
                [results addObject:@{@"name": name, @"passed": @YES}];
            } @catch (NSException *ex) {
                [results addObject:@{@"name": name, @"passed": @NO, @"reason": ex.reason ?: ex.name}];
            }
        };

        runCase(@"ocr_env_switch_defaults_and_disable", ^{
            Check([PGScreenOCR enabledFromEnvironment:@{}], @"default should be enabled");
            Check([PGScreenOCR enabledFromEnvironment:@{@"PEREGRINE_OCR_FALLBACK": @"auto"}], @"auto enables");
            Check(![PGScreenOCR enabledFromEnvironment:@{@"PEREGRINE_OCR_FALLBACK": @"off"}], @"off disables");
            Check(![PGScreenOCR enabledFromEnvironment:@{@"TEST_RUNNER_PEREGRINE_OCR_FALLBACK": @"0"}], @"0 disables");
        });

        runCase(@"ocr_trigger_rules_and_coordinate_mapping", ^{
            CGSize screen = CGSizeMake(390, 844);
            NSString *reason = nil;
            Check(![PGScreenOCR shouldTriggerForSource:@"stub" nodes:@[] screenSize:screen triggerReason:&reason], @"stub never triggers");
            Check(![PGScreenOCR shouldTriggerForSource:@"snapshot-outside" nodes:@[] screenSize:screen triggerReason:&reason], @"outside never triggers");
            Check([PGScreenOCR shouldTriggerForSource:@"screenshot" nodes:@[] screenSize:screen triggerReason:&reason], @"screenshot triggers");
            Check([reason isEqual:@"screenshot_fallback"], @"screenshot reason");

            NSArray *sparse = @[MakeNode(@"Button", @"nav.back", @"Back", (PGElementRect){8, 44, 44, 44}, YES)];
            Check([PGScreenOCR shouldTriggerForSource:@"snapshot" nodes:sparse screenSize:screen triggerReason:&reason], @"sparse snapshot triggers");
            Check([reason isEqual:@"low_semantic_controls"], @"low semantic reason");

            NSArray *rich = @[
                MakeNode(@"Button", @"b1", @"One", (PGElementRect){20, 100, 100, 44}, YES),
                MakeNode(@"Button", @"b2", @"Two", (PGElementRect){140, 100, 100, 44}, YES),
                MakeNode(@"Button", @"b3", @"Three", (PGElementRect){260, 100, 100, 44}, YES)
            ];
            Check(![PGScreenOCR shouldTriggerForSource:@"snapshot" nodes:rich screenSize:screen triggerReason:&reason], @"rich semantics skip OCR");

            // Screens exposing only decorative Images + Cell (e.g. custom onboarding CTAs) must trigger OCR
            NSArray *imagesOnly = @[
                MakeNode(@"Image", @"", @"pic_start_up", (PGElementRect){157, 283, 114, 114}, YES),
                MakeNode(@"Image", @"", @"pic_startup_appname", (PGElementRect){136, 397, 156, 30}, YES),
                MakeNode(@"Image", @"", @"welcome_feature0", (PGElementRect){0, 0, 390, 520}, YES),
                MakeNode(@"Cell", @"", @"", (PGElementRect){0, 0, 390, 700}, YES)
            ];
            Check([PGScreenOCR shouldTriggerForSource:@"snapshot" nodes:imagesOnly screenSize:screen triggerReason:&reason], @"image-only onboarding screen triggers OCR");
            Check([reason isEqual:@"no_native_buttons"], @"no_native_buttons reason");

            // Vision bottom-left (0.1, 0.2, 0.5, 0.1) -> top = (1 - 0.3) * 844 = 591
            PGElementRect pt = [PGScreenOCR pointRectForNormalizedRect:CGRectMake(0.1, 0.2, 0.5, 0.1) screenSize:screen];
            Check(pt.left == 39 && labs(pt.top - 591) <= 1 && pt.width == 195 && labs(pt.height - 84) <= 1, @"Vision->UIKit rect conversion");
        });

        runCase(@"ocr_iou_merge_dedup_safety_and_cache_cooldown", ^{
            CGSize screen = CGSizeMake(390, 844);
            // Existing unlabeled button at (100, 200, 120, 44) -> Vision normalized: x=100/390, y=1-(244/844), w=120/390, h=44/844
            PGElementNode *unlabeled = MakeNode(@"Button", @"", @"", (PGElementRect){100, 200, 120, 44}, YES);
            NSArray *boxes = @[
                // Overlaps unlabeled node (IoU > 0.5) -> merges label without duplicating node
                [PGScreenOCRBox boxWithText:@"Continue" confidence:0.92f normalizedRect:CGRectMake(100.0/390.0, 1.0 - 244.0/844.0, 120.0/390.0, 44.0/844.0)],
                // Uncovered actionable button -> added as ocr-button
                [PGScreenOCRBox boxWithText:@"Explore" confidence:0.88f normalizedRect:CGRectMake(0.2, 0.45, 0.4, 0.05)],
                // Destructive label discovered via OCR -> added with label so PGActionFilter blocks it
                [PGScreenOCRBox boxWithText:@"Delete Account" confidence:0.95f normalizedRect:CGRectMake(0.2, 0.30, 0.4, 0.05)],
                // Low confidence box -> filtered out
                [PGScreenOCRBox boxWithText:@"Noise" confidence:0.30f normalizedRect:CGRectMake(0.2, 0.60, 0.3, 0.04)],
                // Status bar band -> filtered out
                [PGScreenOCRBox boxWithText:@"9:41" confidence:0.99f normalizedRect:CGRectMake(0.05, 0.98, 0.12, 0.018)]
            ];

            __block NSUInteger invokeCount = 0;
            PGScreenOCR *ocr = [[PGScreenOCR alloc] init];
            ocr.enabled = YES;
            ocr.cooldownSteps = 2;
            ocr.recognizer = ^NSArray<PGScreenOCRBox *> *(CGImageRef img) {
                invokeCount += 1;
                return boxes;
            };

            PGScreenOCRResult *first = [ocr augmentNodes:@[unlabeled] source:@"snapshot" image:NULL gray:nil pixelSize:CGSizeZero screenSize:screen fingerprint:777];
            Check(first.triggered && !first.cacheHit, @"first run executes recognizer");
            Check(invokeCount == 1, @"recognizer called once");
            Check(first.mergedLabels == 1, @"merged label onto unlabeled existing node");
            Check(first.addedNodes == 2, @"added Explore and Delete Account");
            Check([first.nodes.firstObject.label isEqual:@"Continue"], @"cloned node received Continue label");
            Check(unlabeled.label.length == 0, @"original caller node not mutated");

            // Verify PGActionFilter lets Explore through and blocks Delete Account!
            PGElementNode *exploreNode = nil, *deleteNode = nil;
            for (PGElementNode *n in first.nodes) {
                if ([n.label isEqual:@"Explore"]) exploreNode = n;
                if ([n.label isEqual:@"Delete Account"]) deleteNode = n;
            }
            Check(exploreNode != nil && [exploreNode.type isEqual:@"ocr-button"], @"Explore is ocr-button");
            Check([PGActionFilter includeNode:exploreNode kind:PGActionFilterEnabled visits:0], @"Explore allowed by ActionFilter");
            Check(deleteNode != nil && ![PGActionFilter includeNode:deleteNode kind:PGActionFilterEnabled visits:0], @"Delete Account blocked by ActionSafety");

            // Same fingerprint hits cache with 0 extra recognizer calls
            PGScreenOCRResult *second = [ocr augmentNodes:@[unlabeled] source:@"snapshot" image:NULL gray:nil pixelSize:CGSizeZero screenSize:screen fingerprint:777];
            Check(second.triggered && second.cacheHit && invokeCount == 1, @"same fingerprint hits cache");

            // Different fingerprint immediately after respects cooldown
            PGScreenOCRResult *cooled = [ocr augmentNodes:@[unlabeled] source:@"snapshot" image:NULL gray:nil pixelSize:CGSizeZero screenSize:screen fingerprint:888];
            Check(!cooled.triggered && [cooled.triggerReason isEqual:@"cooldown"] && invokeCount == 1, @"cooldown skips fresh run");

            // After an executed action, noteActionExecuted clears cooldown so page 2 runs OCR immediately
            [ocr noteActionExecuted];
            PGScreenOCRResult *afterAct = [ocr augmentNodes:@[unlabeled] source:@"snapshot" image:NULL gray:nil pixelSize:CGSizeZero screenSize:screen fingerprint:889];
            Check(afterAct.triggered && !afterAct.cacheHit && invokeCount == 2, @"noteActionExecuted clears cooldown for post-action frame");
        });

        runCase(@"ocr_semantic_categories_error_capture_and_long_text_gating", ^{
            CGSize screen = CGSizeMake(390, 844);
            Check([[PGScreenOCR semanticCategoryForText:@"Network Error - Unable to load"] isEqual:@"error"], @"classifies error");
            Check([[PGScreenOCR semanticCategoryForText:@"Try Again"] isEqual:@"retry"], @"classifies retry");
            Check([[PGScreenOCR semanticCategoryForText:@"Subscribe to Premium"] isEqual:@"paywall"], @"classifies paywall");
            Check([[PGScreenOCR semanticCategoryForText:@"Sign In"] isEqual:@"login"], @"classifies login");

            NSArray<PGScreenOCRBox *> *boxes = @[
                [PGScreenOCRBox boxWithText:@"Something went wrong" confidence:0.95f normalizedRect:CGRectMake(0.1, 0.55, 0.7, 0.04)],
                [PGScreenOCRBox boxWithText:@"Try Again" confidence:0.95f normalizedRect:CGRectMake(0.3, 0.45, 0.4, 0.05)],
                [PGScreenOCRBox boxWithText:@"A descriptive sentence without fill" confidence:0.92f normalizedRect:CGRectMake(0.1, 0.35, 0.8, 0.04)],
                [PGScreenOCRBox boxWithText:@"ShortBtn" confidence:0.91f normalizedRect:CGRectMake(0.2, 0.25, 0.3, 0.05)],
            ];
            PGScreenOCRResult *res = [PGScreenOCR mergeOCRBoxes:boxes intoNodes:@[] screenSize:screen gray:nil pixelSize:CGSizeZero];
            Check(res.errorTexts.count == 1 && [res.errorTexts.firstObject isEqual:@"Something went wrong"], @"captures error surface text");
            Check([res.categoryCounts[@"error"] unsignedIntegerValue] == 1 && [res.categoryCounts[@"retry"] unsignedIntegerValue] == 1, @"records categoryCounts");
            PGElementNode *retryNode = nil, *longProse = nil, *shortBtn = nil;
            for (PGElementNode *n in res.nodes) {
                if ([n.label isEqual:@"Try Again"]) retryNode = n;
                if ([n.label hasPrefix:@"A descriptive sentence"]) longProse = n;
                if ([n.label isEqual:@"ShortBtn"]) shortBtn = n;
            }
            Check(retryNode != nil && retryNode.clickable && [retryNode.type isEqual:@"ocr-button"], @"retry stays clickable ocr-button");
            Check(shortBtn != nil && shortBtn.clickable && [shortBtn.type isEqual:@"ocr-button"], @"short text keeps borderless button recall");
            Check(longProse != nil && !longProse.clickable && [longProse.type isEqual:@"StaticText"], @"uncorroborated long prose stays non-clickable StaticText");
        });

        runCase(@"blind_grid_downsample_delta_and_zone_blocking", ^{
            CGSize screen = CGSizeMake(390, 844);
            NSMutableData *grayA = [NSMutableData dataWithLength:64 * 36];
            NSMutableData *grayB = [NSMutableData dataWithLength:64 * 36];
            memset(grayA.mutableBytes, 80, grayA.length);
            memset(grayB.mutableBytes, 80, grayB.length);

            NSData *thumbA = [PGBlindGridFallback downsampleGray:grayA width:64 height:36];
            NSData *thumbB = [PGBlindGridFallback downsampleGray:grayB width:64 height:36];
            Check(thumbA.length == (NSUInteger)(PGBlindGridThumbWidth * PGBlindGridThumbHeight), @"thumb size 32x18");
            Check([PGBlindGridFallback visualDeltaPermilleBetween:thumbA and:thumbB] == 0, @"identical frames have 0 delta");

            // Change half the screen significantly
            memset((uint8_t *)grayB.mutableBytes, 200, grayB.length / 2);
            thumbB = [PGBlindGridFallback downsampleGray:grayB width:64 height:36];
            NSInteger delta = [PGBlindGridFallback visualDeltaPermilleBetween:thumbA and:thumbB];
            Check(delta >= 450 && delta <= 550, @"half-screen shift yields ~500 permille delta");

            // Activation gating: suppressed when OCR added nodes or semantic interactive node exists
            Check(![PGBlindGridFallback shouldActivateForSource:@"snapshot" nodes:@[] ocrAddedNodes:1 screenSize:screen], @"OCR nodes suppress blind grid");
            PGElementNode *semantic = MakeNode(@"Button", @"ok", @"OK", (PGElementRect){20, 200, 100, 44}, YES);
            Check(![PGBlindGridFallback shouldActivateForSource:@"snapshot" nodes:@[semantic] ocrAddedNodes:0 screenSize:screen], @"semantic control suppresses blind grid");
            Check([PGBlindGridFallback shouldActivateForSource:@"snapshot" nodes:@[] ocrAddedNodes:0 screenSize:screen], @"blank canvas activates blind grid");

            // Outside jump bans zone immediately
            PGBlindGridFallback *grid = [[PGBlindGridFallback alloc] init];
            grid.enabled = YES;
            PGOperate *op1 = [grid proposeOperateForSceneKey:@"GameCanvas" nodes:@[] ocrAddedNodes:0 source:@"snapshot" screenSize:screen gray:grayA pixelSize:CGSizeMake(64, 36)];
            Check(op1 != nil && [op1.name isEqual:@"blind-grid"] && [op1.act isEqual:@"CLICK"], @"proposes first safe zone");
            Check(op1.rect.top >= (NSInteger)(screen.height * 0.12) && op1.rect.left >= (NSInteger)(screen.width * 0.08), @"respects safe touch band");
            [grid verifyOutcomeForeground:YES outside:YES specialScene:NO afterGray:nil pixelSize:CGSizeZero];
            // First zone in permutation order is zone 7
            Check([grid isZone:7 blockedForScene:@"GameCanvas"], @"outside jump blocks zone immediately");

            // 5 consecutive static no-progress steps exhaust static budget and return nil
            for (NSInteger i = 0; i < 5; i++) {
                PGOperate *op = [grid proposeOperateForSceneKey:@"StaticCanvas" nodes:@[] ocrAddedNodes:0 source:@"snapshot" screenSize:screen gray:grayA pixelSize:CGSizeMake(64, 36)];
                Check(op != nil, @"static canvas proposes within 5-step budget");
                [grid verifyOutcomeForeground:YES outside:NO specialScene:NO afterGray:grayA pixelSize:CGSizeMake(64, 36)];
            }
            Check(grid.staticSceneStrikes == 5, @"static strikes reached 5");
            PGOperate *exhausted = [grid proposeOperateForSceneKey:@"StaticCanvas" nodes:@[] ocrAddedNodes:0 source:@"snapshot" screenSize:screen gray:grayA pixelSize:CGSizeMake(64, 36)];
            Check(exhausted == nil, @"exhausted static canvas hands back to recovery ladder");
        });

        runCase(@"visual_fingerprint_cosine_distance_and_cache", ^{
            Check([PGVisualFingerprint enabledFromEnvironment:@{}], @"default enabled");
            Check(![PGVisualFingerprint enabledFromEnvironment:@{@"PEREGRINE_VISUAL_FINGERPRINT": @"0"}], @"0 disables");

            float v1[] = {1.0f, 0.0f, 0.0f, 0.0f};
            float v2[] = {0.98f, 0.199f, 0.0f, 0.0f}; // cos ~ 0.98 -> dist ~ 0.02 (same scene)
            float vMid[] = {0.92f, 0.392f, 0.0f, 0.0f}; // cos ~ 0.92 -> dist ~ 0.08 (3D gameplay motion, distinct)
            float v3[] = {0.0f, 1.0f, 0.0f, 0.0f};    // orthogonal -> dist = 1.0 (new scene)
            NSData *d1 = [NSData dataWithBytes:v1 length:sizeof(v1)];
            NSData *d2 = [NSData dataWithBytes:v2 length:sizeof(v2)];
            NSData *dMid = [NSData dataWithBytes:vMid length:sizeof(vMid)];
            NSData *d3 = [NSData dataWithBytes:v3 length:sizeof(v3)];

            PGVisualFingerprint *fp = [[PGVisualFingerprint alloc] init];
            float distSame = -1.0f, distDiff = -1.0f;
            Check(fp.sameSceneThreshold <= 0.05f, @"default threshold stays tight to prevent 3D game over-clustering");
            Check([fp isSameSceneBetween:d1 and:d2 distance:&distSame] && distSame >= 0.0f && distSame < 0.03f, @"similar vectors are same scene");
            Check(![fp isSameSceneBetween:d1 and:dMid distance:NULL], @"moderate 0.08 motion delta is not collapsed into same scene");
            Check(![fp isSameSceneBetween:d1 and:d3 distance:&distDiff] && distDiff > 0.9f, @"orthogonal vectors are different scene");

            __block NSUInteger calls = 0;
            fp.featureExtractor = ^NSData *(CGImageRef img) { calls++; return d1; };
            BOOL hit = NO; double ms = 0.0;
            NSData *out1 = [fp featureVectorForImage:NULL fingerprint:9001 cacheHit:&hit durationMillis:&ms];
            Check(out1 != nil && !hit && calls == 1, @"first extraction misses cache");
            NSData *out2 = [fp featureVectorForImage:NULL fingerprint:9001 cacheHit:&hit durationMillis:&ms];
            Check(out2 != nil && hit && calls == 1, @"second extraction hits cache");
        });

        runCase(@"visual_icon_detector_gating_dedup_ad_close_and_graceful_noop", ^{
            CGSize screen = CGSizeMake(390, 844);
            // Graceful no-op when no bundled .mlmodelc and no detector seam
            PGVisualIconDetector *emptyDet = [[PGVisualIconDetector alloc] init];
            emptyDet.modelURL = [NSURL fileURLWithPath:@"/nonexistent/PGVisualIconDetector.mlmodelc"];
            Check(![emptyDet isModelAvailable], @"missing model reports unavailable");
            PGVisualIconResult *noop = [emptyDet augmentNodes:@[] source:@"screenshot" image:NULL screenSize:screen fingerprint:11 ocrAddedNodes:0];
            Check(!noop.triggered && !noop.modelAvailable && noop.addedNodes == 0, @"missing model gracefully no-ops");

            // Trigger gating: never on stub, outside, rich AX, or OCR-rich (>=3)
            NSString *reason = nil;
            Check(![PGVisualIconDetector shouldTriggerForSource:@"stub" nodes:@[] ocrAddedNodes:0 screenSize:screen triggerReason:&reason], @"stub skips");
            Check(![PGVisualIconDetector shouldTriggerForSource:@"snapshot-outside" nodes:@[] ocrAddedNodes:0 screenSize:screen triggerReason:&reason], @"outside skips");
            Check(![PGVisualIconDetector shouldTriggerForSource:@"snapshot" nodes:@[] ocrAddedNodes:3 screenSize:screen triggerReason:&reason], @"ocr-rich skips");
            Check([PGVisualIconDetector shouldTriggerForSource:@"screenshot" nodes:@[] ocrAddedNodes:0 screenSize:screen triggerReason:&reason], @"screenshot triggers");
            Check([PGVisualIconDetector shouldTriggerForSource:@"snapshot" nodes:@[] ocrAddedNodes:1 screenSize:screen triggerReason:&reason], @"sparse ax + sparse ocr triggers");

            // Mock seam: IoU dedup, ad_badge exclusion, status-bar exclusion, pixel provenance, cache/cooldown
            PGElementNode *existing = MakeNode(@"Button", @"ax.play", @"Play", (PGElementRect){100, 400, 80, 44}, YES);
            NSArray *dets = @[
                // Overlaps existing AX button -> deduped
                [PGVisualIconDetection detectionWithLabel:@"play_pause" confidence:0.90f normalizedRect:CGRectMake(100.0/390.0, 1.0 - 444.0/844.0, 80.0/390.0, 44.0/844.0)],
                // Uncovered game icon button -> added
                [PGVisualIconDetection detectionWithLabel:@"icon_button" confidence:0.85f normalizedRect:CGRectMake(0.10, 0.30, 0.12, 0.06)],
                // Ad badge -> NEVER clicked
                [PGVisualIconDetection detectionWithLabel:@"ad_badge" confidence:0.95f normalizedRect:CGRectMake(0.05, 0.85, 0.10, 0.04)],
                // Top-right ad close icon -> added in sparse mode AND eligible for adCloseNodeInImage
                [PGVisualIconDetection detectionWithLabel:@"close_icon" confidence:0.92f normalizedRect:CGRectMake(0.88, 0.88, 0.08, 0.04)],
                // Status bar band -> skipped
                [PGVisualIconDetection detectionWithLabel:@"icon_button" confidence:0.99f normalizedRect:CGRectMake(0.10, 0.97, 0.08, 0.02)]
            ];
            __block NSUInteger detectCalls = 0;
            PGVisualIconDetector *det = [[PGVisualIconDetector alloc] init];
            det.cooldownSteps = 2;
            det.detector = ^NSArray<PGVisualIconDetection *> *(CGImageRef img) { detectCalls++; return dets; };

            PGVisualIconResult *r1 = [det augmentNodes:@[existing] source:@"snapshot" image:NULL screenSize:screen fingerprint:555 ocrAddedNodes:0];
            Check(r1.triggered && !r1.cacheHit && detectCalls == 1, @"first sparse frame runs detector");
            Check(r1.addedNodes == 2, @"adds uncovered icon_button and close_icon, skips overlap/ad_badge/status-bar");
            PGVisualIconResult *r2 = [det augmentNodes:@[existing] source:@"snapshot" image:NULL screenSize:screen fingerprint:555 ocrAddedNodes:0];
            Check(r2.triggered && r2.cacheHit && detectCalls == 1, @"same fingerprint hits cache");
            PGVisualIconResult *r3 = [det augmentNodes:@[existing] source:@"snapshot" image:NULL screenSize:screen fingerprint:556 ocrAddedNodes:0];
            Check(!r3.triggered && detectCalls == 1, @"different fingerprint respects cooldown");

            // Dedicated ad-close fallback picks top-right close_icon and rejects center/low-conf
            PGElementNode *adClose = [det adCloseNodeInImage:NULL screenSize:screen];
            Check(adClose != nil && [adClose.label isEqual:@"Visual ad close"] && adClose.rect.left > 300, @"ad close finds top-right close_icon");
            NSArray *badDets = @[
                [PGVisualIconDetection detectionWithLabel:@"close_icon" confidence:0.95f normalizedRect:CGRectMake(0.45, 0.45, 0.08, 0.04)],
                [PGVisualIconDetection detectionWithLabel:@"close_icon" confidence:0.60f normalizedRect:CGRectMake(0.88, 0.88, 0.08, 0.04)]
            ];
            Check([PGVisualIconDetector adCloseNodeFromDetections:badDets screenSize:screen minimumConfidence:0.75f] == nil, @"rejects center and low-confidence ad close");
        });

        NSData *json = [NSJSONSerialization dataWithJSONObject:results options:0 error:nil];
        puts([[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding].UTF8String);
        for (NSDictionary *r in results) {
            if (![r[@"passed"] boolValue]) return 1;
        }
        return 0;
    }
}
'''


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang and Vision framework")
class VisualFallbackTests(unittest.TestCase):
    def test_ocr_and_blind_grid_contracts(self):
        with tempfile.TemporaryDirectory(prefix="pg-visual-fallback-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(DRIVER, encoding="utf-8")
            prefix = build / "prefix.h"
            prefix.write_text("#import <Foundation/Foundation.h>\n#import <CoreGraphics/CoreGraphics.h>\n@class UIImage;\n", encoding="utf-8")
            sources = [
                PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
                PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
                PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
                PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisualControlEvidence.m",
                PRODUCTION / "peregrine-behavior/operate/PGOperate.m",
                PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m",
                PRODUCTION / "peregrine-behavior/strategy/PGActionFilter.m",
                PRODUCTION / "peregrine-behavior/session/PGEnvironment.m",
                PRODUCTION / "peregrine-behavior/session/PGLexicon.m",
                PRODUCTION / "peregrine-runner/screen/PGScreenOCR.m",
                PRODUCTION / "peregrine-runner/screen/PGBlindGridFallback.m",
                PRODUCTION / "peregrine-runner/screen/PGVisualFingerprint.m",
                PRODUCTION / "peregrine-runner/screen/PGVisualIconDetector.m",
                PRODUCTION / "peregrine-runner/screen/PGAdVisualClose.m",
                driver,
            ]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-include", str(prefix),
                "-I", str(ROOT / "tools/launch/tests/native"),
                "-framework", "Foundation", "-framework", "CoreGraphics", "-framework", "Vision", "-framework", "CoreML",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "visual_fallback")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            ran = subprocess.run([str(build / "visual_fallback")], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            rows = json.loads(ran.stdout)
            for row in rows:
                with self.subTest(case=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
