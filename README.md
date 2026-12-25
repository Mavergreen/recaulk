# Recaulk

Modern C library functions for Mac OS X 10.9 Mavericks.

Programs built for newer macOS often call functions 10.9's `libSystem.B.dylib` doesn't have.
Recaulk supplies them:

- `librecaulk.a` for source code
- `libRecaulkSystem.dylib` for binaries
- `librecaulk-cxxabi-exports.a` for one consumer only, libcxx22's `libc++abi.1.dylib` (see C++ exceptions)
- `librecaulk-objc.a` for Objective-C methods 10.9's frameworks lack (see Objective-C methods)
- `libRecaulkObjC.dylib` for binaries that need those methods, or framework classes and symbols 10.9 lacks
- `librecaulk-libsystem.a` and `librecaulk-rest.a`, the same members as `librecaulk.a` split in two, for a toolchain
  that links Recaulk by default (see The libSystem pair)
- `librecaulk-dlsym.a`, opt-in, so that `dlsym` finds `librecaulk.a`'s back-fills, with
  `-Wl,-u,___recaulk_dlsym_<group>` for each group wanted

When running on newer macOS and a system-provided version of a Recaulk function exists, the system's version is preferred, with a few exceptions.

## How to use

`bin/recaulk-config` prints the flags for the tree it sits in: the pkg's `/usr/local/mavergreen/recaulk`, or a copy
of that tree unpacked anywhere else. It follows symbolic links to itself (the `mavergreen` helper links it into
`/usr/local/mavergreen/bin`), so it always answers for the tree it came with. Each call takes one option and prints
one line; for the pkg's tree:

| Option | Prints |
|---|---|
| `--prefix` | `/usr/local/mavergreen/recaulk`, the tree's absolute path, symbolic links resolved |
| `--cflags` | `-isystem /usr/local/mavergreen/recaulk/include/recaulk` |
| `--libs` | `/usr/local/mavergreen/recaulk/lib/librecaulk.a -framework CoreFoundation -lobjc -lc++abi` |
| `--dylib-libs` | `-L/usr/local/mavergreen/recaulk/lib -lRecaulkSystem -Xlinker -rpath -Xlinker /usr/local/mavergreen/recaulk/lib` (`-Xlinker`, so a path holding a comma stays whole) |
| `--version` | the Recaulk release the tree is (`unknown` for any build: a `make` in a clone, or `build/build-lib.sh`'s stage; the pkg, the standalone archive and the Linux tarball stamp the release); it exits 1 if `share/recaulk/version` is not one line |

Given source code:

```sh
cc $(recaulk-config --cflags) myprogram.c $(recaulk-config --libs)
```

The flag options print shell words. Where the tree's path holds a space, or another character the shell would split
or expand, that word is single-quoted, so pass the flags through `eval`:

```sh
eval "cc $(recaulk-config --cflags) myprogram.c $(recaulk-config --libs)"
```

(`--prefix` prints the path as it is, unquoted.)

These flags are for a compiler that does not already carry Recaulk: 10.9's `/usr/bin/clang`, another compiler, or
Mavergreen's clang22 with `--no-default-config`. clang22 as it comes compiles and links against the Recaulk pinned
with it (its `clang.cfg`), so give it none of these flags: a second copy of Recaulk's headers on its command line
collides with its own. To build against this tree with clang22 instead, drop its configuration and give back the
deployment target, SDK and linker it set:

```sh
/usr/local/mavergreen/clang22/bin/clang --no-default-config -mmacosx-version-min=10.9 -isysroot /usr/local/mavergreen/clang22/SDKs/MacOSX10.9.sdk \
   -fuse-ld=lld $(recaulk-config --cflags) myprogram.c $(recaulk-config --libs)
```

Spelled out for the pkg's tree, with 10.9's own compiler and linker (`/usr/bin/clang`, which runs ld64-241):

```sh
/usr/bin/clang -isystem /usr/local/mavergreen/recaulk/include/recaulk \
   myprogram.c /usr/local/mavergreen/recaulk/lib/librecaulk.a -framework CoreFoundation -lobjc -lc++abi
```

Each member of `librecaulk.a` names the frameworks and libraries it needs (CoreFoundation, Security,
CoreServices, CoreGraphics, CoreVideo, `-lobjc`, `-lc++abi`) in its own object file. Mavergreen's clang22 linker (`ld64.lld`)
adds them when it uses that member, so with it the link needs no flags for Recaulk's sake: a program gains only
what the members it uses need. 10.9's ld64-241 adds them only from a member it force-loads, not from one it loads
to resolve a name, so with it name them yourself: `-framework CoreFoundation -lobjc -lc++abi` covers every member
but those that back-fill a CoreGraphics, CoreVideo, Security or CoreServices function, which need that framework too, as a
program calling the function links it anyway. The flag-free way with either linker is to force-load the whole
archive (`-Wl,-force_load,/usr/local/mavergreen/recaulk/lib/librecaulk.a`), which gets everything any member needs.
`tests/system-linker.sh` links and runs both ways with 10.9's linker.

Recaulk's internal names, every one that starts `___recaulk_`, are private externals in `librecaulk.a`,
`librecaulk-objc.a` and `librecaulk-dlsym.a`. They bind across the members a link loads, but no dylib or program built from the archives
exports them. `tests/internal-names-hidden.sh` fails if one ever becomes visible again. So every image compiled
against Recaulk's headers must link Recaulk itself, plugins and extension modules included: a header can name a
function by its `___recaulk_` name (`<math.h>` makes `fma` `___recaulk_fma`). An image that links neither
`librecaulk.a` nor `libRecaulkSystem.dylib` stops at load time on 10.9 with "Symbol not found: ___recaulk_fma".
That holds even with `-undefined dynamic_lookup`, because no host program exports the name. clang22 links Recaulk
into every image it links. A build that links some images by other means, such as CPython's extension modules
linked without `LIBS`, has to add `librecaulk.a` there.

(When you're building a dylib, also pass
`-Wl,-unexported_symbols_list,/usr/local/mavergreen/recaulk/share/recaulk/unexported-symbols.txt`. It names
every global `librecaulk.a` defines, the back-fills among them, so your dylib doesn't export `clock_gettime` or
`aligned_alloc` to its own clients. It also hides a function of your own by one of those names.)

If you link only some members of `librecaulk.a`, refusing ones that define names 10.9 already exports, allow
the pairs `/usr/local/mavergreen/recaulk/share/recaulk/image-local-shadows.txt` lists (`<member> <symbol>
<reason>`, `#` comments). Each is a deliberate, hidden fix to a 10.9 function that binds only inside your image,
and some come with the member that needs them: `dispatch_activate` is correct only when the same image's
`dispatch_resume` and `dispatch_queue_create` are Recaulk's too. The list is exact; no other member defines a
10.9 export.

Every global `librecaulk.a` and `librecaulk-cxxabi-exports.a` define, as `nm` lists them, is a named API or
starts `___recaulk_`, so a consumer can pick members by the names it asks for. MacPorts' private helpers
(the names `build/forward-exclude.txt` classes private, such as `___mpls_opendir`) and clang's block
helpers are renamed `___recaulk_<name>` in the archive. `libRecaulkSystem.dylib` still exports MacPorts'
names unrenamed, as libSystemWrapper.dylib did, but for those `build/parity-exceptions.txt` names: helpers MacPorts
has since dropped, each with the search that found no importer.

(Recaulk fills in the C++ runtime entry points 10.9's libc++abi lacks; those members call the rest of it, and bring
`-lc++abi` with them to clang22's linker. With 10.9's, pass `-lc++abi`, or link with `clang++`, whose `-lc++` re-exports
it.)

To link `libRecaulkSystem.dylib` instead, use `--dylib-libs`. The dylib's install name is
`@rpath/libRecaulkSystem.dylib`, the same dylib wherever the tree is, so a program linking it needs an rpath naming
the `lib/` it loads the dylib from; with none, it does not launch (dyld: `Library not loaded:
@rpath/libRecaulkSystem.dylib`). `--dylib-libs` carries the tree's own `lib/`; for the pkg's tree that is

```sh
cc $(recaulk-config --cflags) myprogram.c -L/usr/local/mavergreen/recaulk/lib -lRecaulkSystem \
   -Wl,-rpath,/usr/local/mavergreen/recaulk/lib
```

An app can carry the dylib instead: link with `-Wl,-rpath,@executable_path/../Frameworks` in place of the tree's rpath
and copy `libRecaulkSystem.dylib` into its `Contents/Frameworks`, as with the stand-in dylib below. A binary whose load
command names the absolute `/usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib`, as Drydock's `replace` below
writes it, loads it from there with no rpath.

A program that links only `librecaulk.a`, and ships no `libRecaulkSystem.dylib`, gets every back-fill but what only the
dylib carries. It loses the dylib-only back-fills `build/dylib-only-backfills.txt` lists (the empty collection literals'
`___NSDictionary0__struct` and `___NSArray0__struct`, which need a constructor at load, which a member of `librecaulk.a`
may not have; see Empty collection literals), and the import redirects, which point a compiled binary's imports at
the dylib (Drydock's `import redirect`, as in Empty collection literals).

### Loadable modules and plugins

A module or plugin loaded into a program that has its own Recaulk (a Python extension module, a plugin bundle) is one
more image in the process, and each image carries its own copy of `librecaulk.a`. Link it into each module, as for
any image (see "How to use": the `___recaulk_` names are private, so the program does not supply them).
clang22 as it comes does it for you: a `-bundle` link, with or without `-undefined dynamic_lookup`, puts
`librecaulk.a` on the link, so a module needs no Recaulk flags (`tests/share-bundle-link.sh`). With another compiler
or linker, add `$(recaulk-config --libs)` to each module's link.

Copies in one process share the state that has to be one per process, through the first loaded image that carries it
(`tests/share-anchor-test.sh`):

- `__ulock_wait` and `__ulock_wake`, the kernel's thread wait and wake calls that Recaulk back-fills (libc++'s
  `std::atomic` wait uses them): a wait in one module is woken by a wake in another, as inside one copy
  (`tests/share-ulock-test.sh`).
- `posix_spawn`'s chdir file actions (`posix_spawn_file_actions_addchdir_np`, which sets a spawned program's starting
  directory): one recorded in one module is carried out by a spawn in another
  (`tests/share-spawn-chdir-test.sh`).
- `mach_continuous_time`, `mach_continuous_approximate_time` and the `clock_gettime` and `clock_gettime_nsec_np`
  clocks built on them (`CLOCK_MONOTONIC`, `CLOCK_MONOTONIC_RAW`, `CLOCK_MONOTONIC_RAW_APPROX`): the sleep offset
  they add to `mach_absolute_time` is measured once per process, by the first copy to read the clock, so a module
  loaded after the machine slept reports the same continuous time as the program, when every copy is from the
  release that made this so or later (`tests/share-continuous-time-test.sh`). Each copy's first read of a continuous
  clock may take a lock while it finds the shared block and measures, so do not make it from a signal handler.

