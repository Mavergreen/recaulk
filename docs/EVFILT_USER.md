# Initial EVFILT_USER trigger on Mavericks

The `user_attach_trigger` kernel fix restores initial `NOTE_TRIGGER` handling on the already supported
10.9.5 13F1911 kernel only (XNU 2422.115.15, UUID 8926E512-6714-34FC-B27C-6AE90EB51D5E).

Apple's [XNU 2422.115.4 kern_event.c](https://github.com/apple-oss-distributions/xnu/blob/xnu-2422.115.4/bsd/kern/kern_event.c#L1079)
shows the defect: `kevent_register` saves incoming fflags in `kn_sfflags`, zeros `kev->fflags`, then copies
`kev` to `kn_kevent`. `filt_userattach` checks `kn_fflags` (the cleared `kn_kevent.fflags`) instead of the
saved field. A later `filt_usertouch` sees the original change, so pre-registration followed by trigger
works. [Current XNU](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_event.c) checks
`kn_sfflags` in `filt_userattach`. This is the boundary Mio 1.2.4 reaches: Darwin's Waker has no setup and
wake sends `EV_ADD | EV_ONESHOT`, `NOTE_TRIGGER`. The standalone C probe on 13F1911 returns success
but delivers no event; the pre-registered path delivers one.

## Exact offline identification

The 13F1911 file was read, not modified. `_kevent_register` is 0xffffff80005c6a10. Its instruction at +0x62
is `lea 0x29e507(%rip), %rcx`, resolving to `sysfilt_ops` at 0xffffff8000864f80. The EVFILT_USER index is
9 (`~(-10)`); its pointer is 0xffffff80008488b0 (`user_filtops`). The attach pointer at that address +8
is 0xffffff80005c8a20. The static function is unnamed in the shipped symbol table, so the descriptor uses
`_kevent_register + 0x2010`, like the existing unnamed wait-result fix uses a neighboring named anchor.

The complete attach function is 32 bytes:

```
55 48 89 e5 48 c7 87 80 00 00 00 00 00 00 00 0f
b6 47 5f 83 e0 01 89 87 88 00 00 00 31 c0 5d c3
```

At +0x0f, `0f b6 47 5f` is `movzbl 0x5f(%rdi), %eax`; the following `and $1` tests bit24
(`NOTE_TRIGGER`). XNU's [knote layout](https://github.com/apple-oss-distributions/xnu/blob/xnu-2422.115.4/bsd/sys/event.h#L404)
puts `kn_sfflags` at 0x4c, `kn_kevent.fflags` at 0x5c, `kn_hook` at 0x80, and `kn_hookid` at 0x88.
The replacement changes only byte +0x12 from 0x5f to 0x4f, reading the saved flags' high byte instead.
The UUID and all 32 expected bytes must match. There is no wildcard scan, extra supported kernel,
userspace event synthesis, fd table, or new process-wide state. Existing kernel locking, delivery,
receipts, event data/udata, deletion and one-shot semantics remain in charge.

## Validation and limits

Offline engine tests check the descriptor, one-byte difference, expected/replacement/corrupt bytes,
UUID mismatch and boot disable; on the exact kernel they also check the filter-table chain and bytes
by reading `/mach_kernel`. The guest C matrix exercises both kevent APIs, initial trigger, one-shot
removal/re-add, persistent coalescing, EV_CLEAR, data/udata, fflag operations, deletion/error receipts,
invalid descriptors and concurrent wakes. The original Mio/Tokio probes are kept as diagnostics,
without introducing Rust as a Recaulk build dependency.

The existing Ubuntu build and on-mavericks workflow compile and run the acceptance path. Kext loading
remains confined to its disposable guest with `RECAULK_KEXT_LOAD=1`; boot/disable comparisons need fresh
guests, because applied fixes cannot unload. Branch/PR validation leaves the native materializer smoke
skipped: that job requires publication on main. No host loading, install, reboot, Actions dispatch or
publication is part of local preparation. Existing unknown-UUID, Safe Boot and boot-argument behavior
must remain unchanged.

Optional downstream acceptance, after a reviewed fix is active in the disposable guest: copy the held
Codex build's exact dependency directory (Mio 1.2.4 / Tokio 1.52.3) and matching Rust compiler/linker,
then run `RUSTC=/path/to/rustc LINKER=/path/to/clang++ sh tests/diagnostics/run-mio-tokio.sh DEPS OUT`.
The runner compiles the original owner-provided probes, bounds each execution and its descendants to
10 seconds, and reports failure if wake, timer, file-read completion or runtime drop hangs. It does not
build Codex, resolve packages, install anything or load a kext. These optional Rust diagnostics are not
a new dependency of Recaulk's standard C guest acceptance matrix.

The optional guest does not need Rust: transfer the already-built binaries as a separate artifact,
verify their recorded SHA-256 sums, and run
`sh tests/diagnostics/run-mio-tokio.sh --run-only /path/to/probes`.
The current Recaulk workflow does not upload those optional binaries. Codex's existing pinned Rust
build/diagnostic workflow should own their artifact handoff and actual daemon follow-through; the C
matrix remains Recaulk's mandatory guest regression. Passing that matrix alone does not establish
that Codex is unblocked.
