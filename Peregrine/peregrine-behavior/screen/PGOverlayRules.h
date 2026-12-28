#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

@class PGElementNode;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PGOverlayKind) {
    PGOverlayKindNone = 0,
    PGOverlayKindPaywall,
    PGOverlayKindAd,
};

// Classifies one screen from its node texts. A full-window container is present in almost every
// point tree, so area alone says little; the text has to carry most of the evidence.
//
// Paywall: largest node covers >= 70% of the screen, at most 12 clickable nodes, and either two
// nodes with subscription words, or one such node plus a price.
// Ad: an explicit dismiss phrase (close ad / skip ad / 关闭广告 /
// 跳过广告, including Close Advertisement) with at most 16 clickable nodes, or that same limit when
// an ad word and a separate close / skip control are both on screen. This explicit evidence
// takes priority even when an ad promotes a subscription. Without subscription words, a largest
// node covering >= 15% with at most 8 clickable nodes plus a countdown also qualifies. A countdown is a skip word plus a
// number, or a number with a seconds unit. A bare number, or two weaker words with no close
// control, does not classify the page.
// A badge such as 广告 alone does not classify the page. Give-up copy and continue-watching
// do not either. The full-screen splash image is not in the tree, so the close control alone
// can sit under 15%.
// textsConfirmExit: a short give-up label such as 放弃奖励 or 确认退出. A longer sentence that
// only mentions it does not match, and 继续观看 does not match.
@interface PGOverlayRules : NSObject

+ (PGOverlayKind)kindForTexts:(NSArray<NSString *> *)texts
                    clickable:(NSInteger)clickable
                  largestArea:(double)largestArea;

// Strictly additive to every positive of the text-only API above. Semantic trees
// often omit full-window containers; additional offer evidence consists of:
// concise subscription/trial copy plus price and a purchase/restore/continue control
// (or only close controls); generic continuation also needs separate pricing copy,
// or a trial purchase control together with restore-purchase evidence when unpriced.
// actionTexts must come from visible controls, excluding text-entry values.
// The legacy price+membership gate fallback remains independently protected too.
+ (PGOverlayKind)kindForTexts:(NSArray<NSString *> *)texts
                 actionTexts:(NSArray<NSString *> *)actionTexts
                   clickable:(NSInteger)clickable
                 largestArea:(double)largestArea;
+ (BOOL)textsDescribeSubscriptionOffer:(NSArray<NSString *> *)texts
                         actionTexts:(NSArray<NSString *> *)actionTexts;

// Visual-only evidence for screens with no readable text (image-only ads / paywalls whose
// accessibility tree is unavailable). Each detection is @{@"class":<visual class>,
// @"x":,@"y":,@"w":,@"h":} with the box normalized to 0..1 (top-left origin).
// Strictly additive and conservative; callers use it only when the text rules found nothing:
//  - Ad: a skip_icon on a top/bottom edge band, or an ad_badge together with a close_icon in a corner.
//  - Paywall: a purchase_cta together with a close_icon/back_icon in the top band (and no ad evidence).
// A close_icon alone, or any ordinary class, never classifies the screen.
+ (PGOverlayKind)kindForVisualDetections:(NSArray<NSDictionary<NSString *, id> *> *)detections;

+ (BOOL)textsConfirmExit:(NSArray<NSString *> *)texts;

+ (BOOL)text:(NSString *)text hasAny:(NSArray<NSString *> *)words;
// A Latin keyword must be a whole word, so subscribe does not match unsubscribe and share does
// not match shared. CJK keywords match anywhere: every CJK character is a letter, so a boundary
// check would reject 立即订阅. Short install words such as 更新 are limited in textIsInstall:.
+ (BOOL)text:(NSString *)text containsKeyword:(NSString *)keyword;
+ (BOOL)textIsCountdown:(NSString *)text;
+ (BOOL)textHasPrice:(NSString *)text;
// Subscription wording, plus vip / 会员 / premium. Used for a full-page membership screen.
+ (BOOL)textIsMembership:(NSString *)text;
+ (BOOL)textIsMembershipEntry:(NSString *)text;
// Subscribe, buy, and trial labels in common languages. Continue and 继续 are not included.
+ (BOOL)textIsPurchase:(NSString *)text;
// Share, 分享, compartir, and the same word in other common languages. Send is not included.
+ (BOOL)textIsShareEntry:(NSString *)text;
// Short give-up label such as 放弃奖励. Used to choose the exit control, not to classify a fresh page.
+ (BOOL)textIsGiveUp:(NSString *)text;
// Exact close / skip token, including cerrar, fechar, fermer and the same set in other common languages.
// A content skip link such as "Skip to main content" is not a short close.
+ (BOOL)textIsShortClose:(NSString *)text;
// Whole-label document jump, such as "Skip to main content". A bare Skip is not one.
+ (BOOL)textIsContentSkipLink:(NSString *)text;
// Whole-label carousel control, such as "Previous Slide". A bare Back or Previous is not one.
+ (BOOL)textIsSlideChrome:(NSString *)text;
// Close and form-exit selection ignores content skip links and slide chrome.
+ (BOOL)textBlocksExitSelection:(NSString *)text;
// A visible content-skip link or web view container is a document, not a task form.
+ (BOOL)nodesDescribeContentDocument:(NSArray<PGElementNode *> *)nodes;
// Whole localized close/skip label, without matching words inside copy.
+ (BOOL)textIsShortCloseAction:(NSString *)text;
// Exact localized Cancel only; excludes close/skip/continue and longer commands.
+ (BOOL)textIsCancel:(NSString *)text;
// Exact localized submission intent; generic Continue/Done/Search is insufficient.
// This is classification evidence only, never permission to submit a task.
+ (BOOL)textIsFormSubmission:(NSString *)text;
// Explicit answer/question/word-bank intent prevents selection exemptions.
+ (BOOL)textIsTaskPrompt:(NSString *)text;
// Localized return labels, separate from purchase/continue and submit wording.
+ (BOOL)textIsBack:(NSString *)text;
// Whole action label only; textIsBack remains the broader classification API.
+ (BOOL)textIsBackAction:(NSString *)text;
// A wide close bar whose text asks to close, so the tap can move to one end.
+ (BOOL)textClosesWideBar:(NSString *)text;
+ (BOOL)textIsInstall:(NSString *)text;
+ (BOOL)textIsDestructive:(NSString *)text;
// Geometric fallback for an unlabeled top-left navigation back button/icon
// (top <= 120pt, left <= 64pt, 16..64pt) when text-based back lookup fails.
+ (nullable PGElementNode *)topLeftBackControlInNodes:(NSArray<PGElementNode *> *)nodes
                                           screenSize:(CGSize)screenSize;

@end

NS_ASSUME_NONNULL_END
