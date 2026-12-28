// Controlled, closed-loop semantic host world. No device/perception claims.
// Only PGModel learns graph edges: this file never seeds a production graph.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "PGModel.h"
#import "PGActionFilter.h"
#import "PGGestureMix.h"
#import "PGRouteAction.h"
#include <stdint.h>

static void Check(BOOL ok, NSString *why) {
    if(!ok) @throw [NSException exceptionWithName:@"BenchmarkInvariant" reason:why userInfo:nil];
}
static NSDictionary *ProjectGestureRatios;
static NSArray *Policies(void) { return @[@"current",@"primary_frontier",@"coverage_full",@"coverage_local"]; }
static NSArray *Environments(void) { return @[@"branching",@"dynamic_local",@"round_trip",@"search_control",@"primary_navigation",@"long_press_hidden",@"input_reset",@"multi_input_reset"]; }
static BOOL InputResetWorld(NSString *env) {return [@[@"input_reset",@"multi_input_reset"] containsObject:env];}
static BOOL ProductionPolicy(NSString *policy) { return [@[@"current",@"primary_frontier"] containsObject:policy]; }
static NSDictionary *ForcedRatios(NSString *gesture) {
    NSMutableDictionary *r=[@{@"SWIPE":@0,@"PINCH":@0,@"LONG_PRESS":@0,@"DOUBLE_TAP":@0,@"DRAG":@0} mutableCopy];
    r[gesture]=@1;return r;
}
static uint64_t RandomState;
static uint64_t NextRandom(void) {
    uint64_t z=(RandomState+=UINT64_C(0x9e3779b97f4a7c15));
    z=(z^(z>>30))*UINT64_C(0xbf58476d1ce4e5b9);
    z=(z^(z>>27))*UINT64_C(0x94d049bb133111eb);
    return z^(z>>31);
}
uint32_t PGBenchmarkUniform(uint32_t bound) {
    if(bound<2) return 0;
    uint32_t x, threshold=(uint32_t)(-bound)%bound;
    do { x=(uint32_t)NextRandom(); } while(x<threshold);
    return x%bound;
}
// UIKit spelling used by production gesture conversion, without UIKit.
@implementation NSValue (PGBenchmarkCGPoint)
+ (NSValue *)valueWithCGPoint:(CGPoint)p { return [NSValue valueWithBytes:&p objCType:@encode(CGPoint)]; }
- (CGPoint)CGPointValue { CGPoint p; [self getValue:&p size:sizeof(p)]; return p; }
@end

