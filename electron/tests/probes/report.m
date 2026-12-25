// spec: report.h
#import "report.h"
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <stdio.h>
#import <unistd.h>

static NSString *reportMode, *reportPath;
static NSMutableDictionary *checks;
static NSMutableArray *transients;
static NSObject *lock;

void reportBegin(NSString *mode, NSString *outPath) {
    reportMode = [mode copy];
    reportPath = [outPath copy];
    checks = [NSMutableDictionary new];
    transients = [NSMutableArray new];
    lock = [NSObject new];
}

void reportTransient(NSString *path) {
    @synchronized (lock) {
        [transients addObject:path];
    }
}

static void removeTransient(NSString *path) {
    if (unlink([path fileSystemRepresentation]) != 0) rmdir([path fileSystemRepresentation]);
}

void reportRemoveTransient(NSString *path) {
    @synchronized (lock) {
        removeTransient(path);
        [transients removeObject:path];
    }
}

void reportCheck(NSString *name, id value, id control) {
    NSMutableDictionary *check = [NSMutableDictionary dictionaryWithObject:value forKey:@"value"];
    if (control) [check setObject:control forKey:@"control"];
    @synchronized (lock) {
        [checks setObject:check forKey:name];
    }
}

// Read from the header dyld mapped, not from the file at the image's path: a shared cache can still serve the
// build an install has since replaced (UNVERIFIED).
static id mappedCurrentVersion(const struct mach_header *header) {
    if (header->magic != MH_MAGIC_64) return [NSNull null];
    const struct load_command *command = (const void *)((const struct mach_header_64 *)header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (command->cmd == LC_ID_DYLIB) {
            uint32_t v = ((const struct dylib_command *)command)->dylib.current_version;
            return [NSString stringWithFormat:@"%u.%u.%u", v >> 16, (v >> 8) & 0xff, v & 0xff];
        }
        command = (const void *)((const char *)command + command->cmdsize);
    }
    return [NSNull null];
}

// The WebKit mapped into this process, which is not necessarily the one installed where the link names it.
NSDictionary *loadedWebKit(void) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        NSString *image = [NSString stringWithUTF8String:_dyld_get_image_name(i)];
        if (![image hasSuffix:@"/WebKit.framework/Versions/A/WebKit"]) continue;
        NSString *plist = [[image stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:@"Resources/Info.plist"];
        id version = [[NSDictionary dictionaryWithContentsOfFile:plist] objectForKey:@"CFBundleVersion"];
        return @{@"version": version ? version : [NSNull null], @"path": image,
                 @"mapped_current_version": mappedCurrentVersion(_dyld_get_image_header(i))};
    }
    return @{@"version": [NSNull null], @"path": [NSNull null], @"mapped_current_version": [NSNull null]};
}

void reportFinish(NSString *status, NSString *reason) {
    @synchronized (lock) {
        NSMutableDictionary *report = [NSMutableDictionary dictionaryWithDictionary:
            @{@"mode": reportMode, @"status": status, @"webkit": loadedWebKit(), @"checks": checks}];
        if (reason) [report setObject:reason forKey:@"reason"];
        // what is made last goes first, so that each directory is empty when its turn comes
        for (NSString *path in [transients reverseObjectEnumerator]) removeTransient(path);
        NSData *data = [NSJSONSerialization dataWithJSONObject:report options:0 error:NULL];
        if (![data writeToFile:reportPath atomically:YES]) {
            fprintf(stderr, "wkprobe: cannot write %s\n", [reportPath fileSystemRepresentation]);
            _exit(1);
        }
        _exit(0);
    }
}
