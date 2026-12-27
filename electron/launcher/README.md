# The frozen launcher

Every converted app's `Contents/MacOS/<name>` is this program. It finds Recaulk's Electron runtime, starts it in the
same process, and says so when it can't. Nothing else: no policy, no receipt, no versions.

Its bytes are published with interface version `I = 1` and copied into every app, so after that **none of the rules
below can change**, not even to fix a bug. Until then they can. `build/build-electron-launcher.sh` builds it, and
nothing ships it yet.

## Finding the runtime

1. `/usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib`
2. `<the directory holding the .app>/recaulk-electron/runtime.dylib`, only if **nothing** is at the first path

The installed runtime comes first so that its updates reach every app, and so that a folder planted beside an app does
nothing where Recaulk's runtime is installed. An app shipped with a newer runtime beside it does not get that one on a
Mac whose installed Recaulk is older; the remedy is the dialog's, to install the latest.

- Nothing is at a path when `lstat` says `ENOENT` or `ENOTDIR`, so a Recaulk too old to have `libexec/electron` counts
  as nothing, and so does a dangling link in a directory above `runtime.dylib`. Anything else is something: a
  `runtime.dylib` that is itself a dangling or looping link, a path this user may not read, a file that is not a regular
  one (after links) or cannot load, a library without the entry. **Something unusable ends the search** in a refusal:
  the launcher has no policy to choose another by.
- A runtime that starts and refuses the app ends the search too. That runtime says so itself, with a
  dialog or on stderr, and the launcher only passes on its exit status.
- The app is found from the executable's real path, every symbolic link resolved. An app opened through a link is
  looked beside where it really is, not beside the link. `argv[0]` is never consulted.
- Only an executable at `<name>.app/Contents/MacOS/<file>` has a "beside", whatever the case of those names. For a
  nested bundle it is the innermost `.app`. A program whose real path can't be found out has none. At a volume's root
  it is `/recaulk-electron/runtime.dylib` of that volume.
- A library loads with `RTLD_NOW | RTLD_LOCAL`, so an unbound symbol is a failure here and not a crash later.
- `RTLD_LOCAL` is for good: on 10.9.5 the runtime can't make its own symbols global afterwards, with `dlopen` of its own
  path and `RTLD_GLOBAL`, with or without `RTLD_NOLOAD` (measured 2026-12-25). It can open *another* library with
  `RTLD_GLOBAL`, and addons then find that one's symbols. So what addons look up must live in such a library, never in
  `runtime.dylib`.
- `recaulk_electron_main` must be defined by the file itself, never re-exported from another library. On 10.9.5,
  `dlopen` of an absolute path loads `$DYLD_LIBRARY_PATH/runtime.dylib` instead when there is one (measured
  2026-12-25). That file's initializers run before the launcher can tell, but it is never entered: the launcher
  refuses. `DYLD_INSERT_LIBRARIES` works as it does for every program.

## Starting it

`int recaulk_electron_main(int argc, char **argv, char **envp)` is called on the main thread with the very pointers
`main` got. Its return value is the process's exit status, through a normal return from `main`. On this path the
launcher changes nothing: no descriptor, signal, variable or directory. A process started with stdin, stdout or
stderr closed reaches the runtime that way.

The program sets no stack size, so the main thread has the system's default.

### What it states: minimum 10.9, SDK 10.11

`LC_VERSION_MIN_MACOSX` says that it runs from 10.9 on and was linked with the 10.11 SDK. Frameworks read that field of
the main program, and here that is the launcher, whatever the runtime and its libraries state. The SDK that builds it is
the pinned 10.9 one, like all of Recaulk's.

- **Why 10.11:** Aqua WebKit keeps its old behaviour for a program that states an older SDK. With 10.9, an https page's
  WebSocket, script and frame reached an http server on this Mac although `allowRunningInsecureContent` was false; with
  10.11 they didn't (measured with 9625.2.8.11.9.3, 2026-12-26). An http image still reaches the server with 10.11, so
  mixed content isn't closed altogether. The engine for WKWebView refuses every view in a program that states less than
  10.11.
