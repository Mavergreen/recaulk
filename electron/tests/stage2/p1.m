// spec: rows.py P1 -- six kinds of storage, in the three stores an app of ours would have, by two bundles and after a relaunch. Each value
//       is who wrote it, "BUNDLE/STORE". The runs share what is on disk: write in a, the same in b, read in a, clear one in a, read
//       in a. A store that reads back its own is the control of those that must not.
#import "facts.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *const NAMES[] = {@"default", @"persist:one", @"persist:two"};
enum { STORES = 3 };
static NSString *bundle(void) { return [[[NSBundle mainBundle] bundleIdentifier] pathExtension]; }

// The identifier the engine will give a store: a version 5 UUID of the bundle's identifier, a zero byte and the partition's exact name.
static NSUUID *identifier(NSString *partition) {
    uuid_t space;
    [[[[NSUUID alloc] initWithUUIDString:@"779FED26-A9FB-4655-9750-95273E774CFB"] autorelease] getUUIDBytes:space];
    NSMutableData *text = [NSMutableData dataWithBytes:space length:sizeof space];
    [text appendData:[[[NSBundle mainBundle] bundleIdentifier] dataUsingEncoding:NSUTF8StringEncoding]];
    [text appendBytes:"" length:1];
    [text appendData:[([partition isEqual:@"default"] ? @"" : partition) dataUsingEncoding:NSUTF8StringEncoding]];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1([text bytes], (CC_LONG)[text length], digest);
    digest[6] = (digest[6] & 0x0f) | 0x50;
    digest[8] = (digest[8] & 0x3f) | 0x80;
    return [[[NSUUID alloc] initWithUUIDBytes:digest] autorelease];
}
static id stores[STORES];
static id store(int n) {
    if (!stores[n]) stores[n] = [[NSClassFromString(@"WKWebsiteDataStore") dataStoreForIdentifier:identifier(NAMES[n])] retain];
    if (!stores[n]) factsFinish(@"incomplete", @"no store for an identifier");
    return stores[n];
}

// HTTP credentials are kept for the session only: a permanent one goes to the user's Keychain, which no store of WebKit's keeps apart.
// A user's name can hold no colon.
static NSString *askWithout(FactsHost *host, NSString *tag) {
    host->challenged = [^NSURLCredential *(NSURLAuthenticationChallenge *challenge) {
        // what the store holds, WebKit may propose
        if (!tag) return [challenge previousFailureCount] ? nil : [challenge proposedCredential];
        return [NSURLCredential credentialWithUser:[tag stringByReplacingOccurrencesOfString:@":" withString:@"-"] password:@"stage2"
                                       persistence:NSURLCredentialPersistenceForSession];
    } copy];
    NSString *said = [host in:factsWorld(nil) wait:@"try { const r = await fetch('/auth'); return r.ok ? await r.text() : 'absent'; } catch { return 'absent'; }"];
    return ![said isKindOfClass:[NSString class]] ? @"error: no answer" : [said stringByReplacingOccurrencesOfString:@"-" withString:@":"];
}

static NSDictionary *visit(int n, NSString *tag) {
    FactsHost *host = [[[FactsHost alloc] initWithStore:store(n)] autorelease];
    if (![host load:factsURL(factsA, @"/store.html")]) factsFinish(@"incomplete", @"the page did not load");
    if (tag) {
        [host in:factsWorld(nil) wait:[NSString stringWithFormat:@"await write('%@'); return 1", tag]];
        askWithout(host, tag);
    }
    NSDictionary *said = factsParsed([host in:factsWorld(nil) wait:@"return JSON.stringify(await read())"]);
    if (![said isKindOfClass:[NSDictionary class]]) factsFinish(@"incomplete", @"a store's page did not answer");
    NSMutableDictionary *found = [NSMutableDictionary dictionaryWithDictionary:said];
    [host close];
    // from a view of its own, so that what answers is the store and not the page's connection
    FactsHost *other = [[[FactsHost alloc] initWithStore:store(n)] autorelease];
    if (![other load:factsURL(factsA, @"/store.html")]) factsFinish(@"incomplete", @"the page did not load");
    [found setObject:askWithout(other, nil) forKey:@"credentials"];
    [other close];
    return found;
}
static NSDictionary *readAll(void) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (int n = 0; n < STORES; n++) [all setObject:visit(n, nil) forKey:NAMES[n]];
    return all;
}
static void writeAll(void) {
    for (int n = 0; n < STORES; n++) visit(n, [NSString stringWithFormat:@"%@/%@", bundle(), NAMES[n]]);
}
// WebKit writes some of it to disk some seconds later, and the next run is another process.
static void flush(void) { factsSpin(7); }

static void write_(void) {
    factsCheck(@"before", readAll());
    writeAll();
    factsCheck(@"found", readAll());
    flush();
}
static void again(void) { factsCheck(@"found", readAll()); }
static void clear(void) {
    writeAll();
    factsCheck(@"primed", readAll());
    __block BOOL cleared = NO;
    [store(1) removeDataOfTypes:[NSClassFromString(@"WKWebsiteDataStore") allWebsiteDataTypes] modifiedSince:[NSDate dateWithTimeIntervalSince1970:0]
              completionHandler:^{ cleared = YES; }];
    if (!factsUntil(10, ^BOOL { return cleared; })) factsFinish(@"incomplete", @"the store was not cleared");
    factsCheck(@"found", readAll());
    flush();
}

// runs begin
const struct facts_run p1Runs[] = {
    {"p1-write", write_}, {"p1-other", write_}, {"p1-again", again}, {"p1-clear", clear}, {"p1-after", again}, {NULL, NULL},
};
// runs end
