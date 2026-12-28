# Build ingredients

Everything baked into what Recaulk ships, and how a change to it reaches a release.

Recaulk is **its own upstream**: it is versioned `YYYYMMDD.N` and nothing external releases it.

| Ingredient | Pinned in | Renovate | On a bump |
|---|---|---|---|
| Recaulk's own source (own upstream) | `UPSTREAM_VERSION`: the date of the newest source a release carries, bumped by hand | ❌ untrackable: nothing external releases it | bumping it on `main` is the decision to release |
| MacPorts macports-legacy-support | `components/macports-legacy-support/version` | ✅ `git-refs` (REF+DIGEST; the pins bot writes TARBALL_SHA256) | publishes a `.N+1` repackage |
| MacOSX10.9 SDK, CMake modules, packaging and signing scripts | `Mavergreen/shipyard@v1` | ✅ github-actions manager tracks the tag | `@v1` moves without the pin changing, so nothing repackages by itself |
| drydock, which `tests/strict-guard-consumer.sh`, `tests/objc-provider-groups.sh` and `tests/locale-collation.sh` check Recaulk against; the library build no longer runs it (it renames symbols in the compiler's assembly), so no shipped byte comes from it | `components/drydock/version`, fetched by those tests through shipyard's `fetch_drydock.sh` or `build/fetch-drydock.sh` | ✅ github-releases manager tracks `Mavergreen/drydock` | builds and tests on the bump's branch, and does **not** repackage (see Conformance deviations, `release-input`) |
| clang22: the compiler, assembler, linker (`ld64.lld`) and archiver (`llvm-ar`) that build everything Recaulk ships, and the Mach-O readers the build and tests use | `components/clang22/version`; on Linux its archive is verified by `components/clang22/linux-sha256` | ✅ github-releases manager tracks `Mavergreen/clang-22`; the pins bot writes `linux-sha256` on Renovate's branch | builds and tests on the bump's branch, and does **not** repackage (see Conformance deviations, `release-input`) |
| Mavergreen cctools: the ld64 whose `-kext` links `RecaulkKPI.kext` (ld64.lld cannot write MH_KEXT_BUNDLE) | `components/cctools/version`, extracted at build time from `cctools-<ver>-linux-x86_64.tar.gz` on Linux and `cctools-<ver>.pkg` on a Mac, verified against its release's `SHA256SUMS` | ✅ github-releases manager tracks `Mavergreen/cctools` | builds and tests on the bump's branch, and does **not** repackage (see Conformance deviations, `release-input`) |
| python315, the `python3` the 10.9 guest tier installs for the macOS-only tests that run it (`build/guest-toolchain.sh`); no shipped byte comes from it | `components/python315/version`, its pkg fetched on the runner by `build/guest-toolchain.sh --fetch`, verified against its release's `SHA256SUMS`, with what it requires at shipyard's `install-products.sh` resolution | ✅ github-releases manager tracks `Mavergreen/python-315` | builds and tests on the bump's branch, and does **not** repackage (see Conformance deviations, `release-input`) |
| Electron-Converter, the upstream reference the Recaulk Electron runtime starts from; vendored at `electron/upstream` and read only by `tests/electron/`, so no shipped byte comes from it. `electron/runtime` starts from it (`electron/runtime/PROVENANCE.md`) | `components/electron-converter/version` (`DIGEST`, and `TREE_SHA256` of the vendored files) | ❌ untrackable: a newer upstream changes the reference the runtime is measured against, so it is adopted only with parity work, by `sh build/update-electron-converter.sh` | `tests/electron-vendored.sh` fails until `TREE_SHA256` matches the tree |
| Wowfunhappy's Aqua WebKit, which has two uses: the Electron runtime's stage-0 probes install it in the 10.9 guest on a probes dispatch, and the runtime's WebKit declarations are copied from its source (the next row); no shipped byte comes from it | `components/aquawebkit/version` (`VERSION`, and `SHA256` of `Aqua.WebKit.dmg`), fetched on the runner by `build/fetch-electron-probe-inputs.sh` from the release URL built from `VERSION`; `electron/tests/probes/verify.py` and the probe expect the `VERSION` it names | ✅ shipyard's preset tracks `Wowfunhappy/WebKit` (github-releases); its bump moves `VERSION` alone, so the bump's pull request fails until `SHA256` is updated and the declarations are recorded again (the next row): `release.yml`'s build job fetches the dmg and checks it on every run that does not publish (a probes dispatch does so in `on-mavericks`). A probes run then measures the new release | builds and tests on the bump's branch, and does **not** repackage (see Conformance deviations, `release-input`) |
| The same WebKit's source, from which `electron/sdk/include` declares the API the Electron runtime uses (the 10.9 SDK has none of it); compiled against, and no shipped byte comes from it yet | `electron/sdk/webkit-source` (`VERSION`, its tag's `COMMIT`, and the SHA-256 of each header cited), and `electron/sdk/sources.json` (each declaration's line and digest); `tests/electron/sdk-declarations-source.sh` checks both against GitHub on every run that does not publish | ❌ untrackable here: it follows `components/aquawebkit/version`, and only a person can judge a declaration that changed | `tests/electron-sdk.sh` fails, offline, until `VERSION` is the pinned one. By hand: put the files that `python3 electron/tests/sdk/declarations.py headers electron/sdk` lists, from the new tag's commit, in a directory by their paths; run `declarations.py record electron/sdk --source DIR --commit HASH --version VERSION`; and correct each header it refuses. Nothing repackages |
| What the probes install beside Aqua WebKit: node24 24.24.0-mavericks.6, with the openssl35 3.5.10-mavericks.15 and ca-certs 3.135.0-mavericks.8 it requires; no shipped byte comes from them | `electron/tests/probes/pins` (each download's SHA-256, and node24's `bin/node`), fetched on the runner by `build/fetch-electron-probe-inputs.sh` | ❌ untrackable here: they are the releases Drydock's baseline was measured with, so a newer one is adopted only with a new probes run | nothing repackages; the next probes dispatch installs the new pins |
| Electron's `electron-api.json`, which Electron publishes with each release: the Electron runtime's API inventory (`electron/content/I1-C0/inventory.json`) is generated from 307 of them; no shipped byte comes from them | `electron/content/electron-api.pins` (each release and its file's SHA-256), fetched by `electron/content/fetch-electron-api.sh`; the files, about 480 MB, are not committed, and the generated inventory is | ❌ untrackable here: a newer Electron changes the ids Drydock and Recaulk share, so it is adopted only by regenerating the inventory, with `electron/content/generate-inventory.py` | `tests/electron-content.sh` fails until the inventory is regenerated; nothing repackages |
| node24, whose headers and libnode the Electron runtime's Node parts are compiled and tested against; no shipped byte comes from it | `components/node24/version`, its pkg fetched by `build/fetch-node24.sh`, verified against its release's `SHA256SUMS` | ✅ github-releases manager tracks `Mavergreen/nodejs-24` | builds on the bump's branch, and does **not** repackage (see the release-input deviation below). CI doesn't run what it built, which takes 10.9: run `tests/electron/node-facts.sh` on a 10.9 machine after each bump and before the Electron runtime ships |
| The names that node24's libnode exports, which Drydock's converter compares a Node addon with (`electron/content/node-exports/`); no shipped byte comes from them | the `floor` of each Node in `electron/content/src/requirements.json`, whose released pkg is verified against its SHA256SUMS | ❌ untrackable here: a newer node24 needs no new list, and the floor moves only when the Electron runtime can't work with less | a new floor needs a new content and its list, from `electron/content/make-node-exports.sh`; `tests/electron-receipt.sh` fails until it is there |
| Apple's xnu 2422.115.4 tables for HFS+ file names, which say when two names are one on 10.9's disk (`electron/content/schemas/hfs-names.json`, under the APSL, whose notice it has); the Electron runtime's reader of receipts is built with the tables, which no release has yet | the two files' SHA-256 in `electron/content/hfsnames.py` | ❌ untrackable: 10.9.5's kernel is the last one | nothing |
| Unicode's canonical decompositions of the 523 characters that HFS+ leaves whole (`electron/runtime/content/nfc-names.json`), as Python's `unicodedata` has them; the same reader is built with them, which no release has yet | the committed file, which names its Unicode version | ❌ untrackable: Unicode never changes one, and adds few | `tests/electron/accept-c.sh` fails with a Python whose Unicode has more, until `electron/runtime/content/make-nfc-names.py` is run |
| Linux host GNU make (MacPorts' Makefile), and the updater's CMake and build tool | the runner's own (`ubuntu-latest`), unpinned; recorded in `build-info-release.txt` as `build-make`, `updater-cmake` and `updater-build-tool` | ❌ untrackable: the runner image provides them | a runner image bump can change them without a commit; exit: a pinned make and CMake for Linux hosts, which shipyard's queue tracks |
| Sparkle, via shipyard | shipyard's `fetch_sparkle_framework.sh`, pinned by hash there | ❌ untrackable here: shipyard owns that pin | follows shipyard |
| `tests/fixtures/libSystemWrapper-exports.txt` | committed | ❌ untrackable: a frozen record of what Wowfunhappy shipped | never bumped by a bot |

MacPorts' source is vendored as plain files in `vendor/macports-legacy-support`, so a native 10.9 build needs no git and no network. `TREE_SHA256` pins the files; `sh build/update-macports.sh` (the only networked step) refills them from GitHub's tarball of `DIGEST`, verified by `TARBALL_SHA256`, leaving out the tarball's five test symlinks. Renovate moves `REF`+`DIGEST`, and `.github/workflows/pins-bot.yml` writes the hashes and `vendor/` on Renovate's branch after checking that the tarball is the commit's tree.

clang22 builds Recaulk on every host, so the Linux build and a native build on 10.9 compile the same source with the same compiler. Its `llvm-ar --format=darwin` writes the archives: clang22's Linux archive has no `llvm-libtool-darwin`.

## Versioning

- self-upstream-date

## Declared state

- upstream: UPSTREAM_VERSION
- macports-legacy-support: components/macports-legacy-support/version

## Trust

- trust: none: shims SecTrust for callers and decides nothing

## Conformance deviations

- hold: Recaulk releases are batched, because every release rebuilds each consumer on macOS (about 72 runner-hours a week), so no push, Renovate bump or reconcile publishes; the owner session times each release with `cut-release.sh recaulk`, a person's local_release dispatch, after a landing it means to ship. Until: consumers no longer rebuild on every Recaulk release, or the family's macOS runner budget makes a release per landing affordable
- release-input:components/clang22/*: clang22 builds what Recaulk ships, but its pin is not in `## Declared state`, so no push that moves only it publishes. clang-22 repackages on every Recaulk release (it ships librecaulk.a), so a Recaulk release on a clang22 bump would have the two repos release each other forever. Cost: a clang22 bump changes Recaulk's bytes only at its next release for another reason, so the release that carries it does not say so. `tests/clang22-not-a-release-input.sh` holds this. Revisit when clang-22 no longer bundles Recaulk, or when shipyard can tell a repackage that only follows another's from one that starts a cycle.
- release-input:components/cctools/*: cctools' ld64 links the kext Recaulk ships, but cctools takes Recaulk through clang22's cfgs and releases on clang22 bumps, so a cctools pin that cut a Recaulk release would join the clang-22 cycle above. Same cost: a cctools bump changes the kext's bytes only at Recaulk's next release for another reason. `tests/clang22-not-a-release-input.sh` holds this too.
- release-input:components/drydock/*: drydock checks Recaulk in tests (`tests/strict-guard-consumer.sh`, `tests/objc-provider-groups.sh`, `tests/locale-collation.sh`) and builds nothing Recaulk ships, since the library build stopped running it, so a drydock bump changes no shipped byte and would cut a release of the same bytes. Its pin stays, so those tests check against the drydock it names. `tests/clang22-not-a-release-input.sh` holds this too. Revisit if a build step runs drydock again.
- release-input:components/python315/*: python315 runs the macOS-only tests on the 10.9 guest tier (`build/guest-toolchain.sh`) and builds nothing Recaulk ships, so a python315 bump changes no shipped byte and would cut a release of the same bytes. `tests/clang22-not-a-release-input.sh` holds this too. Revisit if a build step runs it.
- release-input:components/aquawebkit/*: Aqua WebKit is what the Electron runtime's stage-0 probes install in the 10.9 guest (`build/fetch-electron-probe-inputs.sh`), and what `electron/sdk` declares the API of; nothing Recaulk ships is built from it or runs it, so a bump changes no shipped byte and would cut a release of the same bytes. `tests/clang22-not-a-release-input.sh` holds this too. Revisit when the Electron runtime ships and requires it
- release-input:components/node24/*: node24 is what the Electron runtime's Node parts are compiled and tested against (`build/fetch-node24.sh`); nothing Recaulk ships is built from it yet, so a bump changes no shipped byte and would cut a release of the same bytes. `tests/clang22-not-a-release-input.sh` holds this too. Revisit when the Electron runtime ships
- self-upstream-exclude:components/clang22/linux-sha256: the pins bot's digest of the clang22 Linux archive; an ingredient pin, not Recaulk's own code
- install-path:Library/Extensions/*: RecaulkKPI.kext, the kernel back-fill macFUSE depends on; 10.9 loads third-party kexts only from here. It is in the manifest's outside list, so uninstalling Recaulk removes it
- cxxabi:usr/local/mavergreen/recaulk/lib/librecaulk-cxxabi-exports.a: deliberately defines `__ZTVN10__cxxabiv119__pointer_type_infoE` and `__ZTVN10__cxxabiv129__pointer_to_member_type_infoE`, the two C++ ABI vtables the system exports, so that libcxx22's `libc++abi.1.dylib`, its one intended consumer, exports them and every program reaching the C++ ABI through libcxx22 gets the current catch rules (README "C++ exceptions"); it is linked into nothing else. Exit: when libcxx22 carries those vtables itself
- vendored:vendor/macports-legacy-support: macports-legacy-support: MacPorts legacy-support is vendored unmodified so a clone builds with no network; build/update-macports.sh is its only writer and components/macports-legacy-support/version pins its TREE_SHA256
- vendored:electron/upstream: electron-converter: Electron-Converter's pinned commit, Recaulk's retained paths of it, committed unmodified as the Electron runtime's reference; build/update-electron-converter.sh is its only writer and components/electron-converter/version pins its TREE_SHA256
- self-upstream-exclude:electron/upstream/**: the vendored Electron-Converter reference, read only by tests; not in the pkg. Revisit when the Electron runtime ships from it
- arm64:usr/local/mavergreen/recaulk/lib/librecaulk-arm64.a: libcxx22's arm64 libc++abi.1.dylib and clang22's arm64 links, which developers and CI use on Apple Silicon to build and test Mavericks toolchains, take from it the one C++ ABI name macOS 11's arm64 libc++abi lacks (__cxa_init_primary_exception, which LLVM 22's libc++ needs)
- arm64:usr/local/mavergreen/recaulk/bin/recaulk-materialize: swift's toolchain and developers on Apple Silicon run it to materialize the 10.9 SDK views they build Mavericks targets against
- macos-runner:release.yml:modern-smoke: recaulk-materialize's arm64 slice must run natively on Apple Silicon before it ships (conventions check 37), and only a macOS runner has one; shipyard approved the slot 2026-11-24. Exit: when the family has an arm64 Mac test host that is not a GitHub runner, or the slice is no longer shipped
- macos-runner:electron-genuine.yml:genuine: the Electron runtime's conformance fixtures are held against genuine Electron's own answers, and Electron 28 and 44 run on neither 10.9 nor, as the Mac programs they are, on Linux. Only a person's dispatch starts it (`tests/electron-genuine-workflow.sh`), when the fixtures or the pinned versions change. Exit: when the family has an arm64 Mac test host that is not a GitHub runner, or the runtime no longer ships
- linux: recaulk-materialize and the back-fill libraries serve porters and CI cross-building Mavericks targets on Linux (swift's Linux build materializes its SDK view with it); x86_64 only, a tarball under opt/mavergreen/recaulk/, no .deb; recaulk-materialize is linked -static, so it has no glibc floor (it uses no NSS or dlopen)
- self-upstream-exclude:electron/runtime/**: the Electron runtime's host and JS, copied from Electron-Converter; not in the pkg. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:electron/tests/**: stage-0 probes of the Electron runtime, and their tests; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:electron/sdk/**: the SPI the Electron runtime uses, and the probe lines that show it; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:electron/content/**: the interface artifact's grammar and content, and what builds them; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:electron/launcher/**: the launcher converted apps will carry; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- sdk-pin:*/electron-launcher: states SDK 10.11 with minimum 10.9, though the pinned 10.9 SDK builds it, because WebKit reads the main program's SDK and lets an https page reach http servers below 10.11; `tests/electron-launcher.sh` holds it to exactly those two. Revisit before `I = 1` freezes its bytes
- self-upstream-exclude:electron/runtime-support/**: parts the Electron runtime will be built from; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:build/build-electron-launcher.sh: builds the Electron launcher; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:build/build-electron-probes.sh: builds the stage-0 probes; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:build/build-electron-panes.sh: builds the browser-pane probes; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:build/fetch-electron-probe-inputs.sh: fetches what the stage-0 probes install in the guest; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:build/fetch-node24.sh: fetches the node24 that the Electron runtime's Node parts are compiled and tested against; nothing Recaulk installs. Revisit when stage 5 ships the interface artifact
- self-upstream-exclude:release-notes/**: release-note sources; not in the pkg
- self-upstream-exclude:comment-reasons: the conventions gate's comment config; not in the pkg
- self-upstream-exclude:.claude/**: an agent's settings for working in this repo; not in the pkg

## Upstream release notes

No upstream release notes: Recaulk is its own upstream, and a MacPorts bump is an ingredient move that the notes' Build ingredients section names.

## Releasing

A push or a pull request builds and tests and never publishes. Only a run on `main` publishes, and only
by dispatch: the nightly reconcile dispatches `release.yml` when `UPSTREAM_VERSION` or the MacPorts pin on
`main` names a declared state that no release carries yet, or you can now:

    gh workflow run release.yml -R Mavergreen/recaulk --ref main

A dispatch on any other ref, like a push or a pull request (the pins bot pushes to Renovate's branch as the
pins-bot GitHub App, so its push starts the pull request's run that `main`'s required checks read), builds and
tests and never publishes.

A packaging-only re-release of the same declared state (a new `.N`):

    gh workflow run release.yml -R Mavergreen/recaulk --ref main -f repackage=true

A MacPorts bump dispatches that repackage by itself once it lands on `main`, which happens only after the
pins bot has filled `TARBALL_SHA256` on Renovate's branch. A clang22, cctools or drydock bump does not
(`release-input`, above): a clang22 bump lands on `main` once the pins bot has filled
`components/clang22/linux-sha256`.

## Contributor build

- standalone-build: make
