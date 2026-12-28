#import <XCTest/XCTest.h>
#import "PGEventLog.h"
#import "PGExecutionPolicy.h"

NS_ASSUME_NONNULL_BEGIN
// Counts lifecycle calls at their execution boundary. Command return is not
// evidence that a business page recovered; that needs later observations.
@interface PGAppRestart : NSObject
+ (nullable NSString *)restartApplication:(XCUIApplication *)application source:(NSString *)source policy:(PGExecutionPolicy *)policy log:(nullable PGEventLog *)log;
// Runs after restart diagnostics and immediately before the first lifecycle
// call. Returning NO leaves the application untouched.
+ (nullable NSString *)restartApplication:(XCUIApplication *)application source:(NSString *)source policy:(PGExecutionPolicy *)policy log:(nullable PGEventLog *)log beforeInjection:(nullable BOOL (^)(void))beforeInjection;
@end
NS_ASSUME_NONNULL_END
