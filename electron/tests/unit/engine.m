// platform: 10.9 x86_64 -- views in no window, showing local HTML
// spec: electron/runtime/host/EHEngine.h -- what the host may count on from an engine
//
//   usage: engine webkit1|wk PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     RECAULK_ENGINE_DEFER=1 makes WebKit1's engine answer a turn later, and then every case must pass too.
//   Prints "CASE ENGINE NAME PASS", or FAIL, SKIP (the case isn't for this engine) or NOTRUN (it can't run here) and why.
//   Exit 0: every case for this engine passed or was NOTRUN, and no window was ever made. Exit 3: this engine can't be
//   tested here, and the last line says "NOTRUN" and why.
#import "engine_host.h"
#import "leftovers.h"
#import "stand_in.h"

// spec: engine-cases.txt -- it lists the same cases, and tests/electron/engine-cases.sh reads this table: one case a line
#define CASES \
    WK_ALONE(windowless_page, "the plan's F4: without it no other case can run") \
    WK_ALONE(windowless_pdf, "the plan's F4") \
    WK_ALONE(commit_before_claim, "the plan's F1, which the engine is built on") \
    BOTH(preload_before_page) \
    BOTH(message_in) \
    WEBKIT1(sync_answer, "calls WebKit1's own methods, for now") \
    WEBKIT1(sync_close_inside, "looks inside the bridge") \
    BOTH(push) \
    BOTH(evaluate) \
    BOTH(document_id_changes) \
    BOTH(push_to_old_document_is_dropped) \
    BOTH(delegate_per_view) \
    BOTH(view_object_is_stable) \
    WEBKIT1(draws_background_by_default, "asks WebKit1's WebView") \
    BOTH(event_order) \
    BOTH(close_inside_event) \
    WEBKIT1(close_inside_open_requested, "calls WebKit1's own methods, for now") \
    BOTH(close_inside_dialog) \
    BOTH(close_twice) \
    BOTH(close_while_loading) \
    WEBKIT1(released_unclosed, "calls WebKit1's own methods, for now") \
    WEBKIT1(held_decision, "calls WebKit1's own methods, for now") \
    WEBKIT1(decision_without_delegate, "calls WebKit1's own methods, for now") \
    WEBKIT1(choose_files, "calls WebKit1's own methods, for now") \
    BOTH(files_are_noted_before_the_answer) \
    BOTH(file_paths_noted) \
    WEBKIT1(zoom_round_trip, "calls WebKit1's own methods, for now") \
    BOTH(find_hit_and_miss) \
    BOTH(history) \
    BOTH(clear_history) \
    BOTH(editing_select_all) \
    BOTH(capture_size) \
    WEBKIT1(edge_color, "calls WebKit1's own methods, for now") \
    BOTH(pdf_header) \
    BOTH(print_operation) \
    WEBKIT1(view_lost_during_a_call, "replaces methods of WebKit1's classes") \
    BOTH(freeze_one_view) \
    WEBKIT1(files_entering, "calls WebKit1's own methods, for now") \
    WEBKIT1(menu_items_unasked, "calls WebKit1's own methods, for now") \
    BOTH(page_closes_itself) \
    BOTH(load_numbers) \
    WEBKIT1(request_stages, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_cancelled, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_redirected, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_load_lost, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(close_inside_headers_received, "decideRequest: is optional, and webRequest is stage 3's") \
    BOTH(scheme_request) \
    BOTH(download_events) \
    BOTH(download_decided_too_late) \
    BOTH(download_overwrites_only_if_told) \
    BOTH(download_nil_path_cancels) \
    BOTH(download_cancelled_unanswered) \
    BOTH(download_cancelled_while_deciding) \
    BOTH(download_cancel_then_resume) \
    WEBKIT1(download_resumed, "its server is a class inside this program, which only WebKit1's downloads reach") \
    BOTH(download_without_delegate) \
    BOTH(response_download) \
    BOTH(download_survives_close) \
    WEBKIT1(webkit_download, "starts one by WebKit1's own method") \
    BOTH(app_goes_first) \
    WEBKIT1(defer_is_really_deferred, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_send_then_sync_keeps_order, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_asks_after_what_came_before, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_evaluate_inside_callsync, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_close_drops_events_and_completes_once, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_leaves_webkit_alone_while_it_waits, "tests WebKit1's switch to answer a turn later") \
    BOTH(cancelled_download_says_no_more) \
    BOTH(pause_answered_late) \
    WEBKIT1(cache, "calls WebKit1's own methods, for now") \
    WEBKIT1(cookies_round_trip, "calls WebKit1's own methods, for now") \
    WEBKIT1(stand_in_cookies, "stands in for Foundation's cookies, which only WebKit1 uses") \
    WEBKIT1(stand_in_credentials, "stands in for Foundation's credentials, which only WebKit1 uses")

#define BOTH(name) void name(void);
#define WEBKIT1(name, why) void name(void);
#define WK(name, why) void name(void);
#define WK_ALONE(name, why) void name(void);
CASES
#undef BOTH
#undef WEBKIT1
#undef WK
#undef WK_ALONE
#define BOTH(name) {#name, name, ON_BOTH, NULL},
#define WEBKIT1(name, why) {#name, name, ON_WEBKIT1, why},
#define WK(name, why) {#name, name, ON_WK, why},
#define WK_ALONE(name, why) {#name, name, ON_WK | NEEDS_NO_ENGINE, why},
static const EHCase kCases[] = { CASES };

static unsigned gOn;   // the engine asked for

id<EHEngine> makeTestEngine(void) { return gOn == ON_WK ? makeWKEngine() : makeWebKit1Engine(); }

int main(int argc, char **argv) {
    gOn = argc != 4 ? 0 : strcmp(argv[1], "webkit1") == 0 ? ON_WEBKIT1 : strcmp(argv[1], "wk") == 0 ? ON_WK : 0;
    if (!gOn) { fprintf(stderr, "usage: engine webkit1|wk PORT DIR\n"); return 2; }
    // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and is read early; MallocScribble overwrites freed memory
    if (!getenv("ENGINE_HOME_SET")) {
        setenv("ENGINE_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[3], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("engine: execv");
        return 2;
    }
    alarm(120);
    time_t begun = time(NULL);
    gDefers = gOn == ON_WEBKIT1 && getenv("RECAULK_ENGINE_DEFER") && strcmp(getenv("RECAULK_ENGINE_DEFER"), "1") == 0;
    @autoreleasepool {
        if (!standIn([NSPrintOperation class], @selector(printOperationWithView:), @selector(standIn_printOperationWithView:))
            || !standIn([NSOpenPanel class], @selector(openPanel), @selector(standIn_openPanel))) {
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        gServer = [[NSString stringWithFormat:@"http://127.0.0.1:%s/", argv[2]] retain];
        gDirectory = [@(argv[3]) retain];
        [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
            diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        if (!prepareWebKit1(gOn == ON_WEBKIT1)) {   // for either engine: EHApp, which some cases make, has WebKit1's
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        gEngine = [makeTestEngine() retain];
        if (!gEngine) gNoPass = "no engine";
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            const EHCase *each = &kCases[i];
            int before = gFailures;
            gCase = each->name;
            gNotRun = NULL;
            const char *result = "PASS", *why = "";
            if (!(each->engines & gOn)) { result = "SKIP"; why = each->why; }
            else if (gNoPass && !(each->engines & NEEDS_NO_ENGINE)) { result = "NOTRUN"; why = gNoPass; }
            else @autoreleasepool {
                @try { each->run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                CHECK([[NSApp windows] count] == 0);
                if (gFailures > before) { result = "FAIL"; why = gFirstFailure; }
                else if (gNotRun) { result = "NOTRUN"; why = gNotRun; }
            }
            printf("CASE %s %s %s%s%s\n", argv[1], gCase, result, *why ? " " : "", why);
            fflush(stdout);
        }
    }
    removeLeftovers(begun);
    if (gFailures) return 1;
    if (gNoPass) printf("NOTRUN %s\n", gNoPass);
    return gNoPass ? 3 : 0;
}
