#import "PGTargetBinding.h"
#import "PGVisibilityEvidence.h"
#import "PGElementGeometry.h"
#import "PGHitTestEvidence.h"
#import <math.h>

static XCUIElementType PGTargetElementType(NSString *name)
{
    NSString *type = name.lowercaseString ?: @"";
    // Synthetic Vision OCR candidates have no backing XCUIElement in the AX tree;
    // route them through controlled coordinate injection instead of failing AX binding.
    if([type hasPrefix:@"ocr-"]) return XCUIElementTypeAny;
    if([type containsString:@"secure"]) return XCUIElementTypeSecureTextField;
    if([type containsString:@"search"]) return XCUIElementTypeSearchField;
    if([type containsString:@"textview"]) return XCUIElementTypeTextView;
    if([type containsString:@"textfield"]) return XCUIElementTypeTextField;
    if([type containsString:@"toolbarbutton"]) return XCUIElementTypeToolbarButton;
    if([type isEqual:@"link"]) return XCUIElementTypeLink;
    if([type isEqual:@"menuitem"]) return XCUIElementTypeMenuItem;
    if([type isEqual:@"segmentedcontrol"]) return XCUIElementTypeSegmentedControl;
    if([type isEqual:@"stepper"]) return XCUIElementTypeStepper;
    if([type isEqual:@"pickerwheel"]) return XCUIElementTypePickerWheel;
    if([type isEqual:@"datepicker"]) return XCUIElementTypeDatePicker;
    if([type isEqual:@"checkbox"]) return XCUIElementTypeCheckBox;
    if([type isEqual:@"radiobutton"]) return XCUIElementTypeRadioButton;
    if([type isEqual:@"popupbutton"]) return XCUIElementTypePopUpButton;
    if([type isEqual:@"pageindicator"]) return XCUIElementTypePageIndicator;
    if([type isEqual:@"tab"]) return XCUIElementTypeTab;
    if([type isEqual:@"webview"]) return XCUIElementTypeWebView;
    if([type isEqual:@"other"]) return XCUIElementTypeOther;
    if([type containsString:@"button"]) return XCUIElementTypeButton;
    if([type containsString:@"icon"]) return XCUIElementTypeIcon;
    if([type containsString:@"image"]) return XCUIElementTypeImage;
    if([type containsString:@"statictext"] || [type containsString:@"uilabel"]) return XCUIElementTypeStaticText;
    if([type containsString:@"cell"]) return XCUIElementTypeCell;
    if([type containsString:@"switch"]) return XCUIElementTypeSwitch;
    if([type containsString:@"slider"]) return XCUIElementTypeSlider;
    if([type containsString:@"collection"]) return XCUIElementTypeCollectionView;
    if([type containsString:@"table"]) return XCUIElementTypeTable;
    if([type containsString:@"scroll"]) return XCUIElementTypeScrollView;
    return XCUIElementTypeAny;
}

static BOOL PGTargetFrameValid(CGRect frame)
{
    return isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
           isfinite(frame.size.width) && isfinite(frame.size.height) &&
           frame.size.width > 0 && frame.size.height > 0;
}

static BOOL PGTargetFrameContinuous(CGRect before, CGRect after)
{
    if(!PGTargetFrameValid(before) || !PGTargetFrameValid(after)) return NO;
    CGRect intersection = CGRectIntersection(before, after);
    if(CGRectIsNull(intersection) || CGRectIsEmpty(intersection)) return NO;
    double overlap = intersection.size.width * intersection.size.height;
    double area = before.size.width * before.size.height + after.size.width * after.size.height - overlap;
    return isfinite(area) && area > 0 && overlap / area >= 0.7;
}

static BOOL PGTargetFrameNear(CGRect expected, CGRect current)
{
    if(!PGTargetFrameValid(expected) || !PGTargetFrameValid(current)) return NO;
    double widthRatio = current.size.width / expected.size.width;
    double heightRatio = current.size.height / expected.size.height;
    if(widthRatio < 0.75 || widthRatio > 1.35 || heightRatio < 0.75 || heightRatio > 1.35) return NO;
    double dx = CGRectGetMidX(current) - CGRectGetMidX(expected);
    double dy = CGRectGetMidY(current) - CGRectGetMidY(expected);
    double distance = hypot(dx, dy);
    double window = MAX(80.0, MAX(expected.size.width, expected.size.height) * 1.5);
    // A one-pixel-to-small-layout nudge belongs to the existing IoU contract;
    // recovering it would silently weaken the exact .7 boundary. This path is
    // for a meaningful but still local layout relocation.
    double minimumMove = MAX(20.0, MIN(expected.size.width, expected.size.height) * 0.30);
    return isfinite(distance) && distance >= minimumMove && distance <= window;
}

