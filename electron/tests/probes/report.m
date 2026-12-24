// spec: report.h
#import "report.h"
#import <mach-o/dyld.h>
#import <stdio.h>
#import <unistd.h>

static NSString *reportMode, *reportPath;
static NSMutableDictionary *checks;
static NSObject *lock;

void reportBegin(NSString *mode, NSString *outPath) {
    reportMode = [mode copy];
    reportPath = [outPath copy];
    checks = [NSMutableDictionary new];
    lock = [NSObject new];
}

void reportCheck(NSString *name, id value, id control) {
    NSMutableDictionary *check = [NSMutableDictionary dictionaryWithObject:value forKey:@"value"];
    if (control) [check setObject:control forKey:@"control"];
    @synchronized (lock) {
        [checks setObject:check forKey:name];
    }
}

// The WebKit mapped into this process, which is not necessarily the one installed where the link names it.
static NSDictionary *loadedWebKit(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        NSString *image = [NSString stringWithUTF8String:_dyld_get_image_name(i)];
        if (![image hasSuffix:@"/WebKit.framework/Versions/A/WebKit"]) continue;
        NSString *plist = [[image stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"Resources/Info.plist"];
        id version = [[NSDictionary dictionaryWithContentsOfFile:plist] objectForKey:@"CFBundleVersion"];
        return @{@"version": version ? version : [NSNull null], @"path": image};
    }
    return @{@"version": [NSNull null], @"path": [NSNull null]};
}

void reportFinish(NSString *status, NSString *reason) {
    @synchronized (lock) {
        NSMutableDictionary *report = [NSMutableDictionary dictionaryWithDictionary:
            @{@"mode": reportMode, @"status": status, @"webkit": loadedWebKit(), @"checks": checks}];
        if (reason) [report setObject:reason forKey:@"reason"];
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
        if (![data writeToFile:reportPath atomically:YES]) {
            fprintf(stderr, "wkprobe: cannot write %s\n", [reportPath fileSystemRepresentation]);
            _exit(1);
        }
        _exit(0);
    }
}