The rest stays one per copy, which is right: a cache of a fact about the system that every copy finds alike (the OS
version, a function's address in libSystem), or a helper each copy runs for itself (see below). A close that
`socket_close` has under way is counted by its own copy, and the process's readers are woken whichever copy they are
in (`tests/share-socket-close-test.sh`). Dispatch blocks and queues carry their state through the Objective-C runtime,
which is one per process.
`build/state-inventory.txt` lists every piece of state and which of these it is.

Copies of different Recaulk releases share too, when both carry the state at the same layout; one that does not
keeps its own, and only its state stays apart from the others'. A copy from a release before the one that brought
this sharing carries none of it and keeps its own state, as before: a wait in it is not woken from another copy,
nor is a chdir action recorded in it carried out by another copy's spawn, and its continuous time keeps the offset it
measured for itself.

On a macOS whose system lacks these calls (10.9 through 10.11 for the wait and wake, through 10.14 for the chdir
action), the first loaded module that carries Recaulk stays loaded for the life of the process once any copy has
waited or woken through `__ulock_wait`/`__ulock_wake`, or spawned with a chdir action: it holds the shared state, so
Recaulk pins it, and a later `dlclose` of it does not unload it.

An image that links `librecaulk-objc.a` and keeps a group's root (see Objective-C methods) stays loaded once it has
loaded: the group adds methods to classes every image shares (`NSTimer`, `NSColor`, `NSView`), and their code is the
image's, so 10.9's dyld, which does unmap a bundle or dylib that carries Objective-C on its last `dlclose`, would leave
them pointing at unmapped memory. Each group's constructor pins its image, whether it is a bundle, a dylib, or a dylib
that links the archive hidden, if its root added the methods; where they were there already (a later macOS, or another
copy's), nothing is pinned and the image unloads as usual (`tests/objc-dlclose-test.sh`).

A copy that starts something that runs its own code later pins itself then, as the anchor is pinned, so a later
`dlclose` of it does not unload it: the first dispatch block it makes (the block's code and its state's deallocator
are the copy's), the helper thread its first socket close starts, and its first `pselect` (its per-thread kqueue's
destructor and its fork handler). A copy that never did any of these still unloads (`tests/share-pin-test.sh`), except
`libRecaulkSystem.dylib` on 10.9 and 10.10: its constructor makes `pselect`'s key as it loads, so it is pinned from
then on, and a module linked to it leaves it loaded after a `dlclose`. The shared wait/wake and spawn-directory state
survives an unload too, as the copy that holds it is pinned in memory.

### The standalone archive

Each release also carries `recaulk-<version>-macos-x86_64.tar.gz`, listed in the release's `SHA256SUMS`. It holds the
installed tree under `recaulk-<version>/`: unpack it anywhere. It has no installer and no updater. Use it through
its `bin/recaulk-config`, as in "How to use" above; the flags name the tree where you unpacked it.

The kernel extensions (RecaulkKPI, RecaulkKernelFixes) are not in the archive. They, their LaunchDaemon and the
update check come only with the .pkg (see The kernel back-fill kext and Installation).

For a binary relinked with Drydock against a tree unpacked elsewhere, name the dylib by `@rpath` and give the binary
an rpath to the tree's `lib/`, in place of the pkg's absolute path in the `dylib replace` and `import redirect` lines
below (`TREE` is the unpacked `recaulk-<version>`):

```
dylib  replace  /usr/lib/libSystem.B.dylib  @rpath/libRecaulkSystem.dylib
rpath  append   TREE/lib
```

For `import redirect`, end the line with `@rpath/libRecaulkSystem.dylib` and add the same `rpath append`.

### Objective-C methods

`librecaulk-objc.a` adds framework methods 10.9 lacks, such as NSWorkspace's
`openURLs:withApplicationAtURL:options:configuration:error:` and `isVoiceOverEnabled`. The latter reads the
state VoiceOver records (`voiceOverOnOffKey` in `com.apple.universalaccess`) each time it is asked; unlike
Apple's 10.13 property, it posts no key-value observing change when VoiceOver turns on or off.
`accessibilityDisplayShouldReduceMotion` answers NO: 10.9 has no reduce-motion setting (it arrived in 10.12).

Archive consumers can select only the four `NSControl` methods below with `-Wl,-u,___recaulk_objc_activate_control` and AppKit.
Subclasses inherit them unless they supply their own. Existing methods win. The provider metadata continues to
describe the full AppKit root.

`NSControl`'s `usesSingleLineMode` and `lineBreakMode` and their setters (10.10) are the control's cell's, which 10.9
has; a control with no cell reads NO and `NSLineBreakByWordWrapping`, and ignores the setters. `NSTableColumn`'s `title` and `setTitle:` (10.10) are its header cell's string; a nil title is stored
as `@""`, since 10.10 declares it non-null. `NSWindow`'s `titlebarAppearsTransparent` (10.10) reads NO and its
setter changes nothing, as 10.9 draws no transparent titlebar. It is separate from
`librecaulk.a` and does nothing unless you ask for it: link it and keep its
activation root, and AppKit and Carbon strong-linked:

```sh
cc myprogram.m /usr/local/mavergreen/recaulk/lib/librecaulk-objc.a \
   -Wl,-u,___recaulk_objc_activate -framework AppKit -framework Carbon
```

This link, and the ones below, need nothing more with 10.9's linker either.

Foundation's methods have a root of their own, which needs Foundation alone:
`NSLocale`'s `languageCode` and `countryCode` (10.12), the answers
`objectForKey:` gives for `NSLocaleLanguageCode` and `NSLocaleCountryCode`, except
that `languageCode`, which Apple declares non-null, is `@""` where 10.9 has no
language (`""`, `_US`); and `NSString`'s `containsString:` and
`localizedCaseInsensitiveContainsString:` (10.10), through `rangeOfString:` (the second with
`NSCaseInsensitiveSearch` in the current locale), so like 10.10's neither finds the empty string.

```sh
cc myprogram.m /usr/local/mavergreen/recaulk/lib/librecaulk-objc.a \
   -Wl,-u,___recaulk_objc_activate_foundation -framework Foundation
```

For the three AppKit factory groups, declare the methods in categories as in
`tests/c/objc_factories.m` when using the 10.9 SDK. Each group leaves its class
alone if any of its constructors already exists. The [Intel reference run](https://github.com/Mavergreen/recaulk/actions/runs/50173950717)
compiled `factories.m` with `xcrun clang -fobjc-arc factories.m -framework Cocoa -framework ApplicationServices -o factories`.
On macOS 15.8.3, `./factories` reported a zero initial image view frame and
a 29 by 17 intrinsic size for a 29 by 17 image. All ten constructors returned
instances of the receiving subclass. Use intrinsic sizing for controls whose
metrics vary by system font. The implementation uses `NSImageLeft` for a button
with both a title and an image. Right-to-left layout is unverified.

These constructors send `alloc` to the receiving class so subclasses can customize
allocation. With Drydock 0.14.0, `RECAULK_KEEP=1 sh tests/objc-provider-groups.sh`
reported `provided` for all ten client calls in the saved report. The strict
analyzer left the internal `alloc` sends unresolved because the receiver is
typed `Class`. `tests/objc-provider-groups.sh` links every group and fails on any
open send in Recaulk's own code except those `tests/objc-strict-exceptions` names,
each with the Drydock change that retires it; these three `alloc` sends are among them.

Twenty-eight groups each have a root of their own, thirteen of class methods and fifteen of instance methods:

- `___recaulk_objc_activate_timer` (Foundation): `NSTimer`'s `scheduledTimerWithTimeInterval:repeats:block:` and
  `timerWithTimeInterval:repeats:block:` (10.12), as 10.9's `CFRunLoopTimerCreateWithHandler` timers, which are
  `NSTimer`s whose block is passed the timer. An interval of 0 or less is 0.0001 s, as `NSTimer` documents, and the
  scheduled one runs in the current run loop's default mode.
- `___recaulk_objc_activate_color` (AppKit): `NSColor`'s `labelColor` (10.10), which is 10.9's
  `controlTextColor`, and `linkColor` (10.10), sRGB 0, 0.408, 0.855.
- `___recaulk_objc_activate_graphics_context` (AppKit): `NSGraphicsContext`'s
  `graphicsContextWithCGContext:flipped:` (10.10), through 10.9's `graphicsContextWithGraphicsPort:flipped:`.
- `___recaulk_objc_activate_graphics_port` (AppKit) adds `-[NSGraphicsContext CGContext]`
  when absent. It returns the context's existing graphics port without transferring ownership.
  Keep this root with `-Wl,-u,___recaulk_objc_activate_graphics_port` and declare
  `- (CGContextRef)CGContext` in a category when using the 10.9 SDK. The constructor above remains independent. The [Intel reference probe](https://github.com/Mavergreen/recaulk/actions/runs/50117254742)
  compiled with `xcrun clang -fobjc-arc accessors.m -framework Cocoa -framework CoreServices -o accessors`.
  Running `./accessors` on macOS 15.8.3 printed `bitmap=1 same=1` for a bitmap context.
- `___recaulk_objc_activate_text_field_factories` (AppKit) adds `NSTextField`'s
  `labelWithString:`, `wrappingLabelWithString:`, `labelWithAttributedString:` and
  `textFieldWithString:`. Labels use Mavericks' control text color. The editable
  field scrolls horizontally.
- `___recaulk_objc_activate_button_factories` (AppKit) adds `NSButton`'s
  `buttonWithTitle:target:action:`, `buttonWithImage:target:action:`,
  `buttonWithTitle:image:target:action:`, `checkboxWithTitle:target:action:` and
  `radioButtonWithTitle:target:action:`. Mavericks uses rounded push buttons and
  places the image to the left of a title.
- `___recaulk_objc_activate_image_view_factories` (AppKit) adds `NSImageView`'s
  `imageViewWithImage:`. The initial frame is zero. Use the intrinsic size or
  provide a frame when laying out the view.
- `___recaulk_objc_activate_view_accessibility` and `___recaulk_objc_activate_cell_accessibility` (AppKit):
  `NSView`'s and `NSCell`'s 10.10 accessibility properties `accessibilityLabel`, `accessibilityRole`,
  `accessibilityChildren` and `accessibilitySelectedTextRange` (each getter and setter) and `accessibilityFrame`.
  10.9's VoiceOver reads the attribute API, so a setter overrides the attribute (`AXDescription`, `AXRole`,
  `AXChildren`, `AXSelectedTextRange`) with 10.9's `accessibilitySetOverrideValue:forAttribute:`, and a getter
  returns the override, else 10.9's value of the attribute, else nil (10.9 throws for an attribute the element lacks);
  an absent text range is `{NSNotFound, 0}`, and the frame is 10.9's `AXPosition` and `AXSize` in screen coordinates,
  or `NSZeroRect`. A control's (`NSControl`'s) properties are its cell's, the element 10.9 exposes, as 10.10's
  `NSControl` forwards them. A program that subclasses with its own getters (10.10's way of being accessible) is
  not seen by 10.9's VoiceOver through these: 10.9 asks `accessibilityAttributeValue:`, which only the
  accessibility bridge (below) answers from them.
- `___recaulk_objc_activate_viewcontroller` (AppKit): `NSViewController`'s `viewDidLoad`, `viewWillAppear`,
  `viewDidAppear`, `viewWillDisappear`, `viewDidDisappear`, `viewWillLayout` and `viewDidLayout` (10.10), each a
  no-op, as the class's own is. 10.9's AppKit never sends them, so an override of one runs only when the program
  sends it itself, and its `super` send then returns instead of raising "unrecognized selector". With the group
  active, `NSViewController` answers YES to `respondsToSelector:` and `instancesRespondToSelector:` for all seven on
  10.9, though AppKit still never sends them: a program that feature-tests one to decide whether to call
  `viewDidLoad` itself must test the AppKit version instead (`NSAppKitVersionNumber >= 1343`, 10.10's, or
  `@available(macOS 10.10, *)` in Swift), or its setup never runs.
- `___recaulk_objc_activate_view_menu` (AppKit): `NSView`'s `willOpenMenu:withEvent:` and `didCloseMenu:withEvent:`
  (10.11), each a no-op, as the class's own is. 10.9's AppKit never sends them, so an override of one runs only when
  the program sends it itself, and its `super` send then returns instead of raising "unrecognized selector".
- `___recaulk_objc_activate_status_item` (AppKit): `-[NSStatusItem button]` (10.10). 10.9 has no
  `NSStatusBarButton`: the item draws itself and answers `setToolTip:`, `setImage:`, `setTitle:`, `setTarget:`,
  `setAction:` and the rest, which later SDKs say forward to the button. So the button is the item itself, and
  `item.button.toolTip = tip` sets the item's tool tip. It is not an `NSButton` or an `NSView`, so the recipe declares
  it an `NSStatusItem *`: a message only a button or view answers (`bounds`, `performClick:`) fails to compile.
- `___recaulk_objc_activate_application_windows` (AppKit): `-[NSApplication enumerateWindowsWithOptions:usingBlock:]`
  (10.12), over `-windows`, or with `NSWindowListOrderedFrontToBack` over the app's onscreen windows front to back,
  panels included, as the window server lists them (`+[NSWindow windowNumbersWithOptions:]`; `-orderedWindows` leaves
  panels out); the block may set `*stop`, and may open or close windows, as the walk is over a copy.
- `___recaulk_objc_activate_touch` (AppKit): `-[NSTouch type]` (10.12.2), always `NSTouchTypeIndirect`: every 10.9
  touch is a trackpad's.
- `___recaulk_objc_activate_appearance` (AppKit): `-[NSApplication effectiveAppearance]` (10.14), always 10.9's
  `NSAppearanceNameAqua` appearance, the only one 10.9 draws.
- `___recaulk_objc_activate_reduce_transparency` (AppKit):
  `-[NSWorkspace accessibilityDisplayShouldReduceTransparency]` (10.10), NO: 10.9 has no such setting.
- `___recaulk_objc_activate_window_title` (AppKit): `NSWindow`'s `titleVisibility` (10.10), always
  `NSWindowTitleVisible`; its setter changes nothing, as 10.9 always draws the title.
- `___recaulk_objc_activate_window_toolbar_style` (AppKit): `NSWindow`'s `toolbarStyle` (11.0), always
  `NSWindowToolbarStyleExpanded`, 10.9's only toolbar; its setter changes nothing.
- `___recaulk_objc_activate_window_drag` (AppKit): `-[NSWindow performWindowDragWithEvent:]` (10.11). With the left
  button down it moves the window by the mouse's travel until the button comes up, tracking events as 10.9's own
  title bar does; with no event or no button down it returns at once.
- `___recaulk_objc_activate_window_tabbing` (AppKit, class methods): `+[NSWindow allowsAutomaticWindowTabbing]`
  (10.12), NO, and its setter, which changes nothing: 10.9 has no window tabs.
- `___recaulk_objc_activate_opengl_layer` (QuartzCore): `CAOpenGLLayer`'s `colorspace` and `setColorspace:`
  (10.12 in the SDK), the space kept retained in an associated object. 10.9 draws the layer unmatched, so the value
  is only stored and read back. The group is on `CAOpenGLLayer`, not `CALayer`, as Apple declares it.
- `___recaulk_objc_activate_color_system`, `_color_teal`, `_color_find`, `_color_content` and `_color_indigo`
  (AppKit, class methods): `NSColor`'s semantic and system colors of 10.10, 10.12, 10.13, 10.14 and 10.15. The label
  colors and `placeholderTextColor` are `controlTextColor` at alpha 0.5, 0.25, 0.1 and 0.25; the system colors are
  the sRGB values of Apple's Human Interface Guidelines (`systemBlueColor` 0, 122, 255 of 255, and so on, listed in
  `PROVENANCE.md`); `findHighlightColor` is `yellowColor`; the content colors are 10.9's nearest (`separatorColor`
  is `gridColor`, `controlAccentColor` the current control tint's color).
- `___recaulk_objc_activate_color_hsb` (AppKit, class method) adds
  `+[NSColor colorWithColorSpace:hue:saturation:brightness:alpha:]` (10.12).
  The RGB components belong to the requested space. Extended components and alpha
  are preserved. A nil or non-RGB space raises `NSInvalidArgumentException`.
  Declare the method as in `tests/c/objc_color_hsb.m` with the 10.9 SDK.
- `___recaulk_objc_activate_workspace_open` (AppKit): `NSWorkspace`'s `openApplicationAtURL:`, `openURL:` and
  `openURLs:withApplicationAtURL:` with `configuration:completionHandler:` (10.15), over 10.9's
  `launchApplicationAtURL:options:configuration:error:`. The configuration is `libRecaulkObjC.dylib`'s
  `NSWorkspaceOpenConfiguration` (below), whose properties become 10.9's launch options and dictionary. The launch
  runs on a global queue, as Apple's opens are asynchronous, and the handler runs once there, with the application or
  the error. `promptsUserIfNeeded` asks for no alert: one off the main thread would be AppKit drawing on a background
  thread, so the error goes to the handler.

A group is added whole or not at all: if its class already has any of its methods, none of them is added.

One more root adds no method: `___recaulk_objc_activate_application_delegate` (AppKit) zeroes `NSApp`'s delegate when
the delegate deallocates, as 10.12's weak `delegate` does; before 10.12 it is assign, and AppKit's last-window-closed
check then messages freed memory. It observes `NSApp`'s `delegate` key (from
`NSApplicationWillFinishLaunchingNotification`, or at once if `NSApp` exists), whose notifications AppKit's own setter
posts, and hangs an associated object on each new delegate; that object's `dealloc` sets the delegate to nil if `NSApp`
still names the deallocating one. A delegate released off the main thread is cleared on the main queue, so until that
runs `NSApp` still names freed memory. It replaces no method, and does nothing on 10.12 and later.

#### libRecaulkObjC.dylib

`lib/libRecaulkObjC.dylib` is `librecaulk-objc.a` for binaries: it links every group's root, so each group is added
as the dylib loads, pinned as the archive's are, and only where the class lacks it. It also exports what 10.9's
frameworks lack outright, for a binary built against a later SDK:

- stand-in classes under Apple's names: `CAMetalLayer` (a bare `CALayer`), `MTLTextureDescriptor`,
  `MTLDepthStencilDescriptor`, `MTLRenderPassDescriptor`, `MTLRenderPipelineDescriptor` and `MTLSamplerDescriptor`
  (bare `NSObject`s) and `NSWorkspaceOpenConfiguration`, with 10.15's properties and defaults. Each is exported as an
  alias of a class named `Recaulk...`, so no class of Apple's name is ever registered and newer macOS keeps its own.
  `NSAccessibilityElement` is exported the same way, as an empty subclass of the stand-in dylib's shim (below),
  which itself keeps only its own name;
- `CGColorCreateCopyByMatchingToColorSpace` (10.11), a real conversion through `NSColor`, NULL for a NULL argument or
  a pattern space, as Apple's is;
- `NSPasteboardTypeURL` (`public.url`), `NSPasteboardTypeFileURL` (`public.file-url`) and
  `NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification`, which 10.9 never posts;
- `MTLCreateSystemDefaultDevice`, nil, and `MTLCopyAllDevices`, empty: 10.9 has no Metal, so a program falls back;
- `nw_path_monitor_create` and the rest of a path monitor that delivers one initial update on
  the requested queue. The path is borrowed for the callback and can be retained with
  `nw_retain`. Both `nw_path_is_expensive` and `nw_path_is_constrained` return false.
  Cancellation completes once after delivery. There are no route or interface queries
  and no later change notifications;
- `matrix_identity_float4x4`.

It exports every group's activation root too, so a source build that defines a recipe's
`RECAULK_OBJC_PROVIDER_<group>` gate and links `-lRecaulkObjC` needs nothing more: link it instead of
`librecaulk-objc.a`, not with it, or each group's classes are defined twice.

Loading the dylib turns on every group, the older ones included. Code that feature-tests with `respondsToSelector:`
takes the newer path for every selector a group adds, and on 10.9 to 10.11 `NSApp` is a key-value observing subclass
of `NSApplication` (the delegate root below). `NSWindow`'s `performWindowDragWithEvent:` tracks the mouse in its own
event loop, so timers in the default run loop mode wait until the drag ends.

A binary rewritten to bind Apple's classes and functions (`CAMetalLayer`, Network's, Metal's) to the dylib gets the
stand-ins on every macOS, not only 10.9's: a rewritten binary is for 10.9 alone, or its redirects depend on the
macOS version, which is binary-backports' to decide.

It re-exports `libRecaulkSystem.dylib` and the stand-in `libRecaulkAppKit.dylib`, so one dylib gives a binary
`objc_alloc_init`, the `objc_opt_` sends, `__availability_version_check` and `___chkstk_darwin` too. Its install name
is `@rpath/libRecaulkObjC.dylib`, and it finds the stand-in dylib at `@loader_path/stand-in`. Given a binary, point its
binds there with Drydock, for example:

```
dylib  replace  /System/Library/Frameworks/Network.framework/Versions/A/Network  @rpath/libRecaulkObjC.dylib
import  redirect  _OBJC_CLASS_$_CAMetalLayer  /System/Library/Frameworks/QuartzCore.framework/Versions/A/QuartzCore  @rpath/libRecaulkObjC.dylib
```

#### Declarations that fail to compile until you opt in

A declaration through an SDK view (see SDK declaration metadata) that `librecaulk-objc.a` provides, and that the recipe
declares with no availability at 10.10 or later, is a plain declaration: it compiles, and on 10.9 it would crash when
called with nothing to answer it. Recaulk marks it `__RECAULK_OBJC_GATE_<group>`, so a call fails to compile:

```
Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_<group> and link librecaulk-objc.a with -Wl,-u,___recaulk_objc_activate_<group>
```

For `main`, the root is `___recaulk_objc_activate`. To call one, define `RECAULK_OBJC_PROVIDER_<group>`
(`-DRECAULK_OBJC_PROVIDER_color`), or `RECAULK_OBJC_PROVIDERS` for every group, and link the archive with the root
kept, as above. A header with the macro defined references the group's root (C linkage, so Objective-C++ too), so a
link without the archive fails instead of crashing when the method is called. Once the macro is defined, the header's reference keeps the
root, so `-u` is only needed when you can't define it. Swift's importer (`__swift__`) never
emits the reference: a Swift toolchain passes `-Xcc -DRECAULK_OBJC_PROVIDERS`, links `librecaulk-objc.a` and keeps
the roots itself, for example `-Wl,-u,___recaulk_objc_activate`.

| Group | Root (the `-u` symbol) | Gated declarations |
|---|---|---|
| `main` | `___recaulk_objc_activate` | `NSControl`'s `usesSingleLineMode` and `lineBreakMode`, `NSWindow`'s `titlebarAppearsTransparent` |
| `color` | `___recaulk_objc_activate_color` | `NSColor`'s `labelColor` and `linkColor` |
| `timer` | `___recaulk_objc_activate_timer` | `NSTimer`'s `scheduledTimerWithTimeInterval:repeats:block:` and `timerWithTimeInterval:repeats:block:` |
| `graphics_context` | `___recaulk_objc_activate_graphics_context` | `NSGraphicsContext`'s `graphicsContextWithCGContext:flipped:` |
| `viewcontroller` | `___recaulk_objc_activate_viewcontroller` | `NSViewController`'s seven lifecycle methods |
| `view_menu` | `___recaulk_objc_activate_view_menu` | `NSView`'s `willOpenMenu:withEvent:` and `didCloseMenu:withEvent:` |
| `status_item` | `___recaulk_objc_activate_status_item` | `NSStatusItem`'s `button` |
| `application_windows` | `___recaulk_objc_activate_application_windows` | `NSApplication`'s `enumerateWindowsWithOptions:usingBlock:` |
| `touch` | `___recaulk_objc_activate_touch` | `NSTouch`'s `type` |

The graphics port and the three control factory groups have no SDK gate. The
other groups (`foundation`, `view_accessibility`, `cell_accessibility`) have no gated declaration: what they
provide is declared with 10.10 or later availability, which clang checks, and a call guarded by `@available` or
`respondsToSelector:` works with or without the provider (without it, the check says no).

The gate catches a send through the SDK view's declaration, such as a view controller's own `[self viewDidLoad]`
after `loadView`, which 10.9's AppKit never sends for it. It does not catch every send that needs the group on 10.9:
an override of a gated method compiles with no opt-in, its `super` send included (clang does not diagnose an
unavailable method's `super` send from an override of that same method), and so does a send through a declaration
of your own (a subclass or category that redeclares the method) or by selector (`performSelector:`,
`makeObjectsPerformSelector:`). Each of those still needs the group linked, and its root kept, to run on 10.9. A
Swift toolchain defines `RECAULK_OBJC_PROVIDERS` (above), so its overrides see the plain declarations.

#### The accessibility bridge

10.9's VoiceOver asks an element only through the old attribute API (`accessibilityAttributeNames`,
`accessibilityAttributeValue:` and their kin). A class written for 10.10 or later may implement only the
`NSAccessibility` protocol's getters (`accessibilityRole`, `accessibilityLabel`, `accessibilityValue`, the text ranges,
`accessibilityStringForRange:` and so on), and is then silent on 10.9. Call the bridge once for each such class of
yours, an `NSView` or `NSCell` subclass, before any of its instances is on screen, with the class named literally:

```objc
#include <recaulk/accessibility.h>
recaulk_accessibility_bridge(objc_getClass("PTYTextView"));
recaulk_accessibility_bridge([PSMTabBarControl class]);
```

and link `librecaulk-objc.a` with AppKit (the call pulls the bridge in; there is no root to keep with `-u`). Bridge a
class or a subclass of it, not both: the subclass's old API would reach the bridged superclass's, which Drydock refuses. The
class then answers each old attribute from the 10.10 getter it implements, boxed as 10.9 boxes it (a range, point,
size or rectangle as an `NSValue`, a count or flag as an `NSNumber`; `AXDescription` from `accessibilityLabel`,
`AXPosition` and `AXSize` from `accessibilityFrame`, `AXBoundsForRange` from `accessibilityFrameForRange:`), lists those
attributes and the parameterized ones it implements beside 10.9's, sets an attribute through the 10.10 setter it
implements (`setAccessibilityValue:`, the focus, selection and expansion flags, the selected text and ranges, the
visible character range), and offers each action whose `accessibilityPerform...` method it implements. What its
getters don't answer, 10.9 answers, as for any view or cell. A view 10.9 would ignore (any plain `NSView` subclass, and
a control, whose cell 10.9 exposes instead) is not ignored if it says it is an element (`isAccessibilityElement`) or its
`accessibilityRole` answers a role.

The bridge adds the old methods to the class you pass and to nothing else. Pass only a class of your own that neither
implements any of them itself nor inherits one from a class of yours; its subclasses inherit the bridge. Nil does
nothing. It is not an Objective-C method provider in the declaration (Drydock verifies the call sites from 0.8.0).
The bridge does not pin its image, so a plugin that bridges a class another image owns must not be `dlclose`d.

```sh
cc myprogram.m /usr/local/mavergreen/recaulk/lib/librecaulk-objc.a \
   -Wl,-u,___recaulk_objc_activate_timer -Wl,-u,___recaulk_objc_activate_color \
   -Wl,-u,___recaulk_objc_activate_graphics_context -Wl,-u,___recaulk_objc_activate_view_accessibility \
   -Wl,-u,___recaulk_objc_activate_cell_accessibility -framework AppKit
```

shipyard's `objc-provider-link-args.sh` prints the roots and frameworks of every
provider the declaration lists, so a link made with it activates every root and
links AppKit and Carbon; link by hand, as above, to take some roots alone.

