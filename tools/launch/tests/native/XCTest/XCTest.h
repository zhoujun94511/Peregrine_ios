// Test-only transport boundary. No XCTest decision logic is implemented here.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
extern NSString *PGTestLifecycleFailure;
extern NSInteger PGTestTerminateCount, PGTestLaunchCount;

typedef NS_ENUM(NSInteger, XCUIApplicationState) {
    XCUIApplicationStateUnknown, XCUIApplicationStateNotRunning,
    XCUIApplicationStateRunningBackgroundSuspended, XCUIApplicationStateRunningBackground,
    XCUIApplicationStateRunningForeground
};
typedef NS_ENUM(NSInteger, XCUIElementType) {
    XCUIElementTypeAny, XCUIElementTypeSecureTextField, XCUIElementTypeSearchField,
    XCUIElementTypeTextView, XCUIElementTypeTextField, XCUIElementTypeButton,
    XCUIElementTypeIcon, XCUIElementTypeImage, XCUIElementTypeStaticText,
    XCUIElementTypeCell, XCUIElementTypeSwitch, XCUIElementTypeSlider,
    XCUIElementTypeCollectionView, XCUIElementTypeTable, XCUIElementTypeScrollView,
    XCUIElementTypeOther, XCUIElementTypeApplication, XCUIElementTypeWindow,
    XCUIElementTypeNavigationBar, XCUIElementTypeKeyboard, XCUIElementTypeStatusBar,
    XCUIElementTypeSheet, XCUIElementTypeLink, XCUIElementTypeToolbarButton, XCUIElementTypeMenuItem, XCUIElementTypeSegmentedControl, XCUIElementTypeStepper, XCUIElementTypePageIndicator, XCUIElementTypeColorWell,
    XCUIElementTypeTabBar, XCUIElementTypeToolbar, XCUIElementTypeDialog,
    XCUIElementTypeWebView, XCUIElementTypePickerWheel, XCUIElementTypeDatePicker,
    XCUIElementTypeCheckBox, XCUIElementTypeRadioButton, XCUIElementTypePopUpButton,
    XCUIElementTypeTab, XCUIElementTypeAlert
};
typedef NS_ENUM(NSInteger, XCUIDeviceButton) { XCUIDeviceButtonHome };
typedef CGFloat XCUIGestureVelocity;
extern XCUIGestureVelocity const XCUIGestureVelocityFast;
extern NSMutableArray<NSDictionary *> *PGTestDrags;
@class XCUICoordinate, XCUIElementQuery;
@protocol XCUIElementSnapshot <NSObject>
@property (nonatomic, readonly) CGRect frame;
@property (nonatomic, readonly, copy) NSString *identifier;
@property (nonatomic, readonly, copy) NSString *label;
@property (nonatomic, readonly, strong) id value;
@property (nonatomic, readonly, copy) NSArray<id<XCUIElementSnapshot>> *children;
@property (nonatomic, readonly) XCUIElementType elementType;
@property (nonatomic, readonly, getter=isEnabled) BOOL enabled;
@end
@interface XCUIElement : NSObject <XCUIElementSnapshot>
@property (nonatomic) CGRect frame;
@property (nonatomic) BOOL exists;
@property (nonatomic, copy) NSString *label;
@property (nonatomic, copy) NSString *identifier;
@property (nonatomic, strong) id value;
@property (nonatomic, copy) NSArray<id<XCUIElementSnapshot>> *children;
@property (nonatomic) XCUIElementType elementType;
@property (nonatomic, getter=isEnabled) BOOL enabled;
@property (nonatomic, readonly, getter=isHittable) BOOL hittable;
- (id<XCUIElementSnapshot>)snapshotWithError:(NSError **)error;
- (BOOL)waitForExistenceWithTimeout:(NSTimeInterval)timeout;
@end
@interface XCUIElementQuery : NSObject
@property (nonatomic, readonly) NSUInteger count;
@property (nonatomic, copy) NSArray<XCUIElement *> *allElementsBoundByIndex;
@property (nonatomic, readonly, copy) NSArray<XCUIElement *> *allElementsBoundByAccessibilityElement;
@property (nonatomic, readonly) XCUIElement *firstMatch;
- (XCUIElementQuery *)matchingIdentifier:(NSString *)identifier;
- (XCUIElementQuery *)matchingPredicate:(NSPredicate *)predicate;
@end
@interface XCUIApplication : XCUIElement
@property (nonatomic) XCUIApplicationState state;
@property (nonatomic, strong) XCUIElementQuery *keyboards;
- (XCUIElementQuery *)descendantsMatchingType:(XCUIElementType)type;
- (XCUICoordinate *)coordinateWithNormalizedOffset:(CGVector)offset;
- (void)openURL:(NSURL *)url;
- (void)typeText:(NSString *)text;
- (void)pinchWithScale:(CGFloat)scale velocity:(CGFloat)velocity;
- (void)terminate;
- (void)launch;
- (void)activate;
@end
@interface XCUICoordinate : NSObject
- (XCUICoordinate *)coordinateWithOffset:(CGVector)offset;
- (void)tap;
- (void)doubleTap;
- (void)pressForDuration:(NSTimeInterval)duration;
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other;
- (void)pressForDuration:(NSTimeInterval)duration thenDragToCoordinate:(XCUICoordinate *)other
           withVelocity:(XCUIGestureVelocity)velocity thenHoldForDuration:(NSTimeInterval)holdDuration;
@end
@interface XCUIDevice : NSObject
+ (XCUIDevice *)sharedDevice;
- (void)pressButton:(XCUIDeviceButton)button;
@end

// Controls only the simulated device transport's latency/failure, in milliseconds.
extern NSTimeInterval PGTestUptime;
extern NSInteger PGTestQueryMillis, PGTestInjectionMillis, PGTestTextMillis;
extern NSInteger PGTestInjectionFailures, PGTestTapCount;
extern NSInteger PGTestQueryFailures;
extern NSInteger PGTestQueryCount, PGTestElementSnapshotCount, PGTestElementSnapshotFailures;
extern NSInteger PGTestElementSnapshotExceptions, PGTestMatchingIdentifierCount, PGTestLongIdentifierCount;
extern NSInteger PGTestHittableReadCount, PGTestTextCount;
extern NSMutableArray<NSArray<NSNumber *> *> *PGTestInjectionPoints;
extern NSMutableArray<NSString *> *PGTestTypedTexts;
extern BOOL PGTestKeyboardPresent;
extern NSInteger PGTestStateReadCount, PGTestFailStateRead;
extern NSInteger PGTestBackgroundOnStateRead;
extern NSString *PGTestSnapshotFailure;
extern BOOL PGTestSnapshotOutside;
extern id PGTestCoveringControl;
extern NSArray<XCUIElement *> *PGTestElements;
extern NSArray *PGTestSnapshotNodes;
void PGResetTestTransport(void);
