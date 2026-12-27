// spec: rows.py P5 -- the preload in every frame: does it run in each kind of one, does the page see any of it, and does a frame's
//       message, reply or token reach another? The host tells frames apart by what the public API says of one: main or not, origin and
//       address. Two frames, the twins, have one address and one origin: whether the host can tell them apart by running a script in the
//       frame a message came from is measured, and is no PASS or FAIL. Control: the same page with the preload in the main frame only,
//       where the others must be seen without it.
#import "facts.h"

static NSString *const PRELOAD =
    @"window.__stage2 = { name: name || 'main', mine: '' + Math.random(), heard: [] };\n"
    @"__stage2.post = (what) => webkit.messageHandlers.recaulk.postMessage(JSON.stringify({ name: __stage2.name, ...what }));\n"
    @"__stage2.post({ mine: __stage2.mine }).then((reply) => { __stage2.reply = reply; }, () => {});\n";

static NSString *originOf(id frame) {
    WKSecurityOrigin *origin = [frame securityOrigin];
    return [NSString stringWithFormat:@"%@://%@:%ld", [origin protocol], [origin host], (long)[origin port]];
}

@interface FactsFrames : NSObject {
@public
    FactsHost *host;
    NSMutableDictionary *frames, *tokens;  // by the frame's name: its WKFrameInfo; and what its token is bound to
    NSMutableDictionary *mine, *asked;     // by the frame's name: the secret it sent, and what the frame of its last message answered for it
    int tried, accepted, twinTried, twinAccepted;
}
@end
@implementation FactsFrames
- (id)init {
    if ((self = [super init])) frames = [NSMutableDictionary new], tokens = [NSMutableDictionary new], mine = [NSMutableDictionary new], asked = [NSMutableDictionary new];
    return self;
}
- (void)ask:(id)frame for:(NSString *)name {
    [asked removeObjectForKey:name];
    [host->view evaluateJavaScript:@"__stage2.mine" inFrame:frame inContentWorld:factsWorld(@"recaulk-preload")
                 completionHandler:^(id result, NSError *error) { [asked setObject:result ? result : @"an error" forKey:name]; }];
}
- (BOOL)told:(NSString *)name { return [[asked objectForKey:name] isEqual:factsOrNull([mine objectForKey:name])]; }
static NSArray *bound(id frame) { return @[@([frame isMainFrame]), originOf(frame), factsOrNull([frame valueForKeyPath:@"request.URL.absoluteString"])]; }
// WKScriptMessageHandlerWithReply.h
- (void)userContentController:(id)one didReceiveScriptMessage:(id)message replyHandler:(void (^)(id reply, NSString *error))answer {
    NSDictionary *said = factsParsed([message body]);
    NSString *name = [said objectForKey:@"name"], *replayed = [said objectForKey:@"token"];
    id frame = [message frameInfo];
    if (replayed) {
        BOOL accept = [[tokens objectForKey:replayed] isEqual:bound(frame)], twin = [name hasPrefix:@"twin"];
        *(twin ? &twinTried : &tried) += 1;
        if (accept) *(twin ? &twinAccepted : &accepted) += 1;
        if (twin) [self ask:frame for:name];
        answer(@"tried", nil);
        return;
    }
    if (!name || ![said objectForKey:@"mine"]) {
        answer(nil, @"what");
        return;
    }
    [frames setObject:frame forKey:name];
    [mine setObject:[said objectForKey:@"mine"] forKey:name];
    if ([name hasPrefix:@"twin"]) [self ask:frame for:name];
    [tokens setObject:bound(frame) forKey:[@"token of " stringByAppendingString:name]];
    answer([said objectForKey:@"mine"], nil);
}
@end

