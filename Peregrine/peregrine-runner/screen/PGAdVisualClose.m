#import "PGAdVisualClose.h"
#import "PGVisibilityEvidence.h"
#import "PGLexicon.h"
#import <Vision/Vision.h>
#include <math.h>

@protocol PGAdVisualCloseFallbackDetector <NSObject>
+ (nullable id<PGAdVisualCloseFallbackDetector>)sharedAdCloseDetector;
- (nullable PGElementNode *)adCloseNodeInImage:(nullable CGImageRef)image screenSize:(CGSize)size;
@end

static BOOL PGAdVisualSizeValid(CGSize size)
{
    return isfinite(size.width) && isfinite(size.height) && size.width>0 && size.height>0 &&
        size.width<(double)NSIntegerMax/4 && size.height<(double)NSIntegerMax/4;
}

static BOOL PGAdVisualNormalizedRect(CGRect rect)
{
    return isfinite(rect.origin.x) && isfinite(rect.origin.y) && isfinite(rect.size.width) && isfinite(rect.size.height) &&
        rect.size.width>0 && rect.size.height>0 && rect.origin.x>=0 && rect.origin.y>=0 &&
        CGRectGetMaxX(rect)<=1 && CGRectGetMaxY(rect)<=1;
}

static BOOL PGAdVisualTerminalMark(NSString *mark)
{
    return [[PGLexicon.sharedLexicon gateWordsForSection:@"adVisualClose" key:@"terminalMarks"] containsObject:mark];
}

static CGRect PGAdVisualImageBounds(CGRect bounds, CGRect roi)
{
    // Vision's text observations/ranges are relative to the requested ROI.
    return CGRectMake(roi.origin.x+bounds.origin.x*roi.size.width,roi.origin.y+bounds.origin.y*roi.size.height,
        bounds.size.width*roi.size.width,bounds.size.height*roi.size.height);
}

static BOOL PGAdVisualCloseIntent(NSString *text)
{
    NSString *trimmed=[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if(trimmed.length<2 || trimmed.length>160) return NO;
    NSRange last=[trimmed rangeOfComposedCharacterSequenceAtIndex:trimmed.length-1];
    if(!PGAdVisualTerminalMark([trimmed substringWithRange:last])) return NO;
    NSString *intent=[[trimmed substringToIndex:last.location]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    intent=[intent stringByFoldingWithOptions:NSCaseInsensitiveSearch|NSDiacriticInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
    intent=[[intent lowercaseString] stringByReplacingOccurrencesOfString:@"&" withString:@" and "];
    NSArray *words=[[intent componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    intent=[words componentsJoinedByString:@" "];
    PGLexicon *lex = PGLexicon.sharedLexicon;
    NSArray<NSRegularExpression *> *rules = [lex regexesForPatterns:[lex gatePatternsForSection:@"adVisualClose" key:@"intentPatterns"] caseInsensitive:NO];
    for(NSRegularExpression *rule in rules)
        if([rule numberOfMatchesInString:intent options:0 range:NSMakeRange(0,intent.length)]>0) return YES;
    return NO;
}

@implementation PGAdVisualClose
+ (PGElementNode *)nodeForText:(NSString *)text confidence:(float)confidence
                   lineBounds:(CGRect)line glyphBounds:(CGRect)glyph screenSize:(CGSize)size
{
    if(!isfinite(confidence) || confidence<.6f || confidence>1 || !PGAdVisualSizeValid(size) ||
       !PGAdVisualNormalizedRect(line) || !PGAdVisualNormalizedRect(glyph) || !PGAdVisualCloseIntent(text)) return nil;
    const CGFloat epsilon=.00001;
    if(CGRectGetMinY(line)<.8-epsilon || CGRectGetMinY(glyph)<.8-epsilon ||
       !(CGRectGetMaxX(glyph)<=.2+epsilon || CGRectGetMinX(glyph)>=.8-epsilon)) return nil;
    if(!CGRectContainsRect(CGRectInset(line,-epsilon,-epsilon),glyph) || glyph.size.width>line.size.width*.5) return nil;
    CGFloat width=glyph.size.width*size.width,height=glyph.size.height*size.height;
    if(width<9 || width>32 || height<9 || height>32) return nil;
    PGElementNode *node=[PGElementNode new];
    node.type=@"Button";node.identifier=@"";node.label=@"Visual ad close";
    node.value=@"";node.controller=@"";node.path=@"";node.children=@[];
    node.rect=(PGElementRect){(NSInteger)llround(glyph.origin.x*size.width),
        (NSInteger)llround((1-CGRectGetMaxY(glyph))*size.height),(NSInteger)llround(width),(NSInteger)llround(height)};
    node.visible=YES;node.interactive=YES;node.clickable=YES;
    node.visibility=[PGVisibilityEvidence evidenceFromFields:@{@"version":@1,@"basis":@"pixels",@"state":@"unknown"}];
    return node;
}

+ (PGElementNode *)nodeInImage:(CGImageRef)image screenSize:(CGSize)size
{
    if(image==NULL || !PGAdVisualSizeValid(size)) return nil;
    if(@available(iOS 13.0,macOS 10.15,*))
    {
        @try {
            VNRecognizeTextRequest *request=[VNRecognizeTextRequest new];
            request.recognitionLevel=VNRequestTextRecognitionLevelAccurate;
            request.usesLanguageCorrection=NO;
            request.regionOfInterest=CGRectMake(0,.8,1,.2);
            if(@available(iOS 16.0,macOS 13.0,*)) request.automaticallyDetectsLanguage=YES;
            VNImageRequestHandler *handler=[[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
            NSError *error=nil;
            if(![handler performRequests:@[request] error:&error] || error!=nil) return nil;
            NSUInteger observed=0;
            for(VNRecognizedTextObservation *line in request.results)
            {
                if(++observed>32) break;
                VNRecognizedText *text=[line topCandidates:1].firstObject;
                if(!PGAdVisualCloseIntent(text.string)) continue;
                // Keep the original OCR range even when the line has trailing
                // whitespace. Never substitute the observation's whole box.
                NSUInteger end=text.string.length;
                while(end>0 && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[text.string characterAtIndex:end-1]]) end--;
                if(end==0) continue;
                NSRange last=[text.string rangeOfComposedCharacterSequenceAtIndex:end-1];
                error=nil;
                VNRectangleObservation *glyph=[text boundingBoxForRange:last error:&error];
                if(glyph==nil || error!=nil) continue;
                PGElementNode *node=[self nodeForText:text.string confidence:text.confidence
                    lineBounds:PGAdVisualImageBounds(line.boundingBox,request.regionOfInterest)
                    glyphBounds:PGAdVisualImageBounds(glyph.boundingBox,request.regionOfInterest) screenSize:size];
                if(node) return node;
            }
        } @catch(NSException *exception) { return nil; }
    }
    Class detectorClass = NSClassFromString(@"PGVisualIconDetector");
    if(detectorClass != Nil && [detectorClass respondsToSelector:@selector(sharedAdCloseDetector)])
    {
        id<PGAdVisualCloseFallbackDetector> detector = [(id)detectorClass sharedAdCloseDetector];
        if(detector != nil && [detector respondsToSelector:@selector(adCloseNodeInImage:screenSize:)])
        {
            return [detector adCloseNodeInImage:image screenSize:size];
        }
    }
    return nil;
}
@end
