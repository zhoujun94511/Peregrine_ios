"""Unit tests for unified exploration-lexicon.json (peregrine-lexicon/v2),
PGLexicon loader/matcher/override, and static no-hardcoded-wordlist audit gate."""
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
PRODUCTION = ROOT / "Peregrine"
LEXICON_JSON = PRODUCTION / "peregrine-behavior/config/exploration-lexicon.json"

EXPECTED_LOCALES = (
    "en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "pt", "fr",
    "de", "id", "th", "vi", "ru", "ar", "it", "tr", "hi",
)

EXPECTED_PLATFORM_KEYS = (
    "documentPickerControllers",
    "documentPickerNavigationBarIdentifiers",
    "documentPickerPrefixes",
    "photosPickerControllers",
    "photosPickerPrefixes",
    "shareActivityMarkers",
    "shareIdentifierMarkers",
    "chromeRoleTokens",
    "chromeSuffixTokens",
    "dismissResourceFragments",
    "systemBundles",
    "storeReviewControllers",
    "systemSheetControllers",
    "adControllerMarkers",
)

EXPECTED_SAFETY_LIST_KEYS = (
    "sensitiveInputs",
    "emailFieldHints",
    "numericFieldHints",
    "destructiveActions",
    "accountRemoval",
    "irreversibleWarning",
    "confirmationLabels",
    "paymentOutcomePaid",
    "paymentOutcomeUnpaid",
    "subscriptionSubmitLabels",
    "subscriptionOfferMarkers",
    "purchaseMarkers",
    "targetPurchaseConfirmationMarkers",
    "paymentSubmitLabels",
    "paywallContextDeniedText",
    "externalRiskMarkers",
    "installOrDownloadMarkers",
    "handoffOrPayment",
    "paywallHints",
    "billingLabels",
    "defaultDeniedText",
    "defaultRecoveryText",
)

EXPECTED_GATE_SECTIONS = {
    "overlayRules": (
        "trialWords", "restorePurchaseWords", "contextualRestoreWords",
        "subscriptionWords", "membershipExtraWords", "explicitDismissPhrases",
        "adContentWords", "purchaseWords", "confirmGiveUpMarkers",
        "shortCloseActionWords", "adBadges", "weakAdWords",
        "offerContinueWords", "shareEntryWords", "cancelWords",
        "formSubmissionWords", "taskPromptWords", "contentSkipPhrases", "slideChromePhrases",
        "backActionWords",
        "wideBarCloseWords", "installWords", "pricePattern", "countdownPattern",
    ),
    "overlayGate": (
        "closeWords", "paywallAvoidWords", "adAvoidWords",
        "adCloseWords", "exitWords", "exitPhraseWords", "continueWords",
    ),
    "imageGate": ("previewWords", "closeWords", "avoidWords"),
    "alertGate": ("dismissLabels",),
    "outsideGate": ("shareCloseWords",),
    "reviewPrompt": ("storeKeywords", "ratingStarWords", "deferralPhrases"),
    "adVisualClose": ("terminalMarks", "intentPatterns"),
    "ocr": ("noiseWords", "actionHints", "dismissWords", "avoidWords"),
}

MIGRATED_SOURCE_FILES = (
    "peregrine-behavior/screen/PGOverlayRules.m",
    "peregrine-behavior/operate/PGActionSafety.m",
    "peregrine-behavior/flow/PGReviewPrompt.m",
    "peregrine-behavior/operate/PGInputGenerator.m",
    "peregrine-behavior/screen/PGSystemPicker.m",
    "peregrine-runner/gate/PGOverlayGate.m",
    "peregrine-runner/gate/PGOverlayCloseResolver.m",
    "peregrine-runner/gate/PGImageGate.m",
    "peregrine-runner/gate/PGAlertGate.m",
    "peregrine-runner/gate/PGOutsideGate.m",
    "peregrine-runner/screen/PGAdVisualClose.m",
    "peregrine-runner/screen/PGScreenOCR.m",
)

