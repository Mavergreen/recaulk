// platform: 10.9 x86_64 -- views in no window, showing local HTML
// spec: electron/runtime/host/EHEngine.h -- what the host may count on from an engine
//
//   usage: engine webkit1|wk PORT DIR
//     PORT  slow_server.py's; DIR  a scratch directory, which is also this program's home
//     RECAULK_ENGINE_DEFER=1 makes WebKit1's engine answer a turn later, and then every case must pass too.
//   Prints "CASE ENGINE NAME PASS", or FAIL, SKIP (the case isn't for this engine) or NOTRUN (it can't run here) and why.
//   Exit 0: every case for this engine passed, or was NOTRUN as NOTRUNS has it, and no window was ever made. Exit 3: this engine can't be
//   tested here, and the last line says "NOTRUN" and why.
#import "engine_host.h"
#import "faults.h"
#import "leftovers.h"
#import "outside.h"
#import "stand_in.h"

// spec: engine-cases.txt -- it lists the same cases, and tests/electron/engine-cases.sh reads this table: one case a line
#define CASES \
    WK_ALONE(windowless_page, "measures that a page runs and is drawn in no window, or no other case can run") \
    WK_ALONE(windowless_pdf, "measures that a page in no window gives a PDF") \
    WK_ALONE(commit_before_claim, "measures the order that the engine's claims rest on") \
    WK_ALONE(printing_is_stood_in, "keeps print_operation from printing") \
    BOTH(preload_before_page) \
    BOTH(message_in) \
    WEBKIT1(raw_message_in, "the bytes that its bridge and its pages exchange") \
    WEBKIT1(raw_push, "the bytes that its bridge and its pages exchange") \
    BOTH(sync_answer) \
    WEBKIT1(raw_sync_answer, "the bytes that its bridge and its pages exchange") \
    WEBKIT1(sync_close_inside, "looks inside the bridge") \
    BOTH(push) \
    BOTH(evaluate) \
    BOTH(document_id_changes) \
    BOTH(push_to_old_document_is_dropped) \
    BOTH(delegate_per_view) \
    BOTH(view_object_is_stable) \
    WEBKIT1(draws_background_by_default, "asks its WebView") \
    BOTH(event_order) \
    BOTH(close_inside_event) \
    BOTH(close_inside_open_requested) \
    WEBKIT1(open_requested_by_script, "calls its delegate method, as window.open gets no further; wk_open_by_script") \
    WEBKIT1(link_names_its_window, "its delegate method gets the target of a link") \
    WK(wk_open_by_script, "window.open reaches only this engine; open_requested_by_script") \
    BOTH(close_inside_dialog) \
    WEBKIT1(dialog_answer_while_closing, "its evaluate: goes on in a closed view") \
    BOTH(close_twice) \
    BOTH(close_while_loading) \
    WEBKIT1(close_tells_of_its_load, "the exact events, which its deferral changes") \
    BOTH(released_unclosed) \
    BOTH(held_decision) \
    WEBKIT1(policy_listener_told_once, "calls its delegate method with a listener of its own; held_decision") \
    BOTH(decision_without_delegate) \
    WEBKIT1(policy_listener_without_delegate, "calls its delegate method with a listener of its own; decision_without_delegate") \
    BOTH(choose_files) \
    WEBKIT1(file_listener_kinds, "calls its delegate methods, one for each kind of listener; choose_files") \
    HOST(files_are_noted_before_the_answer, "EHWindow, with an engine of the test's own") \
    BOTH(file_paths_noted) \
    WEBKIT1(file_paths_checked, "the page asks the host for the time that a noted file has now") \
    BOTH(zoom_round_trip) \
    BOTH(find_hit_and_miss) \
    BOTH(history) \
    BOTH(clear_history) \
    BOTH(editing_select_all) \
    BOTH(capture_size) \
    BOTH(edge_color) \
    WEBKIT1(edge_color_of_a_clear_page, "makes its WebView transparent, for which WKWebView has no public call") \
    BOTH(pdf_header) \
    BOTH(print_operation) \
    WEBKIT1(view_lost_during_a_call, "replaces methods of its classes") \
    BOTH(freeze_one_view) \
    WEBKIT1(frozen_frame, "the frame of its WebView; freeze_one_view") \
    WEBKIT1(files_entering, "a program can't drag, and this calls its delegate method; wk_files_entering") \
    WK(wk_files_entering, "a program can't drag, and this calls the page's view; files_entering") \
    WEBKIT1(menu_items_unasked, "calls its delegate method, and only it can ask; wk_optional_left_out") \
    WK(wk_optional_left_out, "it can't ask about a menu; menu_items_unasked") \
    WEBKIT1(page_closes_itself, "it doesn't tell of window.close(); wk_page_asks_to_close") \
    WK(wk_page_asks_to_close, "WebKit1 doesn't tell of window.close(); page_closes_itself") \
    BOTH(load_numbers) \
    BOTH(load_ends_once) \
    BOTH(replaced_at_its_start) \
    BOTH(messages_after_a_number) \
    BOTH(others_load_while_one_waits) \
    WK(wk_every_load_ends, "the ends that WebKit doesn't tell of, which this engine makes itself; load_numbers") \
    WK(wk_loads_end_before_gone, "WebKit's own call says that its page's process has gone") \
    WK(wk_last_load_wins, "counts what WKWebView is asked, whose race between two loads this is") \
    WK(wk_redirect_title_agent, "this engine watches WKWebView's properties for them") \
    WK(wk_steps_in_the_page, "this engine watches WKWebView's address for them") \
    WK(wk_fresh_page, "only this engine puts another page in its view's place") \
    WEBKIT1(request_stages, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_cancelled, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_redirected, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(request_load_lost, "decideRequest: is optional, and webRequest is stage 3's") \
    WEBKIT1(close_inside_headers_received, "decideRequest: is optional, and webRequest is stage 3's") \
    BOTH(scheme_request) \
    WEBKIT1(one_session, "it has one for every partition") \
    BOTH(download_events) \
    WEBKIT1(download_decided_too_late, "it can't wait for the answer; wk_download_decided_late") \
    WK(wk_download_decided_late, "WebKit1 can't wait for the answer; download_decided_too_late") \
    BOTH(download_overwrites_only_if_told) \
    BOTH(download_nil_path_cancels) \
    BOTH(download_cancelled_unanswered) \
    BOTH(download_cancelled_while_deciding) \
    BOTH(download_cancel_then_resume) \
    WEBKIT1(download_resumed, "its server is a class in this program, to keep the user's cookies out of it; wk_download_resumed") \
    WK(wk_download_resumed, "another process fetches, so it needs a real server; download_resumed") \
    BOTH(download_without_delegate) \
    BOTH(response_download) \
    BOTH(download_survives_close) \
    WEBKIT1(webkit_download, "starts one by a private method of its WebView") \
    HOST(app_goes_first, "EHApp's end, with the tested engine in it") \
    WEBKIT1(defer_is_really_deferred, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_send_then_sync_keeps_order, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_asks_after_what_came_before, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_evaluate_inside_callsync, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(defer_close_drops_events_and_completes_once, "tests WebKit1's switch to answer a turn later") \
    WEBKIT1(blank_page_at_once, "WebKit1 loads one inside the call") \
    WEBKIT1(page_goes_elsewhere, "WebKit1's own order") \
    WEBKIT1(question_inside_another, "EHAskNow is WebKit1's engine's") \
    WEBKIT1(defer_leaves_webkit_alone_while_it_waits, "tests WebKit1's switch to answer a turn later") \
    HOST(cancelled_download_says_no_more, "EHApp, with a download of the test's own") \
    HOST(pause_answered_late, "EHApp, with a download of the test's own") \
    BOTH(cache) \
    WEBKIT1(foundations_cache, "looks into Foundation's cache, which only it uses; cache") \
    BOTH(cookies_round_trip) \
    WK(wk_partitions, "WebKit1 has one session; one_session") \
    WK(wk_schemes, "WebKit1 takes any scheme, and in a view that is there already; scheme_request") \
    WK(wk_scheme_answers, "WebKit1 answers through Foundation; scheme_request") \
    WK(wk_new_scheme_keeps_history, "only this engine must put another page in its view's place for one") \
    WK(wk_cookies, "WebKit1 has the user's own; cookies_round_trip") \
    WK(wk_clear_data, "WebKit1 clears only the cookies of one origin") \
    WK(wk_no_such_call, "what WebKit has no public call for") \
    WEBKIT1(stand_in_cookies, "stands in for Foundation's cookies, which only it uses") \
    WEBKIT1(stand_in_credentials, "stands in for Foundation's credentials, which only it uses")

// The cases that may be NOTRUN: for this reason alone, or not even tried until the host has this file. Any other fails.
#define NOTRUNS \
    MAY_NOTRUN(WEBKIT1, cookies_round_trip, "not the guest") \
    MAY_NOTRUN(WK, cache, "a store in memory keeps no cache") \
    NOTRUN_UNTIL(WK, close_inside_open_requested, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, wk_open_by_script, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, close_inside_dialog, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, find_hit_and_miss, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, capture_size, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, pdf_header, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, print_operation, "EHWKPanels.m") \
    NOTRUN_UNTIL(WK, download_events, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, wk_download_decided_late, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_overwrites_only_if_told, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_nil_path_cancels, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_cancelled_unanswered, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_cancelled_while_deciding, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_cancel_then_resume, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, wk_download_resumed, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_without_delegate, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, response_download, "EHWKDownload.m") \
    NOTRUN_UNTIL(WK, download_survives_close, "EHWKDownload.m")

#define BOTH(name) void name(void);
#define HOST(name, why) void name(void);
#define WEBKIT1(name, why) void name(void);
#define WK(name, why) void name(void);
#define WK_ALONE(name, why) void name(void);
CASES
#undef BOTH
#undef HOST
#undef WEBKIT1
#undef WK
#undef WK_ALONE
#define BOTH(name) {#name, name, ON_BOTH, NULL},
#define HOST(name, why) {#name, name, ON_BOTH, why},
#define WEBKIT1(name, why) {#name, name, ON_WEBKIT1, why},
#define WK(name, why) {#name, name, ON_WK, why},
#define WK_ALONE(name, why) {#name, name, ON_WK | NEEDS_NO_ENGINE, why},
static const EHCase kCases[] = { CASES };

typedef struct { const char *name; unsigned engine; const char *why; BOOL waits; } NotRun;
#define MAY_NOTRUN(engine, name, why) {#name, ON_##engine, why, NO},
#define NOTRUN_UNTIL(engine, name, file) {#name, ON_##engine, "until " file, YES},
static const NotRun kNotRuns[] = { NOTRUNS };

static unsigned gOn;   // the engine asked for

id<EHEngine> makeTestEngine(void) { return gOn == ON_WK ? makeWKEngine() : makeWebKit1Engine(); }

static const NotRun *mayNotRun(const char *name) {
    for (size_t i = 0; i < sizeof kNotRuns / sizeof kNotRuns[0]; i++)
        if (kNotRuns[i].engine == gOn && strcmp(kNotRuns[i].name, name) == 0) return &kNotRuns[i];
    return NULL;
}

int main(int argc, char **argv) {
    leaveNoCrashReport();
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
    if (gOn == ON_WK) alarm(250);   // it takes 75 to 95 s here, by how busy the Mac is
    time_t begun = time(NULL);
    gDefers = gOn == ON_WEBKIT1 && getenv("RECAULK_ENGINE_DEFER") && strcmp(getenv("RECAULK_ENGINE_DEFER"), "1") == 0;
    @autoreleasepool {
        gServer = [[NSString stringWithFormat:@"http://127.0.0.1:%s/", argv[2]] retain];
        gDirectory = [@(argv[3]) retain];
        [NSURLCache setSharedURLCache:[[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0
            diskPath:[gDirectory stringByAppendingPathComponent:@"cache"]] autorelease]];
        [[NSApplication sharedApplication] setActivationPolicy:NSApplicationActivationPolicyProhibited];
        gOutside = [[NSMutableArray alloc] init];
        if (!standInForOutside(gOutside)
            || !standIn([NSPrintOperation class], @selector(printOperationWithView:), @selector(standIn_printOperationWithView:))
            || !standIn([NSOpenPanel class], @selector(openPanel), @selector(standIn_openPanel))
            || !prepareWebKit1(gOn == ON_WEBKIT1)) {   // for either engine: EHApp, which some cases make, has WebKit1's
            fprintf(stderr, "engine: a stand-in is not in place\n");
            return 2;
        }
        gForms = gOn == ON_WK ? &kWKForms : &kWebKit1Forms;
        gEngine = [makeTestEngine() retain];
        if (!gEngine) gNoPass = "no engine";
        for (size_t i = 0; i < sizeof kCases / sizeof kCases[0]; i++) {
            const EHCase *each = &kCases[i];
            int before = gFailures, checked = gChecks;
            gCase = each->name;
            gNotRun = NULL;
            const NotRun *listed = mayNotRun(gCase);
            const char *result = "PASS", *why = "";
            if (!(each->engines & gOn)) { result = "SKIP"; why = each->why; }
            else if (gNoPass && !(each->engines & NEEDS_NO_ENGINE)) { result = "NOTRUN"; why = gNoPass; }
            else if (listed && listed->waits) { result = "NOTRUN"; why = listed->why; }
            else @autoreleasepool {
                @try { each->run(); }
                @catch (NSException *e) { CHECK(NO, @"%@", e); }
                BOOL checkedSomething = gChecks > checked || gNotRun;
                CHECK(checkedSomething);
                CHECK([[NSApp windows] count] == 0);
                if (gNotRun && !gNoPass)
                    CHECK(listed && strcmp(listed->why, gNotRun) == 0, @"NOTRUN %s, which engine-cases.txt doesn't have", gNotRun);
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