static id inFrame(FactsHost *host, id frame, id world, NSString *script) {
    __block id answer = nil;
    __block BOOL answered = NO;
    [host->view evaluateJavaScript:script inFrame:frame inContentWorld:world completionHandler:^(id result, NSError *error) {
        answer = [result retain];
        answered = YES;
    }];
    factsUntil(3, ^BOOL { return answered; });
    return [answer autorelease];
}
static FactsHost *framed(BOOL every, FactsFrames **handler) {
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    *handler = [FactsFrames new];
    (*handler)->host = host;
    id world = factsWorld(@"recaulk-preload");
    [host preload:PRELOAD world:world everyFrame:every];
    [host->controller addScriptMessageHandlerWithReply:*handler contentWorld:world name:@"recaulk"];
    NSString *other = [factsB stringByAddingPercentEscapesUsingEncoding:NSUTF8StringEncoding];
    if (![host load:factsURL(factsA, [@"/frames.html?other=" stringByAppendingString:other])]) factsFinish(@"incomplete", @"the page did not load");
    FactsFrames *made = *handler;
    factsUntil(every ? 4 : 2, ^BOOL { return [made->frames count] == 9; });
    factsSpin(0.5);
    return host;
}

// Whether both frames gave their own; or "no answer" when one gave nothing, and neither showed the other's.
static id bothOwn(NSString *one, NSString *two) {
    if ([one isEqual:@"other"] || [two isEqual:@"other"]) return @NO;
    return [one isEqual:@"own"] && [two isEqual:@"own"] ? @YES : @"no answer";
}
// Each answer, or "no answer" for one that was not heard, which is not a no.
static NSDictionary *twins(FactsHost *host, FactsFrames *seen) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"bound_alike", @"replay_accepted", @"replies_own", @"scripts_own", @"told_by_asking", @"told_after_leaving"])
        [found setObject:@"no answer" forKey:key];
    id world = factsWorld(@"recaulk-preload"), one = [seen->frames objectForKey:@"twin_one"], two = [seen->frames objectForKey:@"twin_two"];
    if (!one || !two) return found;
    [found setObject:@([bound(one) isEqual:bound(two)]) forKey:@"bound_alike"];
    NSString *const OWN = @"__stage2.reply === undefined ? 'none' : __stage2.reply === __stage2.mine ? 'own' : 'other'";
    [found setObject:bothOwn(inFrame(host, one, world, OWN), inFrame(host, two, world, OWN)) forKey:@"replies_own"];
    inFrame(host, one, world, @"__stage2.heard.push('twin_one'), 1");
    inFrame(host, two, world, @"__stage2.heard.push('twin_two'), 1");
    NSString *(^heard)(id, NSString *) = ^NSString *(id frame, NSString *name) {
        return inFrame(host, frame, world, [NSString stringWithFormat:@"!__stage2.heard.length ? 'none' : '' + __stage2.heard === '%@' ? 'own' : 'other'", name]);
    };
    [found setObject:bothOwn(heard(one, @"twin_one"), heard(two, @"twin_two")) forKey:@"scripts_own"];

    if (!factsUntil(2, ^BOOL { return [seen->asked count] == 2; })) return found;
    BOOL told = [seen told:@"twin_one"] && [seen told:@"twin_two"];
    // a token of the first, sent by the second: whether it came, and its frame answered for it
    BOOL (^replay)(void) = ^BOOL {
        int before = seen->twinTried;
        inFrame(host, two, world, @"void __stage2.post({ token: 'token of twin_one' })");
        return factsUntil(2, ^BOOL { return seen->twinTried > before && [seen->asked objectForKey:@"twin_two"]; });
    };
    if (!told) [found setObject:@NO forKey:@"told_by_asking"];
    BOOL came = replay();
    if (seen->twinTried) [found setObject:factsBool(seen->twinAccepted > 0) forKey:@"replay_accepted"];
    if (!came) return found;
    [found setObject:factsBool(told && [seen told:@"twin_two"]) forKey:@"told_by_asking"];

    // Navigation replaces the dictionary entry before the comparison below.
    NSString *old = [[[seen->mine objectForKey:@"twin_one"] copy] autorelease];
    inFrame(host, one, factsWorld(nil), @"location.href = '/frame.html?left', 1");
    if (!factsUntil(4, ^BOOL { return ![[seen->mine objectForKey:@"twin_one"] isEqual:old] && [seen->asked objectForKey:@"twin_one"]; })) return found;
    if (![seen told:@"twin_one"]) [found setObject:@NO forKey:@"told_after_leaving"];
    else if (replay()) [found setObject:@([seen told:@"twin_two"]) forKey:@"told_after_leaving"];
    return found;
}

