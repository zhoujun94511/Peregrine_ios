#import <Foundation/Foundation.h>
#import <XCTest/XCTest.h>
#import "PGElementTree.h"

NS_ASSUME_NONNULL_BEGIN

@class PGSession, PGAppWatch, PGCommandServer, PGEventLog, PGStubWatch, PGStubClient;
@class PGExplorationFeedback, PGStepScreen, PGStartupGate, PGOverlayGate, PGImageGate, PGExploreScore;

NSString *PGAppStateName(XCUIApplicationState state);
NSArray<NSString *> *PGInputTexts(NSDictionary *environment);
NSInteger PGActionTimeoutMillis(NSDictionary *environment);
NSInteger PGShotsLimit(NSDictionary *environment);
NSTimeInterval PGIdleWaitSeconds(NSDictionary *environment, NSString *key, NSTimeInterval fallback);
void PGReturnToApp(PGAppWatch *appWatch, XCUIApplication *app, PGEventLog *events, PGStartupGate *startup, BOOL allowsRestart);
NSString *PGImageExhaustionEndReason(PGEventLog *events, BOOL allowsRestart);
NSString * _Nullable PGPaywallExhaustionEndReason(PGOverlayGate *gate, PGEventLog *events);
NSString * _Nullable PGUnavailableObservationEndReason(PGOverlayGate *overlayGate, PGImageGate *imageGate, PGStepScreen * _Nullable screens, PGEventLog *events, BOOL allowsRestart);
void PGNoteOutside(PGExploreScore *score, PGStepScreen *screens, NSString *bundleID);
NSArray<PGElementNode *> *PGPointSpaceNodesForScreen(PGStepScreen *screens);

@interface PGTestRunSessionHelpers : NSObject

+ (void)runLoginPauseWindowWithEnvironment:(NSDictionary *)environment
                                   session:(PGSession *)session
                                  appWatch:(PGAppWatch *)appWatch
                                  commands:(PGCommandServer *)commands
                                    events:(PGEventLog *)events;

+ (void)captureStubNetErrorsWithWatch:(PGStubWatch *)stubWatch
                               client:(PGStubClient *)client
                             dataPort:(NSInteger)dataPort
                               events:(PGEventLog *)events;

+ (void)performLifecycleStressPulseWithApplication:(XCUIApplication *)app
                                          appWatch:(PGAppWatch *)appWatch
                                            events:(PGEventLog *)events
                                          feedback:(PGExplorationFeedback *)feedback
                                           screens:(PGStepScreen *)screens;

@end

NS_ASSUME_NONNULL_END
