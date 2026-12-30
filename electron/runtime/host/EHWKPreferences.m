#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import "EHWKPreferences.h"

// name; the values it takes; those that go without a word: what a page has here in any case, and Electron's own defaults; what is lost
// otherwise. Values are as valueText() writes them, with spaces between. takes NULL: any, as preferences.json calls it inert.
// One row on one line: test_content.py reads them.
typedef struct { const char *name, *takes, *quiet, *loss; } Row;
static const Row kRows[] = {
    // The isolation. Each value is what this engine always does, whatever the app asks
    {"allowRunningInsecureContent", "false", "false", ""},
    {"contextIsolation", "true", "true", ""},
    {"enableRemoteModule", "false", "false", ""},
    {"nodeIntegration", "false", "false", ""},
    {"nodeIntegrationInSubFrames", "false", "false", ""},
    {"nodeIntegrationInWorker", "false", "false", ""},
    {"sandbox", "true", "true", ""},
    {"webSecurity", "true", "true", ""},
    {"webviewTag", "true false", "false", "a <webview> reports an error and loads no guest"},
    // The host's: it gives the store and the scripts themselves, and the engine compares the store with the name
    {"partition", "string null", "string null", ""},
    {"preload", "string null", "string null", ""},
    {"session", "null", "null", ""},
    // What a page has more or less of. Each takes only what WebKit does, which is also Electron's default, but for the two with two values
    {"affinity", "null", "null", ""},
    {"disableBlinkFeatures", "null", "null", ""},
    {"enableBlinkFeatures", "null", "null", ""},
    {"enableDeprecatedPaste", "false", "false", ""},
    {"enableWebSQL", "true false", "false", "pages have no openDatabase()"},
    {"experimentalFeatures", "false", "false", ""},
    {"images", "true", "true", ""},
    {"javascript", "true", "true", ""},
    {"nativeWindowOpen", "true", "true", ""},
    {"navigateOnDragDrop", "false", "false", ""},
    {"plugins", "false", "false", ""},   // but navigator.pdfViewerEnabled is true, and names five plugins. UNVERIFIED: that Electron's is false
    {"webaudio", "true", "true", ""},
    {"webgl", "true", "true", ""},
    {"worldSafeExecuteJavaScript", "true false", "true false", ""},   // the result is always a copy
    // Applied
    {"additionalArguments", NULL, "null list", "it isn't a list of strings"},
    {"zoomFactor", NULL, "null positive", "it isn't a number above 0"},
    // Inert
    {"accessibleTitle", NULL, "null", "assistive programs aren't told of it"},
    {"autoplayPolicy", NULL, "null 'no-user-gesture-required'", "media plays without a gesture"},
    {"backgroundThrottling", NULL, "null true", "a hidden page is throttled as this engine sees fit"},
    {"defaultEncoding", NULL, "null 'ISO-8859-1' 'windows-1252'", "a page that names none is read as windows-1252"},
    {"defaultFontFamily", NULL, "null", "the engine's own fonts are used"},
    {"defaultFontSize", NULL, "null 16", "it is 16"},
    {"defaultMonospaceFontSize", NULL, "null 13", "it is 13"},
    {"devTools", NULL, "null true false", ""},   // there are none in either case, and the inventory says so
    {"disableDialogs", NULL, "null false", "the page's dialogs are shown"},
    {"disableHtmlFullscreenWindowResize", NULL, "null false", "a page can't fill the screen"},
    {"disableWakeLocks", NULL, "null false", "the engine decides on wake locks"},
    {"enableCornerSmoothingCSS", NULL, "null true false", ""},   // WebKit doesn't know the CSS property
    {"enablePreferredSizeMode", NULL, "null false", "preferred-size-changed never comes"},
    {"focusOnNavigation", NULL, "null true", "the engine decides on the focus"},
    {"imageAnimationPolicy", NULL, "null 'animate'", "images are animated"},
    {"minimumFontSize", NULL, "null 0", "it is 0"},
    {"offscreen", NULL, "null false", "the page is drawn in its window"},
    {"safeDialogs", NULL, "null false", "a page may show dialog after dialog"},
    {"safeDialogsMessage", NULL, "null", "a page may show dialog after dialog"},
    {"scrollBounce", NULL, "null false", "scrolling bounces as the system has it"},
    {"spellcheck", NULL, "null true", "spelling is checked as the system has it"},
    {"textAreasAreResizable", NULL, "null true", "they can be resized"},
    {"transparent", NULL, "null false", "the page has a background"},
    {"v8CacheOptions", NULL, "null 'none' 'code' 'bypassHeatCheck' 'bypassHeatCheckAndEagerCompile'", "there is no V8"},
    {"zoomMode", NULL, "null 'default'", "each page has a zoom of its own"},
};

