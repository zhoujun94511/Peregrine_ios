#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <Vision/Vision.h>
#import "PGAdVisualClose.h"
#import "PGVisibilityEvidence.h"
#include <math.h>

static void Check(BOOL ok, NSString *reason)
{ if(!ok) @throw [NSException exceptionWithName:@"AdVisualCloseContract" reason:reason userInfo:nil]; }
static NSArray *Box(CGRect r) { return @[@(r.origin.x),@(r.origin.y),@(r.size.width),@(r.size.height)]; }
static NSDictionary *Fields(PGElementNode *node)
{
    return node ? @{@"type":node.type,@"label":node.label,@"identifier":node.identifier,
        @"rect":@[@(node.rect.left),@(node.rect.top),@(node.rect.width),@(node.rect.height)],
        @"enabled_unknown":@(node.enabled==nil),@"visibility":[node.visibility fields] ?: @{}} : @{};
}
static void CheckNode(PGElementNode *node, CGRect glyph, CGSize size)
{
    Check(node!=nil,@"Strong close intent plus the observed terminal corner glyph must produce a node");
    Check([node.type isEqual:@"Button"] && [node.label isEqual:@"Visual ad close"] && node.identifier.length==0,
        @"The pixel node must expose only the generic close identity");
    Check(node.enabled==nil && [node.visibility.basis isEqual:@"pixels"] && !node.visibility.knownAbsent,
        @"Pixel evidence must keep enabled and occlusion unknown");
    Check(node.visible && node.clickable && node.interactive && node.children.count==0,
        @"The result is one dedicated close control");
    Check(fabs(node.rect.left-glyph.origin.x*size.width)<=1 &&
        fabs(node.rect.top-(1-CGRectGetMaxY(glyph))*size.height)<=1 &&
        fabs(node.rect.width-glyph.size.width*size.width)<=1 && fabs(node.rect.height-glyph.size.height*size.height)<=1,
        @"Coordinates must convert only the original Vision glyph into screen points, without growing to the line");
}

static NSArray *ParserScenarios(void)
{
    // Synthetic semantic/geometry cases; the separate image mode runs actual
    // local Apple Vision against the private screenshot supplied via env.
    CGSize size=CGSizeMake(393,852);
    CGRect line=CGRectMake(.5594168753,.8950948123,.3939645024,.0208296074);
    CGRect glyph=CGRectMake(.9073519,.8950948,.04602786,.01800824);
    NSMutableArray *results=[NSMutableArray array];
    void (^scenario)(NSString *,void (^)(void))=^(NSString *name,void (^body)(void)) {
        NSMutableDictionary *row=[@{@"name":name,@"evidence_kind":@"synthetic parser contract"} mutableCopy];
        @try {body();row[@"passed"]=@YES;} @catch(NSException *e) {row[@"passed"]=@NO;row[@"reason"]=e.reason ?: e.name;}
        [results addObject:row];
    };
    for(NSString *text in @[@"Close and continue to app X",@"关闭广告 ×",@"Cerrar y volver a la app X"])
        scenario(text,^{CheckNode([PGAdVisualClose nodeForText:text confidence:1 lineBounds:line glyphBounds:glyph screenSize:size],glyph,size);});
    scenario(@"left_corner_and_minimum_confidence",^{
        CGRect l=CGRectMake(.02,.9,.18,.025),g=CGRectMake(.15,.902,.035,.02);
        CheckNode([PGAdVisualClose nodeForText:@"Close ad ×" confidence:.6 lineBounds:l glyphBounds:g screenSize:size],g,size);
    });
    for(NSString *text in @[@"Get app X",@"Install app X",@"Close and get app X",@"How to close an ad X",
        @"Article about closing advertisements X",@"X",@"Close X",@"Close and continue to app",
        @"X Close ad",@"Close ad X Install"])
        scenario([@"reject_text: " stringByAppendingString:text],^{
            Check([PGAdVisualClose nodeForText:text confidence:1 lineBounds:line glyphBounds:glyph screenSize:size]==nil,
                @"CTA, content, missing context or a nonterminal/missing glyph must not become a close target");
        });
    NSArray *geometry=@[
        @{@"name":@"body_close",@"line":Box(CGRectMake(.55,.5,.4,.03)),@"glyph":Box(CGRectMake(.9,.5,.046,.02))},
        @{@"name":@"line_crosses_top_twenty_percent",@"line":Box(CGRectMake(.55,.79,.4,.13)),@"glyph":Box(glyph)},
        @{@"name":@"out_of_image",@"line":Box(line),@"glyph":Box(CGRectMake(1.01,.9,.046,.02))},
        @{@"name":@"glyph_from_another_line",@"line":Box(CGRectMake(.02,.9,.2,.03)),@"glyph":Box(glyph)},
        @{@"name":@"middle_glyph",@"line":Box(CGRectMake(.2,.89,.5,.04)),@"glyph":Box(CGRectMake(.5,.9,.046,.02))},
        @{@"name":@"corner_crosses_twenty_percent",@"line":Box(CGRectMake(.5,.89,.4,.04)),@"glyph":Box(CGRectMake(.78,.9,.046,.02))},
        @{@"name":@"too_small",@"line":Box(line),@"glyph":Box(CGRectMake(.91,.9,8.0/393,.018))},
        @{@"name":@"too_large",@"line":Box(line),@"glyph":Box(CGRectMake(.86,.9,33.0/393,.018))},
        @{@"name":@"whole_line_as_glyph",@"line":Box(line),@"glyph":Box(line)},
        @{@"name":@"small_whole_line_as_glyph",@"line":Box(glyph),@"glyph":Box(glyph)}
    ];
    for(NSDictionary *test in geometry) scenario(test[@"name"],^{
        NSArray *l=test[@"line"],*g=test[@"glyph"];
        Check([PGAdVisualClose nodeForText:@"Close and continue to app X" confidence:1
            lineBounds:CGRectMake([l[0] doubleValue],[l[1] doubleValue],[l[2] doubleValue],[l[3] doubleValue])
            glyphBounds:CGRectMake([g[0] doubleValue],[g[1] doubleValue],[g[2] doubleValue],[g[3] doubleValue]) screenSize:size]==nil,
            @"Invalid, unrelated, oversized or non-corner glyph geometry must fail closed");
    });
    scenario(@"low_confidence",^{Check([PGAdVisualClose nodeForText:@"Close ad X" confidence:.59 lineBounds:line glyphBounds:glyph screenSize:size]==nil,@"Confidence below .6 must be rejected");});
    scenario(@"invalid_numeric_input",^{
        Check([PGAdVisualClose nodeForText:@"Close ad X" confidence:NAN lineBounds:line glyphBounds:glyph screenSize:size]==nil,@"Nonfinite confidence must fail closed");
        Check([PGAdVisualClose nodeForText:@"Close ad X" confidence:1 lineBounds:line glyphBounds:glyph screenSize:CGSizeZero]==nil,@"Missing point size must fail closed");
        Check([PGAdVisualClose nodeInImage:NULL screenSize:size]==nil,@"Missing image must fail closed");
    });
    return results;
}

