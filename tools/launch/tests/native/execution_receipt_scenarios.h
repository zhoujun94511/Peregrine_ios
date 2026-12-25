#import <Foundation/Foundation.h>

// Register in the native main with [results addObjectsFromArray:PGExecutionReceiptScenarios()].
// Link execution_receipt_scenarios.m and production PGExecutionReceipt.m when present.
// Deliberately compiles against frozen production without the receipt API as well.
FOUNDATION_EXPORT NSArray<NSDictionary *> *PGExecutionReceiptScenarios(void);
