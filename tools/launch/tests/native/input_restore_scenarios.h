// Included after PGBenchmarkLoop. Actual Model choices/receipts/observations;
// only the finite UI world, delivered outcomes and clock are substituted.
static NSUInteger IRCount(NSArray *events, NSString *phase) {
    NSUInteger count=0;for(NSDictionary *e in events)
        if([e[@"stage"] isEqual:@"input_restore"] && [e[@"phase"] isEqual:phase]) count++;
    return count;
}
static PGBenchmarkLoop *IRLoop(NSString *env, NSMutableArray *events) {
    PGBenchmarkLoop *loop=[[PGBenchmarkLoop alloc] initWithNodes:Observe(env,Initial(env)) seed:7];
    loop.model.selector.inputTexts=@[@"red"];
    void (^original)(NSDictionary *)=[loop.model.planningEventHandler copy];
    loop.model.planningEventHandler=^(NSDictionary *e) {original(e);[events addObject:e];};
    return loop;
}
static PGBenchmarkLoop *IRReturnedForm(NSMutableArray *events) {
    NSString *state=Initial(@"input_reset");PGBenchmarkLoop *loop=IRLoop(@"input_reset",events);
    for(NSUInteger i=0;i<8;i++) {
        PGOperate *op=[loop choose];NSString *next=Apply(@"input_reset",state,Decode(op,loop.nodes));
        [loop deliver:op success:YES attempted:YES nodes:Observe(@"input_reset",next)];
        if([state isEqual:@"picker"] && [next isEqual:@"form::1"]) {
            Check(IRCount(events,@"witness_confirmed")==1 && IRCount(events,@"requested")==0,@"real input and ordinary departure prime an unused witness");
            return loop;
        }
        state=next;
    }
    Check(NO,@"picker must return via actual Model-selected inputs");return nil;
}
static PGBenchmarkLoop *IRLocalWorkDrained(NSMutableArray *events) {
    PGBenchmarkLoop *loop=IRReturnedForm(events);NSString *state=@"form::1";
    PGOperate *first=[loop choose];Check(![loop.choice[@"mode"] isEqual:@"input_restore"],@"first exhaust eligible local work");
    state=Apply(@"input_reset",state,Decode(first,loop.nodes));
    [loop deliver:first success:YES attempted:YES nodes:Observe(@"input_reset",state)];
    // Drain actual local/earned work with the input temporarily ineligible.
    // No graph, attempts or witness is manually seeded or recharged.
    loop.model.selector.nodeEligibility=^BOOL(PGElementNode *n) {return ![n.type isEqual:@"TextField"];};
    BOOL drained=NO;
    for(NSUInteger i=0;i<20;i++) {
        PGOperate *op=[loop choose];NSString *mode=loop.choice[@"mode"];
        if([state isEqual:@"form::1"] && ![mode isEqual:@"frontier"] && ![mode isEqual:@"route"]) {
            [loop.model discardLatestOperate];drained=YES;break;
        }
        state=Apply(@"input_reset",state,Decode(op,loop.nodes));
        [loop deliver:op success:YES attempted:op.act.length>0 nodes:Observe(@"input_reset",state)];
    }
    Check(drained && IRCount(events,@"requested")==0,@"drain local work without spending restoration");
    loop.model.selector.nodeEligibility=nil;[loop refresh:Observe(@"input_reset",state)];return loop;
}
static NSDictionary *InputRestorationContract(void) {
    NSMutableArray *negative=[NSMutableArray new],*verification=[NSMutableArray new];
    for(NSString *env in @[@"input_reset",@"multi_input_reset"]) {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRLoop(env,events);
        NSString *state=Initial(env);BOOL reached=NO;NSUInteger waits=0;NSMutableArray *ticks=[NSMutableArray new];
        // One new observation per decision, matching the live loop. No helper
        // may pre-deliver a confirming frame before the next choice.
        for(NSUInteger tick=0;tick<40;tick++) {
            loop.nodes=Observe(env,state);[loop.model observePlanningNodes:loop.nodes activity:@"HostViewController"];
            PGOperate *op=[loop choose];[ticks addObject:@[state,Decode(op,loop.nodes),loop.choice[@"mode"] ?: @""]];
            if(op.act.length==0) {waits++;continue;}
            NSString *next=Apply(env,state,Decode(op,loop.nodes));
            [loop.model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"tick-%lu",(unsigned long)tick]];
            state=next;if([state hasPrefix:@"result:"]) {reached=YES;break;}
        }
        if(!reached) {
            NSData *data=[NSJSONSerialization dataWithJSONObject:ticks options:0 error:NULL];
            fprintf(stderr,"Single-frame %s: %s\n",env.UTF8String,[[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] UTF8String]);
        }
        Check(reached && waits>0,@"single-frame decisions must retain both input effects and reach a result after reset");
    }
    for(NSString *variant in @[@"wrong_field",@"value_churn",@"boundary",@"zero_input",@"legacy_id",@"ownership_lost",@"discard_handoff"]) {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRLoop(@"multi_input_reset",events);
        PGOperate *op=[loop choose];NSArray *action=Decode(op,loop.nodes);Check([op.act isEqual:@"TYPE"],@"start with a real selected input");
        BOOL left=[action[1] isEqual:@"query"],wrong=[variant isEqual:@"wrong_field"];
        NSString *filled=[NSString stringWithFormat:@"form:%@:%@:0",left!=wrong ? @"red" : @"",left!=wrong ? @"" : @"red"];
        [loop.model notePlanningExecution:op succeeded:YES attempted:![variant isEqual:@"zero_input"]
            executionID:[variant isEqual:@"legacy_id"] ? nil : @"learning-input" foregroundOwned:![variant isEqual:@"ownership_lost"]];
        [loop.model observePlanningNodes:Observe(@"multi_input_reset",filled) activity:@"HostViewController"];
        if([variant isEqual:@"boundary"]) [loop.model interruptPlanning];
        if([variant isEqual:@"discard_handoff"]) {
            [loop.model discardLatestOperate];PGOperate *command=[PGOperate new];command.act=@"SWIPE_UP";
            [loop.model notePlanningExecution:command succeeded:YES attempted:YES executionID:@"preference-input"];
        }
        if([variant isEqual:@"value_churn"]) filled=left ? @"form:blue::0" : @"form::blue:0";
        for(NSUInteger i=0;i<2;i++) [loop.model observePlanningNodes:Observe(@"multi_input_reset",filled) activity:@"HostViewController"];
        Check(IRCount(events,@"witness_confirmed")==0,@"wrong target, unstable, interrupted or unattributed effects cannot train restoration");
        [negative addObject:variant];
    }
    for(NSString *variant in @[@"confirmed",@"alternating",@"unexpected_navigation",@"cancelled",@"failed",@"interrupted"]) {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRLocalWorkDrained(events);
        NSUInteger edges=loop.model.graph.transitions.count,novelty=loop.targetNovelty+loop.navigationNovelty;
        PGOperate *op=[loop choose];
        Check([loop.choice[@"mode"] isEqual:@"input_restore"] && [op.act isEqual:@"TYPE"] && [op.text isEqual:@"red"],@"replay confirmed input recipe at original value context");
        BOOL cancelled=[variant isEqual:@"cancelled"],failed=[variant isEqual:@"failed"];
        [loop.model notePlanningExecution:op succeeded:!cancelled && !failed attempted:!cancelled executionID:@"restore-input"];
        if(cancelled || failed) {
            [loop.model interruptPlanning];[loop refresh:Observe(@"input_reset",@"form::1")];
        } else {
            NSArray *first=Observe(@"input_reset",[variant isEqual:@"unexpected_navigation"] ? @"picker" : @"form:red:1");
            [loop.model observePlanningNodes:first activity:@"HostViewController"];
            Check(loop.model.pendingPlanningExecutionID.length>0,@"one frame cannot confirm restoration");
            PGOperate *waiting=[loop.model operateForNodes:first activity:@"HostViewController"];
            Check(waiting.act.length==0,@"pending restoration cannot grant a dependent action");
            if([variant isEqual:@"interrupted"]) {
                [loop.model interruptPlanning];[loop refresh:Observe(@"input_reset",@"form::1")];
            } else {
                NSArray *second=[variant isEqual:@"alternating"] ? Observe(@"input_reset",@"form:blue:1") : first;
                [loop.model observePlanningNodes:second activity:@"HostViewController"];
                if(loop.model.pendingPlanningExecutionID.length)
                    [loop.model observePlanningNodes:first activity:@"HostViewController"];
                Check([loop.model.planningOutcome[@"input_restore_result"] isEqual:[variant isEqual:@"confirmed"] ? @"confirmed" : @"unconfirmed"],@"exact consecutive value confirmation within three observations");
            }
        }
        Check(loop.model.graph.transitions.count==edges && loop.targetNovelty+loop.navigationNovelty==novelty,
              @"restoration or unexpected navigation cannot earn a graph edge or novelty");
        for(NSUInteger i=0;i<4;i++) {[loop refresh:Observe(@"input_reset",@"form::1")];[loop choose];[loop.model interruptPlanning];}
        Check(IRCount(events,@"requested")==1,@"cancel, failure, boundary and value reset cannot recharge restoration");
        [verification addObject:variant];
    }
    for(NSString *variant in @[@"ineligible",@"unknown_value",@"ambiguous_target"]) {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRLocalWorkDrained(events);
        NSMutableArray *nodes=[Observe(@"input_reset",@"form::1") mutableCopy];
        if([variant isEqual:@"ineligible"]) loop.model.selector.nodeEligibility=^BOOL(PGElementNode *n) {return ![n.type isEqual:@"TextField"];};
        if([variant isEqual:@"unknown_value"]) [nodes[1] setValue:nil forKey:@"value"];
        if([variant isEqual:@"ambiguous_target"]) [nodes addObject:Node(@"TextField",@"query",@"Query",@"",120)];
        [loop refresh:nodes];[loop choose];
        Check(IRCount(events,@"requested")==0,@"unknown, ambiguous and ineligible source cannot authorize restoration");
        [negative addObject:variant];
    }
    {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRReturnedForm(events);
        NSMutableArray *nodes=[Observe(@"input_reset",@"form::1") mutableCopy];
        [nodes addObject:Node(@"Button",@"fresh-local",@"Explore details",@"",420)];
        [loop refresh:nodes];[loop choose];
        Check(IRCount(events,@"requested")==0,@"new eligible local work precedes input restoration");
        [negative addObject:@"fresh_local_work"];
    }
    {
        NSMutableArray *events=[NSMutableArray new];PGBenchmarkLoop *loop=IRLoop(@"multi_input_reset",events);
        NSString *state=Initial(@"multi_input_reset");BOOL checked=NO;
        for(NSUInteger tick=0;tick<40;tick++) {
            loop.nodes=Observe(@"multi_input_reset",state);[loop.model observePlanningNodes:loop.nodes activity:@"HostViewController"];
            if(IRCount(events,@"confirmed")==1) {
                [loop.model discardLatestOperate];PGOperate *command=[PGOperate new];command.act=@"SWIPE_UP";
                [loop.model notePlanningExecution:command succeeded:YES attempted:YES executionID:@"preference-input"];
                [loop.model observePlanningNodes:loop.nodes activity:@"HostViewController"];[loop choose];
                Check(IRCount(events,@"requested")==1,@"preference handoff must revoke restoration continuation before new local work");
                checked=YES;break;
            }
            PGOperate *op=[loop choose];if(op.act.length==0) continue;
            state=Apply(@"multi_input_reset",state,Decode(op,loop.nodes));
            [loop.model notePlanningExecution:op succeeded:YES attempted:YES executionID:[NSString stringWithFormat:@"handoff-%lu",(unsigned long)tick]];
        }
        Check(checked,@"actual first-field restoration must precede handoff test");[negative addObject:@"continuation_handoff"];
    }
    return @{@"rejected_learning_or_source_cases":negative,@"verification_and_no_recharge_cases":verification};
}
