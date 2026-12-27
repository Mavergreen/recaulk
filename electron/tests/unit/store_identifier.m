// platform: 10.9 x86_64 -- Foundation only: no window, no page, no NSApplication, and no WebKit store
// spec: electron/runtime/host/EHWKDataStore.h -- the identifier of a user's data, which may never change
//
//   usage: store_identifier DIR
//     DIR  a scratch directory, not used
//   Exit 0: every case passed.
#import "EHWKDataStore.h"
#import "faults.h"

static int gFailures;
#define CHECK(condition, ...) do { if (!(condition)) { \
    gFailures++; \
    printf("line %d: %s: %s\n", __LINE__, #condition, [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
} } while (0)

// spec: electron/runtime/host/EHWKDataStore.h -- made by Python 3, not by the code under test:
//         uuid.uuid5(uuid.UUID("779FED26-A9FB-4655-9750-95273E774CFB"), bundle + "\0" + partition)
//       If one of these fails, the code is wrong. Never change a value here: users' data is stored under it.
//       A nil partition stands for a thousand times "x".
static NSString *const kPairs[][3] = {   // bundle identifier, partition, identifier
    {@"com.example.app", @"", @"4692B26B-D172-5E58-B747-7793854566E6"},
    {@"com.example.app", @"persist:main", @"97BC3B74-998B-59B6-8131-6A28B5BFF973"},
    {@"com.example.app", @"persist:Main", @"0C696C82-1791-5AF4-962A-6AC0E499CDBF"},
    {@"com.example.app", @"persist:MAIN", @"9B0DC3E9-F8D0-5642-9FCD-96F1AEEB323D"},
    {@"com.example.App", @"persist:main", @"825C6FEF-4C7A-566B-B171-C2CBFFF0EC6D"},
    {@"com.example.app", @"main", @"259AC97A-5C64-5BBC-B2FB-87CED2F33694"},
    {@"com.example.app", @"persist:", @"28C04D1B-8E5F-585D-AD34-E4B4B2B45137"},
    {@"com.example.app", @" persist:main", @"FEAC8B8D-14C2-537C-97DF-223448D0AE60"},
    {@"com.example.app", @"persist:main ", @"D8C52134-B650-548B-A890-7DE027ABFE80"},
    {@"a", @"bc", @"3C147DF1-061E-5155-86F9-A048FCAA3F1F"},
    {@"ab", @"c", @"633E5E45-B121-5AC7-A36F-0B1185FD6BA8"},
    {@"abc", @"", @"2003D9F8-3F3F-52F7-9FC8-644D386B601B"},
    {@"com.example.app", @"persist:caf\u00e9", @"E55B6674-E827-5DE1-A643-3E63F63B7607"},
    {@"com.example.app", @"persist:cafe\u0301", @"15231A84-D352-5850-8883-27BAA1D51A6E"},
    {@"com.example.caf\u00e9", @"", @"E0603DAC-0476-536C-AAAD-D0B53C9A2494"},
    {@"com.example.cafe\u0301", @"", @"0EFB457C-C5A0-51EB-A59A-011B53E074BA"},
    {@"com.example.app", @"persist:\U0001f600", @"7ED47BE7-B82E-5EED-A2CC-8AACA1630531"},
    {@"com.example.app", @"\ufeffpersist:main", @"B61D0029-6869-5A3F-96A4-9567141D182B"},
    {@"com.example.app", @"persist:\ufffd", @"4395726C-7CE9-564C-A5CA-B55F544B4351"},
    {@"com.example.app", @"persist:../a/b\\c\"\n%41", @"E6C8852E-9D94-5780-A77A-53F98D5DB4E0"},
    {@"com.example.app", @"persist:\u1e9e\u00df\ufb01\u03c2", @"650B6B87-17F3-5216-85ED-8DF4A3425D7D"},
    {@"com.example.app", nil, @"F2A79DA3-98EA-5F94-9828-3DE12E01DDEC"},
};
enum { kPairCount = sizeof kPairs / sizeof kPairs[0] };

static void known(void) {
    NSString *thousand = [@"" stringByPaddingToLength:1000 withString:@"x" startingAtIndex:0];
    NSMutableSet *all = [NSMutableSet set];
    for (int i = 0; i < kPairCount; i++) {
        NSString *bundle = kPairs[i][0], *partition = kPairs[i][1] ?: thousand;
        NSString *got = [EHStoreIdentifier(bundle, partition) UUIDString];
        CHECK([got isEqualToString:kPairs[i][2]], @"pair %d is %@, not %@", i, got, kPairs[i][2]);
        // the same names from strings that are kept another way
        got = [EHStoreIdentifier([NSMutableString stringWithString:bundle], [NSMutableString stringWithString:partition])
               UUIDString];
        CHECK([got isEqualToString:kPairs[i][2]], @"pair %d, mutable, is %@", i, got);
        [all addObject:got ?: @""];
    }
    CHECK([all count] == kPairCount, @"%lu of %d differ", (unsigned long)[all count], kPairCount);
}