Don't use `-force_load`; `-u` is enough, and survives `-dead_strip` and LTO. At
load, each method is added only where the class doesn't already have it, so a
native or inherited implementation on newer macOS is left alone.
`share/recaulk/objc-providers.json` lists the methods, their ABI encodings and
the build that produced the archive (source hashes, archive hash, compiler, SDK). It is Drydock's schema 2: the
instance methods registered before groups existed, one per entry as schema 1 had them, under `legacy_providers`, and
the groups under `providers`. The groups include the accessibility bridge's own-absent group, which only Drydock
0.8.0 and later reads, so reading the file takes Drydock 0.8.0, which shipyard pins from 1.0.938 (`@v1` has it); an
older Drydock refuses the whole file rather than skip a group it doesn't know. The source receipt
(`share/recaulk/objc-source.receipt`) records the bridge's explicit super sends, which Drydock writes from 0.8.1, and
a receipt is read only by the Drydock that wrote it, so verifying against this release takes Drydock 0.8.1, which
shipyard pins from 1.0.941. The application delegate's root, which registers no method, is declared as an
`adds-nothing` group (`recaulk.application-delegate.activation.v1`, `"methods": []`) so that Drydock verifies its
code and the source receipt closes its sends. Only Drydock 0.15.0 and later reads that group, so reading the file
takes Drydock 0.15.0, which shipyard pins from 1.0.1193; on Drydock 0.14.1, `objc-provider-link-args.sh` refuses
the whole file (`malformed-provider`, exit 4). Drydock credits a group only from a root that registers its
members and nothing else, every member looked up before any is added, which is why each group has its own root.

#### Stand-in classes

Some 10.10 classes are meant to be subclassed, and a subclass of a class 10.9 lacks never realizes there: its superclass
is missing. `lib/stand-in/libRecaulkAppKit.dylib` holds a shim for each such class `build/standins.txt` lists, today
`RecaulkAccessibilityElement` for `NSAccessibilityElement`. The shim is an `NSObject` subclass with no compiled
methods and no ivars, exported under its own name. Your subclasses bind it two-level, so their superclass always exists.

When the dylib loads, its constructor looks for AppKit's class. Where AppKit has it (10.10 and later), the constructor
realizes both classes, then re-parents the shim onto AppKit's with the deprecated `class_setSuperclass`, checks that the
superclass changed, and adds nothing: AppKit serves every method, and `isKindOfClass:` holds against AppKit's class. Otherwise it adds the
stand-in's methods to the shim: 10.10's API (the factory `+accessibilityElementWithRole:frame:label:parent:`,
`-accessibilityAddChildElement:`, `accessibilityFrameInParentSpace` and the protocol properties, kept in associated
objects), and 10.9's attribute API answered from the 10.10 getters, a subclass's overrides first, as the accessibility
bridge does. The constructor doesn't try the re-parent where AppKit's class has a larger instance size than the shim,
or C++ or ARC ivars (a `.cxx_construct` or `.cxx_destruct`): your subclasses were laid out on `NSObject`'s size. If the
re-parent is refused, unavailable or doesn't take, the constructor logs one line and uses the stand-in:

```
Recaulk: cannot re-parent RecaulkAccessibilityElement onto NSAccessibilityElement (REASON); falling back to the built-in stand-in.
```

REASON is one of `class_setSuperclass is unavailable`, `NSAccessibilityElement is larger than the shim`,
`NSAccessibilityElement has C++ or ARC ivars` and `the superclass did not change`.

Setting `RECAULK_DISABLE_REPARENT` forces the stand-in on any macOS. Ship the dylib in your app's
`Contents/Frameworks`, and link it so your subclasses bind the shim:

```sh
cc myapp.m -framework AppKit /usr/local/mavergreen/recaulk/lib/stand-in/libRecaulkAppKit.dylib \
   -Wl,-rpath,@executable_path/../Frameworks
cp /usr/local/mavergreen/recaulk/lib/stand-in/libRecaulkAppKit.dylib MyApp.app/Contents/Frameworks/
```

Your source imports `<recaulk/accessibility-element.h>` (through `-isystem /usr/local/mavergreen/recaulk/include/recaulk`),
which declares the shim with every 10.10 method the stand-in adds, and subclasses it. For a compiled binary, Drydock retargets its `NSAccessibilityElement` binds to the shim. Nothing may
realize the shim before its constructor runs, so give no subclass a `+load`. (10.9's dyld expands `@executable_path`
or `@loader_path` in an rpath only when a slash follows it: write `@loader_path/.`, never a bare `@loader_path`.)

Given a binary, relink it with [drydock-macho-rewrite](https://github.com/Mavergreen/drydock):

```
dylib  replace  /usr/lib/libSystem.B.dylib  /usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib
```

The source headers also adapt two Mavericks API defects: numeric port-zero
`getaddrinfo` requests no longer crash with `AI_NUMERICSERV`, and `fdopendir`
accepts already-open readable directories without requiring search permission.
MacPorts headers remain intact. Where Recaulk wraps a header MacPorts also
provides, MacPorts' copy is staged unmodified beside it as `_recaulk_macports_<name>`, and
Recaulk's header includes it before adding its own declarations. Beside, not in a subdirectory, so its
`#include_next` is in a file directly in a search directory, which is the only place `zig translate-c`'s
C front end continues one from.
The directory repair uses libc-owned stream state for both inode ABIs and retains
the original failure for union mounts, whose duplicate filtering needs a separate
implementation. Modern systems still use the forwarded native `fdopendir` first.

Source event loops can include `<recaulk/udp_wait.h>` and use
`__recaulk_kevent_wait_udp` after submitting their normal kqueue changes. Supply
an immutable snapshot of enabled, level-triggered UDP readers and zero-initialized
per-loop fairness state. This wait supplements Mavericks' missing empty-datagram
notifications using `select`, without consuming packets or retaining descriptors.
Other filters remain native. Synthetic UDP events report readiness with `data=0`;
receive the datagram to determine its length. The caller owns descriptor lifetime
and must refresh the snapshot when registrations change.

### Lookups by dlsym

A program on 10.9 that asks `dlsym` for a function Recaulk back-fills, such as `SecTrustEvaluateWithError`, gets
NULL from the system. `librecaulk-dlsym.a` makes `dlsym` fall back to Recaulk's back-fills when the system has no
answer. It is opt-in, because it replaces `dlsym` in the image that links it. To opt in, a program names
`lib/librecaulk-dlsym.a` (or `-lrecaulk-dlsym`) and one or more activators, `-Wl,-u,___recaulk_dlsym_<group>`.
`librecaulk.a` alone never gives Recaulk's `dlsym`, even to a program that calls `dlsym`.

| Activator | Back-fills answered |
| --- | --- |
| `___recaulk_dlsym_system` | functions that need only libSystem |
| `___recaulk_dlsym_corefoundation` | CoreFoundation's |
| `___recaulk_dlsym_coregraphics` | CoreGraphics's |
| `___recaulk_dlsym_coreservices` | CoreServices's |
| `___recaulk_dlsym_corevideo` | CoreVideo’s |
| `___recaulk_dlsym_security` | Security's |

`share/recaulk/dlsym-backfills.txt` lists every name in each group. A group's table holds only its own names, so a
program carries only the groups it names. ld64.lld honours each member's `LC_LINKER_OPTION`, so naming the group's framework there is belt and braces; the tests do it with both linkers:

```sh
cc $(recaulk-config --cflags) myprogram.c -Wl,-u,___recaulk_dlsym_security \
   /usr/local/mavergreen/recaulk/lib/librecaulk-dlsym.a $(recaulk-config --libs) -framework Security
```

With 10.9's ld64-241:

```sh
/usr/bin/clang -isystem /usr/local/mavergreen/recaulk/include/recaulk myprogram.c -Wl,-u,___recaulk_dlsym_security \
   /usr/local/mavergreen/recaulk/lib/librecaulk-dlsym.a /usr/local/mavergreen/recaulk/lib/librecaulk.a \
   -framework Security -framework CoreFoundation -lobjc -lc++abi
```

The archive may come before or after `librecaulk.a`, by path or as `-lrecaulk-dlsym` (which needs `-L<prefix>/lib`),
with or without `-dead_strip`. It is the `-u` activator that makes the archive's position irrelevant.

What it does and does not do:

- Recaulk's `dlsym` is hidden. It answers only lookups made by code in the image that links it: a program, or a
  dylib that opts in. It never leaks to other images, so a program linked against an opted-in dylib still gets
  libSystem's `dlsym`.
- Name the archive with no activator and the system answers every lookup, reached through Recaulk's resolver.
  Such a program still gets Recaulk's `dlsym`, and the resolver aborts if it can't find libdyld's `dlsym`.
- A real consumer exports its back-fills by default, so `dlsym(RTLD_DEFAULT, name)` is answered by the system from
  the program itself. The fallback matters for framework handles (such as a `dlopen`ed Security) and for programs
  that don't export.
- A NULL name returns NULL without asking the system, and leaves `dlerror` untouched. 10.9's own `dlsym` crashes
  on NULL.
- It never answers the image-local back-fills (the `posix_spawn` chdir pair, `build/image-local-backfills.txt`);
  names that are only stubs or report failure (the header-less entries in `declarations.txt`, which include entry points the compiler emits, not only stubs), because a feature
  check would pick the stub over a working fallback; or names 10.9's libSystem already exports, because the system
  answers those. `share/recaulk/dlsym-backfills.txt` is the full list of what it does answer.
- `recaulk-config --libs` deliberately does not include `librecaulk-dlsym.a`, because the archive is opt-in.

Proof: `tests/dlsym-backfills-test.sh` tests the runtime fallback, run natively on 10.9 and in the 10.9 guest.
`tests/dlsym-link.sh` tests the links and its reach programs. `tests/dlsym-link-ld64.sh` tests 10.9's own linker, and
`build/pre-release-check.sh` runs it. Finding the system's `dlsym` uses `NSLookupSymbolInImage`, which is not proven on
modern macOS (dyld4); x86_64 runs in Mavergreen's CI only on 10.9 (shipyard's no-Rosetta rule), so it is not tested on modern macOS. The trampoline no-recursion hazard exists only on
10.10 and 10.11, and nothing in CI runs there.

## Fixes to functions 10.9 has

When Recaulk fixes a defect in a function 10.9's libSystem already exports, the fix reaches both
products. `libRecaulkSystem.dylib` exports it publicly (its source is in `src/overrides/`), and
`librecaulk.a` carries it weak and hidden (`src/backfills/`), so it binds only inside the program or
dylib that links the archive and yields to the dylib's in the one link that has both. Each such name is
listed with its reason in `build/image-local-shadows.txt`, and `tests/rule-backfills-add-only.sh`
holds that list exact. Recaulk's C++ exception rules, its `posix_spawn`, its `pselect`, its `close` and
`dup2`, its `pthread_get_stacksize_np`, its `getsegmentdata`, its `mmap`, and its `fma`, `fmal` and `truncl` are
fixes of this kind.