static NSArray *ImageScenarios(void)
{
    NSMutableDictionary *result=[@{@"name":@"actual_local_vision_terminal_x",@"evidence_kind":@"actual Apple Vision on local screenshot"} mutableCopy];
    CGImageSourceRef source=NULL;CGImageRef image=NULL;
    @try {
        NSString *path=NSProcessInfo.processInfo.environment[@"PEREGRINE_AD_VISUAL_IMAGE"];
        Check(path.length>0,@"Set PEREGRINE_AD_VISUAL_IMAGE to the private local screenshot; it is never copied into tracked fixtures");
        source=CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],NULL);
        Check(source!=NULL,@"The actual local image must decode");
        image=CGImageSourceCreateImageAtIndex(source,0,NULL);Check(image!=NULL,@"The screenshot must contain a CGImage");
        result[@"image_pixels"]=@[@(CGImageGetWidth(image)),@(CGImageGetHeight(image))];
        Check(CGImageGetWidth(image)==1179 && CGImageGetHeight(image)==2556,@"This fixture is the captured 1179x2556 baseline, not a generated substitute");
        CGSize size=CGSizeMake(393,852);
        CGRect observedGlyph=CGRectNull;
        // Diagnostics collect actual OCR independently; no mocked observations
        // or synthetic glyph are passed to nodeInImage.
        if(@available(macOS 10.15,iOS 13.0,*)) {
            VNRecognizeTextRequest *request=[VNRecognizeTextRequest new];
            request.recognitionLevel=VNRequestTextRecognitionLevelAccurate;request.usesLanguageCorrection=NO;
            request.regionOfInterest=CGRectMake(0,.8,1,.2);
            if(@available(macOS 13.0,iOS 16.0,*)) request.automaticallyDetectsLanguage=YES;
            NSError *error=nil;
            VNImageRequestHandler *handler=[[VNImageRequestHandler alloc] initWithCGImage:image options:@{}];
            Check([handler performRequests:@[request] error:&error] && !error,@"Actual local Vision must complete successfully");
            NSMutableArray *observations=[NSMutableArray array];
            for(VNRecognizedTextObservation *observation in request.results) {
                VNRecognizedText *text=[observation topCandidates:1].firstObject;
                if(!text.string.length) continue;
                VNRectangleObservation *last=[text boundingBoxForRange:[text.string rangeOfComposedCharacterSequenceAtIndex:text.string.length-1] error:NULL];
                CGRect raw=last ? last.boundingBox : CGRectNull;
                CGRect inImage=last ? CGRectMake(raw.origin.x,.8+raw.origin.y*.2,raw.size.width,raw.size.height*.2) : CGRectNull;
                if([text.string isEqual:@"Close and continue to app X"] && last) observedGlyph=inImage;
                [observations addObject:@{@"text":text.string,@"confidence":@(text.confidence),@"roi_line":Box(observation.boundingBox),
                    @"roi_last_glyph":last ? Box(raw) : @[],@"image_last_glyph":last ? Box(inImage) : @[]}];
            }
            result[@"ocr"]=observations;
        }
        PGElementNode *node=[PGAdVisualClose nodeInImage:image screenSize:size];result[@"node"]=Fields(node);
        Check(!CGRectIsNull(observedGlyph),@"Actual OCR must identify the combined close line's terminal X");
        CheckNode(node,observedGlyph,size);
        Check(node.rect.left>350 && node.rect.top>=70 && node.rect.top<95 && node.rect.width<=32 && node.rect.height<=32,
            @"Actual OCR must return the small top-right X, separate from the disabled AX control at the left");
        result[@"passed"]=@YES;
    } @catch(NSException *e) {result[@"passed"]=@NO;result[@"reason"]=e.reason ?: e.name;}
    if(image) CGImageRelease(image);if(source) CFRelease(source);
    return @[result];
}

int main(int argc,const char *argv[])
{
    @autoreleasepool {
        NSArray *results=argc>1 && strcmp(argv[1],"image")==0 ? ImageScenarios() : ParserScenarios();
        puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:results options:0 error:NULL]
            encoding:NSUTF8StringEncoding].UTF8String);
        for(NSDictionary *result in results) if(![result[@"passed"] boolValue]) return 1;
    }
    return 0;
}