// spec: electron/runtime/host/EHWKDataStore.h -- EHPartitionForm: what Electron does with each; a nil form is one in memory
static NSString *const kForms[][2] = {   // as the app wrote it, its form
    {nil, @""},
    {@"", @""},
    {@"persist:", @""},
    {@"persist:main", @"persist:main"},
    {@"persist:Main", @"persist:main"},
    {@"persist:MAIN", @"persist:main"},
    {@"persist:@AZ[`az{09", @"persist:@az[`az{09"},
    {@"persist:persist:", @"persist:persist:"},
    {@"persist: Main ", @"persist: main "},
    {@"persist:../A\\b", @"persist:../a\\b"},
    // no letter outside ASCII changes: E acute, dotted I, the Kelvin sign, sharp S, fullwidth A, Deseret capital long I
    {@"persist:\u00c9\u0130\u212a\u1e9e\uff21\U00010400", @"persist:\u00c9\u0130\u212a\u1e9e\uff21\U00010400"},
    {@"persist:Cafe\u0301", @"persist:cafe\u0301"},
    // an accent on the colon, which a comparison by whole characters would take for another prefix
    {@"persist:\u0301A", @"persist:\u0301a"},
    {@"main", nil},
    {@"Main", nil},
    {@"persist", nil},
    {@"Persist:main", nil},
    {@"PERSIST:", nil},
    {@" persist:main", nil},
    {@"\ufeffpersist:main", nil},
    {@"per\u017fist:main", nil},   // a long s, which some case folding makes an s
};

static void forms(void) {
    for (size_t i = 0; i < sizeof kForms / sizeof kForms[0]; i++) {
        NSString *form = @"left as it was", *want = kForms[i][1];
        EHPartitionKind kind = EHPartitionForm(kForms[i][0], &form);
        CHECK(kind == (want ? EHPartitionStored : EHPartitionInMemory), @"form %zu is of kind %ld", i, (long)kind);
        // isEqualToString: compares code units, so composed and decomposed differ
        CHECK(want ? [form isEqualToString:want] : !form, @"form %zu is %@, not %@", i, form, want);
        if (!want) { CHECK(!EHStoreIdentifier(@"com.example.app", form), @"form %zu has an identifier", i); continue; }
        NSString *again = nil;
        CHECK(EHPartitionForm(form, &again) == EHPartitionStored && [again isEqualToString:want], @"form %zu, twice: %@", i, again);
    }
    // the two together: these are kPairs' identifiers of "" and of persist:main
    NSString *form = nil;
    EHPartitionForm(@"persist:", &form);
    CHECK([[EHStoreIdentifier(@"com.example.app", form) UUIDString] isEqualToString:@"4692B26B-D172-5E58-B747-7793854566E6"]);
    EHPartitionForm(@"persist:Main", &form);
    CHECK([[EHStoreIdentifier(@"com.example.app", form) UUIDString] isEqualToString:@"97BC3B74-998B-59B6-8131-6A28B5BFF973"]);
    // what has no identifier still has none
    const unichar nul[] = {'p', 'e', 'r', 's', 'i', 's', 't', ':', 'A', 0}, half[] = {'p', 'e', 'r', 's', 'i', 's', 't', ':', 0xD83D};
    EHPartitionForm([NSString stringWithCharacters:nul length:10], &form);
    CHECK([form length] == 10 && !EHStoreIdentifier(@"com.example.app", form), @"a NUL");
    EHPartitionForm([NSString stringWithCharacters:half length:9], &form);
    CHECK([form length] == 9 && !EHStoreIdentifier(@"com.example.app", form), @"half a pair");
}

static NSString *units(const unichar *characters, NSUInteger count) {
    return [NSString stringWithCharacters:characters length:count];
}

static void refused(void) {
    CHECK(!EHStoreIdentifier(nil, @""));
    CHECK(!EHStoreIdentifier(@"", @""));
    CHECK(!EHStoreIdentifier(@"", @"persist:main"));
    CHECK(!EHStoreIdentifier(@"com.example.app", nil));

    const unichar nul[] = {0}, before[] = {0, 'a'}, inside[] = {'a', 0, 'b'}, after[] = {'a', 0};
    const unichar high[] = {0xD83D}, low[] = {0xDE00}, swapped[] = {0xDE00, 0xD83D}, highInside[] = {'a', 0xD83D, 'b'},
        lowInside[] = {'a', 0xDE00, 'b'}, highLast[] = {'a', 0xD83D}, twoHigh[] = {0xD83D, 0xD83D, 0xDE00},
        lowAfterPair[] = {0xD83D, 0xDE00, 0xDE00};
#define UNITS(a) units(a, sizeof a / sizeof a[0])
    NSArray *bad = @[UNITS(nul), UNITS(before), UNITS(inside), UNITS(after), UNITS(high), UNITS(low), UNITS(swapped),
                     UNITS(highInside), UNITS(lowInside), UNITS(highLast), UNITS(twoHigh), UNITS(lowAfterPair)];
    for (NSUInteger i = 0; i < [bad count]; i++) {
        CHECK(!EHStoreIdentifier(bad[i], @"persist:main"), @"bundle identifier %lu", (unsigned long)i);
        CHECK(!EHStoreIdentifier(@"com.example.app", bad[i]), @"partition %lu", (unsigned long)i);
    }
    const unichar pair[] = {0xD83D, 0xDE00};
    CHECK(EHStoreIdentifier(@"com.example.app", UNITS(pair)), @"a whole pair is a character");
}

int main(int argc, char **argv) {
    leaveNoCrashReport();
    (void)argv;
    if (argc != 2) { fprintf(stderr, "usage: store_identifier DIR\n"); return 2; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    alarm(10);
    @autoreleasepool {
        known();
        printf("store_identifier known: %s\n", gFailures ? "FAIL" : "ok");
        int before = gFailures;
        refused();
        printf("store_identifier refused: %s\n", gFailures == before ? "ok" : "FAIL");
        before = gFailures;
        forms();
        printf("store_identifier forms: %s\n", gFailures == before ? "ok" : "FAIL");
    }
    return gFailures ? 1 : 0;
}