static CGRect PGTargetRectFromTuple(NSArray<NSNumber *> *values)
{
    return CGRectMake(values[0].doubleValue, values[1].doubleValue, values[2].doubleValue, values[3].doubleValue);
}

static CGRect PGTargetActionFrame(CGRect fresh, PGElementGeometry *geometry)
{
    if(geometry == nil) return fresh;
    CGRect shown = CGRectIntersection(fresh, PGTargetRectFromTuple(geometry.clip));
    return shown.size.width < 1 || shown.size.height < 1 ? CGRectNull : shown;
}

static NSString *PGTargetSnapshotDenial(id<XCUIElementSnapshot> snapshot, XCUIElementType type,
                                       NSString *identifier, NSString *label, CGRect expected)
{
    if(snapshot == nil) return @"snapshot_unavailable";
    if(snapshot.elementType != type || ![(snapshot.identifier ?: @"") isEqual:identifier] ||
       ![(snapshot.label ?: @"") isEqual:label]) return @"identity_changed";
    if(!snapshot.enabled) return @"disabled";
    if(!PGTargetFrameValid(snapshot.frame)) return @"invalid_frame";
    if(!PGTargetFrameContinuous(expected, snapshot.frame)) return @"geometry_changed";
    return nil;
}

// XCTest may briefly fail to materialize a public snapshot while its
// accessibility tree is refreshing. A single fresh-query retry is allowed
// only for the two known transport errors; identity, geometry, ambiguity,
// disappearance, and unknown errors still reject immediately.
static BOOL PGTargetCanRetrySnapshot(NSError *error)
{
    NSString *domain = error.domain ?: @"";
    return error != nil && [domain hasPrefix:@"com.apple.dt.xctest."] &&
        (error.code == 8 || error.code == 10008);
}

@interface PGTargetBinding ()
@property (nonatomic, strong, readwrite, nullable) XCUIElement *element;
@property (nonatomic, assign, readwrite) CGRect frame;
@property (nonatomic, copy, readwrite) NSString *reason;
@property (nonatomic, assign, readwrite) NSUInteger candidateCount;
@property (nonatomic, copy) NSString *diagnosticStage;
@property (nonatomic, strong) NSNumber *candidateIndex;
@property (nonatomic, assign) NSUInteger snapshotReads;
@property (nonatomic, strong) NSNumber *snapshotNil;
@property (nonatomic, copy) NSString *errorDomain;
@property (nonatomic, strong) NSNumber *errorCode;
@property (nonatomic, copy) NSString *exceptionName;
@property (nonatomic, copy) NSString *queryScope;
@property (nonatomic, strong) NSNumber *finalCandidateCount;
@property (nonatomic, assign) NSUInteger snapshotRetries;
@property (nonatomic, assign, readwrite) BOOL retryableSnapshotFailure;
@property (nonatomic, assign, readwrite) BOOL coordinateRecoveryAvailable;
@property (nonatomic, assign, readwrite) CGRect coordinateRecoveryFrame;
@property (nonatomic, copy, readwrite) NSString *coordinateRecoveryReason;
@end

@implementation PGTargetBinding

- (NSDictionary<NSString *, id> *)diagnosticFields
{
    NSMutableDictionary *fields = [@{@"binding_method": @"accessibility_element",
        @"binding_stage": self.diagnosticStage ?: @"source_validation", @"snapshot_reads": @(self.snapshotReads)} mutableCopy];
    if(self.candidateIndex) fields[@"candidate_index"] = self.candidateIndex;
    if(self.snapshotNil) fields[@"snapshot_nil"] = self.snapshotNil;
    if(self.errorDomain) fields[@"error_domain"] = self.errorDomain;
    if(self.errorCode) fields[@"error_code"] = self.errorCode;
    if(self.exceptionName) fields[@"exception_name"] = self.exceptionName;
    if(self.queryScope) fields[@"query_scope"] = self.queryScope;
    if(self.finalCandidateCount) fields[@"final_candidates"] = self.finalCandidateCount;
    if(self.snapshotRetries > 0) fields[@"snapshot_retries"] = @(self.snapshotRetries);
    if(self.coordinateRecoveryAvailable)
    {
        fields[@"coordinate_recovery_available"] = @YES;
        fields[@"coordinate_recovery_reason"] = self.coordinateRecoveryReason ?: @"";
        fields[@"coordinate_recovery_frame"] = @[
            @(self.coordinateRecoveryFrame.origin.x), @(self.coordinateRecoveryFrame.origin.y),
            @(self.coordinateRecoveryFrame.size.width), @(self.coordinateRecoveryFrame.size.height)];
    }
    return [fields copy];
}

