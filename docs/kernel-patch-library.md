# The kernel patch library

`RecaulkPatch.kext` (`dev.mavergreen.recaulk.patch`) is a library for other kexts that change the running 10.9 kernel. Nothing
loads it by itself: a kext that names it in `OSBundleLibraries` does. `src/kpatch/kpatch.h` is its interface.

So far it only looks. `kp_resolve` gives a kext the running addresses of the kernel symbols it names, the kernel's slide and
UUID, and the bounds of its text and data. It reads them from `/mach_kernel`, checks that file against the running kernel, and
answers all of them or none.

It starts only on Darwin 13, and uses only 10.9's public KPI libraries. `RecaulkKPI.kext` is separate, and never writes to the
kernel.

## Tests

- `tests/kpatch-rules-test.sh`: the parts that call nothing in the kernel, as an ordinary program.
- `tests/kpatch-build-test.sh`: the bundle, its exports and imports; on 10.9, that the kernel's linker takes it.
- `tests/guest/kpatch-boot.sh`: on a disposable 10.9.5 guest restarted between its stages, that a LaunchDaemon's kext pulls the
  library in at boot, and what happens when the library is newer, older or missing.
