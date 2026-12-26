#import "EHWKDataStore.h"
#import <CommonCrypto/CommonDigest.h>

// spec: EHWKDataStore.h -- for ever: a user's data is found by it
static const unsigned char kNamespace[16] = {0x77, 0x9F, 0xED, 0x26, 0xA9, 0xFB, 0x46, 0x55,
                                             0x97, 0x50, 0x95, 0x27, 0x3E, 0x77, 0x4C, 0xFB};

EHPartitionKind EHPartitionForm(NSString *partition, NSString **form) {
    static const unichar kPrefix[] = {'p', 'e', 'r', 's', 'i', 's', 't', ':'};
    enum { kPrefixLength = sizeof kPrefix / sizeof kPrefix[0] };
    NSUInteger length = [partition length];
    *form = @"";
    if (!length) return EHPartitionStored;
    // platform: by code unit, because lowercaseString changes other alphabets' letters too
    NSMutableData *text = [NSMutableData dataWithLength:length * sizeof(unichar)];
    unichar *units = [text mutableBytes];
    [partition getCharacters:units range:NSMakeRange(0, length)];
    if (length < kPrefixLength || memcmp(units, kPrefix, sizeof kPrefix)) {
        *form = nil;
        return EHPartitionInMemory;
    }
    if (length == kPrefixLength) return EHPartitionStored;
    for (NSUInteger i = kPrefixLength; i < length; i++)
        if (units[i] >= 'A' && units[i] <= 'Z') units[i] += 'a' - 'A';
    *form = [NSString stringWithCharacters:units length:length];
    return EHPartitionStored;
}

// Its UTF-8 bytes, or nil where it has none or holds a NUL.
static NSData *nameBytes(NSString *name) {
    NSData *bytes = [name dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
    return bytes && !memchr([bytes bytes], 0, [bytes length]) ? bytes : nil;
}

NSUUID *EHStoreIdentifier(NSString *bundleId, NSString *partition) {
    NSData *bundle = nameBytes(bundleId), *rest = nameBytes(partition);
    if (![bundle length] || !rest) return nil;
    NSMutableData *name = [NSMutableData dataWithBytes:kNamespace length:sizeof kNamespace];
    [name appendData:bundle];
    [name appendBytes:"" length:1];
    [name appendData:rest];
    unsigned char hash[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1([name bytes], (CC_LONG)[name length], hash);
    // spec: RFC 4122 4.3 -- the first 16 bytes, with the version, 5, and the variant put in
    hash[6] = (hash[6] & 0x0F) | 0x50;
    hash[8] = (hash[8] & 0x3F) | 0x80;
    return [[[NSUUID alloc] initWithUUIDBytes:hash] autorelease];
}