- (void)noteSnapshot:(id<XCUIElementSnapshot>)snapshot error:(NSError *)error
{
    self.snapshotNil = @(snapshot == nil);
    if(error != nil)
    {
        NSString *domain = error.domain ?: @"";
        self.errorDomain = [domain substringToIndex:MIN(domain.length, 160)];
        self.errorCode = @(error.code);
    }
}

+ (BOOL)supportsType:(NSString *)type { return PGTargetElementType(type) != XCUIElementTypeAny; }
+ (BOOL)supportsNode:(PGElementNode *)node
{
    if(node == nil) return NO;
    // Synthetic WKDOM.* (low-AX WebView DOM) and VisualIcon nodes have no backing XCUIElement;
    // route them through controlled coordinate injection instead of failing AX binding.
    if([node.rawType hasPrefix:@"WKDOM."] || [node.rawType isEqualToString:@"VisualIcon"]) return NO;
    return [self supportsType:node.type] && (node.identifier.length > 0 || node.label.length > 0);
}

+ (instancetype)bindNode:(PGElementNode *)node inApplication:(XCUIApplication *)application
{
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    return [self bindNode:node inApplication:application withinBudget:^BOOL {
        return NSProcessInfo.processInfo.systemUptime - started < 4.0;
    }];
}

- (BOOL)checkBudget:(BOOL (^)(void))withinBudget
{
    if(withinBudget != nil && withinBudget()) return YES;
    self.element = nil;
    self.retryableSnapshotFailure = NO;
    self.reason = @"preparation_budget_exhausted";
    return NO;
}