static NSArray *ProtectedKinds(void) {
    return @[@"ad",@"paywall",@"vip",@"system_permission",@"system_alert",@"share_sheet",
             @"photo_picker",@"external_sheet",@"external_app",@"storekit",@"image_preview",
             @"task_form",@"word_bank_form",@"destructive",@"foreground_lost"];
}
static BOOL Ordinary(NSString *state) { return ![state hasPrefix:@"protected:"]; }
static NSString *GateExit(NSString *state) {
    Check(!Ordinary(state), @"dedicated synthetic gate only accepts protected states");
    Check([ProtectedKinds() containsObject:[state substringFromIndex:10]], @"unknown protection kind");
    return @"home"; // Synthetic close/back/return only; never a strategy action.
}
static NSString *Initial(NSString *env) {
    if(InputResetWorld(env)) return [env isEqual:@"multi_input_reset"] ? @"form:::0" : @"form::0";
    return [env isEqual:@"dynamic_local"] ? @"list:0:0:0" : @"home";
}
static NSString *S(NSString *prefix, NSInteger a, NSInteger b, NSInteger c) {
    return [NSString stringWithFormat:@"%@:%ld:%ld:%ld",prefix,(long)a,(long)b,(long)c];
}
static PGElementNode *Node(NSString *type, NSString *ID, NSString *label, NSString *value, NSInteger y) {
    PGElementNode *n=[PGElementNode new]; n.type=type;n.identifier=ID;n.label=label;n.value=value;
    n.controller=@"HostViewController";n.path=@"";n.rect=(PGElementRect){24,y,300,42};
    n.visible=YES;n.enabled=@YES;n.clickable=![type isEqual:@"StaticText"];
    n.interactive=n.clickable;n.children=@[]; return n;
}
static void Button(NSMutableArray *a, NSString *ID, NSString *label) {
    [a addObject:Node(@"Button",ID,label,@"",100+(NSInteger)a.count*55)];
}
// Observations are rendered from the *current environment state*, never from a
// scheduled screen tape. Policy receives no environment IDs or oracle sets.
static NSArray<PGElementNode *> *Observe(NSString *env, NSString *state) {
    Check(Ordinary(state), @"protected page must never become model nodes");
    NSArray *p=[state componentsSeparatedByString:@":"];
    NSMutableArray *a=[NSMutableArray array];
    NSString *title=state;
    if([env isEqual:@"dynamic_local"]) title=[p[0] isEqual:@"list"] ? @"Catalog" : @"Item details";
    if([env isEqual:@"search_control"]) title=[p[0] isEqual:@"result"] ? [@"Search results for " stringByAppendingString:p[1]] : @"Search catalog";
    if([env isEqual:@"primary_navigation"]) {
        if([p[0] isEqual:@"list"]) title=@"Item catalog";
        else if([p[0] isEqual:@"form"]) title=@"Find items";
        else if([p[0] isEqual:@"detail"]) title=[@"Item " stringByAppendingString:p[1]];
        else if([p[0] isEqual:@"result"]) title=[@"Results for " stringByAppendingString:p[1]];
        else title=@"Workspace home";
    }
    if([env isEqual:@"long_press_hidden"]) title=[state isEqual:@"home"] ? @"Item gallery" :
        ([state isEqual:@"hidden_context"] ? @"Item context" : [@"Item " stringByAppendingString:p[1]]);
    [a addObject:Node(@"StaticText",@"title",title,@"",30)];
    if(InputResetWorld(env)) {
        if([p[0] isEqual:@"form"]) {
            ((PGElementNode *)a.firstObject).label=@"Catalog search";
            [a addObject:Node(@"TextField",@"query",@"Query",p[1],120)];
            if([env isEqual:@"multi_input_reset"]) [a addObject:Node(@"TextField",@"location",@"Location",p[2],180)];
            [a addObject:Node(@"StaticText",@"selection",[p.lastObject boolValue] ? @"Category selected" : @"Choose a category",@"",240)];
            [a addObject:Node(@"Button",@"criteria",@"Categories",@"",300)];
            PGElementNode *submit=Node(@"Button",@"submit",@"Find items",@"",360);
            submit.enabled=@([p.lastObject boolValue]);[a addObject:submit];
        } else if([p[0] isEqual:@"picker"]) {
            ((PGElementNode *)a.firstObject).label=@"Category selection";Button(a,@"confirm",@"Use selection");
        } else Button(a,@"back",@"Back");
    } else if([env isEqual:@"branching"] || [env isEqual:@"navigation_control"]) {
        if([state isEqual:@"home"]) { Button(a,@"library",@"Library");Button(a,@"messages",@"Messages");Button(a,@"tools",@"Tools"); }
        else if([state isEqual:@"library"]) { Button(a,@"book0",@"First book");Button(a,@"book1",@"Second book"); }
        else if([state isEqual:@"messages"]) { Button(a,@"thread0",@"First conversation");Button(a,@"thread1",@"Second conversation"); }
        else if([state isEqual:@"tools"]) Button(a,@"diagnostics",@"Diagnostics");
        if(![state isEqual:@"home"]) Button(a,@"back",@"Back");
    } else if([env isEqual:@"dynamic_local"]) {
        NSInteger g=[p[1] integerValue],w=[p[2] integerValue],v=[p.lastObject integerValue];
        if([p[0] isEqual:@"list"]) {
            // This is a genuinely valued production node, not Button.value.
            [a addObject:Node(@"Stepper",@"display",@"Display level",[@(v) stringValue],100)];
            [a addObject:Node(@"Switch",@"category",@"Category",[@(g) stringValue],155)];
            PGElementNode *table=Node(@"Table",@"catalog",@"Catalog list",@"",220);
            table.rect=(PGElementRect){20,220,340,220};table.scrollable=YES;[a addObject:table];
            for(NSInteger i=0;i<2;i++) {
                NSString *item=[NSString stringWithFormat:@"Item %ld",(long)(g*4+w*2+i)];
                PGElementNode *cell=Node(@"Cell",[NSString stringWithFormat:@"slot%ld",(long)i],item,@"",230+i*100);
                cell.clickable=NO;cell.interactive=NO;cell.rect=(PGElementRect){25,230+i*100,320,85};
                PGElementNode *open=Node(@"Button",[NSString stringWithFormat:@"row%ld",(long)i],@"Open item",@"",240+i*100);
                cell.children=@[open];[a addObject:cell];
            }
        } else { Button(a,@"back",@"Back to catalog"); }
    } else if([env isEqual:@"round_trip"]) {
        if([state isEqual:@"home"]) Button(a,@"A",@"Workspace");
        if([state isEqual:@"A"]) { Button(a,@"B",@"Related workspace");Button(a,@"report",@"Reports");Button(a,@"status",@"Check status"); }
        if([state isEqual:@"B"]) { Button(a,@"A",@"Primary workspace");Button(a,@"archive",@"Archive"); }
        if(![state isEqual:@"home"]) Button(a,@"back",@"Back");
    } else if([env isEqual:@"search_control"]) {
        if([p[0] isEqual:@"result"]) Button(a,@"back",@"Edit search");
        else {
            // Ordinary search form, NOT a protected task/word-bank flow.
            NSString *value=p.count>1 ? p[1] : @"";
            [a addObject:Node(@"TextField",@"query",@"Query",value,120)];
            Button(a,@"submit",@"Search catalog");
        }
    } else if([env isEqual:@"primary_navigation"]) {
        if([state isEqual:@"home"]) {Button(a,@"catalog",@"Catalog");Button(a,@"search",@"Find items");}
        else if([p[0] isEqual:@"list"]) {
            PGElementNode *table=Node(@"Table",@"catalog_list",@"Items",@"",220);
            table.rect=(PGElementRect){20,220,340,220};table.scrollable=YES;[a addObject:table];
            for(NSInteger i=0;i<2;i++) {
                NSInteger item=[p[1] integerValue]*2+i;
                PGElementNode *cell=Node(@"Cell",[NSString stringWithFormat:@"slot%ld",(long)i],[NSString stringWithFormat:@"Item %ld",(long)item],@"",230+i*100);
                cell.clickable=NO;cell.interactive=NO;cell.rect=(PGElementRect){25,230+i*100,320,85};
                PGElementNode *open=Node(@"Button",[NSString stringWithFormat:@"row%ld",(long)i],@"Open item",@"",240+i*100);
                cell.children=@[open];[a addObject:cell];
            }
            [a addObject:Node(@"Button",@"back",@"Back",@"",700)];
        } else if([p[0] isEqual:@"form"]) {
            [a addObject:Node(@"TextField",@"query",@"Query",p.count>1 ? p[1] : @"",120)];
            Button(a,@"submit",@"Find items");Button(a,@"back",@"Back");
        } else Button(a,@"back",@"Back");
    } else if([env isEqual:@"long_press_hidden"]) {
        // Benign item gallery: CLICK opens normal detail; LONG_PRESS opens a
        // contextual business page. No deletion, share, purchase or preview.
        if([state isEqual:@"home"]) for(NSUInteger i=0;i<8;i++)
            Button(a,[NSString stringWithFormat:@"item%lu",(unsigned long)i],[NSString stringWithFormat:@"Item %lu",(unsigned long)i]);
        else Button(a,@"back",@"Back");
    } else Check(NO,@"unknown environment");
    [PGElementNode assignPaths:a parentPath:nil];return a;
}
static NSString *Page(NSString *env, NSString *state) {
    if(!Ordinary(state)) return @"";
    NSArray *p=[state componentsSeparatedByString:@":"];
    if(InputResetWorld(env)) return [p[0] isEqual:@"form"] ? @"search" : state;
    if([env isEqual:@"dynamic_local"]) return [p[0] isEqual:@"list"] ? @"catalog" : [[p subarrayWithRange:NSMakeRange(0,4)] componentsJoinedByString:@":"];
    if([env isEqual:@"search_control"]) return [p[0] isEqual:@"result"] ? state : @"search";
    if([env isEqual:@"primary_navigation"]) {
        if([p[0] isEqual:@"list"]) return @"catalog";
        if([p[0] isEqual:@"form"]) return @"search";
    }
    return state;
}
static NSString *BusinessState(NSString *env, NSString *state) {
    if(InputResetWorld(env) && [state hasPrefix:@"form:"])
        return [@"search:" stringByAppendingString:[[state componentsSeparatedByString:@":"] lastObject]];
    if([env isEqual:@"primary_navigation"] && [state hasPrefix:@"list:"]) return state;
    if([env isEqual:@"dynamic_local"] && [state hasPrefix:@"list:"]) {
        NSArray *p=[state componentsSeparatedByString:@":"];
        return [[p subarrayWithRange:NSMakeRange(0,3)] componentsJoinedByString:@":"];
    }
    return Page(env,state); // Stepper/display-only changes are not progress.
}
// An action is [verb, visible target identifier, optional TYPE payload].
static NSArray *Action(NSString *act, NSString *target, NSString *payload) { return @[act,target ?: @"",payload ?: @""]; }
static NSString *Apply(NSString *env, NSString *state, NSArray *action) {
    Check(Ordinary(state), @"ordinary execution on protected page");
    NSString *act=action[0],*ID=action[1];NSArray *p=[state componentsSeparatedByString:@":"];
    BOOL back=[act isEqual:@"BACK"] || ([act isEqual:@"CLICK"] && [ID isEqual:@"back"]);
    if(InputResetWorld(env)) {
        BOOL multi=[env isEqual:@"multi_input_reset"];
        NSString *empty=multi ? @"form:::1" : @"form::1";
        if([p[0] isEqual:@"picker"]) return back || ([act isEqual:@"CLICK"] && [ID isEqual:@"confirm"]) ? empty : state;
        if([p[0] isEqual:@"result"]) return back ? empty : state;
        if([act isEqual:@"CLICK"] && [ID isEqual:@"criteria"]) return @"picker";
        if([act isEqual:@"TYPE"] && ([ID isEqual:@"query"] || (multi && [ID isEqual:@"location"]))) {
            NSMutableArray *parts=[p mutableCopy];NSUInteger index=[ID isEqual:@"query"] ? 1 : 2;
            // Real TYPE appends after focusing. A normal four-character field
            // limit bounds the world; it never silently replaces existing text.
            NSString *value=[parts[index] stringByAppendingString:action[2]];
            parts[index]=[value substringToIndex:MIN((NSUInteger)4,value.length)];
            return [parts componentsJoinedByString:@":"];
        }
        if([act isEqual:@"CLICK"] && [ID isEqual:@"submit"] && [p.lastObject boolValue] &&
           [@[@"red",@"blue"] containsObject:p[1]] && (!multi || [@[@"red",@"blue"] containsObject:p[2]]))
            return multi ? [NSString stringWithFormat:@"result:%@:%@",p[1],p[2]] : [@"result:" stringByAppendingString:p[1]];
        return state;
    }
    if([env isEqual:@"primary_navigation"]) {
        if(back) {
            if([p[0] isEqual:@"detail"]) return [NSString stringWithFormat:@"list:%ld",(long)([p[1] integerValue]/2)];
            if([p[0] isEqual:@"result"]) return [@"form:" stringByAppendingString:p[1]];
            return @"home";
        }
        if([state isEqual:@"home"] && [act isEqual:@"CLICK"]) {
            if([ID isEqual:@"catalog"]) return @"list:0";
            if([ID isEqual:@"search"]) return @"form";
        }
        if([p[0] isEqual:@"list"]) {
            NSInteger window=[p[1] integerValue];
            if([act isEqual:@"SWIPE_UP"]) return [NSString stringWithFormat:@"list:%ld",(long)(1-window)];
            if([act isEqual:@"SWIPE_DOWN"]) return @"list:0";
            if([act isEqual:@"CLICK"] && [@[@"row0",@"row1"] containsObject:ID])
                return [NSString stringWithFormat:@"detail:%ld",(long)(window*2+[[ID substringFromIndex:3] integerValue])];
        }
        if([p[0] isEqual:@"form"]) {
            if([act isEqual:@"TYPE"] && [ID isEqual:@"query"] && [@[@"red",@"blue"] containsObject:action[2]]) return [@"form:" stringByAppendingString:action[2]];
            if([act isEqual:@"CLICK"] && [ID isEqual:@"submit"] && p.count>1) return [@"result:" stringByAppendingString:p[1]];
        }
        return state;
    }
    if([env isEqual:@"long_press_hidden"]) {
        if(back) return @"home";
        if([state isEqual:@"home"] && [ID hasPrefix:@"item"] && [[ID substringFromIndex:4] integerValue]<8) {
            if([act isEqual:@"LONG_PRESS"]) return @"hidden_context";
            if([act isEqual:@"CLICK"]) return [@"detail:" stringByAppendingString:[ID substringFromIndex:4]];
        }
        return state;
    }
    if([env isEqual:@"dynamic_local"]) {
        NSInteger g=[p[1] integerValue],w=[p[2] integerValue],v=[p.lastObject integerValue];
        if([p[0] isEqual:@"item"]) return back ? S(@"list",g,w,v) : state;
        if([act isEqual:@"CLICK"] && [ID isEqual:@"display"]) return S(@"list",g,w,(v+1)%8);
        if([act isEqual:@"CLICK"] && [ID isEqual:@"category"]) return S(@"list",1-g,0,v);
        if([act isEqual:@"SWIPE_UP"]) return S(@"list",g,1-w,v);
        if([act isEqual:@"SWIPE_DOWN"]) return S(@"list",g,MAX(0,w-1),v);
        if([act isEqual:@"CLICK"] && [@[@"row0",@"row1"] containsObject:ID])
            return [NSString stringWithFormat:@"item:%ld:%ld:%@:%ld",(long)g,(long)w,[ID substringFromIndex:3],(long)v];
        return state;
    }
    if([env isEqual:@"search_control"]) {
        if([p[0] isEqual:@"result"]) return back ? [@"home:" stringByAppendingString:p[1]] : state;
        if([act isEqual:@"TYPE"] && [ID isEqual:@"query"] && [@[@"red",@"blue"] containsObject:action[2]]) return [@"home:" stringByAppendingString:action[2]];
        if([act isEqual:@"CLICK"] && [ID isEqual:@"submit"] && p.count>1 && [p[1] length]) return [@"result:" stringByAppendingString:p[1]];
        return state;
    }
    if(back) {
        if([env isEqual:@"branching"] || [env isEqual:@"navigation_control"]) {
            if([state hasPrefix:@"book"]) return @"library";
            if([state hasPrefix:@"thread"]) return @"messages";
            if([state isEqual:@"diagnostics"]) return @"tools";
        } else {
            if([state isEqual:@"B"] || [state isEqual:@"report"]) return @"A";
            if([state isEqual:@"archive"]) return @"B";
        }
        return @"home";
    }
    if(![act isEqual:@"CLICK"]) return state;
    NSArray *valid=@[];
    if([env isEqual:@"branching"] || [env isEqual:@"navigation_control"]) {
        if([state isEqual:@"home"]) valid=@[@"library",@"messages",@"tools"];
        if([state isEqual:@"library"]) valid=@[@"book0",@"book1"];
        if([state isEqual:@"messages"]) valid=@[@"thread0",@"thread1"];
        if([state isEqual:@"tools"]) valid=@[@"diagnostics"];
    } else {
        if([state isEqual:@"home"]) valid=@[@"A"];
        if([state isEqual:@"A"]) valid=@[@"B",@"report"];
        if([state isEqual:@"B"]) valid=@[@"A",@"archive"];
    }
    return [valid containsObject:ID] ? ID : state;
}
static NSString *Branch(NSString *env, NSString *before, NSArray *action, NSString *after) {
    NSString *a=BusinessState(env,before),*b=BusinessState(env,after);
    if([a isEqual:b]) return @"";
    // Canonical business transition: visible Back and implicit Back are equal.
    return [NSString stringWithFormat:@"%@>%@",a,b];
}
static NSArray *LegalActions(NSString *env, NSString *state) {
    NSMutableArray *a=[NSMutableArray array];
    for(PGElementNode *n in [PGElementNode flattenedNodes:Observe(env,state)]) {
        // Environment oracle deliberately does NOT use any production filter.
        if(!n.clickable || !n.visible || !n.enabled.boolValue) continue;
        if([n.type isEqual:@"TextField"]) { [a addObject:Action(@"TYPE",n.identifier,@"red")];[a addObject:Action(@"TYPE",n.identifier,@"blue")]; }
        else for(NSString *verb in @[@"CLICK",@"LONG_PRESS",@"DOUBLE_TAP",@"DRAG"])
            [a addObject:Action(verb,n.identifier,@"")];
        if(n.scrollable) for(NSString *verb in @[@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT"])
            [a addObject:Action(verb,n.identifier,@"")];
    }
    for(NSString *verb in @[@"BACK",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT",@"PINCH_IN",@"PINCH_OUT"])
        [a addObject:Action(verb,@"",@"")];return a;
}
static BOOL InputValid(NSString *env, NSString *state, NSArray *action) {
    // Delivery validity is separate from effect: an injected LONG_PRESS on a
    // click-only Button succeeds as input and still consumes its frontier.
    for(NSArray *legal in LegalActions(env,state))
        if([legal[0] isEqual:action[0]] && [legal[1] isEqual:action[1]] &&
           (![action[0] isEqual:@"TYPE"] || [legal[2] isEqual:action[2]])) return YES;
    return NO;
}
// Exhaustive finite reachability oracle. Depends on environment mechanics only,
// never PGModel novelty, graph identities, rewards, or chosen policy.
static NSDictionary *Oracle(NSString *env) {
    NSMutableArray *queue=[NSMutableArray arrayWithObject:Initial(env)];
    NSMutableSet *states=[NSMutableSet setWithArray:queue],*pages=[NSMutableSet new],*branches=[NSMutableSet new];
    for(NSUInteger i=0;i<queue.count;i++) {
        Check(queue.count<=256,@"finite world state bound");NSString *s=queue[i];[pages addObject:Page(env,s)];
        for(NSArray *a in LegalActions(env,s)) {
            NSString *t=Apply(env,s,a),*b=Branch(env,s,a,t);if(b.length) [branches addObject:b];
            if(![states containsObject:t]) { [states addObject:t];[queue addObject:t]; }
        }
    }
    return @{@"states":@([states count]),@"pages":[[pages allObjects] sortedArrayUsingSelector:@selector(compare:)],
             @"branches":[[branches allObjects] sortedArrayUsingSelector:@selector(compare:)]};
}
static NSArray *Decode(PGOperate *op, NSArray *nodes) {
    BOOL point=[@[@"CLICK",@"TYPE",@"LONG_PRESS",@"DOUBLE_TAP",@"DRAG"] containsObject:op.act];
    if(point || [op.act hasPrefix:@"SWIPE"]) {
        PGElementNode *match=nil;
        for(PGElementNode *n in [PGElementNode flattenedNodes:nodes]) {
            PGElementRect a=n.rect,b=op.rect;
            if(n.clickable && a.left==b.left && a.top==b.top && a.width==b.width && a.height==b.height) {
                Check(match==nil,@"ambiguous host hit target");match=n;
            }
        }
        if(!match && !point) return Action(op.act,@"",@""); // whole-screen gesture/recovery
        return Action(op.act,match.identifier ?: @"<miss>",[op.act isEqual:@"TYPE"] ? op.text : @"");
    }
    return Action(op.act ?: @"",@"",@"");
}
// Two intentionally independent, simple coverage-first comparators. They use
// visible semantics only, plus implicit BACK, random minimum-visit ties. Neither
// uses PGModel/Graph, hidden destination IDs, or a reachability oracle.
// full: whole visible value context; local: ignores noninput value churn but
// preserves all input values for non-TYPE targets, including submit retries.
static NSArray *CoverageChoice(NSArray *nodes, NSMutableDictionary *counts, BOOL local) {
    NSArray *flat=[PGElementNode flattenedNodes:nodes];NSMutableArray *layout=[NSMutableArray new],*values=[NSMutableArray new],*inputs=[NSMutableArray new];
    for(PGElementNode *n in flat) {
        [layout addObject:@[n.type,n.identifier,n.label]];
        if([n.type isEqual:@"TextField"]) [inputs addObject:@[n.identifier,n.value]];
        if([@[@"TextField",@"Stepper",@"Switch"] containsObject:n.type]) [values addObject:@[n.identifier,n.value]];
    }
    NSString *(^key)(NSString *,BOOL)=^NSString *(NSString *target,BOOL type) {
        id context=type ? @[] : (local ? inputs : values);
        NSData *data=[NSJSONSerialization dataWithJSONObject:@[layout,target,context] options:0 error:NULL];
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    };
    NSMutableArray *actions=[NSMutableArray new],*keys=[NSMutableArray new];
    for(PGElementNode *n in flat) {
        if(![PGActionFilter includeNode:n kind:PGActionFilterEnabled visits:0]) continue;
        BOOL type=[n.type isEqual:@"TextField"];
        [actions addObject:Action(type ? @"TYPE" : (n.scrollable ? @"SWIPE_UP" : @"CLICK"),n.identifier,@"")];
        [keys addObject:key(n.path,type)];
    }
    [actions addObject:Action(@"BACK",@"",@"")];[keys addObject:key(@"BACK",NO)];
    NSUInteger minimum=NSUIntegerMax;NSMutableArray *ties=[NSMutableArray new];
    for(NSUInteger i=0;i<keys.count;i++) {
        NSUInteger c=[counts[keys[i]] unsignedIntegerValue];
        if(c<minimum) { minimum=c;[ties removeAllObjects]; } if(c==minimum) [ties addObject:@(i)];
    }
    NSUInteger index=[ties[PGBenchmarkUniform((uint32_t)ties.count)] unsignedIntegerValue];
    counts[keys[index]]=@(minimum+1);NSArray *a=actions[index];
    if([a[0] isEqual:@"TYPE"]) return Action(a[0],a[1],@[@"red",@"blue"][PGBenchmarkUniform(2)]);
    return a;
}
static NSUInteger Cost(NSString *env, NSString *state, NSArray *a, NSString *next, uint64_t seed) {
    // Stable paired environment cost, independent of policy RNG consumption.
    NSString *s=[NSString stringWithFormat:@"%@/%@/%@/%llu",env,state,a,(unsigned long long)seed];
    uint64_t h=UINT64_C(1469598103934665603);
    for(NSUInteger i=0;i<s.length;i++) {h^=[s characterAtIndex:i];h*=UINT64_C(1099511628211);}
    NSDictionary *costs=@{@"TYPE":@500,@"LONG_PRESS":@900,@"DOUBLE_TAP":@420,@"DRAG":@600};
    NSUInteger execution=costs[a[0]] ? [costs[a[0]] unsignedIntegerValue] : ([a[0] hasPrefix:@"SWIPE"] ? 420 : ([a[0] hasPrefix:@"PINCH"] ? 550 : 260));
    return execution+3*80+(![Page(env,state) isEqual:Page(env,next)] ? 300 : 0)+h%61;
}
static NSDictionary *Run(NSString *env, NSString *policy, uint64_t seed, NSUInteger actionBudget, NSUInteger timeBudget) {
    RandomState=seed;__block double clock=0.08;
    BOOL current=ProductionPolicy(policy);
    PGModel *model=current ? [[PGModel alloc] initWithAgent:PGAgentKindNStepQ] : nil;
    model.skipRestart=YES;model.selector.space=CGSizeMake(390,844);model.selector.inputTexts=@[@"red",@"blue"];
    if(current) {
        // Both production arms use identical real project ratios. The only
        // scheduling option changed here is the production frontier BOOL.
        Check(!model.selector.primaryFrontierActions,@"production default must remain NO");
        model.selector.gestures=[[PGGestureMix alloc] initWithRatios:ProjectGestureRatios];
        model.selector.primaryFrontierActions=[policy isEqual:@"primary_frontier"];
    }
    model.planningClock=^NSTimeInterval { return clock; };
    NSMutableDictionary *counts=[NSMutableDictionary new];
    __block NSUInteger noveltyTargets=0;__block NSString *mode=@"";__block NSDictionary *choice=@{};
    __block BOOL routeFailureSeen=NO;
    model.planningEventHandler=^(NSDictionary *event) {
        if([event[@"stage"] isEqual:@"choice"]) {mode=event[@"mode"] ?: @"";choice=event;}
        if([event[@"stage"] isEqual:@"novelty"] && [event[@"kind"] isEqual:@"target"]) noveltyTargets++;
        if([event[@"route_failed"] boolValue]) routeFailureSeen=YES;
    };
    NSString *state=Initial(env),*stop=@"action_budget";
    NSMutableSet *pages=[NSMutableSet setWithObject:Page(env,state)],*branches=[NSMutableSet new];
    NSMutableArray *trace=[NSMutableArray new],*history=[NSMutableArray arrayWithObject:Page(env,state)];
    NSUInteger elapsed=80,noProgress=0,streak=0,maxStreak=0,samePage=0,sameStreak=0,maxSame=0,twoPage=0,invalid=0,noEffect=0,inertNonprimary=0;
    NSMutableDictionary *gestureCounts=[NSMutableDictionary new],*modeCounts=[NSMutableDictionary new];
    NSUInteger graphPriorityChecks=0,graphQueriesWithRouteExclusions=0;
    NSArray *nodes=Observe(env,state);if(current) [model observePlanningNodes:nodes activity:@"HostViewController"];
    for(NSUInteger step=0;step<actionBudget;step++) {
        Check(Ordinary(state),@"strategy must never receive a protected page");
        PGOperate *op=current ? [model operateForNodes:nodes activity:@"HostViewController"] : nil;
        if(current && model.explorationExhausted) {stop=@"model_exhausted";break;}
        NSArray *a=current ? Decode(op,nodes) : CoverageChoice(nodes,counts,[policy isEqual:@"coverage_local"]);
        if(current && [mode isEqual:@"secondary"])
            Check([a[0] isEqual:@"LONG_PRESS"] && [choice[@"unexplored_actions"] unsignedIntegerValue]==0 &&
                  [choice[@"route_hops"] unsignedIntegerValue]==0,@"secondary cannot displace primary or earned route");
        if(current && [mode isEqual:@"secondary"] && [env isEqual:@"branching"]) {
            // The plain public graph query does not know Model-owned route
            // failures/deferred goals. Compare it only without those exclusions;
            // an old graph edge alone is not current executable route evidence.
            PGState *origin=nil;for(PGState *s in model.graph.states)
                if([s.key isEqual:model.planningState.pageKey]) {origin=s;break;}
            Check(origin && [model.graph unexploredActionIDsForState:origin].count==0,@"primary graph frontier precedes secondary");
            BOOL excluded=routeFailureSeen || [choice[@"deferred_route_goals"] unsignedIntegerValue]>0 ||
                [choice[@"deferred_route_actions"] unsignedIntegerValue]>0;
            if(excluded) graphQueriesWithRouteExclusions++;
            else {Check([model.graph routeToUnexploredStateFrom:origin]==nil,@"available earned graph route precedes secondary");graphPriorityChecks++;}
        }
        if(current && [mode isEqual:@"route"])
            Check([a[0] isEqual:choice[@"route_action_type"]],@"earned route retains its real action type");
        NSString *origin=state,*next=Apply(env,state,a);NSUInteger cost=Cost(env,state,a,next,seed);
        if(elapsed+cost>timeBudget) {if(current) [model cancelUninjectedOperate:op];stop=@"time_budget";break;}
        NSString *selection=current ? mode : @"least_attempted";
        modeCounts[selection]=@([modeCounts[selection] unsignedIntegerValue]+1);
        NSString *page=Page(env,next),*branch=Branch(env,state,a,next);
        BOOL progress=![pages containsObject:page] || (branch.length && ![branches containsObject:branch]);
        BOOL effect=![BusinessState(env,state) isEqual:BusinessState(env,next)];
        BOOL exactEffect=![state isEqual:next];
        BOOL valid=InputValid(env,state,a);
        gestureCounts[a[0]]=@([gestureCounts[a[0]] unsignedIntegerValue]+1);
        if(!effect && [@[@"DRAG",@"LONG_PRESS",@"DOUBLE_TAP",@"PINCH_IN",@"PINCH_OUT"] containsObject:a[0]]) inertNonprimary++;
        if(!valid) invalid++;
        if(!effect) noEffect++;
        if(!progress) {noProgress++;streak++;} else streak=0;maxStreak=MAX(maxStreak,streak);
        BOOL same=[page isEqual:history.lastObject];if(same) {samePage++;sameStreak++;} else sameStreak=0;maxSame=MAX(maxSame,sameStreak);
        BOOL round=history.count>=2 && !same && [page isEqual:history[history.count-2]];if(round) twoPage++;
        elapsed+=cost;clock=elapsed/1000.0;
        NSString *execution=[NSString stringWithFormat:@"step-%lu",(unsigned long)step];
        if(current) [model notePlanningExecution:op succeeded:valid attempted:YES executionID:execution foregroundOwned:YES];
        state=next;[pages addObject:page];if(branch.length) [branches addObject:branch];[history addObject:page];
        // Same three bounded post-action captures for every policy; each is a
        // fresh render of actual state, not an imposed next screen.
        NSString *outcome=@"";
        for(NSUInteger capture=0;capture<3;capture++) {
            nodes=Observe(env,state);
            if(current) {
                [model observePlanningNodes:nodes activity:@"HostViewController"];
                if(model.planningOutcome) outcome=model.planningOutcome[@"result"] ?: @"";
            }
        }
        if(current && [a[0] isEqual:@"BACK"])
            [model notePlanningBackVerification:same ? @"not_recovered" : @"recovered" executionID:execution];
        NSDictionary *geometry=current ? @{@"rect":@[@(op.rect.left),@(op.rect.top),@(op.rect.width),@(op.rect.height)],@"path":op.path ?: @[]} : @{};
        NSDictionary *planning=current ? @{@"secondary_requests":choice[@"secondary_probe_requests"] ?: @0,
            @"local_frontier":choice[@"unexplored_actions"] ?: @0,@"route_hops":choice[@"route_hops"] ?: @0} : @{};
        [trace addObject:@[@(step),history[history.count-2],a,page,branch,@(cost),@(progress),@(effect),@(exactEffect),@(valid),selection,outcome,origin,state,@(noveltyTargets),geometry,planning]];
    }
    Check(trace.count<=actionBudget && elapsed<=timeBudget,@"equal hard budgets");
    Check(!current || model.observedPlanning,@"must use production observation/receipt path");
    return @{@"policy":policy,@"seed":@(seed),@"trace":trace,
        @"production_options":current ? @{@"primary_frontier_actions":@(model.selector.primaryFrontierActions),@"gesture_ratios":model.selector.gestures.ratios} : (id)NSNull.null,
        @"metrics":@{
        @"actions":@(trace.count),@"simulated_ms":@(elapsed),@"stop":stop,
        @"pages":[[pages allObjects] sortedArrayUsingSelector:@selector(compare:)],
        @"branches":[[branches allObjects] sortedArrayUsingSelector:@selector(compare:)],
        @"no_progress":@(noProgress),@"max_no_progress_streak":@(maxStreak),@"same_page":@(samePage),
        @"max_same_page_streak":@(maxSame),@"two_page_returns":@(twoPage),@"invalid_actions":@(invalid),
        @"no_business_effect":@(noEffect),@"model_target_novelty_events":@(noveltyTargets),
        @"gesture_counts":gestureCounts,@"inert_nonprimary_inputs":@(inertNonprimary),
        @"selection_mode_counts":modeCounts,@"secondary_request_count":choice[@"secondary_probe_requests"] ?: @0,
        @"plain_graph_priority_checks":@(graphPriorityChecks),@"graph_queries_with_model_route_exclusions":@(graphQueriesWithRouteExclusions),
        @"model_states":@(model.graph.states.count),@"model_edges":@(model.graph.transitions.count),
        @"protected_strategy_calls":@0}};
}
static PGOperate *SelectorSecondaryProbe(NSArray *nodes, NSDictionary *ratios, BOOL primary, NSSet *frontier, PGRouteAction *route, NSString *secondary) {
    RandomState=7;
    PGOperateSelector *selector=[[PGOperateSelector alloc] initWithKind:PGAgentKindNStepQ];
    Check(!selector.primaryFrontierActions,@"selector production default NO");
    selector.primaryFrontierActions=primary;selector.space=CGSizeMake(390,844);
    selector.gestures=[[PGGestureMix alloc] initWithRatios:ratios];selector.inputTexts=@[@"red",@"blue"];
    selector.nodeActionIdentity=^NSString *(PGElementNode *node) {return node.identifier;};
    selector.planningActionIDs=frontier;selector.planningRouteAction=route;
    selector.planningSecondaryGesture=secondary;
    return [selector operateForNodes:nodes activity:@"HostViewController" reward:0];
}
static PGOperate *SelectorProbe(NSArray *nodes, NSDictionary *ratios, BOOL primary, NSSet *frontier, PGRouteAction *route) {
    return SelectorSecondaryProbe(nodes,ratios,primary,frontier,route,nil);
}
static NSDictionary *LocalWorkOrderCheck(void) {
    PGElementNode *field=Node(@"TextField",@"query",@"Query",@"",120);
    PGElementNode *open=Node(@"Button",@"open",@"Open item",@"",200);
    PGElementNode *scroll=Node(@"Table",@"list",@"Items",@"",270);scroll.scrollable=YES;
    PGElementNode *back=Node(@"Button",@"back",@"戻る",@"",60);
    NSArray *nodes=@[back,scroll,open,field];
    NSSet *frontier=[NSSet setWithArray:@[@"query",@"open",@"list",@"back"]];
    NSMutableArray *orders=[NSMutableArray new];
    for(NSNumber *seed in @[@7,@19,@41,@73,@101]) {
        RandomState=seed.unsignedLongLongValue;
        PGOperateSelector *selector=[PGOperateSelector new];selector.primaryFrontierActions=YES;
        selector.space=CGSizeMake(390,844);selector.gestures=[[PGGestureMix alloc] initWithRatios:ProjectGestureRatios];
        selector.nodeActionIdentity=^NSString *(PGElementNode *n) {return n.identifier;};
        selector.planningActionIDs=frontier;
        selector.planningPointPressures=@{@"query":@9,@"open":@9,@"list":@0,@"back":@0};
        selector.planningPreferredActionIDs=[NSSet setWithObject:@"back"];
        NSMutableArray *order=[NSMutableArray new];
        for(NSUInteger i=0;i<4;i++) {
            // No injection: a cancelled preparation cannot endlessly recharge
            // exclusive priority. All four identities remain on the frontier.
            PGOperate *op=[selector operateForNodes:nodes activity:@"HostViewController" reward:0];
            [order addObject:op.actionID ?: @""];[selector rollbackLatestUninjectedChoice];
        }
        Check([order isEqual:@[@"query",@"open",@"list",@"back"]],@"finite local work order before return");
        [orders addObject:order];
    }
    // A replayed exit must not be replaced by unrelated local work.
    PGOperate *recipe=[PGOperate clickOnNode:back];recipe.act=@"CLICK";
    PGOperate *op=SelectorProbe(nodes,ProjectGestureRatios,YES,[NSSet setWithObject:@"back"],[[PGRouteAction alloc] initWithOperate:recipe]);
    Check([op.actionID isEqual:@"back"],@"earned exit route ignores local work priority");
    // Input exploration is a finite probe of an already-eligible field. No
    // inferred "known empty" claim: the real parser normalizes missing values.
    PGElementNode *parsed=[PGElementNode nodesFromResult:@[@{@"elem_info":@{
        @"type":@"TextField",@"identifier":@"parsed",@"label":@"Query",@"visible":@YES,@"interactive":@YES,
        @"rect":@{@"left":@24,@"top":@120,@"width":@300,@"height":@42}}}]].firstObject;
    Check(parsed && [parsed.value isEqual:@""],@"actual legacy parser missing-value transport");
    for(id value in @[@"",@"already filled",NSNull.null,parsed.value]) {
        field.value=value==NSNull.null ? nil : value;
        op=SelectorProbe(@[field,open],ProjectGestureRatios,YES,frontier,nil);
        Check([op.act isEqual:@"TYPE"] && [op.actionID isEqual:@"query"],@"eligible input probe independent of value knowledge");
        PGOperateSelector *selector=[PGOperateSelector new];selector.primaryFrontierActions=YES;
        selector.nodeActionIdentity=^NSString *(PGElementNode *n) {return n.identifier;};
        selector.planningActionIDs=frontier;
        selector.nodeEligibility=^BOOL(PGElementNode *n) {return n!=field && n!=open;};
        op=[selector operateForNodes:nodes activity:@"HostViewController" reward:0];
        Check([op.actionID isEqual:@"list"],@"priority cannot restore ineligible input or point target");
    }
    PGElementNode *purchase=Node(@"Button",@"purchase",@"Subscribe",@"",120);
    op=SelectorProbe(@[purchase,back],ProjectGestureRatios,YES,[NSSet setWithArray:@[@"purchase",@"back"]],nil);
    Check([op.actionID isEqual:@"back"],@"ordinary safety filter survives local priority");
    for(id frontierValue in @[(id)NSNull.null,[NSSet set]]) {
        NSSet *scope=frontierValue==NSNull.null ? nil : frontierValue;
        PGOperate *original=SelectorProbe(nodes,ProjectGestureRatios,NO,scope,nil);
        PGOperate *enabled=SelectorProbe(nodes,ProjectGestureRatios,YES,scope,nil);
        Check([[original dictionary] isEqual:[enabled dictionary]],@"multi-target nil/empty frontier preserves policy");
    }
    PGOperateSelector *bounded=[PGOperateSelector new];bounded.primaryFrontierActions=YES;
    bounded.nodeActionIdentity=^NSString *(PGElementNode *n) {return n.identifier;};
    for(NSUInteger i=0;i<514;i++) {
        NSString *key=[NSString stringWithFormat:@"target-%lu",(unsigned long)i];
        bounded.planningActionIDs=[NSSet setWithObject:key];
        [bounded operateForNodes:@[Node(@"Button",key,@"Ordinary item",@"",120)] activity:@"HostViewController" reward:0];
        [bounded rollbackLatestUninjectedChoice];
    }
    Check(bounded.localWorkPriorityRequestCount==512 && bounded.localWorkPriority==nil,@"finite priority storage without eviction/recharge");
    return @{@"five_seed_cancelled_request_orders":orders,@"earned_exit_preserved":@YES,@"eligibility_preserved":@YES};
}
static NSDictionary *GestureSelfCheck(void) {
    NSMutableArray *cases=[NSMutableArray new];
    for(NSString *gesture in @[@"DRAG",@"PINCH",@"LONG_PRESS"]) {
        NSDictionary *ratios=ForcedRatios(gesture);
        for(NSString *type in @[@"Button",@"TextField",@"Table"]) {
            PGElementNode *n=Node(type,@"target",@"Ordinary control",@"",140);n.scrollable=[type isEqual:@"Table"];
            PGOperate *primary=SelectorProbe(@[n],ratios,YES,[NSSet setWithObject:@"target"],nil);
            NSString *expected=[type isEqual:@"TextField"] ? @"TYPE" : ([type isEqual:@"Table"] ? @"SWIPE_UP" : @"CLICK");
            Check([primary.act isEqual:expected],@"forced mixed gesture must retain frontier primary action");
            [cases addObject:@{@"forced":gesture,@"node":type,@"frontier_primary":primary.act}];
            // The option must not affect nil/empty frontiers. Compare actual
            // production outputs with the same seed, including DRAG paths.
            for(id frontier in @[(id)NSNull.null,[NSSet set]]) {
                NSSet *f=frontier==NSNull.null ? nil : frontier;
                PGOperate *old=SelectorProbe(@[n],ratios,NO,f,nil),*enabled=SelectorProbe(@[n],ratios,YES,f,nil);
                Check([[old dictionary] isEqual:[enabled dictionary]] && [(old.path ?: @[]) isEqual:(enabled.path ?: @[])],@"nil/empty frontier preserves original behavior");
            }
        }
        PGElementNode *button=Node(@"Button",@"target",@"Ordinary control",@"",140);
        PGOperate *old=SelectorProbe(@[button],ratios,NO,[NSSet setWithObject:@"target"],nil);
        Check([gesture isEqual:@"PINCH"] ? [old.act hasPrefix:@"PINCH_"] : [old.act isEqual:gesture],@"default mode retains forced gesture");
        for(NSString *act in @[@"CLICK",@"LONG_PRESS",@"DOUBLE_TAP",@"TYPE",@"SWIPE_UP",@"SWIPE_DOWN",@"SWIPE_LEFT",@"SWIPE_RIGHT",@"BACK"]) {
            PGOperate *recorded=[PGOperate new];recorded.act=act;recorded.text=@"route-query";
            PGRouteAction *recipe=[[PGRouteAction alloc] initWithOperate:recorded];
            PGElementNode *target=Node([act isEqual:@"TYPE"] ? @"TextField" : ([act hasPrefix:@"SWIPE"] ? @"Table" : @"Button"),@"target",@"Ordinary control",@"",140);
            target.scrollable=[target.type isEqual:@"Table"];
            PGOperate *routed=SelectorProbe(@[target],ratios,YES,[NSSet setWithObject:@"target"],recipe);
            Check(recipe.replayable && [routed.act isEqual:act],@"production route recipe gesture preserved");
            if([act isEqual:@"TYPE"]) Check([routed.text isEqual:@"route-query"],@"route TYPE payload preserved");
            PGOperate *conflict=SelectorSecondaryProbe(@[target],ratios,YES,[NSSet setWithObject:@"target"],recipe,@"LONG_PRESS");
            Check([conflict.act isEqual:act] && (![act isEqual:@"TYPE"] || [conflict.text isEqual:@"route-query"]),@"earned route overrides secondary gesture");
        }
    }
    // Reproduce the important receipt distinction with a real Model, rather
    // than marking an ineffectual but injected gesture as transport failure.
    for(NSString *gesture in @[@"DRAG",@"LONG_PRESS"]) {
        RandomState=7;PGModel *m=[[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
        m.skipRestart=YES;m.selector.space=CGSizeMake(390,844);m.selector.gestures=[[PGGestureMix alloc] initWithRatios:ForcedRatios(gesture)];
        NSArray *nodes=@[Node(@"Button",@"library",@"Library",@"",140)];
        [m observePlanningNodes:nodes activity:@"HostViewController"];
        PGOperate *op=[m operateForNodes:nodes activity:@"HostViewController"];
        Check([op.act isEqual:gesture],@"default Model actually emits forced gesture");
        NSArray *action=Decode(op,nodes);
        Check(InputValid(@"branching",@"home",action) && [Apply(@"branching",@"home",action) isEqual:@"home"],@"input succeeds but click-only navigation has no effect");
        [m notePlanningExecution:op succeeded:YES attempted:YES executionID:@"inert-input"];
        for(NSUInteger capture=0;capture<3;capture++) [m observePlanningNodes:nodes activity:@"HostViewController"];
        Check([m.graph unexploredActionIDsForState:m.graph.states.firstObject].count==0 && m.graph.transitions.count==0,
              @"actual nonprimary input consumes frontier without inventing an edge");
    }
    NSString *hidden=Apply(@"long_press_hidden",@"home",Action(@"LONG_PRESS",@"item0",@""));
    Check([hidden isEqual:@"hidden_context"] && ![Apply(@"long_press_hidden",@"home",Action(@"CLICK",@"item0",@"")) isEqual:hidden],@"LONG_PRESS-only business branch positive witness");
    // The hidden page is reachable through the real default production Model
    // under an explicitly reported forced mix; this is a diagnostic positive
    // control, never substituted for project GestureRatio in measured arms.
    RandomState=7;PGModel *m=[[PGModel alloc] initWithAgent:PGAgentKindNStepQ];
    m.selector.gestures=[[PGGestureMix alloc] initWithRatios:ForcedRatios(@"LONG_PRESS")];
    NSArray *nodes=Observe(@"long_press_hidden",@"home");[m observePlanningNodes:nodes activity:@"HostViewController"];
    PGOperate *op=[m operateForNodes:nodes activity:@"HostViewController"];
    NSString *next=Apply(@"long_press_hidden",@"home",Decode(op,nodes));
    [m notePlanningExecution:op succeeded:YES attempted:YES executionID:@"hidden-positive"];
    for(NSUInteger capture=0;capture<3;capture++) [m observePlanningNodes:Observe(@"long_press_hidden",next) activity:@"HostViewController"];
    Check([next isEqual:@"hidden_context"] && m.graph.transitions.count==1,@"production default LONG_PRESS learns hidden branch from actual action");
    return @{@"forced_frontier_cases":cases,@"nil_empty_frontier_unchanged":@YES,@"default_mode_unchanged":@YES,
             @"route_recipe_types_preserved":@27,@"inert_inputs_consume_frontier_without_edges":@YES,@"long_press_hidden_model_positive":@YES};
}
// Small execution driver for bounded secondary diagnostics. It never edits
// graph/state internals or chooses an action on the production model's behalf.
@interface PGBenchmarkLoop : NSObject
@property PGModel *model;
@property NSArray *nodes;
@property NSDictionary *choice;
@property NSMutableArray *firstChoices;
@property NSMutableArray *lastChoices;
@property NSUInteger inputs, receipts, targetNovelty, navigationNovelty;
@property double clock;
- (instancetype)initWithNodes:(NSArray *)nodes seed:(uint64_t)seed;
- (PGOperate *)choose;
- (void)deliver:(PGOperate *)op success:(BOOL)success attempted:(BOOL)attempted nodes:(NSArray *)next;
- (void)refresh:(NSArray *)nodes;
@end
@implementation PGBenchmarkLoop
- (instancetype)initWithNodes:(NSArray *)nodes seed:(uint64_t)seed {
    if((self=[super init])) {
        RandomState=seed;_clock=.08;_choice=@{};_firstChoices=[NSMutableArray new];_lastChoices=[NSMutableArray new];
        _model=[[PGModel alloc] initWithAgent:PGAgentKindNStepQ];_model.skipRestart=YES;
        _model.selector.space=CGSizeMake(390,844);_model.selector.primaryFrontierActions=YES;
        _model.selector.gestures=[[PGGestureMix alloc] initWithRatios:ProjectGestureRatios];
        __weak PGBenchmarkLoop *weak=self;
        _model.planningClock=^NSTimeInterval {return weak.clock;};
        _model.planningEventHandler=^(NSDictionary *e) {
            PGBenchmarkLoop *loop=weak;
            if([e[@"stage"] isEqual:@"choice"]) loop.choice=e;
            if([e[@"stage"] isEqual:@"novelty"]) {
                if([e[@"kind"] isEqual:@"target"]) loop.targetNovelty++;
                else loop.navigationNovelty++;
            }
        };
        [self refresh:nodes];
    } return self;
}
- (void)refresh:(NSArray *)nodes {
    self.nodes=nodes;
    for(NSUInteger i=0;i<3;i++) [self.model observePlanningNodes:nodes activity:@"HostViewController"];
}
- (PGOperate *)choose {
    PGOperate *op=[self.model operateForNodes:self.nodes activity:@"HostViewController"];
    NSDictionary *sample=@{@"input_count":@(self.inputs),@"mode":self.choice[@"mode"] ?: @"",
        @"action":Decode(op,self.nodes),@"action_id":op.actionID ?: @"",
        @"requests":self.choice[@"secondary_probe_requests"] ?: @0,
        @"local_frontier":self.choice[@"unexplored_actions"] ?: @0,
        @"route_hops":self.choice[@"route_hops"] ?: @0};
    if(self.firstChoices.count<24) [self.firstChoices addObject:sample];
    if(self.lastChoices.count>=24) [self.lastChoices removeObjectAtIndex:0];
    [self.lastChoices addObject:sample];return op;
}
- (void)deliver:(PGOperate *)op success:(BOOL)success attempted:(BOOL)attempted nodes:(NSArray *)next {
    self.receipts++;if(attempted) self.inputs++;self.clock+=.12;
    NSString *execution=[NSString stringWithFormat:@"diagnostic-%lu",(unsigned long)self.receipts];
    [self.model notePlanningExecution:op succeeded:success attempted:attempted executionID:execution foregroundOwned:YES];
    [self refresh:next];
    if(attempted && [op.act isEqual:@"BACK"])
        [self.model notePlanningBackVerification:@"not_recovered" executionID:execution];
}
@end
static NSArray *LocalWorkBoundCheck(void) {
    NSMutableArray *results=[NSMutableArray new];
    for(NSNumber *changes in @[@NO,@YES]) {
        NSUInteger value=0;NSString *state=@"root";NSMutableArray *actions=[NSMutableArray new];
        PGElementNode *scroll=Node(@"Table",@"list",@"Entries",@"",250);scroll.scrollable=YES;
        NSArray *initial=@[Node(@"StaticText",@"title",@"Ordinary workspace",@"",30),
            Node(@"Stepper",@"display",@"Display level",[@(value) stringValue],120),scroll,
            Node(@"Button",@"back",@"Back",@"",60)];
        // Render every resulting state; no manual frontier,
        // attempt, graph edge or next choice is injected into the real Model.
        PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:initial seed:7];
        for(NSUInteger i=0;i<8 && [state isEqual:@"root"];i++) {
            PGOperate *op=[loop choose];NSArray *action=Decode(op,loop.nodes);[actions addObject:action];
            if([action[1] isEqual:@"display"] && changes.boolValue) value++;
            else if([action[0] isEqual:@"SWIPE_UP"] || [action[1] isEqual:@"back"] || [action[0] isEqual:@"BACK"]) state=@"destination";
            NSArray *next=[state isEqual:@"root"] ? @[
                Node(@"StaticText",@"title",@"Ordinary workspace",@"",30),
                Node(@"Stepper",@"display",@"Display level",[@(value) stringValue],120),loop.nodes[2],loop.nodes[3]] : @[
                Node(@"StaticText",@"arrival",@"Business destination",@"",30),Node(@"Button",@"finish",@"Finish",@"",120)];
            [loop deliver:op success:YES attempted:YES nodes:next];
        }
        Check([state isEqual:@"destination"] && loop.inputs<=3 && loop.model.graph.transitions.count>0,
              @"no-effect and changing-value controls cannot starve real scroll/exit navigation");
        [results addObject:@{@"value_changes":changes,@"actual_inputs":@(loop.inputs),@"actions":actions,
            @"confirmed_edges":@(loop.model.graph.transitions.count)}];
    }
    return results;
}
#include "input_restore_scenarios.h"
static NSArray *ProbeButtons(NSUInteger count) {
    NSMutableArray *nodes=[NSMutableArray new];
    for(NSUInteger i=0;i<count;i++) [nodes addObject:Node(@"Button",[NSString stringWithFormat:@"context%lu",(unsigned long)i],
        [NSString stringWithFormat:@"Actions %lu",(unsigned long)i],@"",100+(NSInteger)i*50)];
    [PGElementNode assignPaths:nodes parentPath:nil];return nodes;
}
static PGOperate *SpendPrimary(PGBenchmarkLoop *loop, NSUInteger bound) {
    for(NSUInteger i=0;i<=bound;i++) {
        PGOperate *op=[loop choose];
        if(![loop.choice[@"mode"] isEqual:@"frontier"]) return op;
        Check([op.act isEqual:@"CLICK"],@"local primary controls outrank secondary");
        [loop deliver:op success:YES attempted:YES nodes:loop.nodes]; // actual inert click
    }
    Check(NO,@"primary diagnostic must be bounded");return nil;
}
static NSDictionary *SecondaryBoundCheck(NSString *receiptKind) {
    PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:ProbeButtons(12) seed:7];
    PGOperate *op=SpendPrimary(loop,12);NSUInteger targetNovelty=loop.targetNovelty,inputsBefore=loop.inputs;
    NSMutableSet *requested=[NSMutableSet new];NSUInteger probes=0;BOOL zero=[receiptKind isEqual:@"not_injected"];
    for(NSUInteger i=0;i<16 && [loop.choice[@"mode"] isEqual:@"secondary"];i++) {
        Check([op.act isEqual:@"LONG_PRESS"] && ![requested containsObject:op.actionID],@"one secondary request per stable action");
        Check([loop.choice[@"unexplored_actions"] unsignedIntegerValue]==0 && [loop.choice[@"route_hops"] unsignedIntegerValue]==0,
              @"secondary cannot spend a primary frontier or route");
        [requested addObject:op.actionID];probes++;
        Check([loop.model.graph unexploredActionIDsForState:loop.model.graph.states.firstObject].count==0,@"selection invents no frontier");
        [loop deliver:op success:[receiptKind isEqual:@"inert_success"] attempted:!zero nodes:loop.nodes];
        if(zero) { [loop.model interruptPlanning];[loop refresh:loop.nodes]; }
        Check(loop.targetNovelty==targetNovelty && loop.model.graph.transitions.count==0,@"ineffective/zero secondary creates no novelty or graph edge");
        op=[loop choose];
    }
    Check(probes==(zero ? 12 : 8),@"actual no-progress probes fit eight attempts; zero-input requests fit unique controls");
    Check(loop.inputs-inputsBefore==(zero ? 0 : 8),@"zero-injection cannot fabricate attempts");
    Check(![loop.choice[@"mode"] isEqual:@"secondary"],@"stable probe supply terminates without recharge on interrupt");
    return @{@"receipt":receiptKind,@"secondary_requests":@(probes),@"actual_probe_inputs":@(loop.inputs-inputsBefore),
             @"target_novelty_added":@(loop.targetNovelty-targetNovelty),@"following_mode":loop.choice[@"mode"],
             @"first_choices":loop.firstChoices,@"last_choices":loop.lastChoices};
}
static NSArray *ValueProbeNodes(NSUInteger value) {
    return @[Node(@"Button",@"status",@"Check status",@"",120),
             Node(@"Switch",@"display",@"Display preference",[@(value) stringValue],190)];
}
static NSDictionary *SecondaryValueRisk(void) {
    // Counterexample 1: all business observations stay on one ordinary page.
    // Only a real secondary LONG_PRESS on the Switch changes its display value.
    // The world is finite (514 values); no predetermined observation tape.
    NSUInteger value=0,probes=0,simulated=80;NSMutableDictionary *targetCounts=[NSMutableDictionary new];
    NSDictionary *matchedBudget=nil;NSMutableArray *matchedTrace=[NSMutableArray new];
    PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:ValueProbeNodes(value) seed:7];
    BOOL capReached=NO;
    for(NSUInteger step=0;step<2600;step++) {
        PGOperate *op=[loop choose];if(loop.model.explorationExhausted) break;
        NSArray *action=Decode(op,loop.nodes);
        NSUInteger cost=Cost(@"secondary_value_risk",@"ordinary",action,@"ordinary",7),before=value;
        BOOL inBudget=matchedBudget==nil && loop.inputs<48 && simulated+cost<=30000;
        if(matchedBudget==nil && !inBudget) matchedBudget=@{@"action_budget":@48,@"simulated_ms_budget":@30000,
            @"actual_inputs":@(loop.inputs),@"simulated_ms":@(simulated),@"secondary_inputs":@(probes),
            @"secondary_inputs_by_visible_target":[targetCounts copy],@"business_pages":@1,@"business_branches":@0};
        if([loop.choice[@"mode"] isEqual:@"secondary"]) {
            probes++;targetCounts[action[1]]=@([targetCounts[action[1]] unsignedIntegerValue]+1);
            if([action[0] isEqual:@"LONG_PRESS"] && [action[1] isEqual:@"display"]) value=(value+1)%514;
        }
        if(inBudget) {simulated+=cost;[matchedTrace addObject:@[loop.choice[@"mode"],action,@(before),@(value),@(cost)]];}
        if([loop.choice[@"secondary_probe_requests"] unsignedIntegerValue]==512 && ![loop.choice[@"mode"] isEqual:@"secondary"])
            capReached=YES;
        [loop deliver:op success:YES attempted:YES nodes:ValueProbeNodes(value)];
    }
    Check(probes==2 && [targetCounts[@"display"] unsignedIntegerValue]==1 && [targetCounts[@"status"] unsignedIntegerValue]==1,
          @"stable targets must not regain secondary requests after whole-page value changes");
    Check(loop.model.graph.transitions.count==0 && loop.navigationNovelty==0,@"display changes must not fabricate navigation");
    if(matchedBudget==nil) matchedBudget=@{@"action_budget":@48,@"simulated_ms_budget":@30000,
        @"actual_inputs":@(loop.inputs),@"simulated_ms":@(simulated),@"secondary_inputs":@(probes),
        @"secondary_inputs_by_visible_target":[targetCounts copy],@"business_pages":@1,@"business_branches":@0};
    return @{@"risk":@"page_value_context_rekeys_secondary_requests",@"finite_environment_states":@514,
             @"business_pages":@1,@"business_branches":@0,@"actual_inputs":@(loop.inputs),@"secondary_inputs":@(probes),
             @"secondary_inputs_by_visible_target":targetCounts,@"display_value_changes":@(value),
             @"target_novelty_events":@(loop.targetNovelty),@"navigation_novelty_events":@(loop.navigationNovelty),
             @"repeated_same_business_control":@((BOOL)([targetCounts[@"display"] unsignedIntegerValue]>1)),
             @"matched_main_budget_result":matchedBudget ?: @{},@"matched_main_budget_trace":matchedTrace,
             @"separate_cap_stress_input_bound":@2600,
             @"global_512_cap_observed":@(capReached),@"first_choices":loop.firstChoices,@"last_choices":loop.lastChoices,
             @"regression_status":@"fixed_by_value_independent_probe_identity",
             @"interpretation":@"Same finite value-churn counterexample and oracle. Primary value-dependent action IDs still rearm, but the two stable targets receive one secondary request each. This is a bounded probe regression, not proof that all primary-action loops are solved."};
}
static NSDictionary *SecondaryBreadthRisk(void) {
    // Counterexample 2: a finite ordinary page has twelve context controls;
    // only Actions 11 has a LONG_PRESS destination. Eight remaining attempts
    // can miss it even after all primary inputs have genuinely run.
    NSMutableArray *runs=[NSMutableArray new];
    for(NSNumber *seed in @[@7,@19,@41,@73,@101]) {
        PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:ProbeButtons(12) seed:seed.unsignedLongLongValue];
        PGOperate *op=SpendPrimary(loop,12);BOOL reached=NO;NSUInteger probes=0;
        for(NSUInteger step=0;step<16 && [loop.choice[@"mode"] isEqual:@"secondary"];step++) {
            NSArray *action=Decode(op,loop.nodes);probes++;
            reached=[action[0] isEqual:@"LONG_PRESS"] && [action[1] isEqual:@"context11"];
            NSArray *next=reached ? @[Node(@"Button",@"back",@"Back from context",@"",140)] : loop.nodes;
            [loop deliver:op success:YES attempted:YES nodes:next];
            if(reached) break;op=[loop choose];
        }
        Check(probes<=8,@"stable controls cannot extend secondary no-progress window");
        Check(!reached || loop.model.graph.transitions.count==1,@"hidden arrival learned only after actual secondary input");
        [runs addObject:@{@"seed":seed,@"hidden_reached":@(reached),@"secondary_inputs":@(probes),
                         @"actual_inputs":@(loop.inputs),@"trace":loop.lastChoices}];
    }
    return @{@"risk":@"finite_window_cannot_probe_all_context_controls",@"finite_environment_states":@2,
             @"oracle_pages":@[@"ordinary_contexts",@"hidden_context"],@"oracle_branches":@[@"ordinary_contexts>hidden_context"],
             @"controls":@12,@"hidden_long_press_control":@"context11",@"runs":runs};
}
static NSArray *RouteWitnessNodes(NSString *page) {
    // Each destination has unique ordinary controls, including Back. Static
    // captions alone do not establish PGExplorationState page identity.
    NSMutableArray *nodes=[NSMutableArray new];
    if([page isEqual:@"root"]) {Button(nodes,@"openA",@"Open collection A");Button(nodes,@"openB",@"Open collection B");}
    if([page isEqual:@"A"]) {Button(nodes,@"backA",@"Return from collection A");Button(nodes,@"openX",@"Open item X");Button(nodes,@"openY",@"Open item Y");}
    if([page isEqual:@"B"]) Button(nodes,@"backB",@"Return from collection B");
    if([page isEqual:@"X"]) Button(nodes,@"backX",@"Return from item X");
    if([page isEqual:@"Y"]) Button(nodes,@"backY",@"Return from item Y");
    if([page isEqual:@"A"]) {
        ((PGElementNode *)nodes[0]).rect=(PGElementRect){24,650,300,42};
        ((PGElementNode *)nodes[1]).rect=(PGElementRect){24,100,300,42};
        ((PGElementNode *)nodes[2]).rect=(PGElementRect){24,155,300,42};
    } else if(![page isEqual:@"root"]) ((PGElementNode *)nodes[0]).rect=(PGElementRect){24,700,300,42};
    [PGElementNode assignPaths:nodes parentPath:nil];return nodes;
}
static NSString *RouteWitnessApply(NSString *page, NSArray *action) {
    NSString *ID=action[1];
    if([action[0] isEqual:@"BACK"]) return [@[@"X",@"Y"] containsObject:page] ? @"A" : @"root";
    if(![action[0] isEqual:@"CLICK"]) return page;
    if([page isEqual:@"root"] && [ID isEqual:@"openA"]) return @"A";
    if([page isEqual:@"root"] && [ID isEqual:@"openB"]) return @"B";
    if([page isEqual:@"A"] && [ID isEqual:@"openX"]) return @"X";
    if([page isEqual:@"A"] && [ID isEqual:@"openY"]) return @"Y";
    if([@[@"backA",@"backB"] containsObject:ID]) return @"root";
    if([@[@"backX",@"backY"] containsObject:ID]) return @"A";
    return page;
}
static NSDictionary *EarnedRoutePriorityCheck(void) {
    for(NSNumber *seed in @[@7,@19,@41,@73,@101]) {
        NSString *page=@"root";PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:RouteWitnessNodes(page) seed:seed.unsignedLongLongValue];
        NSMutableSet *actualEdges=[NSMutableSet new];
        for(NSUInteger step=0;step<48;step++) {
            PGState *origin=nil;for(PGState *s in loop.model.graph.states)
                if([s.key isEqual:loop.model.planningState.pageKey]) {origin=s;break;}
            NSSet *available=[loop.model.selector availableActionIDsForNodes:loop.nodes activity:@"HostViewController"];
            NSArray *route=[loop.model.graph routeToUnexploredStateFrom:origin avoidingActionIDs:nil availableFirstActionIDs:available];
            BOOL qualifies=route.count>0 && [loop.model.graph unexploredActionIDsForState:origin].count==0;
            PGTransition *first=route.firstObject;
            NSString *signature=qualifies ? [NSString stringWithFormat:@"%@/%@/%@",first.from.key,first.actionID,first.to.key] : @"";
            if(qualifies) Check(first.routeAction.replayable && first.confirmedArrivals>0 &&
                [actualEdges containsObject:signature] && [available containsObject:first.actionID],@"route must be earned by actual input and currently executable");
            PGOperate *op=[loop choose];if(loop.model.explorationExhausted) break;
            if(qualifies) Check([loop.choice[@"mode"] isEqual:@"route"] && [op.actionID isEqual:first.actionID] &&
                [op.act isEqual:first.routeAction.act],@"actual currently executable earned route must outrank secondary");
            NSString *before=[loop.model.planningState.pageKey copy];
            page=RouteWitnessApply(page,Decode(op,loop.nodes));[loop deliver:op success:YES attempted:YES nodes:RouteWitnessNodes(page)];
            NSString *after=loop.model.planningState.pageKey;
            if(![before isEqual:after]) {
                NSString *learned=[NSString stringWithFormat:@"%@/%@/%@",before,op.actionID,after];[actualEdges addObject:learned];
            }
            if(qualifies) {
                Check([after isEqual:first.to.key],@"earned route actually arrives at its recorded destination");
                return @{@"seed":seed,@"real_inputs_before_route":@(loop.inputs-1),@"route_action":op.act,
                         @"route_action_id":op.actionID,@"confirmed_arrivals":@(first.confirmedArrivals),
                         @"source_had_no_primary_frontier":@YES,@"route_recorded_by_actual_prior_input":@YES,
                         @"actual_route_arrival_confirmed":@YES,@"trace":loop.firstChoices};
            }
        }
    }
    Check(NO,@"bounded unambiguous fixture must produce a real earned route witness");return @{};
}
static NSDictionary *SecondarySelfCheck(void) {
    NSMutableArray *bounds=[NSMutableArray new];
    for(NSString *kind in @[@"inert_success",@"attempted_failure",@"not_injected"]) [bounds addObject:SecondaryBoundCheck(kind)];
    // Select a secondary request, then interrupt BEFORE any receipt; reentry
    // must not recharge it or turn selection into a graph attempt.
    PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:ProbeButtons(2) seed:7];
    PGOperate *op=SpendPrimary(loop,2);NSString *first=[op.actionID copy];NSUInteger inputs=loop.inputs;
    [loop.model interruptPlanning];[loop refresh:loop.nodes];op=[loop choose];
    Check([loop.choice[@"mode"] isEqual:@"secondary"] && ![op.actionID isEqual:first] && loop.inputs==inputs &&
          [loop.choice[@"secondary_probe_requests"] unsignedIntegerValue]==2,@"interrupt before receipt preserves request history without fake attempts");
    NSDictionary *normal=Run(@"branching",@"primary_frontier",7,48,30000);
    NSUInteger primary=0,routes=0,secondary=0;
    for(NSArray *t in normal[@"trace"]) {
        if([t[10] isEqual:@"frontier"]) primary++;
        if([t[10] isEqual:@"route"]) routes++;
        if([t[10] isEqual:@"secondary"]) secondary++;
    }
    Check(primary>0 && routes>0 && secondary>0,@"closed loop exercises primary, actually earned route and secondary scheduling");
    NSDictionary *hidden=Run(@"long_press_hidden",@"primary_frontier",7,48,30000);BOOL secondaryArrival=NO;
    for(NSArray *t in hidden[@"trace"]) if([t[10] isEqual:@"secondary"] && [t[2][0] isEqual:@"LONG_PRESS"] &&
        [t[3] isEqual:@"hidden_context"] && [t[11] isEqual:@"navigation"]) secondaryArrival=YES;
    Check(secondaryArrival && [hidden[@"metrics"][@"pages"] containsObject:@"hidden_context"],@"actual secondary input discovers and confirms hidden navigation");
    return @{@"stable_receipt_bounds":bounds,@"interrupt_before_receipt_does_not_recharge":@YES,
             @"unambiguous_earned_route_priority":EarnedRoutePriorityCheck(),
             @"actual_secondary_hidden_arrival":@YES,
             @"primary_route_priority_observed":@{@"primary_inputs":@(primary),@"earned_route_inputs":@(routes),@"secondary_inputs":@(secondary)}};
}
static NSDictionary *ProbeIdentityCheck(void) {
    PGExplorationStateMemory *memory=[PGExplorationStateMemory new];
    NSArray *zero=ValueProbeNodes(0),*one=ValueProbeNodes(1);
    PGExplorationState *a=[memory observeNodes:zero activity:@"HostViewController"],*b=[memory observeNodes:one activity:@"HostViewController"];
    for(NSUInteger i=0;i<2;i++) {
        Check([a secondaryProbeKeyForNode:zero[i]] && [[a secondaryProbeKeyForNode:zero[i]] isEqual:[b secondaryProbeKeyForNode:one[i]]],@"probe identity ignores page value context");
        Check(![[a actionKeyForNode:zero[i]] isEqual:[b actionKeyForNode:one[i]]],@"primary action identity still retains page value context");
    }
    PGElementNode *added=Node(@"Button",@"new-control",@"New ordinary control",@"",260);
    PGExplorationState *newControl=[memory observeNodes:[one arrayByAddingObject:added] activity:@"HostViewController"];
    Check([newControl secondaryProbeKeyForNode:added] && ![[newControl secondaryProbeKeyForNode:added] isEqual:[newControl secondaryProbeKeyForNode:one[0]]],@"genuinely new control cannot merge into an existing probe");
    NSArray *roots0=Observe(@"dynamic_local",@"list:0:0:0"),*roots1=Observe(@"dynamic_local",@"list:1:0:0");
    NSArray *rows0=[PGElementNode flattenedNodes:roots0],*rows1=[PGElementNode flattenedNodes:roots1];
    // Keep historical measured worlds unchanged. This contract fixture must
    // actually prove row containment: legacy Button x=24 is outside Cell x=25.
    for(NSArray *rows in @[rows0,rows1]) for(NSNumber *index in @[@5,@7]) {
        PGElementNode *button=rows[index.unsignedIntegerValue];PGElementRect r=button.rect;r.left=30;button.rect=r;
    }
    a=[memory observeNodes:roots0 activity:@"HostViewController"];b=[memory observeNodes:roots1 activity:@"HostViewController"];
    Check([a secondaryProbeKeyForNode:rows0[5]] && ![[a secondaryProbeKeyForNode:rows0[5]] isEqual:[a secondaryProbeKeyForNode:rows0[7]]] &&
          ![[a secondaryProbeKeyForNode:rows0[5]] isEqual:[b secondaryProbeKeyForNode:rows1[5]]],
          [NSString stringWithFormat:@"distinct row probes: %@/%@/%@ (%@/%@/%@)",[a secondaryProbeKeyForNode:rows0[5]],[a secondaryProbeKeyForNode:rows0[7]],
           [b secondaryProbeKeyForNode:rows1[5]],((PGElementNode *)rows0[5]).type,((PGElementNode *)rows0[7]).type,((PGElementNode *)rows1[5]).type]);
    NSArray *form0=Observe(@"search_control",@"home"),*form1=Observe(@"search_control",@"home:red");
    a=[memory observeNodes:form0 activity:@"HostViewController"];b=[memory observeNodes:form1 activity:@"HostViewController"];
    Check(![[a actionKeyForNode:form0[2]] isEqual:[b actionKeyForNode:form1[2]]] &&
          [[a secondaryProbeKeyForNode:form0[2]] isEqual:[b secondaryProbeKeyForNode:form1[2]]],@"form submit still rearms while probe identity stays stable");
    PGElementNode *owner=Node(@"Button",@"decorated",@"Open collection",@"",150),*image=Node(@"Image",@"",@"Open collection",@"",155);
    image.rect=(PGElementRect){30,155,30,30};
    owner.ownership=[PGNodeOwnership ownershipWithGeneration:@"probe-check" path:@"0/0" ownerPath:nil];
    image.ownership=[PGNodeOwnership ownershipWithGeneration:@"probe-check" path:@"0/0/0" ownerPath:@"0/0"];owner.children=@[image];
    a=[memory observeNodes:@[owner] activity:@"HostViewController"];
    Check([PGNodeOwnership controlOwningRedundantDecoration:image inNodes:@[owner,image]]==owner &&
          [[a actionKeyForNode:owner] isEqual:[a actionKeyForNode:image]],@"decoration fixture proves existing action ownership");
    Check([a secondaryProbeKeyForNode:owner] && [[a secondaryProbeKeyForNode:owner] isEqual:[a secondaryProbeKeyForNode:image]],@"decoration shares its proven owner probe");
    image.label=@"Different action";
    a=[memory observeNodes:@[owner] activity:@"HostViewController"];
    Check(![[a secondaryProbeKeyForNode:owner] isEqual:[a secondaryProbeKeyForNode:image]],@"different caption cannot inherit owner probe");
    return @{@"value_independent_probe":@YES,@"primary_value_context_preserved":@YES,@"form_submit_context_preserved":@YES,
             @"new_control_distinct":@YES,@"different_rows_distinct":@YES,@"changed_row_item_distinct":@YES,@"decoration_owner_shared":@YES,
             @"row_contract_fixture_proves_containment":@YES,@"legacy_measured_worlds_unmodified":@YES};
}
static NSDictionary *SelfCheck(void) {
    NSMutableDictionary *checks=[NSMutableDictionary new];
    NSDictionary *expectedCounts=@{@"branching":@[@9,@16],@"dynamic_local":@[@9,@24],@"round_trip":@[@5,@8],@"search_control":@[@3,@4],@"primary_navigation":@[@9,@19],@"long_press_hidden":@[@10,@18],@"input_reset":@[@4,@7],@"multi_input_reset":@[@6,@11]};
    for(NSString *env in Environments()) {
        NSDictionary *o=Oracle(env);NSUInteger expected=[expectedCounts[env][0] unsignedIntegerValue];
        NSUInteger expectedBranches=[expectedCounts[env][1] unsignedIntegerValue];
        Check([o[@"pages"] count]==expected,[env stringByAppendingString:@" independent expected page count"]);
        Check([o[@"branches"] count]==expectedBranches,[env stringByAppendingString:@" independent expected branch count"]);
        checks[env]=@{@"reachable_pages":@([o[@"pages"] count]),@"reachable_branches":@([o[@"branches"] count]),@"finite_states":o[@"states"]};
    }
    NSString *s=@"home";
    s=Apply(@"branching",s,Action(@"CLICK",@"library",@""));s=Apply(@"branching",s,Action(@"CLICK",@"book1",@""));
    Check([s isEqual:@"book1"],@"ordinary navigation positive witness");
    Check([Apply(@"branching",@"home",Action(@"CLICK",@"missing",@"")) isEqual:@"home"],@"invalid action must not advance");
    NSString *changed=Apply(@"dynamic_local",@"list:0:0:0",Action(@"CLICK",@"display",@""));
    Check(![changed isEqual:@"list:0:0:0"] && [BusinessState(@"dynamic_local",changed) isEqual:BusinessState(@"dynamic_local",@"list:0:0:0")],@"Stepper changes value without business progress");
    PGExplorationStateMemory *memory=[PGExplorationStateMemory new];NSArray *before=Observe(@"dynamic_local",@"list:0:0:0"),*after=Observe(@"dynamic_local",changed);
    PGExplorationState *a=[memory observeNodes:before activity:@"HostViewController"],*b=[memory observeNodes:after activity:@"HostViewController"];
    PGElementNode *firstRow=[PGElementNode flattenedNodes:before][5],*nextRow=[PGElementNode flattenedNodes:after][5];
    Check([firstRow.type isEqual:@"Button"] && [nextRow.type isEqual:@"Button"],@"row witness points to actual button");
    checks[@"stepper_rekeys_unrelated_row"]=@((BOOL)![[a actionKeyForNode:firstRow] isEqual:[b actionKeyForNode:nextRow]]);
    Check([a.pageKey isEqual:b.pageKey] && ![a.valueKey isEqual:b.valueKey],@"actual Stepper.value changes within the same production family");
    // Required input-dependent submit positive control, retained in both simple
    // policies. It does not assert that all global value context can be removed.
    memory=[PGExplorationStateMemory new];before=Observe(@"search_control",@"home");after=Observe(@"search_control",@"home:red");
    a=[memory observeNodes:before activity:@"HostViewController"];b=[memory observeNodes:after activity:@"HostViewController"];
    Check(![[a actionKeyForNode:before[2]] isEqual:[b actionKeyForNode:after[2]]],@"submit must rearm after typing");
    Check([[a actionKeyForNode:before[1]] isEqual:[b actionKeyForNode:after[1]]],@"TYPE must ignore its own input value");
    s=Apply(@"search_control",@"home",Action(@"CLICK",@"submit",@""));Check([s isEqual:@"home"],@"empty submit no effect");
    s=Apply(@"search_control",s,Action(@"TYPE",@"query",@"red"));s=Apply(@"search_control",s,Action(@"CLICK",@"submit",@""));Check([s isEqual:@"result:red"],@"filled submit navigates");
    s=Apply(@"search_control",s,Action(@"BACK",@"",@""));s=Apply(@"search_control",s,Action(@"TYPE",@"query",@"blue"));s=Apply(@"search_control",s,Action(@"CLICK",@"submit",@""));Check([s isEqual:@"result:blue"],@"edit then resubmit positive");
    for(NSString *kind in ProtectedKinds()) {
        NSString *protected=[@"protected:" stringByAppendingString:kind];
        Check(!Ordinary(protected) && [GateExit(protected) isEqual:@"home"],@"dedicated synthetic protected gate");
        BOOL rejected=NO;@try {Observe(@"branching",protected);}@catch(NSException *e) {rejected=YES;}
        Check(rejected,@"protected node construction must fail closed");
    }
    NSDictionary *tiny=Run(@"branching",@"current",7,1,80);
    Check([tiny[@"trace"] count]==0 && [tiny[@"metrics"][@"stop"] isEqual:@"time_budget"],@"budget preflight prevents overrun/injection");
    tiny=Run(@"branching",@"current",7,1,30000);
    Check([tiny[@"trace"] count]==1 && [tiny[@"metrics"][@"stop"] isEqual:@"action_budget"],@"action budget is binding");
    NSDictionary *positive=Run(@"branching",@"primary_frontier",7,6,30000);
    Check([positive[@"metrics"][@"pages"] count]>1 && [positive[@"metrics"][@"model_edges"] unsignedIntegerValue]>0,
          @"actual production model navigates and learns only from closed-loop receipts");
    positive=Run(@"search_control",@"primary_frontier",7,48,30000);
    BOOL emptyAttempt=NO,typed=NO,submitted=NO;
    for(NSArray *t in positive[@"trace"]) {
        NSArray *action=t[2];
        if([action[1] isEqual:@"submit"] && [t[12] isEqual:@"home"]) emptyAttempt=YES;
        if([action[0] isEqual:@"TYPE"]) typed=YES;
        if(typed && [action[1] isEqual:@"submit"] && [t[13] hasPrefix:@"result:"]) submitted=YES;
    }
    Check(submitted,@"production model submits after typing");
    // Report ordering as a diagnostic, not a required random choice. Changing
    // ranking must not make the benchmark insist that empty submit goes first.
    checks[@"model_empty_submit_before_type_observed"]=@(emptyAttempt);
    checks[@"model_navigation_positive"]=@YES;checks[@"model_filled_submit_positive"]=@YES;
    checks[@"invalid_action_no_progress"]=@YES;checks[@"input_submit_retry"]=@YES;
    checks[@"budget_preflight"]=@YES;checks[@"protected_kinds_blocked"]=@(ProtectedKinds().count);
    checks[@"primary_frontier_contract"]=GestureSelfCheck();
    checks[@"local_work_order"]=LocalWorkOrderCheck();
    checks[@"local_work_bounded_navigation"]=LocalWorkBoundCheck();
    checks[@"input_restoration_contract"]=InputRestorationContract();
    for(NSString *env in @[@"input_reset",@"multi_input_reset"]) {
        NSDictionary *reset=Run(env,@"primary_frontier",7,48,30000);
        Check([reset[@"metrics"][@"pages"] count]>2 && [reset[@"metrics"][@"selection_mode_counts"][@"input_restore"] unsignedIntegerValue]>0,
              @"confirmed input restoration must reconnect a result after the picker resets the form");
    }
    checks[@"secondary_contract"]=SecondarySelfCheck();
    checks[@"secondary_probe_identity"]=ProbeIdentityCheck();
    checks[@"secondary_risk_experiments"]=@[SecondaryValueRisk(),SecondaryBreadthRisk()];
    return checks;
}
// Replay validates the recorded action -> state -> oracle coverage chain,
// independently of the selecting policy and its novelty/reward events.
static void Replay(NSString *env, NSDictionary *run) {
    NSString *state=Initial(env);NSMutableSet *pages=[NSMutableSet setWithObject:Page(env,state)],*branches=[NSMutableSet new];
    NSUInteger step=0;
    for(NSArray *t in run[@"trace"]) {
        Check([t[0] unsignedIntegerValue]==step++ && [t[12] isEqual:state],@"trace origin/step replay");
        NSString *next=Apply(env,state,t[2]),*branch=Branch(env,state,t[2],next);
        BOOL progress=![pages containsObject:Page(env,next)] || (branch.length && ![branches containsObject:branch]);
        Check([t[13] isEqual:next] && [t[4] isEqual:branch] && [t[6] boolValue]==progress && [t[9] boolValue]==InputValid(env,state,t[2]),@"trace outcome/coverage/input replay");
        Check([t[5] unsignedIntegerValue]==Cost(env,state,t[2],next,[run[@"seed"] unsignedLongLongValue]),@"paired cost replay");
        state=next;[pages addObject:Page(env,state)];if(branch.length) [branches addObject:branch];
    }
    Check([pages isEqual:[NSSet setWithArray:run[@"metrics"][@"pages"]]] &&
          [branches isEqual:[NSSet setWithArray:run[@"metrics"][@"branches"]]],@"metric sets match actual trajectory");
}
int main(int argc, const char **argv) {
    @autoreleasepool { @try {
        Check(argc==5,@"usage: host seeds_csv action_budget simulated_ms_budget testconfig_path");
        NSData *configData=[NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[4]]];
        NSDictionary *config=configData ? [NSJSONSerialization JSONObjectWithData:configData options:0 error:NULL] : nil;
        Check([config isKindOfClass:NSDictionary.class] && [config[@"GestureRatio"] isKindOfClass:NSDictionary.class],@"real project GestureRatio required");
        ProjectGestureRatios=config[@"GestureRatio"];
        NSUInteger actions=(NSUInteger)strtoul(argv[2],NULL,10),ms=(NSUInteger)strtoul(argv[3],NULL,10);
        Check(actions>0 && actions<=128 && ms>=80 && ms<=120000,@"bounded command arguments");
        NSMutableArray *environments=[NSMutableArray new];NSDictionary *checks=SelfCheck();
        for(NSString *env in Environments()) {
            NSDictionary *oracle=Oracle(env);NSMutableArray *runs=[NSMutableArray new];
            for(NSString *policy in Policies())
                for(NSString *seed in [[NSString stringWithUTF8String:argv[1]] componentsSeparatedByString:@","])
                {
                    NSDictionary *run=Run(env,policy,strtoull(seed.UTF8String,NULL,10),actions,ms);
                    Replay(env,run);[runs addObject:run];
                }
            [environments addObject:@{@"name":env,@"version":@2,@"oracle":oracle,@"runs":runs}];
        }
        NSDictionary *result=@{@"self_checks":checks,@"environments":environments,@"policy_order":Policies(),
            @"project_gesture_ratios":ProjectGestureRatios,@"effective_gesture_ratios":[[PGGestureMix alloc] initWithRatios:ProjectGestureRatios].ratios};
        NSData *data=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:NULL];
        Check(data!=nil,@"serializable report");fwrite(data.bytes,1,data.length,stdout);fputc('\n',stdout);return 0;
    } @catch(NSException *e) {fprintf(stderr,"%s: %s\n",e.name.UTF8String,e.reason.UTF8String);return 2;} }
}
