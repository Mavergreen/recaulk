#import <WebKit/WKWebsiteDataRecord.h>

@class WKHTTPCookieStore;

#pragma clang assume_nonnull begin
@interface WKWebsiteDataStore : NSObject <NSSecureCoding>
+ (WKWebsiteDataStore *)nonPersistentDataStore;
+ (NSSet *)allWebsiteDataTypes;                                     // NSString
- (void)fetchDataRecordsOfTypes:(NSSet *)dataTypes completionHandler:(void (^)(NSArray *))completionHandler;   // WKWebsiteDataRecord
- (void)removeDataOfTypes:(NSSet *)dataTypes forDataRecords:(NSArray *)dataRecords completionHandler:(void (^)(void))completionHandler;
- (void)removeDataOfTypes:(NSSet *)dataTypes modifiedSince:(NSDate *)date completionHandler:(void (^)(void))completionHandler;
@property (nonatomic, readonly) WKHTTPCookieStore *httpCookieStore;
+ (WKWebsiteDataStore *)dataStoreForIdentifier:(NSUUID *)identifier;
@end
#pragma clang assume_nonnull end
