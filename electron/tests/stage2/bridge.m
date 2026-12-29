// spec: facts.h FactsBridge -- and electron/tests/js/worlds-env.js, which composes and answers the same scripts without WebKit
#import "facts.h"

static NSString *hex(void) {
    uint8_t bytes[16];
    arc4random_buf(bytes, sizeof bytes);
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < sizeof bytes; i++) [text appendFormat:@"%02x", bytes[i]];
    return text;
}
static NSString *file(NSString *name) {
    NSString *path = [[[factsHelper stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"js"] stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text) factsFinish(@"incomplete", [@"this build has no world scripts: no js/" stringByAppendingString:name]);
    return text;
}
static NSString *json(id value) {
    return [[[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:0 error:NULL] encoding:NSUTF8StringEncoding] autorelease];
}
static NSString *script(NSString *world, NSDictionary *argument) {
    return [NSString stringWithFormat:@"(function (module) {\n%@\n%@\nreturn (\n%@\n)(%@);\n})()", file(@"clone.js"), file(@"world-common.js"),
            file([NSString stringWithFormat:@"world-%@.js", world]), json(argument)];
}

static id worldOf(NSString *name) { return [name isEqual:@"page"] ? factsWorld(nil) : factsWorld([@"recaulk-" stringByAppendingString:name]); }

@implementation FactsBridge {
    NSDictionary *secrets;  // {secret: world}
    NSMutableDictionary *texts;  // {world: its joined script}
    NSString *zoom;         // the factor last set, as clone.js has it. The view itself keeps its own
}

- (id)initWithHost:(FactsHost *)one preload:(NSString *)source privateFirst:(BOOL)first {
    if (!(self = [super init])) return nil;
    host = one;
    tokens = [NSMutableDictionary new];
    claimed = [NSMutableSet new];
    NSString *ofPreload = hex(), *ofPrivate = hex(), *nonce = hex();
    zoom = @"{\"v\":1,\"root\":1,\"nodes\":[]}";
    secrets = [@{ofPreload: @"preload", ofPrivate: @"private"} retain];
    NSDictionary *surfaces = [factsParsed(file(@"sandbox-surface.json")) objectForKey:@"rows"];
    NSString *version = [[[surfaces allKeys] sortedArrayUsingSelector:@selector(localizedStandardCompare:)] lastObject];
    if (!version) factsFinish(@"incomplete", @"sandbox-surface.json has no rows");
    texts = [NSMutableDictionary new];
    [texts setObject:script(@"page", @{@"nonce": nonce}) forKey:@"page"];
    [texts setObject:script(@"private", @{@"secret": ofPrivate, @"webviewTag": @NO}) forKey:@"private"];
    [texts setObject:script(@"preload", @{@"secret": ofPreload, @"nonce": nonce, @"viewId": @1, @"surface": [surfaces objectForKey:version],
                                       @"versions": @{@"electron": version, @"node": @"24.6.0"}, @"systemVersion": @"10.9.5", @"argv": @[@"/stage2"], @"env": @{},
                                       @"preloads": @[@{@"path": @"/stage2/preload.js", @"source": source}]})
              forKey:@"preload"];
    for (NSString *world in first ? @[@"page", @"private", @"preload"] : @[@"page", @"preload", @"private"])
        [host preload:[texts objectForKey:world] world:worldOf(world) everyFrame:NO];
    [host listen:@"recaulk" world:factsWorld(@"recaulk-preload")];
    [host listen:@"recaulk" world:factsWorld(@"recaulk-private")];
    FactsBridge *me = self;  // which lives as long as the run
    host->prompted = [^NSString *(NSString *text, id frame) { return [me prompted:text]; } copy];
    host->message = [^(id message) { [me take:factsParsed([message body])]; } copy];
    host->committed = [^{ [me->claimed removeAllObjects]; } copy];
    return self;
}

- (NSDictionary *)explain {
    NSArray *worlds = @[@"page", @"preload", @"private"];
    NSMutableDictionary *started = [NSMutableDictionary dictionary];
    BOOL answers = YES;
    for (NSString *world in worlds) {
        // spec: electron/runtime/js/world-page.js, world-preload.js, world-private.js -- MARK, which each sets once it has started
        id marked = !answers ? nil : [host in:worldOf(world) run:[world isEqual:@"page"] ? @"'recaulk-page' in document" : @"'__recaulk' in window"];
        answers = [marked isKindOfClass:[NSNumber class]];  // a page that hangs would take 5 s for each
        [started setObject:answers ? @([marked boolValue]) : @"no answer" forKey:world];
    }
    for (NSString *world in worlds) {
        if (![[started objectForKey:world] isEqual:@NO]) continue;
        fprintf(stderr, "stage2: the %s script did not start; what it throws, when run again:\n", [world UTF8String]);
        [host in:worldOf(world) run:[texts objectForKey:world]];
        if (host->ranClean) fprintf(stderr, "stage2: nothing: what the %s script threw at first did not come again\n", [world UTF8String]);
    }
    return started;
}

- (NSString *)prompted:(NSString *)text {
    if (![text hasPrefix:@"recaulk:"]) return asked ? asked(text) : nil;
    NSDictionary *said = factsParsed([[text substringFromIndex:8] stringByReplacingPercentEscapesUsingEncoding:NSUTF8StringEncoding]), *answer = nil;
    if ([[said objectForKey:@"k"] isEqual:@"claim"]) answer = [self claim:[said objectForKey:@"s"]];
    else if ([self take:said]) answer = @{@"a": [[said objectForKey:@"k"] isEqual:@"zoom"] ? zoom : factsOrNull([said objectForKey:@"a"])};
    if (!answer) return nil;
    // spec: electron/runtime/js/world-common.js ask -- encodeURIComponent's set
    return [(id)CFURLCreateStringByAddingPercentEscapes(NULL, (CFStringRef)json(answer), NULL, CFSTR(";/?:@&=+$,#[]%\"\\"), kCFStringEncodingUTF8) autorelease];
}
- (NSDictionary *)claim:(NSString *)secret {
    NSString *world = secret ? [secrets objectForKey:secret] : nil;
    // told in the order whether or not it is answered, so that one before its commit is seen
    if (world) [host->order appendString:[world isEqual:@"preload"] ? @"p" : @"h"];
    if (!world || [claimed containsObject:world]) {
        refused++;
        return nil;
    }
    [claimed addObject:world];
    NSString *token = hex();
    [tokens setObject:@[world, @(host->commits)] forKey:token];
    return @{@"t": token, @"d": [NSString stringWithFormat:@"%d", host->commits]};
}
- (BOOL)take:(NSDictionary *)said {
    if (![said isKindOfClass:[NSDictionary class]]) return NO;
    NSArray *known = [said objectForKey:@"t"] ? [tokens objectForKey:[said objectForKey:@"t"]] : nil;
    if (!known) {
        refused++;
        return NO;
    }
    NSString *kind = [said objectForKey:@"k"];
    if ([kind isEqual:@"zoom"] && [said objectForKey:@"a"]) zoom = [[said objectForKey:@"a"] copy];
    if ([kind isEqual:@"preload-error"]) fprintf(stderr, "stage2: the preload failed: %s\n", [[[said objectForKey:@"a"] description] UTF8String]);
    if (heard) heard([said objectForKey:@"k"], [said objectForKey:@"c"], [said objectForKey:@"a"], [[known objectAtIndex:1] intValue] != host->commits);
    return YES;
}

@end
