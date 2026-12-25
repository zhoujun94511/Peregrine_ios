#import "PGEntryWallGate.h"
#import "PGEventLog.h"

static const NSUInteger PGEntryMaxConsentPerPage = 1;
static const NSUInteger PGEntryMaxOnboardingStreak = 6;
static const NSUInteger PGEntryMaxAuthBackPerPage = 2;
static const NSUInteger PGEntryMaxLoadRetryPerPage = 2;
static const NSUInteger PGEntryMaxUpdateDismissPerPage = 2;

@implementation PGEntryWallGate
{
    uint64_t _lastFingerprint;
    PGEntryWallKind _lastKind;
    NSUInteger _samePageCount;
    NSUInteger _onboardingStreak;
    NSMutableDictionary<NSString *, NSNumber *> *_pageCounts;
}

- (instancetype)init
{
    self = [super init];
    if(self != nil)
    {
        _pageCounts = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)reset
{
    _lastFingerprint = 0;
    _lastKind = PGEntryWallKindNone;
    _samePageCount = 0;
    _onboardingStreak = 0;
    [_pageCounts removeAllObjects];
}

- (PGOperate *)operateForScreen:(PGStepScreen *)screen
{
    if(screen == nil || screen.outside || screen.hierarchyUnread || screen.nodes.count == 0)
    {
        _lastKind = PGEntryWallKindNone;
        return nil;
    }
    CGSize evalSpace = screen.usePoints ? screen.screenSize : screen.pixelSize;
    PGEntryWallDecision *decision = [PGEntryWallRules decisionForNodes:screen.nodes screenSize:evalSpace];
    if(decision.kind == PGEntryWallKindNone || decision.action == PGEntryWallActionNone)
    {
        _onboardingStreak = 0;
        _lastKind = PGEntryWallKindNone;
        return nil;
    }

    NSString *kindName = [PGEntryWallRules nameForKind:decision.kind];
    NSString *pageKey = [NSString stringWithFormat:@"%@|%llu", kindName, (unsigned long long)screen.fingerprint];
    NSUInteger seen = [_pageCounts[pageKey] unsignedIntegerValue];
    NSUInteger budget = 1;
    switch(decision.kind)
    {
        case PGEntryWallKindConsent: budget = PGEntryMaxConsentPerPage; break;
        case PGEntryWallKindUpdatePrompt: budget = PGEntryMaxUpdateDismissPerPage; break;
        case PGEntryWallKindAuthWall: budget = PGEntryMaxAuthBackPerPage; break;
        case PGEntryWallKindLoadRetry: budget = PGEntryMaxLoadRetryPerPage; break;
        case PGEntryWallKindOnboarding: budget = 2; break;
        default: break;
    }
    if(seen >= budget)
    {
        _lastKind = PGEntryWallKindNone;
        return nil;
    }
    if(decision.kind == PGEntryWallKindOnboarding)
    {
        if(_onboardingStreak >= PGEntryMaxOnboardingStreak)
        {
            _lastKind = PGEntryWallKindNone;
            return nil;
        }
        _onboardingStreak += 1;
    }
    else
    {
        _onboardingStreak = 0;
    }

    if(_pageCounts.count >= 512) [_pageCounts removeAllObjects];
    _pageCounts[pageKey] = @(seen + 1);
    _lastFingerprint = screen.fingerprint;
    _lastKind = decision.kind;

    PGOperate *op = nil;
    if(decision.action == PGEntryWallActionClickNode && decision.targetNode != nil)
    {
        op = [PGOperate clickOnNode:decision.targetNode];
        if(!screen.usePoints && screen.pixelSize.width > 0 && screen.pixelSize.height > 0)
        {
            [op scaleFromSize:screen.pixelSize toSize:screen.screenSize];
        }
    }
    else if(decision.action == PGEntryWallActionBack)
    {
        op = [[PGOperate alloc] init];
        op.act = @"BACK";
        op.actionID = @"ENTRY_BACK";
    }
    if(op != nil)
    {
        op.name = [NSString stringWithFormat:@"entry:%@", decision.reason ?: kindName];
        [self.eventLog recordEventType:@"entry_wall_action" fields:@{
            @"kind": kindName,
            @"reason": decision.reason ?: @"",
            @"act": op.act ?: @"",
            @"label": decision.targetNode.label ?: @"",
            @"attempt": @(seen + 1)
        }];
    }
    return op;
}

@end