A back-fill that works only through such a fix is hidden in `librecaulk.a` with it
(`build/image-local-backfills.txt`): `posix_spawn_file_actions_addchdir_np` and `addfchdir_np` record actions only
Recaulk's `posix_spawn` and `posix_spawnp` carry out. So a dylib built from the archive exports both or neither, and
a program that looks the builders up with `dlsym` (as Rust's standard library does) does not find them, and takes its
own way to the directory rather than one libSystem's `posix_spawn` would silently ignore.

`/usr/local/mavergreen/recaulk/share/recaulk/system-overrides.txt` lists, one `<member> <symbol>` per line
(`#` comments), every name `librecaulk.a` defines that 10.9 already exports: those fixes, among them
`pthread_get_stacksize_np`, and MacPorts' public `sysconf`. Each takes effect only where it binds before the system's copy, so a
binary that imports one of these names from a system library has missed Recaulk's fix, usually through link order
(an explicit `-lSystem` ahead of `librecaulk.a`). A product's conformance check can read the list to catch that.

`pthread_get_stacksize_np` gives the main thread the stack the kernel gave it, which 10.9 reports as 512 KiB: the
`LC_MAIN` stacksize rounded up to a page when the program carries one (Apple ld's `-stack_size`), otherwise
`RLIMIT_STACK`'s soft limit rounded up to a page. It replaces MacPorts' fix, which returned the soft limit as is;
`build/macports-superseded.txt` names each MacPorts member Recaulk leaves out for one of its own. MacPorts 1.6.0's
x86_64 `___chkstk_darwin` only returns, so a function whose frame spans pages skips the guard page below the stack;
Recaulk's touches each page, as clang's probe expects, and MacPorts' `assembly.o`, which on x86_64 defines nothing
else, is left out until MacPorts' probes too. MacPorts' `aligned_alloc` leaves `errno` unset where 10.9's
`posix_memalign` refuses, and its `mkostemps` reopens the file read-only to lock it; Recaulk's set `EINVAL`, and
create the file read-write with every flag in one `open`.
`build/macports-headers-excluded.txt` names the MacPorts headers `include/recaulk` leaves out: wrappers that change
nothing with clang22 and the 10.9 SDK, and that, in front of an SDK module's own header, break `-fmodules`.

`getsegmentdata` answers as modern libmacho's does: the segment's address, slid as `__TEXT` is, for every segment from
`__TEXT` on, and its unslid `vmaddr` for one before it. So the main executable's `__PAGEZERO` is `NULL` with its 4 GB
size, where 10.9's answers with `__TEXT`'s address and size; JavaScriptCore trusts the size only when the answer is
`NULL`, and otherwise refuses to start (Claude Code 2.1.339). This holds in a `-no_pie` program too. `getsect.h`'s
other functions answer on 10.9 as modern libmacho's do. The 32-bit `getsegmentdata` has the same defect and stays
unfixed, since Recaulk builds no i386.

`mmap` with an address hint and no `MAP_FIXED` returns the hint when the pages there are free, as on 10.11 and later.
10.9 and 10.10 ignore a hint that lies in the first free stretch of the address space and return the lowest free
address instead, which made Java's ZGC fail to reserve its heap on some starts (`tests/mmap-hint-test.sh`). When the
pages are not free, and for every other call, the system's `mmap` answers as before. `libRecaulkSystem.dylib`'s `mmap`
also drops `MAP_JIT`, which 10.9 does not know. No header renames `mmap`, so a program reaches the fix by link order,
as it reaches `close`.

A hidden definition in an archive binds only when nothing earlier in the link defines the name, and
`-lm`, `-ldl`, `-lpthread` and `-lc` each name libSystem itself. So a program built from source against
Recaulk's headers reaches each C fix by a name of Recaulk's own, whatever its link order: `math.h`,
`spawn.h`, `pthread.h` and `mach-o/getsect.h` declare the 10.9 names first with Recaulk's symbol as their
asm label, and `sys/select.h` renames `pselect`, whose 10.9 declaration picks one of five labelled
variants, so the label it picks is the same variant of Recaulk's. `libRecaulkSystem.dylib` exports those
names too, the only `___recaulk_` names it exports (`build/header-entries.txt`), so the same program
linked against it finds them.
`tests/shadow-renames.sh` holds each listed C function to that. Two cases
still depend on link order, besides `close`, `dup2` (see Closing a socket) and `mmap`: code compiled against Apple's
headers (a prebuilt object), and C++ that
reaches `fmal` or `truncl` through libc++'s `long double` overloads, which call the compiler builtin and
so the plain name. The C++ exception rules are vtables the compiler references, which no header can
rename.

### The libSystem pair

`librecaulk-libsystem.a` holds the members of `librecaulk.a` that define a name 10.9's libSystem exports (its
`pthread_get_stacksize_np`, `sysconf`, `close`, `pselect`, `posix_spawn` and the rest).
`share/recaulk/libsystem-overrides.txt` lists those names. `librecaulk-rest.a` holds every other member. The two
archives hold exactly `librecaulk.a`'s members, byte for byte, and no member is in both.

The pair is for a toolchain that links Recaulk into every program, as clang22's `clang.cfg` does.
`librecaulk-libsystem.a` goes ahead of the program's inputs. A link that names `-lSystem` first, as rustc's does,
then still binds Recaulk's fixes: ld64.lld binds a name to whichever archive or dylib it reaches first.
`librecaulk-rest.a` goes at the tail, so a program's own definitions win. Because no member is in both, such a link
also works under `-Wl,-all_load` and `-ObjC`.

A link names `librecaulk.a` itself, or relies on clang22's default, but not both. Without `-all_load`, naming
`librecaulk.a` beside the pair binds each override to the same member as before, so it is harmless. Under
`-Wl,-all_load` it loads every member twice and fails with duplicate symbols. `tests/libsystem-pair.sh` holds all
of this.

## Declarations

Every public function `librecaulk.a` defines is declared by Recaulk's headers, in the header and under
the condition of its SDK declaration, using 11.3 as the baseline and later SDKs for newer APIs, or in a header of
Recaulk's own where no Apple SDK has it. A definition without a declaration is a trap: an autoconf link
test finds the function, the program drops its own fallback, and a C99 compiler then refuses the call
(LibreSSL's `timingsafe_bcmp`). Two kinds stay undeclared, each listed with its reason: an entry point no
source calls by name (one the compiler emits, an SPI its callers declare themselves, a call a later SDK's
macro makes), and a stub that only reports failure on 10.9, such as `SecKeyCreateRandomKey`, which a
declaration would make a feature check choose over the 10.9 path that works. `build/declarations.txt`
lists every one, and `tests/declarations.sh` holds that list exact and each header declaring its names.

Constants a later SDK names for a function 10.9 has are defined the same way: `<sys/clonefile.h>`
defines `CLONE_NOOWNERCOPY` (0x0002, from the 10.13 SDK), which changes nothing on 10.9, where the
`clonefile` family fails with `ENOTSUP` whatever the flags.

`<zlib.h>` and `<zconf.h>` define `z_const` and `z_crc_t`, which zlib 1.2.5.1 and 1.2.7 added and 10.9's zlib
1.2.5 lacks, as newer zlib defines them: `z_const` is `const` when `ZLIB_CONST` is defined before the include, and
empty otherwise; `z_crc_t` is `unsigned long`, the type 1.2.5's `get_crc_table` returns. A zlib that already defines
them, such as a copy a project bundles, is left alone. zlib functions added after 1.2.5 (`crc32_z`, `uncompress2`
and others) are not supplied.

`<sys/mman.h>` names `MAP_ANONYMOUS` (10.11's name for `MAP_ANON`) exactly where 10.9 names `MAP_ANON`: by
default, or with `_DARWIN_C_SOURCE`. Under a bare `_POSIX_C_SOURCE` neither is defined, so a strict-POSIX
`#ifdef MAP_ANONYMOUS` takes its other branch rather than one that names an undeclared `MAP_ANON`.

`LSCopyApplicationURLsForBundleIdentifier` (10.10), declared through `<CoreServices/CoreServices.h>`, returns
the one application 10.9's LaunchServices would launch for the bundle identifier (`LSFindApplicationForInfo`),
not every copy, or NULL and an OSStatus-domain error such as `kLSApplicationNotFoundErr`.

`<sys/_endian.h>`, and so `<arpa/inet.h>`, `<netinet/in.h>` and `<machine/endian.h>`, defines the 10.10 SDK's
`ntohll`, `htonll`, `NTOHLL` and `HTONLL` beside `ntohl`, under the same conditions. `<dispatch/dispatch.h>`
defines its `dispatch_cancel` and `dispatch_testcancel`, the macros that pick a block's or a source's call; the
function 10.10 also exports under that name stays undeclared, since no call through the macros reaches it.

## C++ exceptions

C++ code linked with `librecaulk.a` catches pointers and member pointers by the current rules on
10.9 too: a thrown `nullptr` as a member pointer, an `int**` as a `const int* const*`, and a null
derived pointer as a null base pointer, which 10.9's libc++abi gets wrong. The rules hold for the
`catch` clauses of the program or dylib that links Recaulk; other libraries, the system's among
them, keep their own.

`librecaulk-cxxabi-exports.a` is the one archive that deliberately exports names the system
exports: the same two C++ ABI vtables, public. Its one intended consumer is libcxx22's
`libc++abi.1.dylib`, which exports them, so every program that reaches the C++ ABI through libcxx22
gets these rules as well. Link it into nothing else.

## arm64

Recaulk is for 10.9, which is x86_64, but the family's arm64 toolchains link through it too. One name
libcxx22's arm64 libc++ needs is missing from macOS 11's arm64 libc++abi: `__cxa_init_primary_exception`,
which `std::make_exception_ptr` calls (the 11.0 and 11.3 SDKs agree).
`lib/librecaulk-arm64.a`, arm64 alone, at 11.0 against the 11.3 SDK, supplies it, and
`share/recaulk/arm64-exports.txt` lists every global the archive defines: the names libcxx22's arm64
`libc++abi.1.dylib` exports, as its x86_64 one exports `librecaulk.a`'s C++ ABI back-fills, and the names any
other dylib linking the archive passes to `-unexported_symbols_list`. As on x86_64, the name is a trampoline
that calls the system's own function wherever the running macOS has one, so Recaulk's body runs only where
the system lacks it.

It does not write the exception header itself, as the x86_64 back-fill does: the running libc++abi decides
whether the header's function pointers are signed (arm64e's signs them; a plain arm64 process's, measured on
macOS 27, does not), and a hand-written header would have to guess that for every release. So it throws the
exception the caller allocated with the system's own `__cxa_throw`, which fills the header, signing what it
signs, catches it, and leaves it with no references, without touching the object, which `make_exception_ptr`
constructs only afterwards. `uncaught_exceptions()` and the exception a handler has caught are as they were,
inside a handler too.

The throw is a real one, and where the body runs it costs what the system's own function does not:

- A debugger's breakpoint on C++ exceptions stops on it. A crash reporter or tracer that hooks `__cxa_throw`
  sees an object that is not constructed yet: one that reads it, for example by calling `what()` on a type
  derived from `std::exception`, crashes (SIGSEGV, shown with a hook calling `what()` on an object filled
  with 0xA5).
- One throw and catch per call: on macOS 27 on an M1, about 11.6 KB of stack (the system's own function uses
  232 bytes) and about 17 µs (the system's own, 27 ns). A thread with a 16 KB stack, or a fiber or coroutine
  with a small one, can overflow. Neither figure was measured on macOS 11 to 14, where the body runs.
- New ways to end the process. `__cxa_throw` allocates the thread's exception globals on first use, and
  aborts if that fails. If the search phase ever failed to find the body's own handler (unwind information
  stripped, or an unwinder failure), the throw would go to `std::terminate`, whose default handler calls
  `what()` on the unconstructed object and crashes with SIGSEGV instead of a clean abort. Neither could be
  made to happen: the handler's unwind information survives a `-dead_strip` dylib link with
  `-reexport-lc++abi`.
- A signal handler that runs on the same thread during the call sees `uncaught_exceptions()` one higher, and
  `current_exception()` returning the unconstructed object.

`tests/arm64-cxxabi.sh` checks each step on an Apple Silicon Mac, and compares the header with the one the
running system's own function writes.

This is unverified on the systems it is for: no macOS 11, 12, 13 or 14 arm64 machine has run it (libc++ first
expects the system to have the function on macOS 15). Every check so far ran on a later macOS, calling
Recaulk's body by its own name. The check to make, the first time the family has an arm64 host or virtual
machine on macOS 11 to 14, is `tests/arm64-cxxabi.sh` there.

The archive is built wherever the compiler targets AArch64 (the release's Linux build and clang22-cross); a
native 10.9 build, whose clang22 does not, has none. The Linux tarball, which is x86_64 only, leaves it out.

## OS version

`os_system_version_get_current_version`, which Swift's runtime calls for `if #available`, is
declared by `<os/system_version.h>` through `include/recaulk`. On 10.9 it reads the version from
`/System/Library/CoreServices/SystemVersion.plist` and returns 0. If it cannot read that file it returns
an `errno` and leaves the version untouched, as it does when the file holds no version it can read. Newer macOS uses its own.

`libRecaulkSystem.dylib`'s `sysctlbyname` answers `kern.osproductversion`, which 10.9's kernel does not have (it fails
with `ENOENT`), with `10.9.5` on 10.9, the version Recaulk installs on, without asking the kernel: inside a sandbox that denies
it, asking starts `sandboxd`. A program built against a later SDK reads the macOS version there: Bun's crash report
otherwise says `macOS v`. It answers as 10.9's kernel answers its own read-only strings (measured with
`kern.osrelease`): a size query gets the length with its NUL, a buffer too short gets nothing and a length of 0, a write
is `EPERM`, a buffer with no length is `ENOMEM`. Every other name is the system's, and so is every name on 10.10 and
later. `sysctlnametomib` and `sysctl` still do not know the name, and `librecaulk.a` has no copy: the override needs a
constructor, which `librecaulk.a` may not have (`tests/osproductversion-test.sh`).

## Memory footprint

`libRecaulkSystem.dylib`'s `task_info` answers `TASK_VM_INFO`'s `phys_footprint`, which 10.9's kernel does not count:
asked with a later SDK's count, it returns the 10.9 SDK's 36 words and success, so a program that reads
`phys_footprint` without checking the count reads 0, as Bun's `process.memoryUsage().rss` and its crash report's
`RSS` and `Peak` do. When the kernel stops at 36 words and the caller has room, Recaulk fills `phys_footprint` in as
`internal` plus `compressed`, the task's anonymous memory in RAM and in the compressor, and returns a count of 38. This
approximates a later kernel's figure, which also counts IOKit mappings and page tables and leaves out volatile
purgeable memory, so it can be lower or higher. When the caller has room for `ledger_phys_footprint_peak` as well, it is filled in past the count, as
`max(phys_footprint, internal_peak)`, an estimate of the peak never below the footprint: a caller that checks the count never reads it, and Bun,
which does not, gets a peak. `min_address` and `max_address`, between the two, are left as the caller had them.
`TASK_VM_INFO_PURGEABLE` gets the same; every other flavor, the 10.9 SDK's count and every failure are the system's;
`librecaulk.a` has no copy, since the override needs a constructor (`tests/task-vm-info-test.sh`).

## Security

`SecKeyCreateSignature` takes Apple's `SecKeyAlgorithm` constants and signs on 10.9 with RSA
PKCS#1 v1.5 or X9.62 ECDSA over a SHA-1, SHA-224, SHA-256, SHA-384 or SHA-512 digest. As Apple's
does for a 10.9 key, it signs RSA input no longer than the digest, and refuses ECDSA input that is
not the digest's length. It refuses RSA-PSS, for which 10.9's Security has no primitive, and every
other algorithm, with `errSecParam`, as Apple's does for an algorithm a key does not support.
`SecTrustEvaluateWithError` reports a failure as Apple's does, in `kCFErrorDomainOSStatus` with
codes such as `errSecNotTrusted` and `errSecCertificateExpired`, and `SecTrustCopyCertificateChain`
returns `NULL` for a chain without certificates. Through `include/recaulk`, `<Security/Security.h>`
declares these and the signing constants where the SDK does not. `SSLSetSessionTicketsEnabled`
succeeds in turning session tickets off, which 10.9's SecureTransport never uses, and reports
`errSecUnimplemented` for a request to turn them on, leaving the context unchanged; it is exported
but not declared, like the ALPN stubs. Newer macOS uses its own implementations.

## AppKit data

Link `librecaulk-objc.a` and AppKit, or use `libRecaulkObjC.dylib`, for
`NSAccessibilityFrameInView`. Import `<AppKit/NSAccessibility.h>`. The function
converts the rectangle to window coordinates and then to screen coordinates.
For a detached view it stops at the first conversion. With a nil view it
returns the input rectangle. See the measured cases in `tests/c/accessibility_frame.m`.

`librecaulk.a` and `libRecaulkSystem.dylib` define `NSPasteboardTypeURL` and
`NSPasteboardTypeFileURL` as `public.url` and `public.file-url`. They also provide
`NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification` as a string of the same
name. This supplies the name only. It does not post notifications.
`libRecaulkObjC.dylib` re-exports all three through `libRecaulkSystem.dylib`.

Linking these archive members requires only CoreFoundation. Through `include/recaulk`,
`<AppKit/NSPasteboard.h>` and `<AppKit/NSAccessibility.h>` declare the names where the
SDK lacks them. Compare strings with `isEqual:` or `CFEqual`. A later system may supply
an equal string at a different address.

The same way, it defines the appearance names `NSAppearanceNameVibrantDark` and `NSAppearanceNameVibrantLight`
(10.10), `NSAppearanceNameDarkAqua` and the four `NSAppearanceNameAccessibilityHighContrast` names (10.14), each
its own name as a string, as AppKit's are. 10.9 has none of those appearances, so `+[NSAppearance
appearanceNamed:]` still returns nil for each: a program can compare names with them, not draw with them.
`<AppKit/NSAppearance.h>` declares them. And it defines `NSEdgeInsetsZero` (10.10, Foundation's there), which
`<AppKit/NSLayoutConstraint.h>`, the 10.9 home of `NSEdgeInsets`, declares.

For font selection, import `<AppKit/NSFontDescriptor.h>` for `NSFontWeight` and
the UltraLight, Light, Regular, Medium, Semibold and Bold weights. For layout,
`<AppKit/NSLayoutConstraint.h>` declares `NSViewNoIntrinsicMetric` and
`<AppKit/NSSplitView.h>` declares `NSSplitViewItemUnspecifiedDimension`.
Both layout constants are `-1`. The archive and `libRecaulkSystem.dylib` supply
all eight values. See `appkit_metrics` in `tests/c/framework_values.m` for
the measured values and the reference run.

## Framework strings

With the 10.9 SDK, use the umbrella headers `<AppKit/AppKit.h>` and
`<AVFoundation/AVFoundation.h>` through `include/recaulk`. The archive and
`libRecaulkSystem.dylib` supply collection section kinds, list markers,
Touch Bar image names and item identifiers, capture device types, notification
names, codecs and video settings keys. Each string has its own archive member.
Compare by value. For example, the decimal marker is `{decimal}`, and
`AVCaptureDeviceTypeExternalUnknown` and `AVCaptureDeviceTypeExternal` both
name `AVCaptureDeviceTypeExternal`. See `framework_strings` in
`tests/c/framework_values.m` for the full list and native measurements.

These constants provide vocabulary for callers. They do not install images,
post notifications or enable hardware or codec support.

For additional 10.9 declarations include `<recaulk/framework-strings.h>`.
It declares the presentation intent key, corner curves, divide blend mode,
four VideoToolbox keys, two notification actions and three credential
preferences. The archive and system dylib also supply the binary import
`NSFileProtectionComplete`. The 10.9 SDK marks that name unavailable to
macOS source. See `additional_strings` for the measured values. The strings
alone provide no file protection, authentication, notification delivery,
rendering or encoding capability.

## Framework values

With `include/recaulk` on the header search path for the 10.9 SDK, import AppKit for
`NSEdgeInsetsEqual` and CoreVideo for `CVBufferCopyAttachments`. Both functions are
available in the archive and in `libRecaulkSystem.dylib`.

The inset comparison uses floating-point equality on each field. A copied attachment
dictionary contains the entries for the requested propagation mode. Release it with
`CFRelease`. Later replacements and removals on the buffer leave the snapshot intact.
The copy is shallow. Synchronize access if another thread can mutate the buffer.

### CoreVideo color metadata

The CoreVideo headers also declare the later image buffer constants for Rec. 2020,
HLG, PQ and SMPTE ST 428-1, and the pixel buffer Metal compatibility key. These
describe metadata only. They do not enable HDR rendering or Metal on Mavericks.

`CVColorPrimariesGetStringForIntegerCodePoint`, `CVTransferFunctionGetStringForIntegerCodePoint`
and `CVYCbCrMatrixGetStringForIntegerCodePoint` return borrowed strings. Codes 0 and 2
give NULL. For an unrecognized code the result includes the field name and decimal
value. Use an autorelease pool and retain a string if you need it beyond the pool.

## Empty collection literals

A newer SDK's clang compiles `@{}` and `@[]` to the address of CoreFoundation's shared empty collections,
`___NSDictionary0__struct` and `___NSArray0__struct`, which 10.9's CoreFoundation lacks. `libRecaulkSystem.dylib`
defines both; `librecaulk.a` does not, since a member there may not run code at load
(`build/dylib-only-backfills.txt`), and a program built against the 10.9 SDK never references them. At load, a constructor builds in each an instance of the class 10.9's own
empty `NSDictionary` or `NSArray` has (`objc_constructInstance`), so each is an immutable empty collection that
nothing owns and nothing frees. A binary built against a newer SDK reaches them with Drydock:

```
import  redirect  ___NSDictionary0__struct  /System/Library/Frameworks/CoreFoundation.framework/Versions/A/CoreFoundation  /usr/local/mavergreen/recaulk/lib/libRecaulkSystem.dylib
```

They are data, so they are not forwarded: on newer macOS a program still gets Recaulk's empty collection, an
equal one at a different address from CoreFoundation's. Compare with `isEqual:` or `count`, never `==`.

## Core Graphics

`CGColorCreateSRGB` makes its color in the named `kCGColorSpaceSRGB` space, which 10.9 has, with
`CGColorCreate`. That space is not extended-range, so on 10.9 each component is kept within 0 to 1; whether
newer macOS's own `CGColorCreateSRGB` keeps an out-of-range component is not yet measured. Through
`include/recaulk`, `<CoreGraphics/CGColor.h>` declares it where the SDK does not. Newer macOS uses its
own implementation.

## Child processes

`posix_spawn_file_actions_addchdir_np` and `posix_spawn_file_actions_addfchdir_np` work on 10.9: the
child starts in the directory they name, and its program path and relative open actions resolve there.
Only the spawning thread's directory changes, and only during the spawn. On 10.9 every chdir action is
taken before the other file actions, wherever it was added among them. To carry them out, programs
linking `librecaulk.a` get Recaulk's `posix_spawn`, `posix_spawnp` and `posix_spawn_file_actions_init`,
`_destroy`, `_addopen`, `_adddup2`, `_addclose` and `_addinherit_np` in place of the system's, inside that program or dylib only; they call
the system's. Newer macOS uses its own chdir actions.

## Vector I/O at an offset

`preadv` and `pwritev` read and write at an offset without moving the file offset, as on macOS 11 and
later, which use their own. On 10.9, a transfer of several buffers over 1 MiB is not atomic: another
writer to the same range can interleave with it.

## Renaming without replacing

`renamex_np` and `renameatx_np` (10.12) rename without replacing on 10.9 too. With `RENAME_EXCL`, a new name that
already exists, even as a symbolic link to nothing or another hard link of the same file, fails the call with
`EEXIST`, and nothing moves; the one exception is the old name's own entry, below. With flags 0 they are `rename`
and `renameat`. `<stdio.h>` declares both, and `RENAME_SECLUDE`, `RENAME_SWAP` and `RENAME_EXCL`, as the 11.3 SDK
does. macOS 10.12 and later use their own.

On 10.9 they do less than on 10.12, and this is a declared deviation, not a defect: the 10.12 behaviour can't be had
on 10.9's kernel, which has no exclusive rename. Where they cannot do what 10.12 does, they refuse with an error
rather than guess, as Linux's `renameat2` refuses with `EINVAL` on a filesystem that lacks it. Above all,
`RENAME_EXCL` never removes or replaces a file it did not create, outside the windows at the end of this list:

- `RENAME_EXCL` links the new name to the file, then unlinks the old one. The link's `EEXIST` is the guarantee
  that nothing is replaced, and for a moment both names exist. Across volumes the link fails with `EXDEV`, as
  `rename` does.
- A new name that is the old name's own entry (the same path, or one that differs only in case or Unicode
  normalisation on a volume that ignores those) is renamed with `renameat`, as 10.12 does, when the file has one
  link and both names are spelled in one directory: the same directory part and, unless that is absolute, the
  same descriptor. Otherwise the call fails with `EEXIST`: with more links the entry can't be told from another
  hard link of the same file, where `renameat` would report a rename it did not make, and through two
  directories a directory between could change first; a refusal is safe, a false success isn't. 10.12's own
  call (measured on macOS 27.3, APFS) fails with `EEXIST` for another hard link and renames a case-only change
  of a file with two links.
- A new name ending in a slash names a directory: `EEXIST` if one is there, else the lookup's error (`ENOENT`,
  `ENOTDIR`), as 10.12 answers, and no link is made.
- An immutable or append-only file fails with `EPERM`, as 10.12's does. A directory or a symbolic link fails
  with `ENOTSUP`, unless it has one link and the new name is its own entry (a symbolic link can; a directory on
  HFS+ or APFS has two or more links, so gets `EEXIST`): 10.9's `link` follows a symbolic link, and links a directory its owner
  names on HFS+. So does a volume without hard links (FAT, SMB, some FUSE filesystems), whose `link` refuses
  with `EPERM` or `ENOTSUP`; an immutable or append-only new directory, which `link` refuses with `EPERM` too,
  gets `ENOTSUP` where 10.12 gives `EPERM`.
- After the link the new name is checked. If it can't be, the call fails with that error and both names remain.
  If it names another file, the call fails with `ENOTSUP` and touches nothing: either the old name became a
  symbolic link before the link, which followed it, so the new name stays a hard link to what that pointed at,
  or another process replaced the new name, and the two can't be told apart.
- Before the unlink the old name is checked again: gone, or another file, and the file has moved; the call
  succeeds and leaves the old name alone. Any other failure to check it fails the call with that error, and both
  names remain. If the unlink fails, the call fails with the unlink's error, and the new name is unlinked again
  only while it is still the file this call linked there; when it isn't, or that unlink fails too, both names
  remain.
- Every other flag, `RENAME_SWAP` and `RENAME_SECLUDE` among them, alone or with `RENAME_EXCL`, fails with
  `ENOTSUP`.
- Each step looks its names up again, and 10.9 has neither an unlink of a name only while it is a given file nor
  a rename that won't replace, so the checks narrow a race but don't close it. Another process's file can be
  lost in these windows: (b) the old name replaced between its last check and its unlink, which unlinks theirs;
  (c) after the old name's unlink failed, the new name replaced between the undo's check and its unlink, which
  unlinks theirs; (d) for the old name's own entry, the one directory both names are spelled in swapped, between
  the check and `renameat`, for one on a volume where the two names are separate entries, which replaces theirs.
  (a), the new name replaced after the link, is closed: the check after the link never unlinks. The same holds
  when a directory on a path moves, or the process changes its working directory, during the call (MacPorts'
  `*at` calls switch the calling thread's directory, and with two descriptors look one up by its path).

`tests/renamex-np-test.sh` holds each of these on 10.9, through both functions, and checks after every case that
no file but the old name was removed or changed; `tests/rename-excl-races-test.sh` makes each race happen at the
step it names, (b) and (c) among them.

## System directories

`sysdir_start_search_path_enumeration` and `sysdir_get_next_search_path_enumeration` (10.12), which `<sysdir.h>`
declares as the 11.3 SDK does, answer on 10.9 as its `NSStartSearchPathEnumeration` and
`NSGetNextSearchPathEnumeration` do: 10.12 renamed those, keeping every directory and domain value.
`tests/sysdir-test.sh` compares the two on 10.9 for every directory and every combination of domains.

## Waiting with pselect

10.9's `pselect` sets the signal mask, calls `select`, then restores the mask, as three steps, so a signal
it unblocks that is already pending, or arrives before `select` starts, runs its handler and the wait then
sleeps on. Recaulk's `pselect`, all five of 10.9's symbols for it, never loses such a signal: it returns
`EINTR`, the handler run, as an atomic `pselect` does. Each thread keeps a kqueue that records every signal
posted to the process, from when the image loads (the main thread), the fork (a child) or its first wait
(any other thread); 10.11 and later use their own atomic `pselect`.

Limits on 10.9: a signal handled outside any wait can end the thread's next wait at once with `EINTR`; a
signal sent to one thread (`pthread_kill`) is no better covered than by 10.9's own; one that another
thread handles can end the wait with `EINTR`; one under way as a thread's first wait begins (the main thread's too, in a program linking
`librecaulk.a`: `libRecaulkSystem.dylib` registers it as it loads), or as a fork's child registers its
kqueue, is not seen; and a signal can end a wait a moment before its handler
runs, which it then does as the caller next unblocks it. xnu tells the kqueue of a signal before it picks
the thread that takes it, so in a program with other threads a wait that signal ends stays one it can be
delivered to for up to 10 ms more (ending as the handler runs); a signal xnu picks a thread for later than
that, with every other thread blocking it, waits on the first thread until that one unblocks it. Where no kqueue can be had (descriptors or
memory exhausted), a wait falls back to 10.9's own `pselect` rather than fail. A program may close the
kqueue's descriptor, as sshd's `closefrom` does: the next wait notices and registers another. Callers
already loop on `EINTR`. `librecaulk.a` must come before libSystem in the link, as clang
puts it; after libSystem, libSystem's `pselect` binds instead.

## Closing a socket

`close` and `dup2` never hang on a socket another thread is entering a `read`, `accept` or `recv` on.
10.9's can wait for seconds, or for ever: closing a descriptor in use wakes its users and waits for them to
leave, and a thread that took the descriptor but had not yet gone to sleep misses that wakeup. Its kernel
looks again only when some other descriptor in the process is released. So while a close or `dup2` of a socket
is under way, Recaulk keeps a helper thread releasing a descriptor of its own (it makes and closes a kqueue)
every 200 microseconds after the first millisecond, and after a second every 10 ms, until the close returns.
The helper starts at the first such close, which should not be one in a signal handler. Any other descriptor
costs one `fstat`. This applies on every macOS: macOS 11's `accept` has the same window.

No header renames `close`, `dup2` or `kevent` (a macro named `close` would rename C++'s `stream.close()`, and
one named `kevent` would rename `struct kevent`), so a program reaches Recaulk's by link order: `librecaulk.a`
ahead of libSystem, as clang22 links. `tests/socket-close-race.sh` and `tests/kqueue-close-race.sh` hold both
products to this. So nearly every program clang22 links carries these fixes, since nearly every program calls
`close`. The same is true of MacPorts' `sysconf`.

`kevent`, `kevent64`, `close`, `close$NOCANCEL` and `dup2` also cooperate to avoid XNU 10.9/10.10's
`KN_STAYQUEUED | KN_DROPPING` spinlock-timeout panic when closing a kqueue-registered character device
(such as a PTY from `/dev/ptmx`) while another thread polls the same kqueue. On kernels older than 10.11
(`xnu-3247`), Recaulk records `EV_ADD` registrations (`EVFILT_READ` / `EVFILT_WRITE`) on `S_ISCHR` descriptors
in a shared cross-image block (`RECAULK_SHARE_KQUEUE_CLOSE`, version 1) and issues `EV_DELETE` (with
`nevents = 0`, matching `kevent` vs `kevent64`) before `close` or `dup2` enters `knote_fdclose`. Because
`EV_DELETE` sets `KN_DISABLED | KN_DROPPING` atomically under `kqlock(kq)`, `kqueue_process` skips the
dropping knote cleanly and never livelocks—protecting applications even on systems without
`RecaulkKernelFixes.kext`. `tests/kqueue-close-race.sh` holds both products to this.

## Floating point

`fma` and `fmal` round `a*b+c` once, in the current rounding mode, as C requires; 10.9's do not.
Its `fma` gets the sign wrong when the product and the addend nearly cancel (`fma(1+ε, ε-1, 1)` is
`-ε²`, not `ε²`), and its `fmal` misrounds in the directed modes and near the denormals, overflows
whenever the product alone would, and loses products too small to be a denormal. `truncl` keeps the
sign of a zero result: 10.9's, given a value between -1 and 1, takes the sign of its zero from whatever
its caller left in a register, so `truncl(-0.5)` can be `+0` and `truncl(0.5)` `-0`. `fmaf`, `trunc` and
`truncf` are 10.9's own, which are right.

Recaulk's three are used on every macOS, not only 10.9: Apple's published Libm source ends with 10.9's,
and no later x86_64 macOS has been tested, so no version is known to be right. `fma` uses the CPU's FMA
instruction, one correct rounding by definition, wherever the CPU has it and the OS saves the AVX state
it needs; elsewhere, 10.9's own Macs among them, it computes in software. `fmal` and `truncl` compute in
software everywhere. `fma` and `fmal` raise inexact, underflow (a tiny result, judged after rounding, as
x86 does), overflow and invalid as IEEE 754 does; `truncl` raises nothing.

`fma`'s choice between the two is the only CPU dispatch in Recaulk: a `cpuid` and `xgetbv` probe and one FMA
instruction. A program that must contain none of those, such as an emulator that patches the instructions it
finds, can compile with `-DRECAULK_NO_CPU_DISPATCH`. Then `<math.h>` names `fma`'s software path directly, and
the program links only that path, correctly rounded and on any CPU, never the probe or the instruction.
`tests/libm-fixes-test.sh` checks that such a program carries none of them and gets every result right.

## Compiler builtins

`__extendhfsf2` and `__truncsfhf2`, which clang calls to widen and narrow a `_Float16`, convert exactly,
rounding to nearest, ties to even. They are compiler-rt's, which 10.9's libSystem predates. Recaulk's are
weak and not forwarded, so a program that brings its own compiler-rt (Zig's `compiler_rt.c.o`) links with
`librecaulk.a` in either order, and its own win.

## Queue assertions

`dispatch_assert_queue`, as the `dispatch_assert_queue$V2` a modern SDK binds (Swift's
`MainActor.assumeIsolated` and `preconditionIsolated` call it), is the system's on 10.12 and later. On
10.9 to 10.11 Recaulk's returns when the calling thread is running a block for the queue or for a queue
that targets it, and for the main queue whenever it is called on the main thread. It traps, with
libdispatch's message, only when the thread is provably off the queue:

- a thread other than the main thread that is running no dispatch block at all (a thread of its own); or
- the queue is the main queue, the thread is not the main thread, and the main thread is still running,
  so the main queue can only run there.

Everywhere else it returns. 10.9's libdispatch shows a thread only the innermost queue it is running a
block for. The queue that called `dispatch_sync` or `dispatch_apply` is hidden, and the newer system counts
it as one the thread is on. So a thread running a block for some other queue may still be on the asserted
one, and Recaulk returns rather than trap falsely. That covers:

- the main thread asserting any queue but the main queue, inside a main-queue block or outside any block:
  10.9 reports the main queue as the main thread's current queue in both, so it cannot tell either from a
  main-queue block running inside a `dispatch_sync` to the asserted queue;
- any other thread asserting a queue while it runs a block of an unrelated queue;
- asserting the main queue off the main thread once `dispatch_main` has ended the main thread.

10.12 and later trap in each of these when the thread is in fact off the queue. To see a queue's place in a
thread's queues, Recaulk sets one queue-specific value of its own on each queue it is asked about and on
the default overcommit root queue.

## Dispatch on 10.9

The libdispatch calls 10.10 to 10.12 added, as Recaulk gives them on 10.9 (the system's own on a later macOS):

- `dispatch_get_global_queue` given a QoS class returns the global queue of the priority 10.10's `queue.h` pairs it
  with: user-interactive and user-initiated the high-priority queue, default the default one, utility the
  low-priority one, background the background one. 10.9's returns NULL for a class. It is a fix to a function 10.9
  has (see "Fixes to functions 10.9 has"): `<dispatch/dispatch.h>` binds a program built from source to it by asm
  label, whatever its link order, and `libRecaulkSystem.dylib` exports it for a program relinked onto it.
- `DISPATCH_APPLY_AUTO` (10.12) names the default-priority global queue, since 10.9's `dispatch_apply` needs a
  real queue; 10.12's chooses one by the caller's QoS. `dispatch_queue_global_t` (10.12) is `dispatch_queue_t`.
  Both are header-only.
- `dispatch_queue_attr_make_initially_inactive` gives an attribute with which `dispatch_queue_create` (and
  `dispatch_queue_create_with_target`, `dispatch_workloop_create_inactive`) creates the queue suspended.
  The attribute is an Objective-C object, as the system's are, so Swift and ARC code can retain and release it.
  It is a dispatch object every copy of Recaulk in the process shares. Recaulk makes no class for it, so Drydock's
  strict guard has nothing it cannot model; attributes from earlier Recaulks are still honoured.
  `dispatch_activate` starts such a queue, and a source, once; a second call, or a call on any other object,
  does nothing, as on 10.12. A `dispatch_resume` of such a queue or source is its activation, so a
  `dispatch_activate` after it does nothing too. A source suspended and resumed before it ever started counts as
  started: 10.9 cannot tell the two apart. `dispatch_queue_create` and `dispatch_resume` are fixes to functions
  10.9 has, bound as `dispatch_get_global_queue` is.
- `dispatch_queue_create_with_target` sets the target queue it is given.
- `dispatch_queue_attr_make_with_qos_class` keeps the class and relative priority on the attribute, with its
  inactivity and concurrency in either order, and `dispatch_queue_get_qos_class` reports them for a queue made from
  it; any other queue reports `QOS_CLASS_UNSPECIFIED` and 0. On 10.9 the class schedules nothing: 10.9 has none.
  On 10.10 and 10.11, where the system has QoS but not inactivity, `dispatch_queue_attr_make_with_qos_class` is
  Recaulk's, applying the system's to the attribute the queue is made from, so each keeps what the other set.
  Recaulk's attributes are interned: the same settings give the same object, in every copy of Recaulk.
- `dispatch_queue_attr_make_with_autorelease_frequency` returns the attribute it is given: 10.9's queues drain no
  autorelease pool of their own.
- `dispatch_assert_queue_not` traps, with libdispatch's message, only where the thread is provably on the queue
  (running a block for it or for a queue that targets it, or on the main thread for the main queue), and returns
  where 10.9 cannot tell, the converse of `dispatch_assert_queue` (see "Queue assertions").
- `dispatch_assert_queue_barrier` is `dispatch_assert_queue`: 10.9 cannot tell a barrier block of a concurrent
  queue from any other.
- `dispatch_block_wait` and `dispatch_block_notify` work on a block `dispatch_block_create` made: a wait returns 0
  once the block has finished and non-zero when its timeout passes first; a notification is submitted once it has
  finished, at once if it already has. A cancelled block that has not begun does nothing when it runs, and
  finishes then. A block released without running never notifies, as with libdispatch.
- A block's cancelled and finished state is shared by every copy of Recaulk in the process -- a program's own and
  one a library such as Swift's Dispatch links -- from release 20261120 on: a copy from before then sees only
  the blocks it made.

`<dispatch/dispatch.h>` declares them, `dispatch_queue_create_with_target` and the assertions with the `$V2` labels
the 11.3 SDK gives them, and `dispatch_block_flags_t` as its flag enum.

## Swift's Dispatch

Swift's Dispatch overlay wants dispatch's objects as classes (`DispatchQueue`, `DispatchGroup` and the rest), and
the 10.9 SDK declares them as protocol types. So under `__swift__` (Swift's importer, never C or Objective-C),
`<dispatch/dispatch.h>` declares them as the 11.3 SDK does under `OS_OBJECT_SWIFT3`: `OS_object : NSObject`,
`OS_dispatch_object : OS_object`, each dispatch type a subclass of `OS_dispatch_object` except `OS_dispatch_data`,
an `NSObject`. They are `objc_runtime_visible` declarations of the classes 10.9's libdispatch already registers,
whose ancestry matches (`tests/dispatch-swift-classes.sh` checks it on 10.9); nothing new is defined.
`dispatch_retain` and `dispatch_release` stay functions, as 11.3 has them for Swift. The source class adopts
11.3's per-type protocols (`OS_dispatch_source_timer` and the rest) in the declarations only: 10.9's runtime has
none of them, so in Swift a static upcast to `DispatchSourceTimer` works and a dynamic `as?` does not.

With a newer SDK, which declares the classes itself, nothing is added.

## The kernel back-fill kext

`RecaulkKPI.kext` (`dev.mavergreen.recaulk.kpi`) is a library kext for 10.9. It supplies the 7 kernel
functions macFUSE 5.5.0's kext imports and 10.9's public KPIs lack:

- `__memcpy_chk` and `__strncpy_chk`: panic when the copy is longer than its destination, as macOS 12 does.
- `ubc_upl_map_range`, `buf_map_range` and `buf_unmap_range`, over 10.9's `ubc_upl_map`, `buf_map` and
  `buf_unmap`. Each returns the address of the same byte as on macOS 12. Two deviations: `ubc_upl_map_range` maps
  the whole UPL, ignoring `size`, and always maps it read-write, ignoring `prot`.
- `vfs_get_notify_attributes`, reimplemented.
- `vnode_notify`. 10.9's kernel has it, but exports it only to Apple's kexts. Recaulk's forwards to the
  kernel's own function. On its first call, once root is mounted, a kernel thread of its own finds that function
  in `/mach_kernel`'s symbol table, so the caller's sandbox or chroot cannot decide the outcome. It accepts the result only when three other symbols agree on the KASLR slide, and the running
  kernel's UUID matches the file's. If any check fails, it delivers nothing and returns 0, so kqueue and
  FSEvents see no change.

It also supplies one vnode-operation wrapper, for a consumer's kext to reach through Drydock's
`vnodeop wrap _vnop_getattr_desc _recaulk_vnop_getattr_root_parentid`, which wraps every
table's getattr entry (vnode, biglock, spec and fifo), so the wrapper passes every vnode but a root through:

- `int recaulk_vnop_getattr_root_parentid(struct vnop_getattr_args *ap, int (*next)(struct vnop_getattr_args *))`
  calls `next`, the kext's own getattr. When that succeeds on a volume's root, and the caller asked for
  `va_parentid` but `next` left it out, it reports 1, as HFS+ does. Anything else is left as `next` returned it.
  macFUSE 5.5.0 never reports a root's parent, and 10.9's `getattrlist` then fails `ATTR_CMN_PAROBJID` with
  `EINVAL`, so a Finder copy onto the volume fails with error -50 (measured by linuxfs on 10.9 on 2026-12-21, in
  its `finder-copy-fix-design.md`).
  1 is also what macFUSE reports as the parent of the root's children. Where the root's own object ID is 1
  (linuxfs measured that on btrfs; ext4's root is 2), the root is reported as its own parent.

Its log lines, through the kernel's `printf`, begin `RecaulkKPI: `. A consumer may test for them:

- `vnode_notify: forwarding to kernel ...` once the first call has resolved the kernel's function;
- `vnode_notify: FALLBACK, delivering nothing (<reason>, error <n>)` when it could not;
- `not starting: this kernel is Darwin <n> ...` on anything but 10.9.

The kext starts only on Darwin 13 (10.9). Elsewhere it refuses to start, because macOS 12 and later export these
functions themselves. `debug.recaulk_kpi.vnode_notify_forwarded` counts forwarded calls.

What a consumer relies on is the bundle id, `OSBundleCompatibleVersion` 1.0.0 (kept while every exported
signature holds) and its dependence only on `com.apple.kpi.bsd`, `com.apple.kpi.libkern` and `com.apple.kpi.mach` 13.0.0. `CFBundleVersion`
is the release, as `YYMM.DD.N`: `OSKext` parses at most 4, 2 and 2 digits, and that order matches the releases'. A consumer that needs a name added
after 1.0.0, such as the getattr wrapper, names the `CFBundleVersion` of the release that added it in its
`OSBundleLibraries`, so an older RecaulkKPI fails the dependency check instead of half-loading it.

Recaulk's pkg installs it at `/Library/Extensions/RecaulkKPI.kext`, root:wheel, and its postinstall runs
`kextcache -system-caches` on the boot volume, so a consumer's first load is immediate. Uninstalling Recaulk
removes it; a kext that depends on it then fails to load.

`sh build/build-kext.sh OUT` compiles it with clang22 and links it on any host. The kernel's loader on 10.9
accepts only `MH_KEXT_BUNDLE`, which needs ld64's `-kext`: clang22's lld writes no such file. So the link uses
Mavergreen cctools' ld64, pinned in `components/cctools/version` and fetched into `OUT/tools`; `RECAULK_KEXT_LD`
names another. Two builds are byte-identical, `LC_UUID` included.

## The kernel-fixes kext

`RecaulkKernelFixes.kext` (`dev.mavergreen.recaulk.kernelfixes`) fixes panics in the 10.9.5 kernel. It fixes
exactly one kernel, 13F1911 (xnu-2422.115.15, `LC_UUID` 8926E512-6714-34FC-B27C-6AE90EB51D5E), the last 10.9.5
security update. On any other 10.9 kernel it applies nothing and logs `no fixes for this kernel (UUID <hex>)`.
On any other Darwin it refuses to start.

It finds each site through `/mach_kernel`'s symbol table, read on a kernel thread of its own. It trusts the
result only when the live addresses of `printf` and `panic` agree on the KASLR slide and the running kernel's
UUID matches the file's. It writes only over the bytes it expects, with every CPU parked in a rendezvous, and
`CR0.WP` lifted only for the write.

### Its fixes

- **`user_attach_trigger`**: initial `EV_ADD` with `NOTE_TRIGGER` for `EVFILT_USER` returns success but
  loses the wake. The kernel saves input flags in `kn_sfflags`, then attach reads the cleared
  `kn_fflags`. A one-byte field displacement correction reads the saved flags. The complete 32-byte
  attach function and existing kernel UUID are guarded; delivery and locking are unchanged.
  [Source, exact offline address proof and acceptance cases](docs/EVFILT_USER.md).

- **`kqueue_scan_restart`**: `kqueue_scan_continue` panics `invalid wait_result (3)` when a `kevent` wait ends
  `THREAD_RESTART` (`bsd/kern/kern_event.c`, line 2167 in 13F1911). Chromium Legacy's helpers hit it
  (blueboxd/chromium-legacy#44). The fix returns `EBADF` instead, as 10.12 and later do. The program that called
  `kevent` sees `EBADF` and must cope with it: Chromium treats it as fatal, so the helper exits where the kernel
  used to panic (blueboxd/chromium-legacy#44, comment 1066959291). This fix is ported from Wowfunhappy's KQueueScanContinuePatch,
  made with krackers and declared CC-0 (gist 8212f5bea4c601ac9a6297789f232321, comment 6488041). With
  `wait_result_prepost` applied it should never fire, so it is a backstop: where the kernel would have panicked it
  prints the panic's own message, `"kqueue_scan_continue: - invalid wait_result (3)"@...kern_event.c:2167` (with no
  newline, so the system log joins it to the line after), and returns `EBADF`. His kext's silent replacement counts
  as this fix already applied.
- **`wait_result_prepost`**: the cause of that panic. `wait_queue_assert_wait64_locked` returns `THREAD_AWAKENED`
  for a wait queue set that already has a post, without storing it in the thread's `wait_result`
  (`osfmk/kern/wait_queue.c`, line 1199). `kqueue_scan` ignores the return and blocks; `thread_block`, finding
  the thread still runnable, runs `kqueue_scan_continue` with whatever the thread's previous wait left there. A
  leftover `THREAD_RESTART` (a Mach receive on a port another thread destroyed) is the panic above; a leftover
  `THREAD_TIMED_OUT` makes a `kevent` with no timeout return 0 events, and `THREAD_INTERRUPTED` makes it fail
  `EINTR`, with no signal. It takes a kqueue watching a Mach port set (`EVFILT_MACHPORT`) whose message lands
  while `kevent` is between its scan and its wait. The fix stores `THREAD_AWAKENED` before returning it, as 10.10
  does (xnu-2782.1.97). The function has no symbol, so the site is `_wait_queue_set_unlink_one+0x13e`; the 43
  bytes it rewrites test the same bits, in one comparison, to make room for the store. Found by Wowfunhappy and
  krackers (gist 8212f5bea4c601ac9a6297789f232321, comment 6490893). `tests/kfix-wait-result-kit.sh` builds the
  kit that proves it on a disposable guest: the bug reproduced without the fix, the panic turned to `EBADF` by
  the backstop alone, and neither with both. Its silent race needs no privileges: on a 12-core 10.9.5 Mac with
  only the backstop, about 25 of 14,600 untimed `kevent`s in 20 seconds returned 0 events.
- **`signal_target_exit`**: `psignal_internal` picks a thread to signal without a reference, then calls
  `thread_abort_safely` on it (`bsd/kern/kern_sig.c`). If the thread exits and is freed in between, the
  kernel panics `trying to interlock destroyed mutex`. It takes a thread asleep in the kernel, picked for a
  signal (say, a child's `SIGCHLD`) just as another thread's `exit` tears the process down; Go programs such as
  `docker`, run often, hit it every few days. The fix makes an exiting thread wait out any signal in
  flight to its process before its state is torn down. It hooks the one call to `uthread_cleanup` in
  `thread_terminate_self`: the call is retargeted, in one store, to a jump placed in the unused padding before
  `timer_call_init`. A thread in `vfork`, the one its child's signals pick, also waits out the child's. If
  DTrace's fbt could mistake a byte of that jump for a function return, which depends on where the kext lands,
  it refuses with a reason, and loading it again places it elsewhere.
- **`kqueue_stayqueued_drop`**: closing or `dup2`ing a kqueue-registered character device (notably a PTY from
  `/dev/ptmx`, whose `filt_specattach` calls `knote_markstayqueued` to set `KN_STAYQUEUED`) without first
  issuing `EV_DELETE` (as Go's runtime netpoller does) runs `knote_fdclose` -> `kqlock2knotedrop`, setting
  `KN_DROPPING` under `kqlock` without clearing `KN_STAYQUEUED` or setting `KN_DISABLED`. A concurrent
  `kevent()` -> `kqueue_scan` -> `knote_process` tests only `KN_DISABLED`, skips dequeueing because
  `KN_STAYQUEUED` is set while rewriting `kn_status`, sees `KN_DROPPING` in `kqlock2knoteuse`, returns
  `EJUSTRETURN` with `kqlock` still held, and spins forever on the same knote until `knote_drop` hits the
  12-second `Spinlock acquisition timed out` panic. Meanwhile `filt_specdetach` runs without `kqlock` and
  clears `KN_STAYQUEUED` with an unlocked non-atomic byte write (`andb`), racing with `kqlock`-protected
  `kn_status` updates (including `KN_USEWAIT` and `knote_process`'s store), and any knote that reaches
  `knote_drop` with `KN_STAYQUEUED` still set skips dequeueing before being freed (use-after-free). The fix
  rewrites 6 bytes across three coupled `13F1911` sites in a single `mp_rendezvous_no_intrs` rendezvous (after
  checking all three guarded windows, so no CPU can observe `filt_specdetach` without `knote_drop`'s
  unconditional dequeue): `knote_drop` (`_kqueue_dealloc+0x32a`, 1 byte) tests `KN_QUEUED` instead of
  `KN_STAYQUEUED | KN_QUEUED` so every queued knote is dequeued before free; `knote_process`
  (`_kqueue_scan+0x250`, 1 byte) tests `KN_DISABLED | KN_DROPPING` instead of `KN_DISABLED` alone so dropping
  knotes take the existing `inprocess` fast path without rewriting `kn_status`; and `filt_specdetach`
  (`_spec_kqfilter+0x15da`, 4 bytes, reached via `_spec_filtops`'s `f_detach`) `nop`s out the unlocked `andb`
  because every `f_detach` caller enters `knote_drop` under `kqlock` immediately afterward. This also covers
  `EVFILT_MACHPORT`, `EV_ONESHOT` with `f_touch` (`!f_isfd`) livelocks in `knote_process`, and `f_attach`
  failure drop races (Apple fixed the root cause in OS X 10.11, `xnu-3247.1.106`). XNU 10.9's pre-existing
  `kqueue_select` quirk (omitting `kn->kn_tq = &inprocessq` when `select()` or `poll()` watches a kqueue fd
  itself) is unchanged, and `src/backfills/kqueue_close.c` (see Closing a socket) remains active for
  machines without the kext.

### Reading and controlling it

Its log lines begin `RecaulkKernelFixes: `:

- `<fix>: applied`;
- `<fix>: already applied (by another kext)`;
- `<fix>: refused (<reason>)`, including `refused (its writes share kernel text with <other fix>)` when a fix would
  write over, or in the same 64-byte cache line as, kernel text an earlier fix wrote or found already patched;
- `<fix>: disabled (boot-arg)`;
- `no fixes for this kernel (UUID <hex>)`;
- `not starting: this kernel is Darwin <n> ...`.

`sysctl debug.recaulk_kfix.<fix>` reports each fix (`kqueue_scan_restart`, `wait_result_prepost`,
`signal_target_exit`, `user_attach_trigger`, `kqueue_stayqueued_drop`): 0 not applied, 1 applied, and 2 applied by another kext (`user_attach_trigger` and `kqueue_stayqueued_drop` also recognize their corrected bytes).

`sysctl debug.recaulk_kfix_why` lists every fix with its last log line's words, such as `applied` or `refused (...)`,
so one command says what each fix did and why; `debug.recaulk_kfix_why.<fix>` reads one.

The boot-arg `recaulk_kfix=0` turns every fix off. `recaulk_kfix=-<fix>[,-<fix>]` turns off the fixes named.
A Safe Boot (hold Shift) never loads it, and if something loads it anyway it applies nothing.

Once it has applied a fix it refuses to unload, because the kernel's patched code depends on it. Uninstalling
Recaulk removes it, and the kernel is unpatched at the next boot.

### Installation

Recaulk's pkg installs it at `/Library/Extensions/RecaulkKernelFixes.kext`. The LaunchDaemon
`dev.mavergreen.recaulk.kernelfixes` loads it at every boot, except a Safe Boot. On the boot volume the
postinstall loads that daemon at once. The postinstall also retires Wowfunhappy's KQueueScanContinuePatch: it
unloads `wowfunhappy.KQueueScanContinuePatch-loader` and removes that daemon and
`/Library/Extensions/KQueueScanContinuePatch.kext`. A kernel his kext already patched stays patched until
reboot, and RecaulkKernelFixes reports that fix as state 2 meanwhile.

10.9 loads an unsigned kext from `/Library/Extensions` only when its bundle id is in `OSKextSigExceptionList`, in
`/System/Library/Extensions/AppleKextExcludeList.kext/Contents/Info.plist`. Otherwise kextd logs `invalid
signature ... will not load`, unless the Mac boots with `kext-dev-mode=1`. So the package declares
`dev.mavergreen.recaulk.kernelfixes` with shipyard's `stage_product.sh --boot-kext`: shipyard's postinstall adds it
there at the installed version and restarts kextd so it reads the list again, and uninstalling Recaulk removes the
entry. This is Wowfunhappy's mechanism (gist ee66f57e5e7a04e42a7a5e2b98a10874).

`KEXT_SRC=src/kfix KEXT_NAME=RecaulkKernelFixes sh build/build-kext.sh OUT` builds it like RecaulkKPI.
`tests/kfix-engine-test.sh` checks the engine on synthetic bytes, and on 13F1911 checks the pinned sites in
`/mach_kernel` by reading the file. `tests/kfix-runtime-test.sh` loads the kext on the disposable 10.9.5 guest
only. There it checks that all five fixes apply, `kevent` still works, `tests/c/kfix_stayqueued_drop.c`
(linking stock `libSystem` directly, without Recaulk's userspace `close`/`kevent` shim) survives concurrent
PTY `EV_ADD | EV_CLEAR`, `EV_ONESHOT`, and `EV_ADD`/`close` stress without `EV_DELETE` on two or more CPUs
with post-stress pipe delivery intact, and the kext refuses to unload. For
`signal_target_exit` it loads a test-only kext, `tests/kext/widen`, that delays the abort 5 ms, then classifies the
thread it would abort and skips the abort if that thread is already freed; `tests/c/kfix_exit_race.c`, the race's minimal shape, then makes 200 such
picks. Unfixed, most picked threads are already freed (182 of 200 on 13F1911); fixed, none are. It needs two or more CPUs: on one,
the exiting thread is never freed in the window, so an unfixed kernel would pass too. In its mode 1 the
widener calls through, and an unfixed kernel panics within seconds, the same panic as the field's; that check
is run by hand, never in CI. `RECAULK_KFIX_ROUND=foreign`, on a fresh boot, also
checks that a kernel with another UUID gets no fixes, and that the kext stands down after Wowfunhappy's kext.

## Licences

Recaulk's own code is under the ISC licence in `LICENSE`. Some MacPorts members of `librecaulk.a` are
built from Apple sources under the Apple Public Source License 2.0, whose section 2.3 asks object code
to say, in the code itself, where its source is. Each such member carries that notice as a string in
the section `__TEXT,__recaulk_apsl`, under a local symbol, `_recaulk_apsl_notice`. Nothing exports
it, and `-dead_strip` keeps it whenever the member is linked. `libRecaulkSystem.dylib` carries every
member's notice. MacPorts' sources stay unmodified: the build compiles those members a second time,
with a header holding the notice. A member is Apple-derived when anything clang22 reads to compile it,
other than the SDK and the compiler's own headers, carries Apple's licence mark. Any such licence other
than APSL 2.0, or a file the build cannot read, stops the build until its notice is decided.
`build/apsl-declaration-only.txt` exempts MacPorts headers that hold declarations only, each at the
sha256 it was reviewed at, so a changed one counts again.

`share/recaulk/notices.tsv` lists the notices, one tab-separated line per artifact and member:
artifact (`librecaulk.a` or `libRecaulkSystem.dylib`), member, licence, the Apple-licensed files,
their Apple copyright lines (not their other authors'), those files' URLs at the pinned MacPorts commit, and the notice text. Lines
starting `#` are comments. Each release attaches the same file as `recaulk-notices.tsv`. A consumer
that links `librecaulk.a` can take the members its link pulls in (ld64's `-why_load`, or the
`__recaulk_apsl` strings in its output) and assemble its own NOTICE from those lines.

`src/kfix/kqueue_scan_restart.c` is ported from Wowfunhappy's KQueueScanContinuePatch, which he declared CC-0
(`src/kfix/NOTICE.md`). `tests/kext/wowfunhappy/` holds an unchanged copy of it, which the guest test builds.

## SDK declaration metadata

`share/sdk-metadata/recipes.json` is data, not code: recipes that let an Objective-C target built
against the pinned 10.9 SDK see declarations a later SDK added, without changing the SDK. Recaulk owns
what each recipe means; shipyard's `MavericksSDKMetadata.cmake` checks a recipe against the SDK's bytes,
writes the edited headers to a scratch overlay, and opts one target into it; `recaulk-materialize` (below) does
the same without CMake. Nothing here is linked.

The file is one JSON object, schema 1:

- `schema` (`1`), `sdk` (`MacOSX10.9`) and `sdk_archive_sha256`, the SHA-256 of the SDK archive the
  recipes were written against.
- `recipes`, each with a unique `id` (lowercase letters, digits, `.` and `-`; a changed recipe takes a new
  id), the SDK-relative `header` and its exact `sha256`, `aliases` (other SDK-relative paths that reach the
  same header, such as a framework's `Headers` link) and `replacements`, `{old, new}` pairs of literal text.
  Each `old` must occur exactly once in the header; shipyard refuses the recipe otherwise.

`foundation-array-generics-v1` gives `NSArray` and `NSMutableArray` their lightweight generic
parameters, so `NSArray<NSString *> *` compiles against the 10.9 SDK. It adds no method signatures and
no other classes. The other Foundation recipes do the same, one header each, with the type parameters
the 10.11 SDK declares:

- `foundation-dictionary-generics-v1`: `NSDictionary<KeyType, ObjectType>` and `NSMutableDictionary`;
- `foundation-set-generics-v1`: `NSSet`, `NSMutableSet` and `NSCountedSet`;
- `foundation-orderedset-generics-v1`: `NSOrderedSet` and `NSMutableOrderedSet`;
- `foundation-maptable-generics-v1`: `NSMapTable<KeyType, ObjectType>`;
- `foundation-enumerator-generics-v1`: `NSEnumerator`;
- `foundation-directoryenumerator-generics-v1`: `NSDirectoryEnumerator` (with the enumerator recipe).

`foundation-objcruntime-macros-v1` defines, where the SDK does not, `NS_DESIGNATED_INITIALIZER` and
`NS_ASSUME_NONNULL_BEGIN`/`END` as the 10.10 and 10.11 SDKs do. These are compile-time annotations: the
compiler checks with them and emits the same code.

`foundation-objcruntime-macros-v2` is v1 plus the annotations the 10.11 to 10.13 SDKs added to the same header:
`NS_NOESCAPE`, `NS_SWIFT_NAME`, `NS_SWIFT_UNAVAILABLE`, `NS_REFINED_FOR_SWIFT`, `NS_SWIFT_NOTHROW`, and
`NS_STRING_ENUM`, `NS_EXTENSIBLE_STRING_ENUM`, `NS_TYPED_ENUM` and `NS_TYPED_EXTENSIBLE_ENUM`, each the attribute
those SDKs use where clang has it. A target selects one or the other.

`corefoundation-availability-v1` adds the availability spellings later SDKs use, as attributes clang checks
the same way: `__NSi_` and `__NSd_` for 10.10 to 10.15 and their point releases (behind
`NS_AVAILABLE_MAC`, `NS_CLASS_AVAILABLE`, `NS_ENUM_AVAILABLE_MAC` and `NS_DEPRECATED_MAC`), and
`API_AVAILABLE`, `API_UNAVAILABLE`, `API_DEPRECATED` and `API_DEPRECATED_WITH_REPLACEMENT` for up to six
platforms each. Like the SDK's own, they make a use of something newer than the deployment target a warning
(`-Wunguarded-availability`) and its reference weak; they supply nothing at run time. A file that includes
`<os/availability.h>` itself still finds no such header on 10.9's SDK.

`foundation-array-generics-v2` is `foundation-array-generics-v1` plus element-typed `objectAtIndex:`,
`firstObject`, `lastObject` and subscripting, as the 10.11 SDK declares them, so `array.lastObject.name`
compiles. It edits the same header, so a target selects one or the other.

The AppKit recipes re-declare as properties the accessors the 10.10 SDK turned into properties
(`NSView.hidden`, `NSControl.enabled` and `continuous`, `NSCell.highlighted`, `NSTextField.editable`,
`bordered` and `selectable`, `NSWindowController.windowLoaded`). Each uses the 10.9 method as its getter,
so the code compiled is the same. They also add the newer names of existing constants and types
(`NSTextAlignmentRight`, `NSRectEdgeMinY`, `NSWindowStyleMask`) and the `NSSearchFieldDelegate`
protocol.

The 10.12 SDK renamed many AppKit constants; these recipes add the new names with the 10.9 values, so the
code compiled is the same:

- `appkit-event-v2`: `appkit-event-stage-v1` plus `NSEventType*`, `NSEventMask*` (with `NSEventMaskAny`),
  `NSEventModifierFlags` and `NSEventModifierFlag*`;
- `appkit-event-v4`: `appkit-event-v2` plus `NSPointingDeviceType*`, the typedef `NSEventButtonMask`
  (`NSUInteger`) with `NSEventButtonMaskPen*`, and the typedef `NSEventSubtype` (`short`, as 10.9's
  `-[NSEvent subtype]` returns) with `NSEventSubtypeMouseEvent`, `NSEventSubtypeTabletPoint` and
  `NSEventSubtypeTabletProximity`; `appkit-event-v5`, the `swift-appkit` profile's, is it with that profile's
  declarations, so a target that selected `appkit-event-v3` moves to v5;
- `appkit-window-v2`: `appkit-window-v1` plus `NSWindowStyleMask*`, including the panel masks, and
  `NSWindowTabbingMode` with `tabbingMode` at its 10.12 availability (a caller checks
  `respondsToSelector:@selector(setTabbingMode:)` first);
- `appkit-window-v3`: `appkit-window-v2` plus `NSWindowCollectionBehaviorFullScreenNone` (`1 << 9`), which
  later SDKs give 10.7 and 10.9's omits;
- `appkit-window-v4`: `appkit-window-v3` plus the 10.12 typedef `NSWindowLevel` (`NSInteger`), `isVisible`
  as `@property (readonly, getter=isVisible) BOOL visible`, and `sheetParent` as a readonly property (`assign`,
  where 11.3 says `weak`, since 10.9 consumers build without ARC);
- `appkit-window-v7`: `appkit-window-v4` plus `contentLayoutRect` at its 10.10 availability; 10.9 has no such
  method, so a caller checks `respondsToSelector:@selector(contentLayoutRect)` first. `appkit-window-v8`, the
  `swift-appkit` profile's, is it with that profile's declarations, so a target that selected `appkit-window-v6`
  moves to v8;
- `appkit-alert-v2`: `appkit-alert-style-v1` plus `-[NSAlert window]` typed `NSWindow *`, so `[sender window]` on
  an `id` is an `NSWindow`;
- `appkit-textattachment-v1`: 10.11's `NSTextAttachment` `image` property, marked 10.11, so each use needs a
  guard; 10.9 has no such accessor;
- `appkit-tabview-v1`: `tabViewItems` as 10.11's `NSArray<__kindof NSTabViewItem *>` property; select it with
  `foundation-array-v3` (or the `swift-foundation` profile), which makes `NSArray` generic;
- `appkit-application-v1`: `NSApp` typed `NSApplication *`, as later SDKs type it, so `NSApp.keyWindow` compiles;
- `appkit-tabviewitem-v1`: `-[NSTabViewItem view]` typed `NSView *`;
- `appkit-nib-v1`: the 10.12 typedef `NSNibName` (`NSString *`);
- `appkit-pasteboard-v1`: the typedef `NSPasteboardType` (`NSString *`, an extensible string enum); 10.9's type
  constants keep their `NSString *` type, the same type;
- `appkit-accessibility-v4`: `appkit-accessibility-v3` plus the 10.12 typedef `NSAccessibilityRole` (`NSString *`);
- `appkit-attributedstring-v1`: the 10.11 typedef `NSUnderlineStyle` (`NSInteger`) and `NSUnderlineByWord`
  (`0x8000`, the value of 10.9's variable `NSUnderlineByWordMask`);
- `appkit-cell-properties-v2`: `appkit-cell-properties-v1` plus `NSControlSize*`;
- `appkit-cell-properties-v3`: `appkit-cell-properties-v2` plus the 10.14 names `NSBackgroundStyleNormal` and
  `NSBackgroundStyleEmphasized` (10.9's `Light` and `Dark`);
- `appkit-cell-properties-v4`: `appkit-cell-properties-v3` plus the accessibility properties below;
- `appkit-cell-properties-v5`: `appkit-cell-properties-v4` plus the 10.13 names `NSControlStateValue`,
  `NSControlStateValueOff`, `NSControlStateValueOn` and `NSControlStateValueMixed` (10.9's `NSOffState` and kin);
- `appkit-view-properties-v2`: `appkit-view-properties-v1` plus the accessibility properties below;
- `appkit-view-v3`: `appkit-view-properties-v2` plus 10.10's `NSVisualEffectView`, declared in `NSView.h`
  because 10.9 has no `NSVisualEffectView.h`. It includes its material, blending-mode and state enums, with
  the 10.11 and 10.14 materials marked as such, and `allowsVibrancy`. 10.9 has no such class, so references to
  it are weak: check `[NSVisualEffectView class]` before using it. `allowsVibrancy` is declared on the class,
  not on `NSView` as 10.10 has it, because 10.9's `NSView` does not answer it. It also adds the 10.12 typedef
  `NSAutoresizingMaskOptions` (`NSUInteger`);
- `appkit-control-v2`: `appkit-control-properties-v1` and `appkit-control-single-line-v1` together;
- `appkit-compositing-v1`: `NSCompositingOperation*`;
- `appkit-alert-style-v1`: `NSAlertStyle*`;
- `appkit-buttoncell-names-v1`: `NSButtonType*` and `NSBezelStyle*`, as members of their enumerations, so
  they keep the enumeration's type.

For Objective-C and Objective-C++ ports that use the later names for PNG output,
OpenGL window settings or the right Command key, select any of these recipes with
`recaulk-materialize --recipe`. Each adds only compile-time constants. Remove any local
macros for the names you select before including the edited headers. A preprocessor
guard such as `#ifndef kVK_RightCommand` cannot detect an enum member.

| Recipe | Names |
| --- | --- |
| `appkit-bitmap-file-type-v1` | `NSBitmapImageFileTypePNG` |
| `appkit-opengl-parameters-v1` | `NSOpenGLContextParameterSwapInterval`, `NSOpenGLContextParameterSurfaceOpacity` |
| `carbon-right-command-v1` | `kVK_RightCommand` |

Each later version edits the same header as the ones before it and includes them, so a target selects one.

`appkit-accessibility-protocols-v1` declares the 10.10 role protocols (`NSAccessibilityElement`,
`NSAccessibilityGroup`, `NSAccessibilityButton`, `NSAccessibilitySwitch`, `NSAccessibilityRadioButton`,
`NSAccessibilityCheckBox`, `NSAccessibilityStaticText` and `NSAccessibilityNavigableStaticText`), so a class can
declare that it adopts them. They are compile-time only: 10.9's accessibility never asks through them, so a class
must still answer through `accessibilityAttributeValue:` and its kin to be accessible on 10.9.
`appkit-accessibility-v2` is v1 plus the 10.10 `NSAccessibilityElement` class, weak-imported: on 10.9 the class
is nil, so a caller checks `[NSAccessibilityElement class]` first, and a subclass of it does not load there.
`appkit-accessibility-v3`, `appkit-view-properties-v2` and `appkit-cell-properties-v4` declare 10.10's
`accessibilityLabel`, `accessibilityRole` and `accessibilityChildren` properties on `NSAccessibilityElement`, `NSView`
and `NSCell`. 10.9 has no such methods: a subclass's override compiles and runs where it is called, but calling
`super`'s, or setting one on a plain view or cell, needs `respondsToSelector:` first on 10.9.

`appkit-viewcontroller-lifecycle-v1` declares `NSViewController`'s 10.10 lifecycle methods (`viewDidLoad`,
`viewWillAppear`, `viewDidAppear`, `viewWillDisappear`, `viewDidDisappear`, `viewWillLayout` and `viewDidLayout`)
at their availability, so an override that calls `super` compiles. Nothing provides them on 10.9, whose AppKit
never sends them: an override there never runs, so work it does must also be reached another way on 10.9.
`appkit-viewcontroller-v2` is `appkit-titlebar-accessory-v1` and `appkit-viewcontroller-lifecycle-v1` together,
for a target that needs both. `appkit-control-single-line-v1` declares `NSControl`'s `usesSingleLineMode` (10.10),
which `librecaulk-objc.a`'s AppKit root provides. `appkit-color-separator-v1` declares `+[NSColor separatorColor]`
at 10.14: nothing provides it on 10.9, so a caller checks `@available` first. `appkit-appearance-name-v1` and
`appkit-menuitem-identifier-v1` declare `NSAppearance`'s `name` and `NSMenuItem`'s `identifier` as properties: 10.9
answers both, and its SDK does not declare them. `appkit-tablecolumn-title-v1` declares `NSTableColumn`'s `title`
(10.10), which `librecaulk-objc.a`'s AppKit root provides. `appkit-appearance-name-v2` is `appkit-appearance-name-v1`
with `-[NSAppearance bestMatchFromAppearancesWithNames:]` at 10.14, which nothing provides on 10.9.
`appkit-window-v6` (and `appkit-window-v8`, the `swift-appkit` profile's now) declares `NSWindow`'s `titlebarAppearsTransparent` with no
availability, as `librecaulk-objc.a`'s AppKit root provides it; it is gated (see Objective-C methods).

`appkit-statusitem-v1`, `appkit-application-v3` (`appkit-application-v1` plus it; `appkit-application-v4`, the
`swift-appkit` profile's, is v3 with that profile's declarations) and `appkit-touch-v1` declare
`NSStatusItem`'s `button` (typed `NSStatusItem *`, what it is on 10.9, where 10.10 types it `NSStatusBarButton *`,
a class 10.9 lacks), `NSApplication`'s `enumerateWindowsWithOptions:usingBlock:` (with
`NSWindowListOptions` and `NSWindowListOrderedFrontToBack`) and `NSTouch`'s `type` (with `NSTouchType`). Each
method is gated in its group (see Objective-C methods). A probe's `// reject: DECLARATION` line is code its recipe
must refuse: `appkit-statusitem-v1`'s proves that `item.button.bounds` and `[item.button performClick:nil]` fail to
compile.

`coreaudio-types-v1` adds `kAudioChannelLayoutTag_WAVE_6_1` (`(188U<<16) | 7`) and `kAudioChannelLayoutTag_WAVE_7_1`
(`(189U<<16) | 8`) to `CoreAudioTypes.h`, and `iokit-hidkeys-v1` adds `kIOHIDTransportUSBValue`,
`kIOHIDTransportBluetoothValue`, `kIOHIDTransportI2CValue` and `kIOHIDTransportSPIValue` (`"USB"`, `"Bluetooth"`,
`"I2C"`, `"SPI"`) to `IOHIDKeys.h`, with the 11.3 SDK's values. They are plain values, so nothing on 10.9 needs to
provide them.

`foundation-filemanager-keys-v1` adds the 10.12 typedefs `NSFileAttributeKey` and `NSFileAttributeType`
(`NSString *`); `foundation-filemanager-v2` is it and `foundation-directoryenumerator-generics-v1` together.
`foundation-kvo-change-key-v1` adds the 10.12 typedef `NSKeyValueChangeKey` and gives the change dictionary's
keys that type; `foundation-attributed-string-key-v1` adds 10.13's `NSAttributedStringKey` the same way.
`foundation-url-file-url-v1` declares `NSURL`'s `fileURL` property, whose getter is 10.9's `isFileURL`.
`foundation-filecoordinator-v1` adds `NSFileCoordinatorReadingImmediatelyAvailableMetadataOnly`
and `NSFileCoordinatorReadingForUploading` at their 10.10 availability; 10.9's `NSFileCoordinator` does not know
them, so a caller checks `@available` first.

APIs 10.9 does not have at all are declared with their availability, so references to them are weak
and a binary using them still loads on 10.9. A caller must check that they exist before using them:
`NSEvent.stage`, `NSTextField.placeholderString`, `NSTitlebarAccessoryViewController` and
`-[NSWindow addTitlebarAccessoryViewController:]` (`appkit-*`), the WebKit2 classes a caller looks up at
run time (`webkit-wkwebview-v1`), and `LSCopyDefaultApplicationURLForURL`
(`launchservices-default-app-v1`). Linking such a reference needs the linker told that the symbol may
stay undefined, since 10.9's frameworks do not export it.

`foundation-string-contains-v1` declares the two `NSString` methods with their 10.10 availability, which
that root provides on 10.9.

`foundation-locale-codes-v1` declares `NSLocale`'s `languageCode` and `countryCode` with their 10.12
availability; `librecaulk-objc.a`'s Foundation root provides them on 10.9 (see Objective-C methods).

`foundation-processinfo-version-v1` declares `NSOperatingSystemVersion`, `-[NSProcessInfo
operatingSystemVersion]` and `-isOperatingSystemAtLeastVersion:` plainly, with no availability and no
back-fill: the 10.10 SDK was the first to declare them, but 10.9.5's Foundation already implements both,
which `tests/foundation-os-version-test.sh` holds it to.

`launchservices-default-app-v2` declares `LSCopyDefaultApplicationURLForURL` plainly instead, with no
availability: Recaulk back-fills it in `librecaulk.a`, which clang22 links into every program, so callers
need no presence check and the reference is an ordinary one. v1's comment told callers to check first;
v1 stays for the consumers that pinned it, and new ones use v2.

`tests/sdk-metadata-compile.sh` proves each recipe with its probe in `tests/fixtures/sdk-probes/<id>.m`:
the probe compiles with `-Werror` through the recipe's overlay, made by shipyard's own module, and fails
to compile without it. A probe's `// weak:` symbols must be weak references in its object file. A
`// ast: FILTER REGEX` line proves what compiling cannot, such as a getter redeclared as a property or a
bridged CF type. The line holds when clang's AST dump of the declarations named FILTER matches REGEX
through the overlay but not on the SDK alone. A probe with such lines may compile without its recipe. The
probes run `SDK_METADATA_JOBS` at a time (4 by default), and `SDK_METADATA_ONLY` names the ids to run
(`consumer` names the consumer probes). A consumer probe in `tests/fixtures/sdk-probes-consumer/` names a
profile (`// profile: NAME`) and compiles with `-Werror -Wall` through that whole profile, the way an
Objective-C consumer selecting it would.

`build/stage-sdk-metadata.sh` validates the file (`build/sdk-metadata-validate.cmake`, through
`shipyard-cmake -P`) and stages it, with `profiles.json` (below); malformed data stages nothing.

### Profiles

`share/sdk-metadata/profiles.json` names fixed sets of recipe ids. A toolchain and every client of what it
builds must see the same SDK view, so they select a profile by name instead of picking recipes one by one:

```json
{"schema": 1, "profiles": {"swift-foundation": {"description": "...", "recipes": ["foundation-url-v2", "..."]}}}
```

Every id in a profile is in `recipes.json`, and no two of them edit one header; staging refuses anything
else (`build/sdk-metadata-profiles-validate.cmake`). A profile's list is fixed for a Recaulk version. A
consumer that also selects recipes of its own may select only recipes on headers the profile does not touch.
If it needs more on such a header, it asks for a v-next of the profile's recipe.

A profile may name a `base`: another profile whose every recipe id it carries too, as `swift-appkit` does
`swift-foundation`. Staging refuses a base that is not a profile, a chain of bases that loops, and a profile
missing any of its base's ids, and `recaulk-materialize` checks the same before it reads the SDK, so a client of
the larger view always sees the smaller one's headers unchanged. No recipe edits `usr/include/dispatch/` or
`usr/include/pthread/qos.h`: toolchains map those through overlays of their own.

`swift-foundation` is Foundation as swift-5.4's Foundation overlay needs it on 10.9. It covers 144 headers
in Foundation, CoreFoundation, `objc/NSObject.h` and `objc/runtime.h`:
- 10.9's getters redeclared as the properties the macOS 11.3 SDK declares, keeping 10.9's types and adding
  no nullability; a setter that 10.9 declares on a subclass (`NSMutableURLRequest`'s) becomes the readwrite
  property 11.3 redeclares there;
- `nonnull` where swift's overlay depends on it: `-[NSObject init]`, `description`, `debugDescription`,
  `-[NSError localizedDescription]` (without it the overlay's `Error.localizedDescription` calls itself),
  `-[NSScanner string]`, `+[NSString availableStringEncodings]` and
  `-[NSIndexSet indexesInRange:options:passingTest:]`;
- the typed string enums, such as `NSURLResourceKey` and `NSNotificationName`, with 10.9's constants and
  the methods the overlay calls retyped to them, `NSKeyValueChangeKey` as `NS_STRING_ENUM`, `CFLocaleKey` as
  `CF_STRING_ENUM`, and `NSErrorDomain` and `NSErrorUserInfoKey` as plain typedefs, as 11.3 has them;
- `NSPropertyListReadOptions` as 11.3's `NSPropertyListMutabilityOptions`;
- CF toll-free bridging annotations;
- generic result types where swift's overlay needs them;
- `NS_ENUM`/`NS_OPTIONS` shapes for `NSEnumerationOptions`, `NSURLRequestCachePolicy`,
  `NSURLRequestNetworkServiceType`, `NSRectEdge` and `objc_AssociationPolicy`.

Each of its recipes contains the earlier recipe on its header, so an Objective-C consumer can switch to it too,
together with the recipes its probe's `// needs:` line names: the generics recipes (`foundation-array-v3`,
`foundation-dictionary-v2`, `foundation-set-v2`, `foundation-orderedset-v2`, `foundation-enumerator-v2`,
`foundation-maptable-v2`, `foundation-filemanager-v3`), whose type parameters the generic results name, and
`corefoundation-base-v1`. A CoreFoundation recipe without `corefoundation-base-v1` still compiles, but its types
are not bridged.

These recipes are generated, not written by hand:
- `build/extract-swift-foundation-facts.py` reads clang's AST of the pinned 10.9 SDK and of the family's
  macOS 11.3 SDK (the `sdk11-3` product). Together with `sdk-metadata/swift-foundation-hand.json` (the string
  enums, members, anchors and enum shapes to take), it writes `sdk-metadata/swift-foundation-facts.json`.
  Each fact is a 10.9 declaration, its byte offset, and its later form.
- `build/gen-swift-foundation-recipes.py` turns the facts into one recipe per header, a probe for each, and
  the profile. Pass it the newest release tag's `recipes.json` as `--released`:
  - an unchanged recipe keeps its id;
  - a changed one that no release shipped is rewritten in place;
  - a changed released one becomes `-vN+1`.

  It records every id it has made in `sdk-metadata/swift-foundation-generated.json` (`--generated`), so a
  chained recipe is built on the hand-written recipe beneath its lineage, never on its own predecessor.

  It needs `--providers src/objc/providers.json`: each plain declaration of a method or property Recaulk provides
  gets `__RECAULK_OBJC_GATE_<group>` before its semicolon (see Objective-C methods). The groups' guarded gate and
  activation-root reference ride on the earliest replacement by position; when that replacement starts inside an
  `@interface` or `@protocol`, its `old` is widened back over the enclosing `@interface`/`@protocol` line so they
  land before it. The generator fails if
  that point is not at file scope: inside braces, or in a conditional that an `#else`, `#elif` or `#endif` ends
  before the last gated declaration (an enclosing `#if` that stays open, such as an include guard, is fine). `build/objc-provider-gate.py --sdk SDK --providers P --recipes R --ids ID...`
  does the same for hand-written recipes, appending the `-vN+1` entry.

  A hand-written v-next on one of these headers is folded in only if it does not already contain the
  generated edits.

`tests/swift-foundation-facts.sh` and `tests/swift-foundation-recipes.sh` prove both scripts on fixtures and
check that the committed facts, recipes, probes and profile are current.

`swift-appkit` is AppKit as swift-5.4's AppKit overlay needs it on 10.9, and it contains all of `swift-foundation`,
so a Swift compile that uses AppKit selects this one profile. It covers the 33 AppKit headers of swift-gg's table
(`sdk-metadata/swift-appkit-rows.tsv`), in the same ways as above, plus:
- `NS_OPTIONS`/`NS_ENUM` types where 10.9 has a plain typedef or none: `NSWindowStyleMask`, `NSEventModifierFlags`,
  `NSAutoresizingMaskOptions`, `NSTrackingAreaOptions` (one type for 10.9's three anonymous enums),
  `NSFontDescriptorSymbolicTraits`, `NSTextAlignment`, `NSCompositingOperation`, `NSBackingStoreType`,
  `NSWindowOrderingMode` and `NSLineBreakMode`, with 10.9's values. The one later value,
  `NSWindowStyleMaskFullSizeContentView` (10.10), carries 10.10 availability;
- `NSImageName` and `NSNibName` as `NS_SWIFT_BRIDGED_TYPEDEF`, and `NSFontDescriptorAttributeName` and
  `NSUserInterfaceItemIdentifier` as extensible string enums;
- `NS_DESIGNATED_INITIALIZER` on `NSView`'s and `NSViewController`'s initializers, and `controlTextDidChange:` and
  its siblings as optional methods of `NSControlTextEditingDelegate`, with NSObject's informal category of them
  hidden from Swift 4.2 and later as 11.3 hides it;
- `-[NSTableView makeViewWithIdentifier:owner:]` taking `NSUserInterfaceItemIdentifier`;
- `+[NSApplication sharedApplication]` as a class property, so Swift writes `NSApplication.shared`
  (`appkit-application-v2`, which is `appkit-application-v1` plus it and `NSNotificationName`-typed notification names;
  the profile now selects `appkit-application-v4`, which also declares `enumerateWindowsWithOptions:usingBlock:`).
  Only that one of NSApplication's later properties: the others would retype getters an `NSApplication` subclass
  overrides;
- the class methods `librecaulk-objc.a`'s groups provide, gated (see Objective-C methods): `NSColor`'s `labelColor` and
  `linkColor` (`appkit-color-v4`, beside `secondaryLabelColor` at 10.10 and `unemphasizedSelectedTextColor` and
  `separatorColor` at 10.14, which nothing provides), `+[NSGraphicsContext graphicsContextWithCGContext:flipped:]`
  (`appkit-graphicscontext-v3`) and, in swift-foundation too, `NSTimer`'s block timers (`foundation-timer-v3`);
- the instance methods they provide, gated too: `NSControl`'s `lineBreakMode` (`appkit-control-v5`),
  `NSViewController`'s lifecycle methods (`appkit-viewcontroller-v4`) and `NSView`'s `willOpenMenu:withEvent:` and
  `didCloseMenu:withEvent:` (`appkit-view-v5`).

A property whose name is a C++ keyword (`NSImage`'s `template`) is declared as the 11.3 SDK declares it: Objective-C
sees the property, Objective-C++ the accessor methods (`appkit-image-v2`), so a `.mm` that imports Cocoa compiles
through either profile's view.

No recipe carries `NS_SWIFT_NAME`: swift's own AppKit apinotes name things. Its recipes on headers that already had
recipes contain them, so an Objective-C consumer can switch to them. Two changes reach such a consumer: an override
of a getter whose type is now one of these types must use that type, as with the 10.12 and later SDKs
(`- (NSWindowStyleMask)styleMask`), and an `NSView` or `NSViewController` subclass's initializers are checked
against the designated ones.

The same two scripts make it: `extract-swift-foundation-facts.py --import AppKit/AppKit.h --files <those headers>
--hand sdk-metadata/swift-appkit-hand.json`, then `gen-swift-foundation-recipes.py --profile swift-appkit
--base-profile swift-foundation --generated sdk-metadata/swift-appkit-generated.json --providers src/objc/providers.json`, after swift-foundation's
run. The hand file's `base_edits` rewrite exact text of a header's existing recipe (a plain typedef into a tagged
type) before the facts are combined. `tests/swift-appkit-facts.sh` checks the facts are current and that every row
of the table has one; `tests/swift-appkit-recipes.sh` checks the recipes and both profiles are current;
`tests/swift-appkit-availability.sh` checks `NSWindowStyleMaskFullSizeContentView`'s availability.

An Objective-C client of a view should compile with `-Werror=unguarded-availability`. clang warns about an unguarded
call to a 10.10 to 12 declaration only with `-Wunguarded-availability` (the default covers 10.13 and later), and a
header cannot turn it on for its includer, so without the flag an unguarded call to a declaration 10.9 lacks builds
and crashes when it runs. Swift's importer enforces availability itself.

Every Objective-C declaration after 10.9 that a recipe adds is exactly one of:
- gated (see Objective-C methods);
- availability-marked (10.10 or later);
- declared for overriding or delegation (`sdk-metadata/objc-declared-for-overriding.txt`), such as the delegate
  methods an app implements;
- implemented by 10.9.5 itself (`sdk-metadata/objc-implemented-by-10.9.txt`), proven at run time;
- provided as a stand-in (`NSAccessibilityElement`).

Adopting a protocol, or changing one a 10.9 class conforms to, counts as adding its methods.
`build/objc-provider-gate.py --audit` lists any declaration in none of these classes, and `--marked` the
availability-marked ones.

### Materializing an SDK view

`bin/recaulk-materialize` applies a profile's recipes to your own copy of the 10.9 SDK. Apple's headers are never
shipped, so the edited copies are made on your machine, from your SDK, and the SDK itself is never written:

```sh
recaulk-materialize --sdk /usr/local/mavergreen/sdk10-9/SDKs/MacOSX10.9.sdk --out ~/Library/Caches/me/view \
  --profile swift-foundation
```

`--out` must not exist; its parent must. Into it go:

- `sdk/MacOSX10.9.sdk/`, links to each of the SDK's top-level entries plus an `SDKSettings.json` made from the
  SDK's own `SDKSettings.plist` (unless the SDK has one). Pass this as `-isysroot` or swift's `-sdk`: swiftc reads
  the SDK version only from `SDKSettings.json` on disk.
- `headers/`, each rewritten header, and `overlay.json`, a clang VFS overlay (`-ivfsoverlay`) mapping each header's
  paths under `sdk/MacOSX10.9.sdk`, under the SDK as you gave it, and under its real path, so it works whichever of
  the three your sysroot is. It is case-sensitive on every host.
- `stamp.json`: the profile, the recipe ids, a SHA-256 of the selected recipes, the SDK's real path, the output
  format and every file's SHA-256.

On Linux, unpack the release's `recaulk-<version>-linux-x86_64.tar.gz` (listed in its `SHA256SUMS`) and run
`opt/mavergreen/recaulk/bin/recaulk-materialize`, a static binary; the tarball also carries the `.pkg`'s `lib/`,
`include/` and `share/`, all but `librecaulk-cxxabi-exports.a`.

It runs on 10.9.5 without the Command Line Tools, on a modern Mac and on Linux, with nothing else installed, and
reads `recipes.json` and `profiles.json` from `../share/sdk-metadata/` beside itself (`--recipes`, `--profiles`
override them). `--recipe ID` (repeatable) selects recipes instead of a profile.

A second run on a complete `--out` with the same profile, recipes, SDK and format reads only `stamp.json` and exits
0; `--verify` also re-hashes every file. An `--out` made for anything else is refused, never replaced: remove it,
or keep one `--out` per cache key. `--print-stamp --profile NAME` prints that key's Recaulk half on one line, without
the SDK: format, profile, ids and recipes, but not Recaulk's release, so a release that leaves a profile alone keeps
every cache. The tree is built beside `--out` and renamed into place, so concurrent runs never see half of one.

It exits 0 when `--out` is complete, 1 with one line on stderr naming the header, recipe, path or stamp key at
fault, and 2 on a usage error. The output for the same inputs and `--out` is byte-identical; a change to any output
byte bumps the format (`tests/materialize-publish.sh` holds a golden tree).

## Building from a clone

The release build calls the same `make` entry point with pinned tools.
For a local build use `make`, then `make test`. Use `make clean` to remove
the generated files.

On 10.9 the Command Line Tools suffice to build. For the tests, also put `python3` on `PATH`
(`tests/objc-provider-gate-unit.sh` runs `python3 -I`).

```sh
make          # builds the library tree into out/
make test     # builds, then runs the tests tests/plain-tests.txt lists against out/
make check    # make test, then the static gates under that list's "# check" heading
make clean    # removes obj/ and what make wrote in out/
```

Run GNU make: on 10.9 that is `/usr/bin/make`. Another make first on your `PATH` (pkgsrc's `bmake`) cannot read the
Makefile, and the build stops saying so.

`make` writes `out/lib` (`librecaulk.a`, `librecaulk-objc.a`, `librecaulk-cxxabi-exports.a`, `librecaulk-dlsym.a`,
`libRecaulkSystem.dylib`, `libRecaulkObjC.dylib` and the stand-in `libRecaulkAppKit.dylib`), `out/include/recaulk`, `out/share` and
`out/bin/recaulk-config`, laid out as the installed tree is, and its
intermediate files in `obj/`. It writes nothing outside the clone. It marks each with a `.recaulk-tree` file, and
refuses an `OUT` or `WORK` that holds the clone, that is not empty and lacks the mark, or that is a file, and an
`OUT` that is `WORK` or inside it, since every build and `make clean` empty `WORK` and remove from `OUT` what a build
writes there; anything else in `OUT` stays.

`make test` and `make check` rebuild from scratch each time: every `make` builds again (`all` is phony) and empties `WORK` first.

`make test` runs each listed test with the tree and the tools `make` used, and prints `PASS`, `SKIP` (the test
does not apply here) or `FAIL` for each; it fails if any test fails. On 10.9 each test builds its programs into
`obj/test-bin` and runs them; elsewhere it only builds them, and the tests that compare with 10.9's exports
read them from a 10.9 SDK, so pass `SDK=<a 10.9 SDK>` there (without one they say SKIP). The list's comments name the tests it leaves out
and why: the kext tests, the ones that need root, a guest, clang22, shipyard or a newer toolchain than 10.9's,
and the ones that read the release's stage, receipts or pkg. Against a plain build, `tests/headers.sh` also
leaves its 11.3 SDK and `-fmodules` cases to the release, and says so.

`CC` is whichever `clang` comes first on your `PATH`. If that is not the system's (Mavergreen's clang22, say, whose
`clang.cfg` puts the installed Recaulk ahead of yours), run make with the system `PATH` or pass `CC=/usr/bin/clang`.

The variables, each settable on the command line (`make CC=/path/to/clang SDK=/path/to/MacOSX10.9.sdk`):

| Variable | Default | What it is |
|---|---|---|
| `CC` | `clang` | the C compiler |
| `CXX` | `$(CC)++` | the C++ compiler `make test` uses; set it too when `CC` is not clang or a path to one, since `cc` would give `cc++` |
| `SDK` | empty | the SDK; empty is the system's own headers and libraries |
| `AR` | `ar` | the archiver |
| `ARFLAGS` | `rcs` | its flags |
| `NM` | `nm` | the symbol lister |
| `NMEDIT` | `nmedit` | cctools' symbol editor, which hides Recaulk's internal names in its archives |
| `ARCHS` | `x86_64` | the architectures; only x86_64 is built so far ([#36](https://github.com/Mavergreen/recaulk/issues/36)) |
| `TARGET_FLAGS` | `-mmacosx-version-min=10.9` | target selection; each arch adds its `-arch` |
| `LIPO` | `lipo` | joins the arches |
| `LINK_FLAGS` | empty | linker selection |
| `MP_MAKEFLAGS` | empty | more variables for MacPorts' Makefile |
| `REPRO_FLAGS` | empty | the release's reproducibility flags |
| `OBJC_BRIDGE_FLAGS` | empty | the release's flags for the accessibility bridge |
| `OUT` | `out` | where the tree goes |
| `WORK` | `obj` | intermediate files, one directory per arch |
| `INSTALL_NAME` | `@rpath/libRecaulkSystem.dylib` | `libRecaulkSystem.dylib`'s install name |

Any of them, the clone's path included, may hold a space. `tests/plain-tests-list.sh` holds this table to the
Makefile.

The release is this same `make`, run by `build/build-lib.sh` with clang22, the pinned SDK and the release's
flags. What stays release-only is around it: fetching clang22 and the SDK, validating the staged SDK
metadata, `build-tools.txt` and the Objective-C source receipt. The kexts, the updater and the pkg are built
apart from it, by the release alone. On 10.9, `tests/plain-build-parity.sh` builds a clone with `make` and holds
it to the release's stage: the same archive members, the same exported symbols per member and per dylib, the same
symbol lists, notices and forwarded set, and the same Objective-C manifest but for the fields that name the build.
That clone and its `make` are the `plain-make-spaced` fixture (`tests/fixtures/plain-make-spaced.fixture.sh`),
built once per key of its inputs and 10.9's command-line tools, which `tests/plain-build.sh` reads too: the fixture
records what `make` left outside the clone and in its `TMPDIR`, and the tests judge it.

10.9's clang ignores `#pragma STDC FENV_ACCESS` (it warns that it does), which `fma`, `fmal` and the exact
libm helpers (`libm_exact.c`) rely on to keep the rounding mode and the exception flags. Built with it, they
are right only because it does not fold their run-time arguments; `tests/libm-fixes-test.sh` checks every
case and passes today. The release's clang22 honours the pragma.

## Tests

`sh build/build-lib.sh` builds Recaulk with clang22 (`components/clang22/version`, fetched by
`build/fetch-clang22.sh`) on Linux, a modern Mac or 10.9 alike, and `sh build/test.sh` runs its tests:
shipyard's `run-repo-tests.sh`, with any arguments you give it, and with `RECAULK_BUILD` naming this
checkout's build directory when you have not set it. A test whose `# inputs:` names `$RECAULK_BUILD/...`
then keys on the build it reads. `build/test.sh` is the entry point that can reuse a test's earlier pass
(`CACHED`): a key covers a test's inputs, not the variables it reads, so every test with `# inputs:` also names
`$RECAULK_PASS_CLEAN/test.sh`, which `build/test.sh` exports only when you have set no variable a test, the
build or shipyard may read beyond those any shell, CI runner or `run-repo-tests.sh` sets. Otherwise it prints
`build/test: not reusing passes: <VAR> is set` for each and runs every test. A direct call of
`run-repo-tests.sh` never reuses Recaulk's passes.

The build directory, unless `RECAULK_BUILD` names another, is `$TMPDIR/mm-build/<checkout's name>`: for a checkout reached
through a symbolic link, the name of the directory the link leads to.
With `RECAULK_BUILD` unset, `build-lib.sh` first looks in shipyard's fixture cache for a `release-build`
fixture (`tests/fixtures/release-build.fixture.sh`) built from the same inputs, by any checkout. If there
is one and the build directory is not already that seed (its `.fixture-key` names it and it has a
`stage`), it replaces the directory's `stage`, `work` and `build-tools.txt` with copies of the
fixture's, writes the fixture's key to `.fixture-key`, prints `build-lib: seeded from fixture <key>`, and
builds nothing; `test-bin` and the rest stay. A directory already that seed is kept as it is.
A new worktree of an unchanged tree therefore starts with a copy of a build another worktree already
made. A directory `RECAULK_BUILD` names is never seeded, and neither is one while the caller has set any
variable the build may read: any name `build/`, the `Makefile`, `vendor/` or shipyard's scripts and components
reference, or one the compiler, linker or make reads on its own (`build/lib.sh`'s `recaulk_build_vars`), unless it
is one any shell, CI runner or `run-repo-tests.sh` sets (`recaulk_seed_ignored`: `PATH`, `HOME`, `TMPDIR`, `CI` and
the rest); `build-lib.sh` then prints `build-lib: not seeding: <VAR> is set`. The fixture script runs its build
through `build/fixture-exec.sh`, under `env -i`, handed only `PATH`, `HOME`, the cache and temporary directories
and the shipyard, so what it publishes is the build of its inputs whatever its caller set. The `release-spaced`
fixture is the same build into a directory and with an SDK path that hold a space; `tests/spaced-paths.sh` checks
that its stage is the same bytes as `release-build`'s. Either way `build-lib.sh` builds from empty, as
always, and removes any `.fixture-key` there. `build/lib.sh`'s `recaulk_fixture_env` sets up what every caller of
`fixture_path` or `fixture_lookup` needs so that all of them compute one fixture's same key; that key covers all
of shipyard's scripts and components, by content (`$SHIPYARD_SCRIPTS/**` and `$SHIPYARD_COMPONENTS/**`, which
`recaulk_fixture_env` and `build/test.sh` export), so a shipyard release that changes any of them makes a new
fixture, and two checkouts of one shipyard share it. The variables are checked only once the fixture cache holds a
seed, so with the cache off (CI, `SHIPYARD_NO_CACHE`) nothing is said.

CI reuses nothing from another run. A run that publishes, or a release dispatch (`cut-release`, which passes
`repackage=true`), runs every test at full depth with `SHIPYARD_FIXTURE_HONESTY=1`; other runs take
`run-repo-tests.sh`'s CI subset. Every run's `fixture-honesty` job runs `build/fixture-honesty.sh` on the stage the
build job shipped: it builds the `release-build` fixture with `SHIPYARD_FIXTURE_HONESTY=1`, from a copy holding only
the inputs its `# inputs:` declare, and fails unless that stage is the shipped one, byte for byte and in each entry's
type, mode and link target, naming each entry that differs. The build job ships the fixture's input key lines
(`fixture-honesty.sh --print-explain`) and key beside the stage; when the honesty job's lines differ in any but the
`host:` lines (separate runners can run different kernels), shipyard or an installed SDK moved between the jobs,
and it fails, naming the lines and asking for a rerun. Each job records its lines right after its build, since
shipyard keys an SDK installed under `/usr/local/mavergreen/sdk*` and the build fetches it. A failed
build there, or a stage that differs, means the fixture reads an input it does not declare, so a seed could be
stale. To check before a push, build with `SHIPYARD_NO_CACHE=1 sh build/build-lib.sh`, then run
`sh build/fixture-honesty.sh <build directory>/stage`.

A test that runs an x86_64 program has two halves, and `RECAULK_TEST_PHASE` says which a run does:

- `build`: compile the programs into the build tree's `test-bin/` with clang22 and check them
  (`llvm-nm`, `llvm-otool`, and that each loads only what stock 10.9 has), then stop. Linux and a modern
  Mac do this, and never run an x86_64 program: Rosetta is not a test platform.
- `run`: on 10.9, with no compiler, shipyard or SDK, run the programs `build` made and judge them.
  `RECAULK_BUILD` names the build tree; `RECAULK_INSTALLED`, when set, names the installed Recaulk the
  tests use instead of the build tree's stage, whose libraries must be the same bytes. `tests/guest/run-runtime-tests.sh` runs every such test this
  way, each bounded at 300 s; a hang, a failure or a skip fails.
  The few that need a system without the pkg are marked `(RECAULK_BEFORE_INSTALL)` on line 2, and the guest runs
  them with `--before-install` before it installs the pkg.
- `both`: both halves in one run, natively on a 10.9 machine with the Command Line Tools.

Unset, it is `both` on 10.9 and `build` elsewhere. CI builds on Linux, installs the pkg on a real 10.9.5
guest through [mavericks-vm](https://github.com/Mavergreen/mavericks-vm), and runs the `run` half there
against the installed Recaulk.

Launch Services launches apps only in a logged-in (Aqua) session, which `objc-workspace-backfill.sh` (the
Objective-C provider's real delivery) and `objc-workspace-context-test.sh` need. The guest job asks
mavericks-vm for one (`aqua-session: true`) and runs the tests through its `guest-macosx-aqua`, so they
run in that session. Run anywhere without one, those two skip (77), and the guest runner counts a skip
as a failure.

The macOS-only tests (`# platform: macOS-only`) run in no Linux job. A second guest job,
`on-mavericks-macos-tier`, runs those that need only family toolchain packages and what 10.9 ships, every run,
at full depth and with `SHIPYARD_FIXTURE_HONESTY=1`. The runner fetches the packages
`sh build/guest-toolchain.sh` names, each at the version Recaulk pins (`components/clang22`, `drydock`, `python315`
and `cctools`, shipyard's own pins for cmake and the 10.9 and 11.3 SDKs, the shipyard CI installs, and this run's
pkg) and nothing at "latest" but what a pinned package requires, which shipyard's `install-products.sh` resolves.
The guest installs them with `installer` (`tests/guest/install-macos-tier.sh`), timing each, and
`tests/guest/run-macos-tier.sh` runs the tests, failing on a skip. The job warns when the toolchain takes more
than 15 minutes or a quarter of the job, the point at which to cache it in the guest image instead. Every other
macOS-only test runs in `build/pre-release-check.sh` (below), because it needs Apple's command-line tools, or only
on a modern Mac (the native-launch oracles, which 10.9 lacks, and `tests/arm64-cxxabi.sh`, which runs arm64
programs on Apple Silicon); `tests/macos-only-placement.sh` holds that each is
in exactly one of those places.

### Comparing path monitor callbacks

On Mavericks, `make test` runs `tests/c/path_monitor.c` against the current stand-in.
One client waits up to two seconds for an initial update. The other suspends its
serial queue, starts the monitor, cancels twice and resumes the queue. Both check
for one update before one cancellation on the requested queue. A third Recaulk test
cancels from inside the update on a concurrent queue.

To collect a reference on a modern Mac with Network.framework, run from the checkout
in a clean build environment with Apple's Command Line Tools.

```sh
mkdir -p obj
xcrun clang -fblocks tests/c/path_monitor.c -framework Network -o obj/path-reference
sw_vers
obj/path-reference
```

The reference reports both observations without asserting the stand-in's behavior.
A creation failure or cancellation timeout exits with status 2. The initial wait
is a sampling window. It cannot establish whether a later update would arrive.

## Releasing

Before every `cut-release`, run `sh build/pre-release-check.sh` on the 10.9 box that has Apple's command-line
tools. It first runs `sh build/build-lib.sh` into the release build directory the tests read (incremental, and
seeded where it can be), so their release side is this tree, not a stale build; a failed build fails the check.
Then it runs `tests/plain-build.sh`, `plain-build-parity.sh`, `recaulk-config.sh`, `system-linker.sh`,
`dlsym-link-ld64.sh` and `objc-workspace-reference-root.sh`, each with
`SHIPYARD_NO_CACHE=1 SHIPYARD_FIXTURE_HONESTY=1` and the environment
`build/test.sh` gives a test, prints one `PASS`, `SKIP` or `FAIL` line per test, and exits 0 only if all of them
pass. A skip fails it. CI cannot run these: they need the command-line tools' `make`, `git`, `/usr/bin/clang` or
ld64, and its guest has no command-line tools. They move to the guest tier ("Tests") when the family's
Developer Tools for Mavericks ship. Shipyard's
`cut-release.sh` has no preflight hook, so nothing makes you run this: do. The check gives its tests a
`TMPDIR` of its own and removes it at the end, so the fixtures it builds (about 56 MB each, left behind by
shipyard's no-cache mode) do not pile up.
