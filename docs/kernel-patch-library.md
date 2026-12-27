# The kernel patch library

`RecaulkPatch.kext` (`dev.mavergreen.recaulk.patch`) is a library for other kexts that change the running 10.9 kernel. Nothing
loads it by itself: a kext that names it in `OSBundleLibraries` does. `src/kpatch/kpatch.h` is its interface.

`kp_resolve` gives a kext the running addresses of the kernel symbols it names, the kernel's slide and
UUID, and the bounds of its text and data. It reads them from `/mach_kernel`, checks that file against the running kernel, and
answers all of them or none.

`kp_apply` writes a kext's whole plan to the kernel, or nothing, while every CPU is stopped. A plan lists each place, the bytes
that must be there first, and why no thread can be in the middle of them. The library refuses a plan that touches another
kext's. `kp_restore` puts the kernel's bytes back, so that the kext can unload.

A plan can also hook a call or a function pointer. The hooked place then reaches a stub of the library's, which calls the kext's
handler. The handler answers: run the kernel's function as usual, return this value instead, or, where the kernel's function
never returns, leave through another kernel function. The stub counts who is inside, so `kp_restore` can tell when the last
thread is out of the handler. Until then it answers `KP_DRAINING`, and the kext must stay loaded. Once a hook has been in the
kernel, the library itself stays until a restart.

It starts only on Darwin 13, and uses only 10.9's public KPI libraries. `RecaulkKPI.kext` is separate, and never writes to the
kernel.

## Tests

- `tests/kpatch-rules-test.sh`: the parts that call nothing in the kernel, as an ordinary program.
- `tests/kpatch-park-test.sh`, `tests/kpatch-apply-test.sh`: the write itself, and a plan applied and restored, on memory of the
  test's own.
- `tests/kpatch-build-test.sh`: the bundle, its exports and imports; on 10.9, that the kernel's linker takes it.
- `tests/kpatch-insn-test.sh`: the test kext's plans never leave a thread inside an instruction, applied or restored.
- `tests/kpatch-runtime-test.sh`: on a disposable 10.9.5 guest of its own, a kext that patches the kernel, puts it back and unloads,
  under load, and the rules such a kext keeps. The ordinary guest run passes over it.
- `tests/guest/kpatch-boot.sh`: on a disposable 10.9.5 guest restarted between its stages, that a LaunchDaemon's kext pulls the
  library in at boot, and what happens when the library is newer, older or missing.