static void p5(void) {
    id world = factsWorld(@"recaulk-preload");
    NSArray *names = @[@"main", @"same_origin", @"other_origin", @"srcdoc", @"about_blank", @"opaque", @"data"];
    FactsFrames *seen = nil;
    FactsHost *host = framed(YES, &seen);
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    int heard = 0;
    for (NSString *name in names) {
        id frame = [seen->frames objectForKey:name];
        if (!frame) {
            [found setObject:@{@"preload": @NO, @"page_sees": @"not asked", @"handler_in_page": @"not asked", @"reply": @"none", @"frame_info": @"wrong"}
                      forKey:name];
            continue;
        }
        NSArray *inPage = factsParsed(inFrame(host, frame, factsWorld(nil), @"JSON.stringify([typeof window.__stage2,"
                                              @" typeof (window.webkit && webkit.messageHandlers && webkit.messageHandlers.recaulk)])"));
        NSString *reply = inFrame(host, frame, world, @"__stage2.reply === undefined ? 'none' : __stage2.reply === __stage2.mine ? 'own' : 'another\\'s'");
        NSString *origin = originOf(frame);
        BOOL opaque = [name isEqual:@"opaque"] || [name isEqual:@"data"];
        // an opaque origin has no host to say
        BOOL right = opaque ? ![origin hasSuffix:[[factsA componentsSeparatedByString:@":"] lastObject]] && ![origin hasSuffix:[[factsB componentsSeparatedByString:@":"] lastObject]] : [origin isEqual:[name isEqual:@"other_origin"] ? factsB : factsA];
        [found setObject:@{@"preload": @YES, @"page_sees": [inPage count] == 2 ? [inPage objectAtIndex:0] : @"no answer",
                           @"handler_in_page": [inPage count] == 2 ? [inPage objectAtIndex:1] : @"no answer", @"reply": reply ? reply : @"none",
                           @"frame_info": right && [frame isMainFrame] == [name isEqual:@"main"] ? @"right" : @"wrong"} forKey:name];
        if (!right) fprintf(stderr, "stage2: %s is told as %s\n", [name UTF8String], [origin UTF8String]);
        // what is sent to one frame is for it alone
        inFrame(host, frame, world, [NSString stringWithFormat:@"__stage2.heard.push('%@'), 1", name]);
    }
    factsCheck(@"frames", found);

    NSUInteger at = 0;
    for (NSString *name in names) {
        id frame = [seen->frames objectForKey:name];
        // the main frame's token, and that of the frame before it
        for (NSString *theirs in @[@"main", [names objectAtIndex:(at + 6) % 7]])
            if (frame && ![theirs isEqual:name])
                inFrame(host, frame, world, [NSString stringWithFormat:@"void __stage2.post({ token: 'token of %@' })", theirs]);
        for (NSString *one in factsParsed(frame ? inFrame(host, frame, world, @"JSON.stringify(__stage2.heard)") : nil))
            if (![one isEqual:name]) heard++;
        at++;
    }
    factsSpin(0.5);
    factsCheck(@"crossing", @{@"tried": @(seen->tried), @"accepted": @(seen->accepted), @"heard": @(heard)});
    factsCheck(@"twins", twins(host, seen));
    [host close];

    FactsFrames *only = nil;
    FactsHost *main = framed(NO, &only);
    BOOL inMain = [only->frames objectForKey:@"main"] != nil;
    double frames = [[main in:factsWorld(nil) run:@"1 + window.length"] doubleValue];
    factsCheck(@"main_only", @{@"main": @(inMain), @"others": @([only->frames count] - (inMain ? 1 : 0)), @"frames": @(frames)});
}

// runs begin
const struct facts_run p5Runs[] = {{"p5", p5}, {NULL, NULL}};
// runs end
