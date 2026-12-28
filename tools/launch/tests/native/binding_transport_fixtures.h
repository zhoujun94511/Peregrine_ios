#pragma once
#import <XCTest/XCTest.h>
#import "PGElementTree.h"

// Shared declarations for simulated public query transport, never production policy.
@interface PGBindingSnapshotElement : XCUIElement
@property (nonatomic, strong) XCUIElement *attributesSnapshot;
@property (nonatomic, copy) void (^snapshotHook)(void);
@property (nonatomic) NSInteger snapshotReads;
@end

@interface PGIdentityQueryFixture : XCUIElementQuery
@property (nonatomic, copy) NSArray<XCUIElement *> *elements;
@property (nonatomic) XCUIElementType fixtureType;
@property (nonatomic, strong) NSPredicate *predicate;
@property (nonatomic, copy) void (^afterEnumeration)(void);
@property (nonatomic) NSUInteger indexEnumerations;
@property (nonatomic) NSUInteger identityEnumerations;
@end

@interface PGIdentityApplicationFixture : XCUIApplication
@property (nonatomic, strong) PGIdentityQueryFixture *queryFixture;
@property (nonatomic) BOOL backgroundOnBindingLog;
@end

@interface PGErrorBindingFixture : PGBindingSnapshotElement
@property (nonatomic) NSUInteger failAfterRead;
@property (nonatomic) BOOL includeSnapshotOnError;
@property (nonatomic) BOOL failOnce;
@property (nonatomic) BOOL knownError;
@end

static PGErrorBindingFixture *BQElement(PGElementNode *source, NSString *identifier, NSString *label)
{
    PGErrorBindingFixture *element = [PGErrorBindingFixture new];
    element.elementType = XCUIElementTypeButton; element.exists = YES; element.enabled = YES;
    element.identifier = identifier; element.label = label;
    element.frame = CGRectMake(source.rect.left, source.rect.top, source.rect.width, source.rect.height);
    return element;
}

