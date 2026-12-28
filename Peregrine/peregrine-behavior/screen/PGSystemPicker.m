#import "PGSystemPicker.h"
#import "PGElementTree.h"
#import "PGLexicon.h"

@implementation PGSystemPicker
+ (NSString *)canonicalActivityForPickerInNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSString *controller = [activity componentsSeparatedByString:@"."].lastObject ?: @"";
    if([activity isEqual:@"Peregrine.SystemDocumentPicker"] ||
       [[lex platformSetForKey:@"documentPickerControllers"] containsObject:controller])
        return @"Peregrine.SystemDocumentPicker";
    NSSet<NSString *> *navBarIDs = [lex platformSetForKey:@"documentPickerNavigationBarIdentifiers"];
    NSArray<NSString *> *docPrefixes = [lex platformWordsForKey:@"documentPickerPrefixes"];
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.visible) continue;
        NSString *identifier = node.identifier ?: @"";
        BOOL navigation = [node.type.lowercaseString hasSuffix:@"navigationbar"];
        if(navigation && [navBarIDs containsObject:identifier]) return @"Peregrine.SystemDocumentPicker";
        for(NSString *prefix in docPrefixes)
        {
            if([identifier hasPrefix:prefix]) return @"Peregrine.SystemDocumentPicker";
        }
    }
    return [self photosPickerInNodes:nodes activity:activity] ? @"Peregrine.SystemPhotosPicker" : nil;
}
+ (BOOL)photosPickerInNodes:(NSArray<PGElementNode *> *)nodes activity:(NSString *)activity
{
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSString *controller = [activity componentsSeparatedByString:@"."].lastObject ?: @"";
    NSArray<NSString *> *photoPrefixes = [lex platformWordsForKey:@"photosPickerPrefixes"];
    if([activity isEqual:@"Peregrine.SystemPhotosPicker"] ||
       [[lex platformSetForKey:@"photosPickerControllers"] containsObject:controller]) return YES;
    for(NSString *prefix in photoPrefixes)
    {
        if([activity hasPrefix:prefix]) return YES;
    }
    for(PGElementNode *node in [PGElementNode flattenedNodes:nodes])
    {
        if(!node.visible) continue;
        NSString *identifier = node.identifier ?: @"";
        for(NSString *prefix in photoPrefixes)
        {
            if([identifier hasPrefix:prefix]) return YES;
        }
    }
    return NO;
}
@end
