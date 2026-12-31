// platform: 10.9 x86_64
// spec: outside.m cookieGuard -- exercise the installed methods without touching Foundation storage.
#import "../outside.m"
#import "../faults.h"

@interface CounterJar : NSObject
@property int sets, deletes;
@end
@implementation CounterJar
- (void)setCookie:(NSHTTPCookie *)cookie { self.sets++; }
- (void)deleteCookie:(NSHTTPCookie *)cookie { self.deletes++; }
@end

static CounterJar *jar;
static NSHTTPCookie *cookieFor(NSString *domain) {
    return [NSHTTPCookie cookieWithProperties:@{NSHTTPCookieName:@"one", NSHTTPCookieValue:@"1",
        NSHTTPCookieDomain:domain, NSHTTPCookiePath:@"/"}];
}

static void writePair(void) {
    NSHTTPCookie *cookie = cookieFor(@"unit.invalid");
    [jar setCookie:cookie];
    [jar deleteCookie:cookie];
}

static void checkScope(void) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        @autoreleasepool { writePair(); }
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    dispatch_release(done);
    writePair();
    @throw @"end the cookie case";
}

int main(void) {
    leaveNoCrashReport();
    @autoreleasepool {
        unsetenv("RECAULK_ELECTRON_PROBES");
        gNoted = [NSMutableArray new];
        Class c = [CounterJar class];
        jar = [CounterJar new];
        if (!standInAt(c, @selector(setCookie:), &c, 1, NO) || !standInAt(c, @selector(deleteCookie:), &c, 1, NO)) return 2;
        writePair();
        if (jar.sets || jar.deletes || gNoted.count != 2) return 3;
        if (withGuestCookieWrites(writePair)) return 4;

        // Only the counter receives this test's calls, including during the simulated guest case.
        @try { withCookieJar((id)jar, checkScope); return 7; }
        @catch (NSString *reason) { if (![reason isEqual:@"end the cookie case"] || guestJar) return 8; }
        guestJar = (id)jar;
        [jar setCookie:cookieFor(@"other.invalid")];
        CounterJar *other = [CounterJar new];
        [other deleteCookie:cookieFor(@"unit.invalid")];
        if (other.deletes || jar.sets != 1) return 5;
        guestJar = nil;
        writePair();
        if (gNoted.count != 8 || jar.sets != 1 || jar.deletes != 1) return 6;
        puts("cookie guard OK");
    }
    return 0;
}
