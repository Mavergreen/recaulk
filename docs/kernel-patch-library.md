# The kernel patch library

`RecaulkPatch.kext` (`dev.mavergreen.recaulk.patch`) is a library for other kexts that change the running 10.9 kernel. Nothing
loads it by itself: a kext that names it in `OSBundleLibraries` does. `src/kpatch/kpatch.h` is its interface.
The installer and both developer archives place it under `share/recaulk/kernel/kpatch.h` in the product tree.
Only kernel clients should add that directory to their include path.

`kp_resolve` gives a kext the running addresses of the kernel symbols it names, the kernel's slide and
UUID, and the bounds of its text and data. It reads them from `/mach_kernel`, checks that file against the running kernel, and
answers all of them or none.

`kp_apply` writes a kext's whole plan to the kernel, or nothing, while every CPU is stopped. A plan lists each place, the bytes
that must be there first, and why no thread can be in the middle of them. The library refuses a plan that touches another
kext's. `kp_restore` puts the kernel's bytes back, so that the kext can unload. It compares every place first, those a plan only
checks too, so a plan should not check bytes the kernel changes by itself. A kext may unload in one of three cases: what it added
runs only with interrupts off, all it wrote are hooks, or what it wrote uses the kernel's own code and data alone. The last is the
kext's word: the library can check a pointer for it, but not an instruction.

A plan can also hook a call or a function pointer. The hooked place then reaches a stub of the library's, which calls the kext's
handler. The handler answers: run the kernel's function as usual, return this value instead, or, where the kernel's function
never returns, leave through another kernel function. The stub counts who is inside, so `kp_restore` can tell when the last
thread is out of the handler. Until then it answers `KP_DRAINING`, and the kext must stay loaded. Once a hook has been in the
kernel, the library itself stays until a restart.

It starts only on Darwin 13, and uses only 10.9's public KPI libraries. `RecaulkKPI.kext` is separate, and never writes to the
kernel.

## What a kext that uses it must do

The library cannot check these. Break one of the first three, and the kernel may jump into memory that is gone.

1. Call `kp_apply` as the last step of the kext's start that can fail. A kext whose start fails is unloaded without its stop
   being called.
2. Once a plan is applied, return success from start, even if a later plan is refused.
3. Return failure from stop unless every applied plan came back `KP_RESTORED`, and free nothing a handler uses before that.
4. Go on working after a refused stop. After `KP_DIFFERS` or `KP_CPUS` nothing has changed; after `KP_DRAINING` the hooks are out.
5. Try again after `KP_CPUS`. The library never waits for a CPU.
6. In a handler, never block with a continuation, and never call a kernel function that may not return: answer `KP_LEAVE`.
7. If hooks work in pairs, finish the work under way before calling `kp_restore`, which knows only who is in a handler.
8. Close its other ways in (sysctls, timers, threads) itself.

Two things keep a kext loaded until a restart: a traced process killed while asleep in a handler can stay in it for good, and a
kext that breaks the first rule leaves its plan behind, which goes on claiming its bytes.

## Versions

`OSBundleCompatibleVersion` stays 1.0.0 as long as every call and structure keeps its meaning. A kext that needs something newer
names the Recaulk release that brought it. 10.9 checks that against the library already loaded, so after an update such a kext may
have to wait for a restart. Without the library, or with one too old, the kext does not load and the kernel stays as it was.

## Tests

- `tests/kpatch-rules-test.sh`: the parts that call nothing in the kernel, as an ordinary program.
- `tests/kpatch-park-test.sh`, `tests/kpatch-apply-test.sh`, `tests/kpatch-stub-test.sh`: the write itself, a plan applied and
  restored, and the stubs, in an ordinary program.
- `tests/kpatch-build-test.sh`: the bundle, its exports and imports; on 10.9, that the kernel's linker takes it.
- `tests/kpatch-insn-test.sh`: the test kext's plans never leave a thread inside an instruction, applied or restored.
- `tests/kpatch-runtime-test.sh`: on a disposable 10.9.5 guest of its own, a kext that patches the kernel, puts it back and unloads,
  under load, and the rules such a kext keeps. The ordinary guest run passes over it.
- `tests/guest/kpatch-boot.sh`: on a disposable 10.9.5 guest restarted between its stages, that a LaunchDaemon's kext pulls the
  library in at boot, and what happens when the library is newer, older or missing.

## Resolver lifetime

Both RecaulkKPI and RecaulkPatch wait for a resolver result under a mutex.
The worker signals completion while holding that mutex. Before releasing it,
the worker must leave the extension for good. Otherwise a caller could finish
and permit unload while the worker still needs its return instructions.

The linked worker ends in a tail jump to the kernel's mutex unlock function.
The waiter cannot reacquire the mutex until the worker has left extension
code. This permits the kernel thread itself to finish later. RecaulkKPI keeps
the local arrays in a separate function so their stack guard runs before the
worker announces completion.

The build checks this property with `build/check-resolver.awk` on both linked
extensions. If a compiler changes the worker's control flow, inspect the new
output before accepting it. `tests/resolver-lifetime.sh` exercises the check.