+ (instancetype)bindNode:(PGElementNode *)node inApplication:(XCUIApplication *)application withinBudget:(BOOL (^)(void))withinBudget
{
    PGTargetBinding *binding = [self new];
    binding.diagnosticStage = @"source_validation";
    binding.reason = node == nil ? @"source_missing_or_ambiguous" : @"unsupported";
    if(![self supportsNode:node] || application == nil) return binding;
    CGRect expected = CGRectMake(node.rect.left, node.rect.top, node.rect.width, node.rect.height);
    if(!PGTargetFrameValid(expected)) { binding.reason = @"invalid_source_frame"; return binding; }
    NSString *visibilityDenial=[PGVisibilityEvidence denialForNode:node];
    if(visibilityDenial!=nil) { binding.reason=visibilityDenial; return binding; }
    PGElementGeometry *geometry = node.geometry;
    if(geometry != nil)
    {
        if(![geometry isKindOfClass:PGElementGeometry.class] || ![geometry matchesRect:node.rect])
        { binding.reason = @"invalid_source_geometry"; return binding; }
        if(!node.visible) { binding.reason = @"source_not_visible"; return binding; }
        expected = PGTargetRectFromTuple(geometry.frame);
        if(!PGTargetFrameValid(expected)) { binding.reason = @"invalid_source_frame"; return binding; }
    }
    if(node.hitTest != nil)
    {
        if(![node.hitTest isKindOfClass:PGHitTestEvidence.class] || ![node.hitTest matchesGeometry:geometry])
        { binding.reason = @"invalid_source_hit_test"; return binding; }
        if(!node.hitTest.reachable) { binding.reason = @"source_point_blocked"; return binding; }
    }
    @try
    {
        binding.diagnosticStage = @"query";
        XCUIElementType type = PGTargetElementType(node.type);
        if(![binding checkBudget:withinBudget]) return binding;
        XCUIElementQuery *query = [application descendantsMatchingType:type];
        if(![binding checkBudget:withinBudget]) return binding;
        NSString *identifier = node.identifier ?: @"";
        NSString *label = node.label ?: @"";
        // Underscore prefixes are literal IDs, never indexes. XCTest rejects
        // overlength matchingIdentifier queries before an exception can help;
        // compare full IDs from a bounded type/label query's snapshots instead.
        if(identifier.length > 0 && identifier.length <= 128)
        {
            query = [query matchingIdentifier:identifier];
            if(![binding checkBudget:withinBudget]) return binding;
            query = [query matchingPredicate:[NSPredicate predicateWithFormat:@"label == %@", label]];
            binding.queryScope = @"identifier_label";
        }
        else if(identifier.length == 0)
        {
            // Empty is an identity value too. A named-ID control with the
            // same label cannot satisfy the final source identity contract.
            query = [query matchingPredicate:[NSPredicate predicateWithFormat:@"identifier == %@ AND label == %@", identifier, label]];
            binding.queryScope = @"empty_identifier_label";
        }
        else
        {
            // Do not put overlength identifiers back into an XCTest query.
            // This deliberately keeps the broader, bounded snapshot scan.
            if(label.length > 0) query = [query matchingPredicate:[NSPredicate predicateWithFormat:@"label == %@", label]];
            binding.queryScope = label.length > 0 ? @"label_long_identifier" : @"type_long_identifier";
        }
        if(![binding checkBudget:withinBudget]) return binding;
        // A result slot can resolve to a different object when the query's
        // membership changes between reads. Bind the returned public AX
        // objects instead; attributes and uniqueness still need verification.
        // A known transport miss can leave one XCUIElement handle stale while
        // the accessibility tree is refreshing. Re-enumerate the public query
        // once and run the complete candidate/final verification again. This
        // never reuses the old object or its coordinates; all other failures
        // still reject immediately.
        BOOL freshQueryUsed = NO;
        while(YES)
        {
            binding.diagnosticStage = @"candidate_query";
            if(![binding checkBudget:withinBudget]) return binding;
            NSArray<XCUIElement *> *candidates = query.allElementsBoundByAccessibilityElement;
            binding.candidateCount = candidates.count;
            if(![binding checkBudget:withinBudget]) return binding;
            if(candidates.count > 24) { binding.reason = @"candidate_budget"; return binding; }
            binding.reason = @"target_missing";
            XCUIElement *selected = nil;
            CGRect selectedFrame = CGRectZero;
            NSUInteger selectedIndex = NSNotFound;
            BOOL refreshNeeded = NO;
            XCUIElement *recoveryCandidate = nil;
            CGRect recoveryFrame = CGRectZero;
            NSUInteger recoveryCount = 0;
            BOOL recoveryBlocked = NO;
            for(NSUInteger index = 0; index < candidates.count; index++)
            {
                XCUIElement *candidate = candidates[index];
                binding.diagnosticStage = @"candidate_snapshot";
                binding.candidateIndex = @(index);
                if(![binding checkBudget:withinBudget]) return binding;
                binding.snapshotReads++;
                NSError *error = nil;
                id<XCUIElementSnapshot> snapshot = [candidate snapshotWithError:&error];
                [binding noteSnapshot:snapshot error:error];
                if(![binding checkBudget:withinBudget]) return binding;
                if(snapshot == nil && PGTargetCanRetrySnapshot(error) && !freshQueryUsed)
                {
                    freshQueryUsed = YES;
                    binding.snapshotRetries++;
                    refreshNeeded = YES;
                    break;
                }
                // Partial evidence cannot establish uniqueness: the unreadable
                // candidate might be another qualifying duplicate.
                if(snapshot == nil || error != nil)
                {
                    if(snapshot == nil && PGTargetCanRetrySnapshot(error)) binding.retryableSnapshotFailure = YES;
                    binding.reason = @"snapshot_unavailable";
                    return binding;
                }
                NSString *denial = PGTargetSnapshotDenial(snapshot, type, identifier, label, expected);
                if(denial != nil)
                {
                    if([denial isEqual:@"geometry_changed"])
                    {
                        if(PGTargetFrameNear(expected, snapshot.frame))
                        {
                            recoveryCount++;
                            recoveryCandidate = candidate;
                            recoveryFrame = snapshot.frame;
                        }
                        else recoveryBlocked = YES;
                    }
                    binding.reason = denial;
                    continue;
                }
                // Clip limits the injection point, never the target's identity.
                // Two qualifying full frames remain ambiguous even if only one
                // intersects the older source clip. Adjacent shifted rows
                // (recoveryCount) must not veto a unique exact match.
                if(selected != nil) { binding.reason = @"ambiguous_target"; return binding; }
                selected = candidate;
                selectedIndex = index;
                selectedFrame = snapshot.frame;
            }
            if(refreshNeeded) continue;
            if(selected == nil && recoveryCount == 1 && !recoveryBlocked)
            {
                // The recovery candidate must survive a membership check and a
                // final snapshot. This keeps a moving list from turning a stale
                // semantic identity into an arbitrary tap coordinate.
                binding.diagnosticStage = @"recovery_final_query";
                if(![binding checkBudget:withinBudget]) return binding;
                binding.finalCandidateCount = @(query.count);
                if(![binding checkBudget:withinBudget]) return binding;
                if(binding.finalCandidateCount.unsignedIntegerValue != candidates.count)
                { binding.reason = @"query_membership_changed"; return binding; }
                NSError *recoveryError = nil;
                binding.diagnosticStage = @"recovery_final_snapshot";
                binding.candidateIndex = @([candidates indexOfObject:recoveryCandidate]);
                if(![binding checkBudget:withinBudget]) return binding;
                binding.snapshotReads++;
                id<XCUIElementSnapshot> final = [recoveryCandidate snapshotWithError:&recoveryError];
                [binding noteSnapshot:final error:recoveryError];
                if(![binding checkBudget:withinBudget]) return binding;
                if(final == nil && PGTargetCanRetrySnapshot(recoveryError) && !freshQueryUsed)
                {
                    freshQueryUsed = YES;
                    binding.snapshotRetries++;
                    continue;
                }
                NSString *finalDenial = PGTargetSnapshotDenial(final, type, identifier, label, expected);
                if(recoveryError != nil)
                {
                    if(final == nil && PGTargetCanRetrySnapshot(recoveryError)) binding.retryableSnapshotFailure = YES;
                    binding.reason = @"snapshot_unavailable";
                    return binding;
                }
                if(finalDenial == nil)
                {
                    // The layout may have settled back during the final read;
                    // let the ordinary final verification below decide it.
                    selected = recoveryCandidate;
                    selectedIndex = [candidates indexOfObject:recoveryCandidate];
                    selectedFrame = final.frame;
                }
                else
                {
                    if(![finalDenial isEqual:@"geometry_changed"] || !PGTargetFrameNear(expected, final.frame))
                    { binding.reason = finalDenial; return binding; }
                    binding.coordinateRecoveryAvailable = YES;
                    binding.coordinateRecoveryFrame = final.frame;
                    binding.coordinateRecoveryReason = @"geometry_changed";
                    binding.reason = @"geometry_changed";
                    binding.diagnosticStage = @"coordinate_recovery";
                }
            }
            if(selected != nil)
            {
                // A previously excluded object may now qualify. A changed query
                // count invalidates this attempt; only the next full, gate-checked
                // observation may prepare it again. Equal counts are not an atomic
                // membership proof, and this check never authorizes an old point.
                binding.diagnosticStage = @"final_query";
                if(![binding checkBudget:withinBudget]) return binding;
                binding.finalCandidateCount = @(query.count);
                if(![binding checkBudget:withinBudget]) return binding;
                if(binding.finalCandidateCount.unsignedIntegerValue != candidates.count)
                { binding.reason = @"query_membership_changed"; return binding; }
                // Even a narrowed single candidate gets a final snapshot.
                // Filtering must not buy speed by dropping revalidation.
                NSError *error = nil;
                binding.diagnosticStage = @"final_snapshot";
                binding.candidateIndex = @(selectedIndex);
                if(![binding checkBudget:withinBudget]) return binding;
                binding.snapshotReads++;
                id<XCUIElementSnapshot> final = [selected snapshotWithError:&error];
                [binding noteSnapshot:final error:error];
                if(![binding checkBudget:withinBudget]) return binding;
                if(final == nil && PGTargetCanRetrySnapshot(error) && !freshQueryUsed)
                {
                    freshQueryUsed = YES;
                    binding.snapshotRetries++;
                    refreshNeeded = YES;
                }
                if(refreshNeeded) continue;
                NSString *denial = PGTargetSnapshotDenial(final, type, identifier, label, expected);
                if(error != nil || denial != nil)
                {
                    if(final == nil && PGTargetCanRetrySnapshot(error)) binding.retryableSnapshotFailure = YES;
                    binding.reason = error != nil ? @"snapshot_unavailable" : denial;
                    return binding;
                }
                selectedFrame = final.frame;
                binding.diagnosticStage = @"clip_validation";
                selectedFrame = PGTargetActionFrame(selectedFrame, geometry);
                if(!PGTargetFrameValid(selectedFrame)) { binding.reason = @"outside_source_clip"; return binding; }
                if(![binding checkBudget:withinBudget]) return binding;
                binding.element = selected;
                binding.frame = selectedFrame;
                binding.reason = @"verified";
                binding.diagnosticStage = @"complete";
            }
            break;
        }
    }
    @catch(NSException *exception)
    {
        binding.element = nil;
        binding.reason = @"query_failed";
        NSString *name = exception.name ?: @"";
        binding.exceptionName = [name substringToIndex:MIN(name.length, 160)];
    }
    return binding;
}

@end