- **Why not a later one:** each later SDK changes more of WebKit's behaviour that nobody has measured here. From 10.9 to
  10.11 three of its 114 behaviours change (asked of 9625.2.8.11.9.3's JavaScriptCore): mixed content, picture in
  picture, and, from 10.10 on, `SupportsInitConstructors`. By its name and its one caller, the last decides whether an
  `init` method in a `JSExport` protocol becomes a JavaScript constructor. Recaulk uses no `JSExport`; an app's native
  module that does gets the newer behaviour.
- **The system's own frameworks:** on 10.9.5 CoreFoundation's `_CFExecutableLinkedOnOrAfter` gives the same answers to a
  program that states 10.8, 10.9, 10.11 or 15.0, and whether it links AppKit or opens it as the runtime does (measured
  2026-12-27). What in them asks dyld for the field compares it with 10.9 or less, so 10.11 answers as 10.9 does:
  CoreFoundation, Foundation, AVFoundation, libsystem_c, libxml2 and dyld itself (their code, read 2026-12-27).
  LaunchServices compares nothing that we saw, but keeps the number in its database; who reads it there wasn't traced.
- `tests/electron-launcher.sh` fails on any other minimum or SDK. The family's compat guard asks for the pinned SDK, so
  `INGREDIENTS.md` declares the difference, for a file named `electron-launcher` alone. The interface artifact must
  carry it under that name.

## Refusing

In this order:

1. `SIGPIPE` is ignored and no signal is blocked, so a stderr nobody reads can't end the launcher.
2. One line goes to stderr: `recaulk-electron: no usable runtime: PATH: REASON`, with `; PATH: REASON` for the second
   path when it was looked at. The reason is `dlerror()`, or why the file could not be used. Control characters become
   spaces. A path of 1024 bytes or more can't be opened, and the reason says it is too long. Writing stops after 5
   seconds if nobody reads (1 when asked to run as Node), and a closed stderr is passed over.
3. `/usr/bin/osascript` is started, to show one fixed sentence with an OK button: "This app needs
   Recaulk's Electron runtime. Install the latest Recaulk, then open the app again." It gets `/dev/null` for
   descriptors 0 to 2 and no other, default signals, and only `PATH` in its environment. The script says
   `giving up after 300`, so the dialog ends itself even when something kills the launcher first. That 10.9's `osascript`
   compiles this is measured; that the dialog keeps to it is UNVERIFIED (`electron/tests/launcher/guest-checklist.md`).
4. The same line goes to the system log, through `syslog(3)` at `LOG_USER | LOG_ERR`. The dialog comes first because
   `syslog(3)` can wait on a stuck `syslogd`.
5. The launcher waits for the dialog. How it ends is ignored, and so is its absence. 300 seconds after step 2 the
   launcher kills it and exits, wherever it was in steps 3 to 5. Waiting keeps a program that restarts the app from
   piling up dialogs.
6. It exits 78 (`EX_CONFIG`), with `_exit`, so nothing a wrong library registered can change that.

### Asked to run as Node

When `ELECTRON_RUN_AS_NODE` is set and not empty, which is Electron's own test, steps 3 and 5 are left out: no dialog
starts, and the launcher exits 78 at once. An app that starts itself as Node many times would otherwise show as many
dialogs, each waiting 300 seconds.

- The variable is read only after the launcher has decided to refuse. Where it looks for a runtime, and what happens when
  one loads, depend on no variable. A runtime that starts and refuses decides for itself how to say so.
- `syslog(3)` can wait on a stuck `syslogd`, so 1 second after step 2 the timer's handler calls `_exit(78)`. A signal
  interrupts that wait: 10.9.5's `libsystem_asl`, where `syslog(3)` is, imports nothing that blocks signals (read
  2026-12-25), but libraries it uses do. A test holds this with a `syslog` that never returns. With a `syslogd` that is
  really stuck it is UNVERIFIED (`electron/tests/launcher/guest-checklist.md`).
- The line may then be on stderr alone. If stderr and the system log are both stuck, it may be lost altogether.
- **Accepted:** the launcher can't read an app's `RunAsNode` fuse. An app with that fuse off, started with the variable
  set and no usable runtime, gets no dialog either. Someone who opens it that way sees nothing; only the system log has
  the line.

## Signing

The published bytes are unsigned. Converting an app signs its copy ad hoc with the app's bundle identifier, so the
header keeps 1024 bytes free for `LC_CODE_SIGNATURE`. A test signs a copy with 10.9's `codesign`, verifies it and runs
it. That takes the Command Line Tools, which the guest lacks, so only a 10.9 developer's machine covers signing; the
guest skips it, saying so.

## Building

clang22 with `--no-default-config`: no Recaulk archive and no C++ runtime, since 10.9's own libSystem has every
function it calls. The bytes depend on the source, clang22 and the 10.9 SDK, and not on the checkout, the work
directory or the environment. A new clang22 can change them, so once `I = 1` is published the artifact must carry the
published bytes and not a rebuild. That Linux and 10.9 build the same bytes is UNVERIFIED.

## Tests

- `tests/electron-launcher.sh` holds the bytes: two builds alike, their SHA-256 the reviewed one (below),
  and the load commands, undefined symbols and strings exactly those in this directory's `.txt` files.
- `tests/electron-launcher-test.sh` runs the rules above on 10.9 (`electron/tests/launcher/run.py`), with ordinary apps
  at ordinary paths.
- `tests/electron-launcher-guest-test.sh` runs the launches that can harm a machine someone uses, only on the disposable
  guest. A program at a path of 1018 bytes or more crashes 10.9.5's `taskgated`, whatever the program does (measured
  2026-12-25), so nothing starts one. The case that comes near runs only when asked, with
  `RECAULK_LAUNCHER_LONG_PATHS=1`: a crash there would take unrelated tests with it.
- `electron/tests/launcher/guest-checklist.md` is what a person checks before `I = 1`.
- `tests/electron-launcher-published-test.sh` runs the published bytes themselves. They look at the real installed path,
  so the guest runs this before the pkg is installed (`tests/guest/run-runtime-tests.sh --before-install`) and fails if
  something is there. A developer's machine with a runtime installed skips it, saying so. The other two run the test
  build, whose installed path is in the test's own directory.

The only build-time setting is one block at the top of `launcher.c`, for the test build: its installed runtime, its
dialog program and its two time limits.

**That the published bytes have no override is shown by reading the source, and by nothing less.** `main` is handed the
environment, so reading a variable needs neither `getenv` nor a string in the file. The one variable it does read is
`ELECTRON_RUN_AS_NODE`, after it has decided to refuse. `launcher.sha256` records which bytes
were read. Before it, two checks catch the plain mistakes, and are tested against a launcher that makes them: the lines
that touch the arguments or the environment are exactly the reviewed ones, and the time limits are
300, 5 and 1 seconds.
Each line of `launcher.sha256` is a SHA-256, the clang22 and the host (`uname -s`) that built it. A build by the same two
must match. Any other clang22 or host may build other bytes, so there the test only says that they are unreviewed, and
the checks of lines, limits, symbols and strings stand alone; a routine clang22 bump stays green. Before `I = 1`, read
`launcher.c` again and record the bytes to be published. **At `I = 1` those stored bytes ship, never a rebuild.**
