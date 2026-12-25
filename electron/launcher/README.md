# The frozen launcher

Every converted app's `Contents/MacOS/<name>` is this program. It finds Recaulk's Electron runtime, starts it in the
same process, and says so when it can't. Nothing else: no policy, no receipt, no versions.

Its bytes are published with interface version `I = 1` and copied into every app, so after that **none of the rules
below can change**, not even to fix a bug. Until then they can. `build/build-electron-launcher.sh` builds it, and
nothing ships it yet.

## Finding the runtime

1. `<the directory holding the .app>/recaulk-electron/runtime.dylib`
2. `/usr/local/mavergreen/recaulk/libexec/electron/runtime.dylib`

- The app is found from the executable's real path, every symbolic link resolved. An app opened through a link is
  looked beside where it really is, not beside the link. `argv[0]` is never consulted.
- Only an executable at `<name>.app/Contents/MacOS/<file>` has a "beside", whatever the case of those names. For a
  nested bundle it is the innermost `.app`. At a volume's root it is `/recaulk-electron/runtime.dylib` of that volume.
- A candidate is skipped, and the next one tried, when it is missing, is not a regular file (after links), or cannot
  load. It loads with `RTLD_NOW | RTLD_LOCAL`, so an unbound symbol is a failure here and not a crash later. The
  runtime can widen its own scope later; the launcher could never narrow it.
- **Once a library's code has run in the process, no other is tried.** A candidate that loads and lacks
  `recaulk_electron_main` ends the search in a refusal.
- `recaulk_electron_main` must be defined by the candidate file itself. On 10.9.5, `dlopen` of an absolute path loads
  `$DYLD_LIBRARY_PATH/runtime.dylib` instead when there is one (measured 2026-12-25). That file's initializers run
  before the launcher can tell, but it is never entered: the launcher refuses. `DYLD_INSERT_LIBRARIES` works as it
  does for every program.

## Starting it

`int recaulk_electron_main(int argc, char **argv, char **envp)` is called on the main thread with the very pointers
`main` got. Its return value is the process's exit status, through a normal return from `main`. On this path the
launcher changes nothing: no descriptor, signal, variable or directory. A process started with stdin, stdout or
stderr closed reaches the runtime that way.

The program sets no stack size, so the main thread has the system's default. It is linked for 10.9 with the 10.9 SDK,
which is what the system's frameworks read as the app's own. On 10.9.5 CoreFoundation's
`_CFExecutableLinkedOnOrAfter` gives an app started this way the same answers as a program that links AppKit itself
(measured 2026-12-25).

## Refusing

In this order:

1. `SIGPIPE` is ignored and no signal is blocked, so a stderr nobody reads can't end the launcher.
2. One line goes to stderr: `recaulk-electron: no usable runtime: PATH: REASON`, with `; PATH: REASON` for the second
   path when it was tried. The reason is `dlerror()`, or why the file could not be used. Control characters become
   spaces. Writing stops after 5 seconds if nobody reads, and a
   closed stderr is passed over.
3. The same line goes to the system log, through `syslog(3)` at `LOG_USER | LOG_ERR`.
4. `/usr/bin/osascript` shows the fixed sentence, with an OK button. It gets `/dev/null` for descriptors 0 to 2 and no
   other, default signals, and only `PATH` in its environment. How it ends is ignored, and so is its absence.
5. The launcher waits for the dialog, for 300 seconds at most, then kills it. Waiting keeps a program that restarts
   the app from piling up dialogs.
6. It exits 78 (`EX_CONFIG`), with `_exit`, so nothing a wrong library registered can change that.

## Signing

The published bytes are unsigned. Converting an app signs its copy ad hoc with the app's bundle identifier, so the
header keeps 1024 bytes free for `LC_CODE_SIGNATURE`. A test signs a copy with 10.9's `codesign`, verifies it and runs
it.

## Building

clang22 with `--no-default-config`: no Recaulk archive and no C++ runtime, since 10.9's own libSystem has every
function it calls. The bytes depend on the source, clang22 and the 10.9 SDK, and not on the checkout, the work
directory or the environment. A new clang22 can change them, so once `I = 1` is published the artifact must carry the
published bytes and not a rebuild. That Linux and 10.9 build the same bytes is UNVERIFIED.

## Tests

- `tests/electron-launcher.sh` holds the bytes: two builds alike, and the load commands, undefined symbols and strings
  exactly those in this directory's `.txt` files.
- `tests/electron-launcher-test.sh` runs the rules above on 10.9 (`electron/tests/launcher/run.py`).

The only build-time setting is one block at the top of `launcher.c`, for the test build: its installed runtime, its
dialog program and its two time limits. `strings.txt` shows that the published bytes hold neither test path, and
`undefined-symbols.txt` that they cannot read a variable: there is no `getenv`.
