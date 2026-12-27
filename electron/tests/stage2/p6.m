// spec: rows.py P6 -- what a page of a custom scheme may do (pages/scheme.html asks itself), whether another origin can read it, and
//       whether a session without the scheme can. Controls: the scheme's own page reads it all in the same ways; the same page over https, and over http for the socket, since an https
//       page's ws: may be refused as insecure content.
#import "facts.h"

@interface FactsScheme : NSObject
@end
@implementation FactsScheme
// WKURLSchemeHandler.h
- (void)webView:(id)view startURLSchemeTask:(Stage2SchemeTask *)task {
    NSURL *url = [[task request] URL];
    NSString *name = [[url path] lastPathComponent], *kind = [[name pathExtension] isEqual:@"png"] ? @"image/png" : @"text/html; charset=utf-8";
    NSData *body = [NSData dataWithContentsOfFile:[[[factsHelper stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"pages"]
                                                      stringByAppendingPathComponent:name]];
    [task didReceiveResponse:[[[NSHTTPURLResponse alloc] initWithURL:url statusCode:body ? 200 : 404 HTTPVersion:@"HTTP/1.1"
                                                        headerFields:@{@"Content-Type": kind}] autorelease]];
    if (body) [task didReceiveData:body];
    [task didFinish];
}
- (void)webView:(id)view stopURLSchemeTask:(id)task {}
@end

static NSDictionary *asked(FactsHost *host, NSString *origin) {
    NSString *socket = [factsA stringByReplacingOccurrencesOfString:@"http:" withString:@"ws:"];
    BOOL loaded = [host load:factsURL(origin, [NSString stringWithFormat:@"/scheme.html?ws=%@/ws", socket])];
    NSDictionary *found = loaded ? factsParsed([host in:factsWorld(nil) wait:@"return JSON.stringify(await asked)"]) : nil;
    if (loaded && !found) factsFinish(@"incomplete", [origin stringByAppendingString:@": the page did not answer"]);
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:found ? found : @{}];
    [all setObject:@(loaded) forKey:@"loaded"];
    return all;
}
// Three ways to read what the scheme serves. "read" is all of it, by the page's own script.
static NSString *const READ =
    @"const at = 'eapp://bundle/', found = {};\n"
    @"try { found.fetch = (await (await fetch(at + 'scheme.html')).text()).length ? 'read' : 'blocked'; } catch { found.fetch = 'failed'; }\n"
    @"const image = new Image();\n"
    @"if (await new Promise((done) => { image.onload = () => done(true); image.onerror = () => done(false); image.src = at + 'dot.png'; })) {\n"
    @"  const context = document.createElement('canvas').getContext('2d');\n"
    @"  context.drawImage(image, 0, 0);\n"
    @"  try { context.getImageData(0, 0, 1, 1); found.image = 'read'; } catch { found.image = 'blocked'; }\n"
    @"} else found.image = 'failed';\n"
    @"const frame = document.createElement('iframe');\n"
    @"const loaded = new Promise((done) => { frame.onload = () => done(true); setTimeout(() => done(false), 3000); });\n"
    @"frame.src = at + 'plain.html';\n"
    @"document.body.append(frame);\n"
    @"found.frame = !(await loaded) ? 'failed' : 'blocked';\n"
    @"try { if (frame.contentWindow.location.href.startsWith(at)) found.frame = 'read'; } catch {}\n"
    @"return JSON.stringify(found);";
static void p6(void) {
    static NSString *const SCHEME = @"eapp://bundle";
    FactsHost *host = [[FactsHost alloc] initWithStore:nil];
    [host->configuration setURLSchemeHandler:[[FactsScheme new] autorelease] forURLScheme:@"eapp"];
    factsCheck(@"scheme", asked(host, SCHEME));

    // from a page of another origin in the same session
    if (![host load:factsURL(factsA, @"/plain.html")]) factsFinish(@"incomplete", @"the other origin's page did not load");
    factsCheck(@"foreign", factsParsed([host in:factsWorld(nil) wait:READ]));
    if (![host load:factsURL(SCHEME, @"/plain.html")]) factsFinish(@"incomplete", @"the scheme's own page did not load");
    factsCheck(@"own", factsParsed([host in:factsWorld(nil) wait:READ]));

    FactsHost *other = [[FactsHost alloc] initWithStore:nil];
    factsCheck(@"other_session", @{@"loaded": @([other load:factsURL(SCHEME, @"/plain.html")])});
    factsCheck(@"http", asked([[FactsHost alloc] initWithStore:nil], factsA));
    if (!factsHTTPS) factsFinish(@"incomplete", @"no https page to compare with");
    factsCheck(@"https", asked([[FactsHost alloc] initWithStore:nil], factsHTTPS));
}

// runs begin
const struct facts_run p6Runs[] = {{"p6", p6}, {NULL, NULL}};
// runs end