# Representative non-ASCII / localized tokens that must never reappear in source.
FORBIDDEN_HARDCODED_LITERALS = (
    '@"以后再说"',
    '@"恢复购买"',
    '@"放弃奖励"',
    '@"免费试用"',
    '@"关闭广告"',
    '@"跳过广告"',
    '@"继续观看"',
    '@"稍后提醒我"',
    '@"Wiederherstellen"',
    '@"ahora no"',
    '@"berlangganan"',
    '@"подписк"',
    '@"キャンセル"',
    '@"나중에"',
    '@"إغلاق"',
    '@"ปิด"',
    '@"रद्द"',
    '@"UIDocumentBrowserViewController"',
    '@"PHPickerViewController"',
    '@"UIActivity"',
    '@"shareCell"',
)

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "PGLexicon.h"
#import "PGOverlayRules.h"
#import "PGActionSafety.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"LexiconFailure" reason:msg userInfo:nil];
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        Check(argc >= 3, @"expected base lexicon path and temp dir");
        NSString *path = [NSString stringWithUTF8String:argv[1]];
        NSString *tmpDir = [NSString stringWithUTF8String:argv[2]];

        // 1. Auto-discovered sharedLexicon resolves production config
        PGLexicon *shared = PGLexicon.sharedLexicon;
        Check(shared != nil && shared.loadedFromResource, @"sharedLexicon auto-loads resource");
        Check([shared.schemaVersion isEqualToString:@"peregrine-lexicon/v2"], @"schemaVersion is v2");
        Check(shared.localeCodes.count == 17, @"all 17 locales loaded");

        // 2. Direct load + convenience properties + matcher ASCII/Non-ASCII partitioning
        PGLexicon *loaded = [PGLexicon lexiconFromFile:path];
        Check(loaded != nil && loaded.loadedFromResource, @"loads v2 lexicon directly");
        Check(loaded.sensitiveInputKeywords.count >= 75, @"expanded sensitive inputs loaded");
        Check([loaded.sensitiveInputKeywords containsObject:@"password"] &&
              [loaded.sensitiveInputKeywords containsObject:@"验证码"] &&
              [loaded.sensitiveInputKeywords containsObject:@"passwort"] &&
              [loaded.sensitiveInputKeywords containsObject:@"cvv"], @"multilingual sensitive terms present");
        Check([loaded.emailFieldHints containsObject:@"email"], @"email hints loaded");
        Check([loaded.numericFieldHints containsObject:@"amount"], @"numeric hints loaded");
        Check([loaded.ocrNoiseWords containsObject:@"5g"], @"ocr noise loaded");
        Check([loaded.ocrActionHints containsObject:@"continue"], @"ocr action hints loaded");

        PGLexiconMatcher *sensMatcher = [loaded safetyMatcherForKey:@"sensitiveInputs"];
        Check(sensMatcher.asciiTerms.count > 0 && sensMatcher.nonAsciiTerms.count > 0, @"matcher partitions ASCII and non-ASCII terms");
        Check([sensMatcher containsSubstringIn:@"enter your cvv code"], @"ASCII matcher finds cvv");
        Check([sensMatcher containsSubstringIn:@"请输入手机验证码"], @"non-ASCII matcher finds 验证码");
        Check(![sensMatcher containsSubstringIn:@"ordinary search query"], @"matcher avoids false positive on ordinary text");

        // 3. Locale aggregation across 17 languages
        NSArray<NSString *> *paywallLocale = [loaded localeWordsForKey:@"paywallMarkers"];
        Check(paywallLocale.count >= 40, @"locale aggregation combines 17 languages");
        PGLexiconMatcher *adExitMatcher = [loaded localeMatcherForKey:@"adExitTargets"];
        Check([adExitMatcher containsSubstringIn:@"close ad"] && [adExitMatcher containsSubstringIn:@"关闭广告"], @"locale matcher works");
        PGLexiconMatcher *dismissMatcher = [loaded localeMatcherForKey:@"dismissTargets"];
        Check([dismissMatcher containsSubstringIn:@"skip"] && [dismissMatcher containsSubstringIn:@"跳过"], @"locale dismissTargets matcher works");

        // 4. Platform & Gate queries & Regex caching
        Check([[loaded platformSetForKey:@"documentPickerControllers"] containsObject:@"UIDocumentPickerViewController"], @"platform doc picker loaded");
        Check([[loaded platformSetForKey:@"chromeRoleTokens"] containsObject:@"toolbar"], @"platform chrome roles loaded");
        NSRegularExpression *priceRe1 = [loaded regexForPattern:[loaded gatePatternForSection:@"overlayRules" key:@"pricePattern"] caseInsensitive:YES];
        NSRegularExpression *priceRe2 = [loaded regexForPattern:[loaded gatePatternForSection:@"overlayRules" key:@"pricePattern"] caseInsensitive:YES];
        Check(priceRe1 != nil && priceRe1 == priceRe2, @"compiled regex is cached per lexicon instance");

        // 5. Legacy gate semantics via PGLexicon
        Check([PGOverlayRules textHasPrice:@"$9.99/month"], @"price pattern via lexicon");
        Check([PGOverlayRules textIsCountdown:@"跳过 5s"], @"countdown pattern via lexicon");
        Check([PGOverlayRules textIsDestructive:@"Delete Account"], @"destructive keyword via lexicon");
        PGElementNode *accNode = [PGElementNode new]; accNode.type = @"Button"; accNode.label = @"注销账号";
        PGElementNode *cmpNode = [PGElementNode new]; cmpNode.type = @"Button"; cmpNode.identifier = @"ic_clear_history";
        PGElementNode *safeNode = [PGElementNode new]; safeNode.type = @"Button"; safeNode.label = @"Continue Reading";
        Check([PGActionSafety nodeIsDestructive:accNode], @"accountRemoval safety via lexicon");
        Check([PGActionSafety nodeIsDestructive:cmpNode], @"destructiveCompoundPattern via lexicon");
        Check(![PGActionSafety nodeIsDestructive:safeNode], @"ordinary label stays safe");

        // 5b. Image-only ad / paywall evidence from visual classes (R4): additive and conservative.
        #define PGDET(c, X, Y, W, H) @{@"class": c, @"x": @(X), @"y": @(Y), @"w": @(W), @"h": @(H)}
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"skip_icon", 0.80, 0.05, 0.15, 0.05)]] == PGOverlayKindAd, @"skip_icon on top edge band is an ad");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"skip_icon", 0.80, 0.90, 0.15, 0.05)]] == PGOverlayKindAd, @"skip_icon on bottom edge band is an ad");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"skip_icon", 0.40, 0.45, 0.10, 0.05)]] == PGOverlayKindNone, @"skip_icon mid-screen alone is not an ad");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"ad_badge", 0.05, 0.05, 0.10, 0.03), PGDET(@"close_icon", 0.88, 0.04, 0.08, 0.04)]] == PGOverlayKindAd, @"ad_badge + corner close_icon is an ad");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"close_icon", 0.88, 0.04, 0.08, 0.04)]] == PGOverlayKindNone, @"close_icon alone never classifies");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"ad_badge", 0.05, 0.05, 0.10, 0.03)]] == PGOverlayKindNone, @"ad_badge alone never classifies");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"purchase_cta", 0.20, 0.80, 0.60, 0.07), PGDET(@"close_icon", 0.05, 0.04, 0.08, 0.04)]] == PGOverlayKindPaywall, @"purchase_cta + top close_icon is a paywall");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"purchase_cta", 0.20, 0.80, 0.60, 0.07), PGDET(@"back_icon", 0.03, 0.05, 0.06, 0.04)]] == PGOverlayKindPaywall, @"purchase_cta + top back_icon is a paywall");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"purchase_cta", 0.20, 0.80, 0.60, 0.07)]] == PGOverlayKindNone, @"purchase_cta alone never classifies");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"purchase_cta", 0.20, 0.80, 0.60, 0.07), PGDET(@"skip_icon", 0.80, 0.05, 0.15, 0.05)]] == PGOverlayKindAd, @"explicit ad evidence wins over purchase_cta");
        Check([PGOverlayRules kindForVisualDetections:@[PGDET(@"button_text", 0.1, 0.1, 0.2, 0.05), PGDET(@"list_card", 0.0, 0.2, 1.0, 0.2)]] == PGOverlayKindNone, @"ordinary classes never classify");
        Check([PGOverlayRules kindForVisualDetections:@[]] == PGOverlayKindNone, @"empty detections are none");
        #undef PGDET

        // 6. UTF-8 BOM tolerance + merge override
        NSString *overridePath = [tmpDir stringByAppendingPathComponent:@"override-merge.json"];
        NSString *overrideBody = @"\xEF\xBB\xBF{\"schemaVersion\":\"peregrine-lexicon/v2\",\"overrideMode\":\"merge\",\"safety\":{\"sensitiveInputs\":[\"custom_secret_token\"]},\"gates\":{\"ocr\":{\"noiseWords\":[\"custom_noise_badge\"]}}}";
        [overrideBody writeToFile:overridePath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        PGLexicon *merged = [PGLexicon lexiconFromFile:path overrideFile:overridePath];
        Check(merged != nil && merged.loadedFromResource, @"merge override with UTF-8 BOM loads");
        Check([merged.sensitiveInputKeywords containsObject:@"password"] &&
              [merged.sensitiveInputKeywords containsObject:@"custom_secret_token"], @"merge preserves base and appends override");
        Check([merged.ocrNoiseWords containsObject:@"5g"] &&
              [merged.ocrNoiseWords containsObject:@"custom_noise_badge"], @"merge extends nested gate lists");

        // 7. setSharedLexicon hot-swap and reset
        [PGLexicon setSharedLexicon:merged];
        Check([PGLexicon.sharedLexicon.sensitiveInputKeywords containsObject:@"custom_secret_token"], @"setSharedLexicon overrides active instance");
        [PGLexicon setSharedLexicon:nil];
        Check(![PGLexicon.sharedLexicon.sensitiveInputKeywords containsObject:@"custom_secret_token"], @"setSharedLexicon(nil) restores default");

        // 8. Missing file & unsupported schemaVersion rejected
        Check([PGLexicon lexiconFromFile:@"/nonexistent/lexicon.json"] == nil, @"missing path returns nil");
        NSString *badPath = [tmpDir stringByAppendingPathComponent:@"bad-lexicon.json"];
        [@"{\"schemaVersion\":\"peregrine-lexicon/v99\"}" writeToFile:badPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        Check([PGLexicon lexiconFromFile:badPath] == nil, @"unsupported schemaVersion rejected");

        puts("lexicon v2 ok");
        return 0;
    }
}
'''


class LexiconSchemaAndAuditTests(unittest.TestCase):
    def test_schema_v2_structure_completeness_and_regex_validity(self):
        data = json.loads(LEXICON_JSON.read_text(encoding="utf-8"))
        self.assertEqual(data.get("schemaVersion"), "peregrine-lexicon/v2")

        # 1. platform section
        platform_sec = data.get("platform")
        self.assertIsInstance(platform_sec, dict)
        for key in EXPECTED_PLATFORM_KEYS:
            vals = platform_sec.get(key)
            self.assertIsInstance(vals, list, f"platform.{key} missing")
            self.assertGreater(len(vals), 0, f"platform.{key} empty")
            self.assertEqual(len(vals), len(set(vals)), f"duplicate entries in platform.{key}")

        # 2. safety section
        safety_sec = data.get("safety")
        self.assertIsInstance(safety_sec, dict)
        for key in EXPECTED_SAFETY_LIST_KEYS:
            vals = safety_sec.get(key)
            self.assertIsInstance(vals, list, f"safety.{key} missing")
            self.assertGreater(len(vals), 0, f"safety.{key} empty")
            self.assertEqual(len(vals), len(set(vals)), f"duplicate entries in safety.{key}")
        self.assertGreaterEqual(len(safety_sec["sensitiveInputs"]), 75)
        self.assertIsInstance(safety_sec.get("destructiveCompoundPattern"), str)
        re.compile(safety_sec["destructiveCompoundPattern"])

        # 3. gates section
        gates_sec = data.get("gates")
        self.assertIsInstance(gates_sec, dict)
        for section, keys in EXPECTED_GATE_SECTIONS.items():
            sub = gates_sec.get(section)
            self.assertIsInstance(sub, dict, f"gates.{section} missing")
            for key in keys:
                val = sub.get(key)
                if key.endswith("Pattern"):
                    self.assertIsInstance(val, str, f"gates.{section}.{key} must be regex string")
                    self.assertGreater(len(val), 0)
                    re.compile(val)
                elif key.endswith("Patterns"):
                    self.assertIsInstance(val, list, f"gates.{section}.{key} must be regex list")
                    self.assertGreater(len(val), 0)
                    for pat in val:
                        re.compile(pat)
                else:
                    self.assertIsInstance(val, list, f"gates.{section}.{key} missing")
                    self.assertGreater(len(val), 0, f"gates.{section}.{key} empty")
                    self.assertEqual(len(val), len(set(val)), f"duplicate entries in gates.{section}.{key}")

        # 4. locales section (all 17 locales with consistent XTest-Nova category keys)
        locales_sec = data.get("locales")
        self.assertIsInstance(locales_sec, dict)
        self.assertEqual(set(locales_sec.keys()), set(EXPECTED_LOCALES))
        en_keys = set(locales_sec["en"].keys())
        self.assertGreaterEqual(len(en_keys), 40)
        for loc in EXPECTED_LOCALES:
            loc_map = locales_sec[loc]
            self.assertIsInstance(loc_map, dict, f"locales.{loc} must be dict")
            self.assertEqual(set(loc_map.keys()), en_keys, f"locales.{loc} category keys drift from en")
            for cat, items in loc_map.items():
                self.assertIsInstance(items, list, f"locales.{loc}.{cat} must be list")
                self.assertGreater(len(items), 0, f"locales.{loc}.{cat} must not be empty")
                self.assertEqual(len(items), len(set(items)), f"duplicate entries in locales.{loc}.{cat}")

        # 5. Enriched active gate thresholds (verifying XTest-Nova 17-locale fusion into gates)
        self.assertGreaterEqual(len(gates_sec["overlayRules"]["subscriptionWords"]), 150)
        self.assertGreaterEqual(len(gates_sec["overlayRules"]["purchaseWords"]), 120)
        self.assertGreaterEqual(len(gates_sec["overlayRules"]["installWords"]), 140)
        self.assertGreaterEqual(len(gates_sec["overlayRules"]["adContentWords"]), 100)
        self.assertGreaterEqual(len(gates_sec["overlayGate"]["closeWords"]), 110)
        self.assertGreaterEqual(len(gates_sec["overlayGate"]["paywallAvoidWords"]), 200)
        self.assertGreaterEqual(len(gates_sec["overlayGate"]["adAvoidWords"]), 140)
        self.assertGreaterEqual(len(gates_sec["overlayGate"]["adCloseWords"]), 110)
        self.assertGreaterEqual(len(gates_sec["alertGate"]["dismissLabels"]), 160)
        self.assertGreaterEqual(len(gates_sec["outsideGate"]["shareCloseWords"]), 90)

    def test_no_hardcoded_wordlists_in_migrated_sources(self):
        """Static gate preventing hardcoded multi-language wordlists from returning to source."""
        for rel in MIGRATED_SOURCE_FILES:
            path = PRODUCTION / rel
            text = path.read_text(encoding="utf-8")
            self.assertIn('#import "PGLexicon.h"', text, f"{rel} must import PGLexicon.h")
            for literal in FORBIDDEN_HARDCODED_LITERALS:
                self.assertNotIn(literal, text, f"hardcoded keyword {literal} leaked back into {rel}")
            # Ensure no large hardcoded NSString array literals (>= 10 string literals inside @[...])
            # remain in migrated gate/rule files (PGInputGenerator's equivalence class names & fuzz alphabets excluded).
            if not rel.endswith("PGInputGenerator.m"):
                for match in re.finditer(r"@\[(.*?)\]", text, re.DOTALL):
                    string_literals = re.findall(r'@"[^"]*"', match.group(1))
                    self.assertLess(
                        len(string_literals), 10,
                        f"large hardcoded string array ({len(string_literals)} items) found in {rel}: {match.group(0)[:120]}"
                    )

    @unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
    def test_pglexicon_runtime_loader_matcher_and_override(self):
        with tempfile.TemporaryDirectory(prefix="pg-lexicon-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(DRIVER, encoding="utf-8")
            sources = [
                PRODUCTION / "peregrine-behavior/session/PGEnvironment.m",
                PRODUCTION / "peregrine-behavior/session/PGLexicon.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
                PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
                PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
                PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m",
                PRODUCTION / "peregrine-behavior/operate/PGOperate.m",
                PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m",
                driver,
            ]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-framework", "Foundation", "-framework", "CoreGraphics",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "lexicon_test")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])

            # Standard run
            ran = subprocess.run([str(build / "lexicon_test"), str(LEXICON_JSON), str(build)], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            self.assertIn("lexicon v2 ok", ran.stdout)

            # PEREGRINE_CONFIG env override run (merge mode)
            cfg_dir = build / "custom_cfg"
            cfg_dir.mkdir()
            (cfg_dir / "exploration-lexicon.json").write_text(
                json.dumps({
                    "schemaVersion": "peregrine-lexicon/v2",
                    "overrideMode": "merge",
                    "safety": {"sensitiveInputs": ["env_override_secret"]},
                }),
                encoding="utf-8",
            )
            env = dict(os.environ, PEREGRINE_CONFIG=str(cfg_dir))
            env_driver = build / "env_driver.m"
            env_driver.write_text(r'''
#import <Foundation/Foundation.h>
#import "PGLexicon.h"
int main(void) {
    @autoreleasepool {
        PGLexicon *lex = PGLexicon.sharedLexicon;
        if (!lex.loadedFromResource) return 1;
        if (![lex.sensitiveInputKeywords containsObject:@"env_override_secret"]) return 2;
        if (![lex.sensitiveInputKeywords containsObject:@"password"]) return 3;
        puts("env override ok");
        return 0;
    }
}
''', encoding="utf-8")
            env_cmd = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-framework", "Foundation",
                "-I", str(PRODUCTION / "peregrine-behavior/session"),
                str(PRODUCTION / "peregrine-behavior/session/PGLexicon.m"),
                str(env_driver), "-o", str(build / "env_override_test"),
            ]
            c2 = subprocess.run(env_cmd, capture_output=True, text=True, timeout=60)
            self.assertEqual(c2.returncode, 0, c2.stderr[-4000:])
            r2 = subprocess.run([str(build / "env_override_test")], env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(r2.returncode, 0, r2.stdout + r2.stderr)
            self.assertIn("env override ok", r2.stdout)


if __name__ == "__main__":
    unittest.main(verbosity=2)
