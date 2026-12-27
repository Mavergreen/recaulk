#import "EHEnvironment.h"
#import "EHWebKit1Engine.h"
#import "EHProtocol.h"
#import "EHMainProcess.h"
#import "EHWebKit1DataStore.h"
#import "EHWebKit1View.h"

#pragma mark - Answering later

@interface EHWaiting : NSObject {
@public
    id owner;                 // not retained; EHForget
    void (^deliver)(id owner);
    void (^gone)(void);
    BOOL forWebKit;           // EHAnswerLater
    NSUInteger number;
}
@end
@implementation EHWaiting
- (void)dealloc { [deliver release]; [gone release]; [super dealloc]; }
@end

static NSMutableArray *gWaiting;
static CFMutableSetRef gInOrder;          // the owners of EHKeepInOrder, not retained
static NSUInteger gLastNumber;
static CFMutableBagRef gAsking;           // the owners that EHAskNow asks for, once for each question; not retained
static CFRunLoopSourceRef gTurn;

static BOOL defers(void) {
    static int answer = -1;
    if (answer < 0) {
        // As main took it, or from the environment of a test program, whose main takes nothing
        const char *value = EHSwitch("RECAULK_ENGINE_DEFER") ?: getenv("RECAULK_ENGINE_DEFER");
        answer = value && strcmp(value, "1") == 0;
    }
    return answer;
}

static BOOL asksFor(id owner) { return owner && gAsking && CFBagContainsValue(gAsking, owner); }
static BOOL waitsFor(id owner) {
    for (EHWaiting *each in gWaiting) if (each->owner == owner) return YES;
    return NO;
}

static void askForTurn(void) {
    if (![gWaiting count]) return;
    CFRunLoopSourceSignal(gTurn);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

// Everything that waited when this began. What is delivered may run the loop itself, which then goes on with the rest.
static void deliverWaiting(void *unused) {
    NSUInteger last = gLastNumber;
    for (;;) {
        EHWaiting *next = nil;
        for (EHWaiting *each in gWaiting) {
            if (each->number > last) break;
            if (each->forWebKit && asksFor(each->owner)) continue;
            next = [[each retain] autorelease];
            break;
        }
        if (!next) return;
        [gWaiting removeObjectIdenticalTo:next];
        askForTurn();
        @autoreleasepool {
            [[next->owner retain] autorelease];
            next->deliver(next->owner);
        }
    }
}

static void enqueue(id owner, void (^deliver)(id), void (^gone)(void), BOOL forWebKit) {
    if (!gWaiting) {
        gWaiting = [[NSMutableArray alloc] init];
        CFRunLoopSourceContext context = {.perform = deliverWaiting};
        gTurn = CFRunLoopSourceCreate(NULL, 0, &context);
        CFRunLoopAddSource(CFRunLoopGetMain(), gTurn, kCFRunLoopCommonModes);
        CFRunLoopAddSource(CFRunLoopGetMain(), gTurn, (CFStringRef)EHMainProcessWaitMode);
    }
    EHWaiting *waiting = [[[EHWaiting alloc] init] autorelease];
    waiting->owner = owner;
    waiting->deliver = [deliver copy];
    waiting->gone = [gone copy];
    waiting->forWebKit = forWebKit;
    waiting->number = ++gLastNumber;
    [gWaiting addObject:waiting];
    askForTurn();
}

static BOOL keepsOrder(id owner) { return owner && gInOrder && CFSetContainsValue(gInOrder, owner); }
static void later(id owner, void (^deliver)(id), void (^gone)(void), BOOL forWebKit) {
    BOOL waits = defers() || (keepsOrder(owner) && (waitsFor(owner) || (forWebKit && asksFor(owner))));
    if (waits) enqueue(owner, deliver, gone, forWebKit); else deliver(owner);
}

void EHLater(id owner, void (^deliver)(id owner), void (^gone)(void)) { later(owner, deliver, gone, NO); }
void EHTell(id owner, void (^deliver)(id owner)) {
    if (defers() || keepsOrder(owner)) enqueue(owner, deliver, nil, NO); else deliver(owner);
}
void EHAnswerLater(id owner, void (^deliver)(id owner), void (^gone)(void)) { later(owner, deliver, gone, YES); }

void EHKeepInOrder(id owner) {
    if (!gInOrder) gInOrder = CFSetCreateMutable(NULL, 0, NULL);
    CFSetAddValue(gInOrder, owner);
}

void EHForget(id owner) {
    if (gInOrder) CFSetRemoveValue(gInOrder, owner);
    NSMutableArray *its = [NSMutableArray array];
    for (EHWaiting *each in gWaiting) if (each->owner == owner) [its addObject:each];
    for (EHWaiting *each in its) [gWaiting removeObjectIdenticalTo:each];
    for (EHWaiting *each in its) if (each->gone) each->gone();
}

void EHAskNow(id owner, void (^question)(void)) {
    if (!gAsking) gAsking = CFBagCreateMutable(NULL, 0, NULL);
    if (owner) CFBagAddValue(gAsking, owner);
    @try {
        deliverWaiting(NULL);
        question();
    } @finally {
        if (owner) CFBagRemoveValue(gAsking, owner);
        askForTurn();
    }
}

#pragma mark -

@implementation EHWebKit1Engine {
    EHWebKit1DataStore *_dataStore;
    EHWebKit1Downloads *_downloads;
}

@synthesize delegate = _delegate;

+ (id<EHEngine>)engine { return [[[self alloc] init] autorelease]; }
- (BOOL)reportsParsing { return NO; }

- (id)init {
    if (!(self = [super init])) return nil;
    _downloads = [[EHWebKit1Downloads alloc] initWithEngine:self];
    _dataStore = [[EHWebKit1DataStore alloc] initWithEngine:self downloads:_downloads];
    return self;
}

- (void)dealloc {
    [_downloads setEngine:nil];   // a view may outlive this
    [_dataStore release]; [_downloads release];
    [super dealloc];
}

// WebKit1 makes no child for window.open: the page is answered nil, whatever the host says.
- (id<EHEngineView>)createViewWithConfiguration:(EHViewConfiguration *)configuration {
    if ([configuration openRequest]) return nil;
    return [[[EHWebKit1View alloc] initWithConfiguration:configuration downloads:_downloads] autorelease];
}

// WebKit1 keeps no partition apart, and has never refused a window that asks for one: all of them are this session.
- (id<EHEngineDataStore>)dataStoreForPartition:(NSString *)partition { return _dataStore; }

- (void)completeSchemeRequest:(NSNumber *)requestId with:(NSDictionary *)response {
    [EHProtocol completeRequest:requestId with:response];
}

@end