static const Row *rowOf(NSString *name) {
    for (size_t i = 0; i < sizeof kRows / sizeof kRows[0]; i++) if ([name isEqual:@(kRows[i].name)]) return &kRows[i];
    return NULL;
}

static BOOL isBoolean(id value) { return CFGetTypeID((CFTypeRef)value) == CFBooleanGetTypeID(); }
static BOOL isStrings(id value) {
    if (![value isKindOfClass:[NSArray class]]) return NO;
    for (id each in value) {
        if (![each isKindOfClass:[NSString class]]) return NO;
    }
    return YES;
}
static BOOL isAboveZero(id value) {
    return [value isKindOfClass:[NSNumber class]] && !isBoolean(value) && [value doubleValue] > 0 && isfinite([value doubleValue]);
}

static NSString *valueText(id value) {
    if (value == [NSNull null]) return @"null";
    if (isBoolean(value)) return [value boolValue] ? @"true" : @"false";
    if ([value isKindOfClass:[NSNumber class]]) return [value stringValue];
    if ([value isKindOfClass:[NSString class]]) return [NSString stringWithFormat:@"'%@'", value];
    return [value isKindOfClass:[NSArray class]] ? @"a list" : @"an object";
}

static BOOL isAmong(id value, const char *values) {
    for (NSString *each in [@(values) componentsSeparatedByString:@" "]) {
        if ([each isEqual:valueText(value)] || ([each isEqual:@"string"] && [value isKindOfClass:[NSString class]])
            || ([each isEqual:@"list"] && isStrings(value)) || ([each isEqual:@"positive"] && isAboveZero(value))) return YES;
    }
    return NO;
}

static NSArray *namesOf(NSDictionary *preferences) { return [[preferences allKeys] sortedArrayUsingSelector:@selector(compare:)]; }

uint32_t EHWKProgramSDK(void) {
    const struct mach_header *program = _dyld_get_image_header(0);   // 64-bit, as this is
    const char *at = program ? (const char *)program + sizeof(struct mach_header_64) : NULL;
    for (uint32_t i = 0; program && i < program->ncmds; i++) {
        const struct load_command *command = (const struct load_command *)at;
        if (command->cmd == LC_VERSION_MIN_MACOSX) return ((const struct version_min_command *)at)->sdk;
        at += command->cmdsize;
    }
    return 0;
}

// spec: classes.json -- what every class states, except webviewTag, which only enables reporting of failed attachments
static NSString *const kStated = @"allowRunningInsecureContent contextIsolation nodeIntegration nodeIntegrationInSubFrames nodeIntegrationInWorker sandbox webSecurity";

NSString *EHWKRefusal(NSDictionary *preferences, uint32_t sdk, BOOL stated) {
    if (stated) for (NSString *name in [kStated componentsSeparatedByString:@" "]) {
        if (!preferences[name]) return [NSString stringWithFormat:@"webPreferences.%@ isn't stated", name];
    }
    for (NSString *name in namesOf(preferences)) {
        const Row *row = rowOf(name);
        if (!row) return [NSString stringWithFormat:@"webPreferences.%@ isn't known to this engine", name];
        if (row->takes && !isAmong(preferences[name], row->takes))
            return [NSString stringWithFormat:@"webPreferences.%@ can't be %@ in this engine", name, valueText(preferences[name])];
    }
    if (preferences[@"allowRunningInsecureContent"] && sdk < 0x000A0B00)
        return [NSString stringWithFormat:@"webPreferences.allowRunningInsecureContent can't be false in a program linked with the SDK of %u.%u; it takes 10.11's", sdk >> 16, sdk >> 8 & 0xff];
    return nil;
}

NSDictionary *EHWKWithoutEffect(NSDictionary *preferences) {
    NSMutableDictionary *said = [NSMutableDictionary dictionary];
    for (NSString *name in namesOf(preferences)) {
        const Row *row = rowOf(name);
        if (row && !isAmong(preferences[name], row->quiet))
            said[name] = [NSString stringWithFormat:@"webPreferences.%@ %@ has no effect: %s", name, valueText(preferences[name]), row->loss];
    }
    return said;
}

NSNumber *EHWKZoomOf(NSDictionary *preferences) { return isAboveZero(preferences[@"zoomFactor"]) ? preferences[@"zoomFactor"] : nil; }
NSArray *EHWKArgumentsOf(NSDictionary *preferences) { return isStrings(preferences[@"additionalArguments"]) ? preferences[@"additionalArguments"] : nil; }
