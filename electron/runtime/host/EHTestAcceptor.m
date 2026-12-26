#import "EHTestAcceptor.h"

@interface EHTestAccepted : NSObject <EHAccepted>
- (id)initWithPreferences:(NSDictionary *)preferences;
@end
@implementation EHTestAccepted {
    NSDictionary *_preferences;
}
- (id)initWithPreferences:(NSDictionary *)preferences {
    if ((self = [super init])) _preferences = [preferences copy];
    return self;
}
- (NSDictionary *)preferences { return _preferences; }
- (void)dealloc { [_preferences release]; [super dealloc]; }
@end

// What GIVEN sets, over what was there: a null leaves it.
static void take(NSDictionary *given, NSMutableDictionary *preferences) {
    for (NSString *name in given[@"explicit"])
        if (given[@"explicit"][name] != [NSNull null]) preferences[name] = given[@"explicit"][name];
    if ([given[@"preload"] isKindOfClass:[NSString class]]) preferences[@"preload"] = given[@"preload"];
    // An object that is no session is as the default one, whose name is ""
    if (given[@"store"] != [NSNull null]) preferences[@"partition"] = [given[@"store"] isKindOfClass:[NSString class]] ? given[@"store"] : @"";
    preferences[@"partition"] = [preferences[@"partition"] ?: @"" description];
}

@implementation EHTestAcceptor

- (id<EHAccepted>)acceptCreation:(NSDictionary *)creation error:(NSError **)error {
    NSMutableDictionary *preferences = [NSMutableDictionary dictionary];
    NSDictionary *opener = [creation[@"opener"] isKindOfClass:[NSDictionary class]] ? creation[@"opener"] : nil;
    for (NSDictionary *given in [@[creation] arrayByAddingObjectsFromArray:[opener[@"hooks"] allValues] ?: @[]]) {
        NSDictionary *uncarried = given[@"uncarried"];
        if (![uncarried count] || [self goesOnWithout:uncarried]) continue;
        NSString *names = [[[uncarried allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "];
        if (error) *error = [NSError errorWithDomain:@"EHTestAcceptor" code:1 userInfo:@{NSLocalizedDescriptionKey:
            [@"The test host can't leave this out: " stringByAppendingString:names]}];
        return nil;
    }
    take(creation, preferences);
    if (opener) {
        for (NSDictionary *hook in [opener[@"hooks"] allValues]) take(hook, preferences);
        preferences[@"partition"] = [opener[@"creation"] preferences][@"partition"];
    }
    return [[[EHTestAccepted alloc] initWithPreferences:preferences] autorelease];
}
- (void)creationWasMade:(id<EHAccepted>)accepted { }

- (BOOL)acceptUse:(NSString *)name item:(id)item error:(NSError **)error { return YES; }
- (BOOL)acceptSessionPreload:(NSString *)path type:(NSString *)type error:(NSError **)error { return YES; }
- (void)preloadHasChanged:(NSString *)path { }
- (BOOL)acceptPartition:(NSString *)partition error:(NSError **)error { return YES; }
- (BOOL)acceptSessionPathWithError:(NSError **)error { return YES; }
- (BOOL)acceptSwitch:(NSString *)name value:(NSString *)value error:(NSError **)error { return YES; }
- (BOOL)acceptArgument:(NSString *)argument error:(NSError **)error { return YES; }
- (void)finishObservations { }

- (BOOL)goesOnWithout:(NSDictionary *)uncarried {
    NSLog(@"[host] left out: %@", uncarried);
    // Without one of these it would be another session, switch or script
    return !uncarried[@"partition"] && !uncarried[@"name"] && !uncarried[@"path"];
}
- (id)preloadOutsidePayload:(NSString *)path { return path; }

@end
