#import "alert_choice_scenarios.h"
#import "PGAlertChoice.h"

static void Check(BOOL passed, NSString *reason)
{
    if(!passed) @throw [NSException exceptionWithName:@"ScenarioFailure" reason:reason userInfo:nil];
}

static NSNumber *Choice(NSArray<NSString *> *labels, BOOL dismissOnly)
{
    return [PGAlertChoice indexForLabels:labels dismissLabels:@[
        @"Cancel", @"Not Now", @"Don't Allow", @"Don’t Allow", @"取消", @"Abbrechen", @"キャンセル", @"Annuler"
    ] dismissOnly:dismissOnly];
}

NSArray<NSDictionary *> *PGAlertChoiceScenarios(void)
{
    NSMutableArray *results = [NSMutableArray array];
    void (^scenario)(NSString *, void (^)(void)) = ^(NSString *name, void (^body)(void)) {
        @try { body(); [results addObject:@{@"name": name, @"passed": @YES}]; }
        @catch(NSException *exception) { [results addObject:@{@"name": name, @"passed": @NO, @"reason": exception.reason ?: @""}]; }
    };
    scenario(@"alert_all_destructive_buttons_have_no_choice", ^{
        for(NSArray *labels in @[@[@"Delete", @"Reset"], @[@"删除账号", @"清空数据", @"退出登录"]])
            Check(Choice(labels, NO) == nil, @"reject every dangerous fallback, including the preferred second button");
    });
    scenario(@"alert_single_destructive_button_has_no_choice", ^{
        for(NSString *label in @[@"Delete", @"Reset", @"Log out", @"删除账号"])
            Check(Choice(@[label], NO) == nil, @"a single dangerous button must not be selected");
    });
    scenario(@"alert_multilingual_destructive_buttons_have_no_choice", ^{
        for(NSString *label in @[@"Supprimer", @"Löschen", @"Abmelden", @"Eliminar", @"Excluir", @"削除", @"삭제", @"Удалить", @"حذف", @"Hapus", @"Sil", @"Xóa", @"ลบ", @"हटाएं"])
            Check(Choice(@[label, label, label], NO) == nil, [@"shared risk rules must reject " stringByAppendingString:label]);
    });
    scenario(@"alert_cancel_is_preserved_in_either_position", ^{
        Check([Choice(@[@"Cancel", @"Delete"], NO) isEqual:@0], @"keep a leading cancel");
        Check([Choice(@[@"Delete", @"Cancel"], NO) isEqual:@1], @"keep a trailing cancel");
        Check([Choice(@[@"Cancel", @"Delete", @"Reset"], NO) isEqual:@0], @"a dangerous second button must fall back to cancel");
    });
    scenario(@"alert_localized_cancel_is_preserved", ^{
        for(NSString *cancel in @[@"取消", @"Abbrechen", @"キャンセル", @"Annuler"])
            Check([Choice(@[@"Delete", cancel], NO) isEqual:@1], @"localized cancel must remain available");
    });
    scenario(@"alert_cancel_matching_is_exact_trimmed_and_case_insensitive", ^{
        Check([Choice(@[@"  cAnCeL\n", @"Delete"], NO) isEqual:@0], @"preserve normalized exact cancel matching");
        Check(Choice(@[@"Cancel Delete", @"Reset"], NO) == nil, @"a dangerous label mentioning cancel is not a dismiss action");
    });
    scenario(@"alert_safe_fallback_remains_available", ^{
        Check([Choice(@[@"Keep", @"Delete", @"Reset"], NO) isEqual:@0], @"preserve the first ordinary fallback when the preferred button is dangerous");
    });
    scenario(@"alert_ordinary_permissions_keep_existing_order", ^{
        Check([Choice(@[@"Allow"], NO) isEqual:@0], @"one ordinary permission remains selectable");
        Check([Choice(@[@"Ask Next Time", @"Allow"], NO) isEqual:@1], @"two ordinary buttons still prefer the last");
        Check([Choice(@[@"Cancel", @"Allow"], NO) isEqual:@0], @"the existing two-button dismiss priority must not change");
        Check([Choice(@[@"Allow Once", @"Allow While Using App", @"More Options"], NO) isEqual:@1], @"three ordinary buttons still prefer the second");
        Check([Choice(@[@"Cancel", @"Allow", @"More Options"], NO) isEqual:@1], @"do not change the existing second-button preference into unconditional cancel");
    });
    scenario(@"alert_permission_button_order_is_preserved", ^{
        for(NSString *deny in @[@"Don't Allow", @"Don’t Allow"])
        {
            Check([Choice(@[deny, @"Allow"], NO) isEqual:@0], @"a leading denial must retain existing two-button dismiss priority");
            Check([Choice(@[@"Allow", deny], NO) isEqual:@1], @"a trailing denial keeps the existing last-button choice");
        }
    });
    scenario(@"alert_dismiss_only_context_never_falls_back_to_permission", ^{
        Check(Choice(@[@"Log In", @"Allow"], YES) == nil, @"passcode/text-entry contexts without cancel remain protected");
        Check([Choice(@[@"Cancel", @"Allow", @"Other"], YES) isEqual:@0], @"dismiss-only context must choose cancel even with three buttons");
    });
    scenario(@"alert_purchase_and_install_prompts_remain_dismiss_only", ^{
        for(NSString *label in @[@"Buy now", @"Subscribe", @"购买", @"Install", @"Update", @"安装"])
        {
            Check(Choice(@[@"Continue", label], NO) == nil, @"protected prompt without cancel cannot choose another ordinary button");
            Check([Choice(@[label, @"Cancel"], NO) isEqual:@1], @"protected prompt can still be cancelled");
        }
    });
    scenario(@"alert_empty_choices_and_input_identity_are_preserved", ^{
        Check(Choice(@[], NO) == nil, @"an empty prompt has no choice");
        NSMutableArray *labels = [@[@"Delete", @"Cancel"] mutableCopy];
        NSArray *before = [labels copy];
        Check([Choice(labels, NO) isEqual:@1] && [labels isEqual:before], @"choice must preserve order and source labels");
        Check([Choice(@[@"Resettable Preferences"], NO) isEqual:@0], @"Latin risk keywords must retain shared whole-word matching");
    });
    return results;
}
