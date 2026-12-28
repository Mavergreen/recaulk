// Run C test core only. The fixture opens HTTPS on an ephemeral port.
// Pin the exact DER leaf that the driver saved before launching the app.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <objc/runtime.h>

static NSData *guestLeaf;

@interface EHGuestCertificate : NSObject
@end
@implementation EHGuestCertificate
- (void)webView:(id)view didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
        completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))done {
    NSURLProtectionSpace *space = [challenge protectionSpace];
    SecTrustRef trust = [space serverTrust];
    NSURLCredential *credential = nil;
    if ([[space authenticationMethod] isEqual:NSURLAuthenticationMethodServerTrust] &&
        ![space isProxy] && [[space protocol] isEqual:@"https"] && [[space host] isEqual:@"127.0.0.1"] &&
        ![challenge previousFailureCount] && trust && SecTrustGetCertificateCount(trust) > 0) {
        SecCertificateRef leaf = SecTrustGetCertificateAtIndex(trust, 0);
        NSData *der = leaf ? (NSData *)SecCertificateCopyData(leaf) : nil;
        if ([der isEqualToData:guestLeaf]) credential = [NSURLCredential credentialForTrust:trust];
        [der release];
    }
    note(credential ? @"guest certificate matched" : @"guest certificate mismatch");
    done(credential ? NSURLSessionAuthChallengeUseCredential : NSURLSessionAuthChallengeCancelAuthenticationChallenge,
         credential);
}
@end

static BOOL installGuestCertificate(Class delegate, NSString *encoded) {
    SEL selector = @selector(webView:didReceiveAuthenticationChallenge:completionHandler:);
    if (!delegate || [delegate instancesRespondToSelector:selector]) return NO;
    Method method = class_getInstanceMethod([EHGuestCertificate class], selector);
    guestLeaf = [[NSData alloc] initWithBase64EncodedString:encoded options:0];
    return [guestLeaf length] && method &&
        class_addMethod(delegate, selector, method_getImplementation(method), method_getTypeEncoding(method));
}
