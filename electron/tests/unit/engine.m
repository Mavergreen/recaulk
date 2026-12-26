// platform: 10.9 x86_64 -- WebKit1 views in no window, showing local HTML
// spec: electron/runtime/host/EHEngine.h -- what the host may count on from an engine, as EHWebKit1Engine keeps it
//
//   usage: engine PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     RECAULK_ENGINE_DEFER=1 makes the engine answer a turn later, and then every case must pass too.
//   Exit 0: every case passed, and no window was ever made.
#import "engine_host.h"
#import "leftovers.h"
#import "stand_in.h"

#define CASES \
    CASE(preload_before_page) CASE(message_in) CASE(sync_answer) CASE(sync_close_inside) CASE(push) CASE(evaluate) \
    CASE(document_id_changes) CASE(push_to_old_document_is_dropped) CASE(delegate_per_view) CASE(view_object_is_stable) \
    CASE(draws_background_by_default) CASE(event_order) CASE(close_inside_event) CASE(close_inside_open_requested) \
    CASE(close_inside_dialog) CASE(close_twice) CASE(close_while_loading) CASE(released_unclosed) \
    CASE(held_decision) CASE(decision_without_delegate) CASE(choose_files) CASE(files_are_noted_before_the_answer) \
    CASE(file_paths_noted) \
    CASE(zoom_round_trip) CASE(find_hit_and_miss) CASE(history) CASE(clear_history) CASE(editing_select_all) \
    CASE(capture_size) CASE(edge_color) CASE(pdf_header) CASE(print_operation) CASE(view_lost_during_a_call) \
    CASE(freeze_one_view) CASE(files_entering) \
    CASE(menu_items_unasked) CASE(page_closes_itself) CASE(load_numbers) \
    CASE(request_stages) CASE(request_cancelled) CASE(request_redirected) CASE(request_load_lost) \
    CASE(close_inside_headers_received) CASE(scheme_request) \
    CASE(download_events) CASE(download_decided_too_late) CASE(download_overwrites_only_if_told) \
    CASE(download_nil_path_cancels) CASE(download_cancelled_unanswered) CASE(download_cancelled_while_deciding) \
    CASE(download_cancel_then_resume) CASE(download_resumed) \
    CASE(download_without_delegate) CASE(response_download) CASE(download_survives_close) \
    CASE(webkit_download) CASE(app_goes_first) \
    CASE(defer_is_really_deferred) CASE(defer_send_then_sync_keeps_order) CASE(defer_asks_after_what_came_before) \
    CASE(defer_evaluate_inside_callsync) CASE(defer_close_drops_events_and_completes_once) \
    CASE(defer_leaves_webkit_alone_while_it_waits) \
    CASE(cancelled_download_says_no_more) CASE(pause_answered_late) \
    CASE(cache) CASE(cookies_round_trip) CASE(stand_in_cookies) CASE(stand_in_credentials)

#define CASE(name) void name(void);
CASES
#undef CASE
#define CASE(name) {#name, name},
static const struct { const char *name; void (*run)(void); } kCases[] = { CASES };

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: engine PORT DIR\n"); return 2; }
    // platform: CFFIXED_USER_HOME moves NSHomeDirectory() on 10.9, and is read early; MallocScribble overwrites freed memory
    if (!getenv("ENGINE_HOME_SET")) {
        setenv("ENGINE_HOME_SET", "1", 1);
        setenv("CFFIXED_USER_HOME", argv[2], 1);
        setenv("MallocScribble", "1", 1);
        execv(argv[0], argv);
        perror("engine: execv");
        return 2;
    }
    alarm(120);
    time_t begun = time(NULL);
    gDefers = getenv("RECAULK_ENGINE_DEFER") && strcmp(getenv("RECAULK_ENGINE_DEFER"), "1") == 0;
    @autoreleasepool {
        if (!standIn([NSPrintOperation class], @selector(printOperationWithView:), @selector(standIn_printOperationWithView:))
            || !standIn([NSOpenPanel class], @selector(openPanel), @selector(standIn_openPanel))) {
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        gServer = [[NSString stringWithFormat:@"http://127.0.0.1:%s/", argv[1]] retain];
        gDirectory = [@(argv[2]) retain];
        [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
            diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        if (!prepareWebKit1()) {
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        gEngine = [makeWebKit1Engine() retain];
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            gCase = kCases[i].name;
            int before = gFailures;
            gNotRun = NULL;
            @autoreleasepool {
                @try { kCases[i].run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                CHECK([[NSApp windows] count] == 0);
            }
            if (gNotRun) printf("%s: NOTRUN %s\n", gCase, gNotRun);
            else printf("%s: %s\n", gCase, gFailures == before ? "ok" : "FAILED");
            fflush(stdout);
        }
    }
    removeLeftovers(begun);
    return gFailures ? 1 : 0;
}
