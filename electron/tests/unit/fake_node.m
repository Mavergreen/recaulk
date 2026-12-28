// platform: 10.9 x86_64 -- Foundation only
#import "fake_node.h"
#import <unistd.h>

@implementation FakeNode {
    int _fd;
    void (^_handler)(FakeNode *, NSDictionary *);
}
+ (FakeNode *)nodeWithFileDescriptor:(int)fd handler:(void (^)(FakeNode *, NSDictionary *))handler {
    FakeNode *node = [[[FakeNode alloc] init] autorelease];
    node->_fd = fd;
    node->_handler = [handler copy];
    [NSThread detachNewThreadSelector:@selector(run) toTarget:node withObject:nil];
    return node;
}
- (void)dealloc { [_handler release]; [super dealloc]; }

- (void)send:(NSDictionary *)frame {
    NSMutableData *line = [[[NSJSONSerialization dataWithJSONObject:frame options:0 error:NULL] mutableCopy] autorelease];
    [line appendBytes:"\n" length:1];
    if (write(_fd, [line bytes], [line length]) != (ssize_t)[line length]) _exit(5);
}
- (void)command:(NSString *)method payload:(NSDictionary *)payload {
    [self send:@{@"t": @"cmd", @"id": @1, @"m": method, @"p": payload}];
}
- (void)answer:(id)callId with:(id)result {
    [self send:@{@"t": @"res", @"id": callId, @"ok": @YES, @"r": result}];
}
- (void)run {
    FILE *in = fdopen(dup(_fd), "r");
    char *line = NULL;
    size_t size = 0;
    ssize_t length;
    while ((length = getline(&line, &size, in)) > 0) {
        @autoreleasepool {
            _handler(self, [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:line length:(NSUInteger)length]
                                                           options:0 error:NULL]);
        }
    }
}
@end
