"""Unit tests for M1-3: PGInputGenerator (18 equivalence classes, determinism, safety)."""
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
#import "PGInputGenerator.h"
#import "PGOperateSelector.h"

static void Check(BOOL cond, NSString *msg) {
    if (!cond) {
        @throw [NSException exceptionWithName:@"InputGenFailure" reason:msg userInfo:nil];
    }
}

static PGElementNode *Field(NSString *type, NSString *ident, NSString *label, NSString *value) {
    PGElementNode *n = [PGElementNode new];
    n.type = type; n.identifier = ident ?: @""; n.label = label ?: @""; n.value = value ?: @"";
    n.controller = @""; n.path = @"0/1"; n.rect = (PGElementRect){20, 120, 320, 44};
    n.visible = YES; n.clickable = YES; n.interactive = YES; n.children = @[];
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

        runCase(@"all_18_equivalence_classes_deterministic_and_bounded", ^{
            NSArray<NSString *> *classes = [PGInputGenerator equivalenceClasses];
            Check(classes.count == 18, @"must expose exactly 18 equivalence classes");
            PGElementNode *field = Field(@"TextField", @"profile.nickname", @"Nickname", @"");
            PGInputGenerator *genA = [[PGInputGenerator alloc] initWithSeed:2026091003ULL casesPerField:18 maxLength:64];
            PGInputGenerator *genB = [[PGInputGenerator alloc] initWithSeed:2026091003ULL casesPerField:18 maxLength:64];
            PGInputGenerator *genOtherSeed = [[PGInputGenerator alloc] initWithSeed:999999ULL casesPerField:18 maxLength:64];

            NSMutableSet<NSString *> *seen = [NSMutableSet set];
            BOOL diffSeedVaried = NO;
            for (NSUInteger i = 0; i < 18; i++) {
                PGInputCase *a = [genA nextCaseForNode:field];
                PGInputCase *b = [genB nextCaseForNode:field];
                PGInputCase *c = [genOtherSeed nextCaseForNode:field];
                Check(a != nil && b != nil && c != nil, @"non-nil case");
                Check([a.className isEqual:b.className] && [a.text isEqual:b.text], @"same seed reproduces identically");
                Check(a.unicodeLength <= 64, @"respects maxLength");
                [seen addObject:a.className];
                if (![a.text isEqual:c.text]) diffSeedVaried = YES;
                if ([a.className isEqual:@"empty"]) Check(a.clearOnly && a.text.length == 0, @"empty is clearOnly");
                if ([a.className isEqual:@"ascii_boundary_minus_1"]) Check(a.unicodeLength == 31, @"31 chars");
                if ([a.className isEqual:@"ascii_boundary"]) Check(a.unicodeLength == 32, @"32 chars");
                if ([a.className isEqual:@"ascii_boundary_plus_1"]) Check(a.unicodeLength == 33, @"33 chars");
                if ([a.className isEqual:@"ascii_max"]) Check(a.unicodeLength == 64, @"maxLength 64 chars");
                if ([a.className isEqual:@"email_valid"]) Check([a.text containsString:@"@example.test"], @"valid email shape");
            }
            Check(seen.count == 18, @"all 18 classes covered");
            Check(diffSeedVaried, @"different seeds diversify generated strings");
        });

        runCase(@"unicode_truncation_preserves_emoji_surrogate_pairs", ^{
            NSString *emojis = @"🚀🧪📱🔍✨";
            NSString *cut = [PGInputGenerator truncate:emojis toUnicodeScalarLimit:2];
            Check([cut isEqual:@"🚀🧪"], @"cleanly truncates 2 emojis without splitting UTF-16 surrogates");
            Check([PGInputGenerator unicodeScalarLength:cut] == 2, @"scalar length is 2");
        });

        runCase(@"breadth_mode_defaults_to_single_safe_hinted_input", ^{
            PGInputGenerator *gen = [PGInputGenerator generatorFromEnvironment:@{}];
            Check(gen.casesPerField == 1 && gen.maxLength == 64, @"default breadth mode");
            PGElementNode *email = Field(@"TextField", @"user_email", @"Email", @"");
            PGInputCase *c = [gen nextCaseForNode:email];
            Check([c.className isEqual:@"email_valid"], @"email field gets valid email in breadth mode");
            PGElementNode *emailWithVal = Field(@"TextField", @"user_email", @"Email", @"already_typed");
            PGInputCase *c2 = [gen nextCaseForNode:emailWithVal];
            Check([c.text isEqual:c2.text], @"field value does not change generated identity");
        });

        runCase(@"sensitive_fields_excluded_from_generator_and_selector", ^{
            NSArray *sensitive = @[
                Field(@"SecureTextField", @"login.secret", @"Password", @""),
                Field(@"TextField", @"sms_otp", @"验证码", @""),
                Field(@"TextField", @"card_cvv", @"CVV", @""),
                Field(@"TextField", @"pay_pin", @"支付密码", @"")
            ];
            PGInputGenerator *gen = [[PGInputGenerator alloc] initWithSeed:42 casesPerField:18 maxLength:64];
            for (PGElementNode *f in sensitive) {
                Check([PGInputGenerator nodeIsSensitiveField:f], @"detected as sensitive");
                Check([gen nextCaseForNode:f] == nil, @"generator refuses sensitive field");
            }
            PGOperateSelector *selector = [[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
            selector.inputGenerator = gen;
            PGElementNode *safeField = Field(@"TextField", @"search_box", @"Search", @"");
            safeField.path = @"0/2";
            safeField.rect = (PGElementRect){20, 220, 320, 44};
            NSArray *allNodes = [sensitive arrayByAddingObject:safeField];
            PGOperate *picked = [selector operateForNodes:allNodes activity:@"FormVC" reward:0];
            Check([picked.act isEqual:@"TYPE"] && picked.rect.top == 220,
                  @"selector skips all sensitive fields and picks safe text field");
            Check(picked.text.length > 0, @"selector populates generated text");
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


@unittest.skipUnless(platform.system() == "Darwin", "requires macOS clang")
class InputGeneratorTests(unittest.TestCase):
    def test_deterministic_18_class_input_generator(self):
        with tempfile.TemporaryDirectory(prefix="pg-input-gen-") as folder:
            build = Path(folder)
            driver = build / "driver.m"
            driver.write_text(DRIVER, encoding="utf-8")
            sources = [
                PRODUCTION / "peregrine-behavior/screen/PGElementTree.m",
                PRODUCTION / "peregrine-behavior/screen/PGElementGeometry.m",
                PRODUCTION / "peregrine-behavior/screen/PGHitTestEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGVisibilityEvidence.m",
                PRODUCTION / "peregrine-behavior/screen/PGNodeOwnership.m",
                PRODUCTION / "peregrine-behavior/screen/PGTreeIntegrity.m",
                PRODUCTION / "peregrine-behavior/screen/PGOverlayRules.m",
                PRODUCTION / "peregrine-behavior/operate/PGOperate.m",
                PRODUCTION / "peregrine-behavior/operate/PGActionSafety.m",
                PRODUCTION / "peregrine-behavior/session/PGEnvironment.m",
                PRODUCTION / "peregrine-behavior/session/PGLexicon.m",
                PRODUCTION / "peregrine-behavior/operate/PGInputGenerator.m",
                PRODUCTION / "peregrine-behavior/strategy/PGActionFilter.m",
                PRODUCTION / "peregrine-behavior/strategy/PGOperateSelector.m",
                PRODUCTION / "peregrine-behavior/strategy/PGExploreStrategy.m",
                PRODUCTION / "peregrine-behavior/strategy/PGGestureMix.m",
                PRODUCTION / "peregrine-behavior/strategy/PGRouteAction.m",
                PRODUCTION / "peregrine-behavior/result/PGReuseModel.m",
                driver,
            ]
            command = [
                "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fmodules",
                f"-fmodules-cache-path={build / 'modules'}",
                "-framework", "Foundation", "-framework", "CoreGraphics",
            ]
            for inc in sorted({p.parent for p in PRODUCTION.glob("peregrine-*/*/*.h")} | {PRODUCTION / "peregrine-behavior"}):
                command += ["-I", str(inc)]
            command += [str(s) for s in sources] + ["-o", str(build / "input_gen")]
            compiled = subprocess.run(command, capture_output=True, text=True, timeout=120)
            self.assertEqual(compiled.returncode, 0, compiled.stderr[-8000:])
            ran = subprocess.run([str(build / "input_gen")], capture_output=True, text=True, timeout=30)
            self.assertEqual(ran.returncode, 0, ran.stdout + ran.stderr)
            rows = json.loads(ran.stdout)
            for row in rows:
                with self.subTest(case=row["name"]):
                    self.assertTrue(row["passed"], row.get("reason"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
