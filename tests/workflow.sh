#!/bin/sh
# platform: host-agnostic
set -eu
cd "$(dirname "$0")/.."
w=.github/workflows/release.yml
grep -Eq 'uses: Mavergreen/shipyard/\.github/actions/install@v1' "$w" \
  || { echo "install action not pinned to @v1"; exit 1; }
# spec: shipyard SKILL.md "shipyard: consume its facilities" -- one shipyard per run: version-check publishes the
#       version its install got; every later install takes it, so v1 moving between jobs can't split a run
grep -q 'shipyard_version: \${{ steps.shipyard.outputs.version }}' "$w" \
  || { echo "version-check must publish its shipyard version"; exit 1; }
n_inst="$(grep -c 'uses: Mavergreen/shipyard/\.github/actions/install@v1' "$w")"
n_pin="$(grep -cE '^          version: \$\{\{ needs\.(version-check|build)\.outputs\.shipyard_version \}\}$' "$w")"
[ "$n_pin" -eq $((n_inst - 1)) ] \
  || { echo "every shipyard install after version-check's must take its version ($n_pin of $((n_inst - 1)))"; exit 1; }
grep -q 'cmake --install' "$w" && { echo "must NOT hand-install shipyard in CI"; exit 1; }
grep -q 'submodule' "$w" && { echo "must NOT submodule shipyard"; exit 1; }
grep -q 'build/version.sh' "$w" && { echo "the version is derived in the workflow, not by build/version.sh"; exit 1; }
grep -Eq '^[[:space:]]*tags:' "$w" && { echo "a tag must not trigger a release"; exit 1; }
grep -q 'build/build-lib.sh' "$w" || { echo "workflow must build the library"; exit 1; }
grep -q 'build/package-pkg.sh' "$w" || { echo "workflow must package"; exit 1; }
grep -q 'SPARKLE_PRIVATE_KEY' "$w" || { echo "workflow must sign"; exit 1; }
grep -q 'publish-release.yml@v1' "$w" || { echo "workflow must publish via the shared publish-release.yml"; exit 1; }
grep -q 'gh release create' "$w" && { echo "must NOT hand-roll publishing; use publish-release.yml"; exit 1; }
grep -q 'RELEASE_NOTES.md' "$w" || { echo "the notes must travel in the artifact as RELEASE_NOTES.md"; exit 1; }
grep -q 'fetch-depth: 0' "$w" || { echo "checkout must fetch tags (fetch-depth: 0)"; exit 1; }

lineof() { grep -n "$1" "$w" | head -1 | cut -d: -f1; }
b="$(lineof 'sh build/build-lib.sh')"; t="$(lineof 'sh "\$SHIPYARD_SCRIPTS/run-repo-tests.sh"')"
[ -n "$b" ] && [ -n "$t" ] && [ "$b" -lt "$t" ] || { echo "build-lib.sh must run before run-repo-tests.sh"; exit 1; }
for s in release-state-record.sh check-ingredient-pins.sh stand-in-feeds.sh; do
  grep -q "$s" "$w" || { echo "workflow must call $s"; exit 1; }
done
grep -q -- '--product recaulk' "$w" || { echo "signing must use --product recaulk"; exit 1; }
grep -q -- '--product Recaulk' "$w" || { echo "notes must use --product Recaulk"; exit 1; }
grep -q 'recaulk_build_dir)/stage/usr/local/mavergreen/recaulk/share/recaulk/notices.tsv" dist/recaulk-notices.tsv$' "$w" || { echo "the release must attach the installed notices.tsv as recaulk-notices.tsv (README.md \"Licences\")"; exit 1; }
grep -q 'name: Exactly one .pkg, named recaulk-<version>.pkg' "$w" || { echo "the one-pkg step is missing"; exit 1; }
# spec: the conventions SKILL.md "Standalone archive" -- the archive package-pkg.sh makes ships beside the pkg, and the
#       notes' Standalone archive section (release-notes.sh --standalone) names it: no installer, no updater
grep -q 'cp "\$pkg" "\$sa" ' "$w" || { echo "the release must copy recaulk-<version>-macos-x86_64.tar.gz into dist/"; exit 1; }
grep -q -- '--standalone "dist/recaulk-\$VER-macos-x86_64.tar.gz"' "$w" || { echo "the notes must name the standalone archive (release-notes.sh --standalone)"; exit 1; }
tmp="$(mktemp -d "${TMPDIR:-/tmp}/workflow.XXXXXX")"   # template: 10.9 BSD mktemp requires one
trap 'rm -rf "$tmp"' EXIT
awk '
  /^ *id: ver$/ { seen = 1; next }
  seen && !on && /^ *run: \|$/ { on = 1; next }
  on { if ($0 !~ /^ *$/ && $0 !~ /^          /) exit; sub(/^          /, ""); print }
' "$w" > "$tmp/ver.sh"
[ -s "$tmp/ver.sh" ] || { echo "could not extract the ver step's script"; exit 1; }
mkdir "$tmp/stubs" "$tmp/repo"
# spec: SKILL.md "A release is a declared state, not an event" (QUEUE 230) -- release-decision.sh decides version, publish and mode for every event (its own tests
#       hold the event matrix); the ver step passes its answer through unchanged
printf '#!/bin/sh\n[ "$*" = "--product recaulk --repo Mavergreen/recaulk" ] || exit 9\nprintf "version=20261005.7\\npublish=%%s\\nmode=auto\\nreason=stub\\n" "$STUB_PUBLISH"\n' > "$tmp/stubs/release-decision.sh"
printf '#!/bin/sh\necho "$*" > "%s/check-args"\n' "$tmp" > "$tmp/stubs/check-release-version.sh"
printf '20261005\n' > "$tmp/repo/UPSTREAM_VERSION"
run_ver() {   # the ver step: $1 the publish release-decision.sh answers, $2 the electron_probes input
  rm -f "$tmp/out"
  ( cd "$tmp/repo" && GITHUB_SHA=0123abc GITHUB_REPOSITORY=Mavergreen/recaulk STUB_PUBLISH="$1" ELECTRON_PROBES="$2" RUNNER_TEMP="$tmp" \
      SHIPYARD_SCRIPTS="$tmp/stubs" GITHUB_OUTPUT="$tmp/out" sh -c "git init -q . 2>/dev/null; sh \"$tmp/ver.sh\"" > "$tmp/ver-out" )
}
ver_publish() {
  run_ver "$1" false || { echo "the ver step's script failed for publish=$1"; exit 1; }
  # spec: the conventions SKILL.md "Versioning" -- the same step checks the version, publishing exactly when it publishes
  p="$(sed -n 's/^publish=//p' "$tmp/out")"
  grep -q -- "--product recaulk --version 20261005.7 .* --mode auto --publishing $p\$" "$tmp/check-args" \
    || { echo "the ver step must run check-release-version.sh with --publishing $p: $(cat "$tmp/check-args")"; exit 1; }
  printf '%s\n' "$p"
}
for want in yes no; do
  got="$(ver_publish "$want")"
  [ "$got" = "$want" ] || { echo "release-decision.sh said publish=$want, the ver step said $got"; exit 1; }
done
[ "$(sed -n 's/^ver=//p' "$tmp/out")" = 20261005.7 ] || { echo "the ver step must take its version from release-decision.sh"; exit 1; }
# spec: electron/tests/probes/guest-run.sh -- the probes change the guest (system frameworks, keychain, packet filter)
#       before on-mavericks is done with it, so no run that publishes may carry them
! run_ver yes true && grep -qxF '::error::electron_probes cannot run in a run that publishes: dispatch it from a branch other than main, or without electron_probes' "$tmp/ver-out" \
  || { echo "version-check must refuse electron_probes in a run that publishes, saying why"; exit 1; }
run_ver no true || { echo "version-check must accept electron_probes in a run that publishes nothing"; exit 1; }
grep -qxF '          ELECTRON_PROBES: ${{ inputs.electron_probes }}' "$w" \
  || { echo "the ver step must be given inputs.electron_probes"; exit 1; }
! grep -Eq 'release-(mode|needed)\.sh' "$w" || { echo "release.yml must decide only through release-decision.sh"; exit 1; }
[ "$(sed -n '/^jobs:/,$p' "$w" | grep -c "github.ref == 'refs/heads/main'")" -eq 3 ] || { echo "scan, publish and modern-smoke must each require github.ref == 'refs/heads/main'"; exit 1; }
# spec: shipyard QUEUE 278 -- the concurrency group is shipyard's own release.yml's, so pushes to main queue in one group
sed -n '/^concurrency:/,/^  cancel-in-progress:/p' "$w" | grep -qF "|| github.event_name == 'push' && github.ref == 'refs/heads/main')" \
  || { echo "release.yml's concurrency group must queue pushes to main, as shipyard's does"; exit 1; }
if grep -q 'dist/' "$w"; then
  grep -Eq '^dist/' .mavericks-intree || { echo "release.yml writes dist/, so .mavericks-intree must list it"; exit 1; }
fi
# spec: shipyard 2026-11-29: the family's release trigger is push to main plus pull_request; a branch push would build a PR twice.
rel_push="$(sed -n '/^  push:$/,/^  [a-z_]*:$/p' "$w" | sed '1d;$d')"
[ "$rel_push" = '    branches: [main]' ] || { echo "release.yml must trigger on push to main only (pull_request covers branches)"; exit 1; }
rc=.github/workflows/reconcile.yml
grep -q 'actions: write' "$rc" || { echo "reconcile.yml needs actions: write"; exit 1; }
# spec: SKILL.md "A release is a declared state, not an event" (QUEUE 230) -- the push run is the one publisher; no caller dispatches a second
[ ! -e .github/workflows/repackage-on-ingredient-bump.yml ] || { echo "repackage-on-ingredient-bump.yml must not exist"; exit 1; }
pb=.github/workflows/pins-bot.yml
on_block="$(sed -n '/^on:/,/^permissions:/p' "$pb" | sed '1d;$d' | grep -v '^[[:space:]]*$')"
[ "$(printf '%s\n' "$on_block" | grep -Ec '^  [a-z_]+:')" -eq 1 ] && printf '%s\n' "$on_block" | grep -Eq '^  push:$' \
  || { echo "pins-bot.yml must trigger on push only"; exit 1; }
[ "$(printf '%s\n' "$on_block" | wc -l | tr -d ' ')" -eq 2 ] && printf '%s\n' "$on_block" | grep -Eq "^    branches: \['renovate/\*\*'\]$" \
  || { echo "pins-bot.yml must trigger on renovate/** only"; exit 1; }
grep -q '^permissions: {}$' "$pb" || { echo "pins-bot.yml must have permissions: {} at the top"; exit 1; }
push_job="$(sed -n '/^  push:$/,$p' "$pb")"
[ "$(printf '%s\n' "$push_job" | grep -A1 '^    permissions:$' | tail -1)" = '      contents: read' ] \
  && ! printf '%s\n' "$push_job" | grep -Eq '^ +(contents|actions): write$' \
  || { echo "pins-bot.yml's push job: its GITHUB_TOKEN must read only"; exit 1; }
printf '%s\n' "$push_job" | grep -qx '        uses: actions/create-github-app-token@v3' \
  && printf '%s\n' "$push_job" | grep -qx '          client-id: ${{ vars.PINS_BOT_CLIENT_ID }}' \
  && printf '%s\n' "$push_job" | grep -qx '          private-key: ${{ secrets.PINS_BOT_PRIVATE_KEY }}' \
  && [ "$(printf '%s\n' "$push_job" | grep -c '^ *permission-')" -eq 1 ] \
  && printf '%s\n' "$push_job" | grep -qx '          permission-contents: write' \
  && printf '%s\n' "$push_job" | grep -qx '          token: ${{ steps.app.outputs.token }}' \
  || { echo "pins-bot.yml's push job must push with the pins-bot App's token, contents: write alone"; exit 1; }
! grep -q 'gh workflow run\|GH_TOKEN\|github.token' "$pb" || { echo "pins-bot.yml must dispatch nothing and write with no GITHUB_TOKEN"; exit 1; }
grep -qF "user.email='342268518+mavergreen-pins-bot[bot]@users.noreply.github.com'" "$pb" \
  || { echo "pins-bot.yml must commit as the pins-bot App's bot"; exit 1; }
grep -qxF "  group: pins-bot-\${{ github.ref }}\${{ github.actor == 'mavergreen-pins-bot[bot]' && format('-{0}', github.run_id) || '' }}" "$pb" \
  && sed -n '/^  pins:$/,/^  push:$/p' "$pb" | grep -qxF "    if: github.actor != 'mavergreen-pins-bot[bot]'" \
  || { echo "pins-bot.yml: the run the bot's own push starts must not cancel the run that pushed, nor check again"; exit 1; }
# spec: README.md "Tests" -- runtime tests build on the runner and run on a 10.9 guest, never Rosetta
for f in .github/workflows/*.yml; do
  ! grep -n -i -E 'rosetta|arch -x86_64' "$f" || { echo "$f relies on Rosetta"; exit 1; }
done
grep -q 'RECAULK_TEST_PHASE: build' "$w" || { echo "the build job's tests must run in the build phase"; exit 1; }
grep -q 'name: recaulk-tests' "$w" || { echo "the build job must hand the guest its build tree, as artifact recaulk-tests"; exit 1; }
job() { sed -n "/^  $1:\$/,/^  [a-z-]*:\$/p" "$w" | sed '$d' | grep -v '^ *#'; }
om="$(job on-mavericks)"
[ -n "$om" ] || { echo "no on-mavericks job"; exit 1; }
for want in 'needs: \[build\]' 'timeout-minutes: \$\{\{ inputs\.electron_probes && 120 \|\| 60 \}\}' 'uses: Mavergreen/mavericks-vm@v1' 'copyback: false' \
    'image-key: \$\{\{ secrets.MAVERICKS_VM_KEY \}\}' \
    'sudo installer -pkg "dist/recaulk-\$RECAULK_VERSION.pkg" -target /' \
    'RECAULK_VERSION: \$\{\{ needs.build.outputs.ver \}\}' \
    'got="\$\(/usr/libexec/PlistBuddy -c .Print :version. /usr/local/mavergreen/recaulk/mavergreen.plist\)"' \
    '/usr/local/bin/mavergreen check' \
    'aqua-session: true' \
    'RECAULK_BUILD="\$PWD/mm-build/recaulk" RECAULK_INSTALLED=/usr/local/mavergreen/recaulk /usr/local/bin/guest-macosx-aqua sh tests/guest/run-runtime-tests.sh \|\| late="\$late run-runtime-tests.sh"' \
    'sh build/launch-updater.sh \|\| late="\$late launch-updater.sh"' \
    'if \[ "\$\{RECAULK_ELECTRON_PROBES:-\}" = true \]; then sh electron-probes/probes/guest-lanes.sh electron-probe-inputs; fi'; do
  printf '%s\n' "$om" | grep -Eq "^ *(- )?$want\$" || { echo "the on-mavericks job lacks a line $want"; exit 1; }
done
# spec: electron/tests/probes/guest-run.sh -- a guest run is scarce, so what fails after the install does not stop the probes;
#       it is told and fails the job when the script ends, however it ends
[ "$(printf '%s\n' "$om" | sed -n '/^            late=$/,/launch-updater\.sh/p' | sed 's/^ *//')" = 'late=
trap '\''[ -z "$late" ] || { echo "FAIL: after the pkg was installed, these failed:$late; see above"; exit 1; }'\'' EXIT
RECAULK_BUILD="$PWD/mm-build/recaulk" RECAULK_INSTALLED=/usr/local/mavergreen/recaulk /usr/local/bin/guest-macosx-aqua sh tests/guest/run-runtime-tests.sh || late="$late run-runtime-tests.sh"
sh build/launch-updater.sh || late="$late launch-updater.sh"' ] && [ "$(printf '%s\n' "$om" | grep -c "^ *trap ")" -eq 1 ] \
  || { echo "on-mavericks must keep a failure after the install for its end, and fail then"; exit 1; }
# spec: tests/guest/run-runtime-tests.sh --before-install -- the tests that need a system without the pkg run right before
#       it is installed, so after a Recaulk the image carried is gone
[ "$(printf '%s\n' "$om" | grep -A1 'run-runtime-tests\.sh --before-install')" = \
  '            RECAULK_BUILD="$PWD/mm-build/recaulk" /usr/local/bin/guest-macosx-aqua sh tests/guest/run-runtime-tests.sh --before-install || { early=$?; echo "FAIL: the tests before the install exited $early; going on, and this job will fail"; }
            sudo installer -pkg "dist/recaulk-$RECAULK_VERSION.pkg" -target /' ] \
  || { echo "on-mavericks must run the tests marked (RECAULK_BEFORE_INSTALL) right before it installs the pkg"; exit 1; }
[ "$(printf '%s\n' "$om" | grep -c '^    if:')" -eq 1 ] \
  && printf '%s\n' "$om" | grep -qxF "    if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository" \
  || { echo "on-mavericks may be skipped only for a fork's pull request"; exit 1; }
! printf '%s\n' "$om" | grep -q 'continue-on-error' || { echo "on-mavericks must not continue on error: publish needs it to pass"; exit 1; }
# spec: tests/guest/run-macos-tier.sh -- the macOS-only tests that need only family packages run on the 10.9 guest every
#       run, in a job of their own; only a fork's pull request, which gets no secrets to boot the guest and never
#       publishes, skips it, as it skips on-mavericks; any other run that cannot boot the guest fails rather than passes
mt="$(job on-mavericks-macos-tier)"
[ -n "$mt" ] || { echo "no on-mavericks-macos-tier job"; exit 1; }
for want in 'needs: \[build\]' 'runs-on: ubuntu-latest' 'timeout-minutes: 90' 'uses: Mavergreen/mavericks-vm@v1' \
    'uses: Mavergreen/shipyard/\.github/actions/install@v1' 'copyback: false' 'persist-credentials: false' \
    'image-key: \$\{\{ secrets.MAVERICKS_VM_KEY \}\}' 'name: recaulk-tests' 'name: recaulk' \
    'RECAULK_PKG="dist/recaulk-\$RECAULK_VERSION\.pkg" sh build/guest-toolchain\.sh --fetch guest-toolchain' \
    'sh tests/guest/install-macos-tier\.sh guest-toolchain' \
    'SHIPYARD_SCRIPTS=/usr/local/mavergreen/shipyard/share/cmake/MavericksShipyard/scripts sh tests/guest/run-macos-tier\.sh' \
    'sh tests/guest/install-macos-tier\.sh --time-rule guest-toolchain'; do
  printf '%s\n' "$mt" | grep -Eq "^ *(- )?$want\$" || { echo "the on-mavericks-macos-tier job lacks a line $want"; exit 1; }
done
[ "$(printf '%s\n' "$mt" | grep -c '^    if:')" -eq 1 ] \
  && printf '%s\n' "$mt" | grep -qxF "    if: github.event_name != 'pull_request' || github.event.pull_request.head.repo.full_name == github.repository" \
  || { echo "on-mavericks-macos-tier may be skipped only for a fork's pull request"; exit 1; }
! printf '%s\n' "$mt" | grep -q 'continue-on-error' || { echo "on-mavericks-macos-tier must not continue on error: publish needs it to pass"; exit 1; }
[ "$(printf '%s\n' "$mt" | grep -A3 '^    permissions:$' | sed 1d | tr -d ' ' | tr '\n' ' ')" = 'contents:read packages:write steps: ' ] \
  || { echo "on-mavericks-macos-tier's GITHUB_TOKEN reads contents and writes packages (mavericks-vm's image cache), as on-mavericks's"; exit 1; }
[ "$(printf '%s\n' "$om" | grep -A3 '^    permissions:$' | sed 1d | tr -d ' ' | tr '\n' ' ')" = 'contents:read packages:write steps: ' ] \
  || { echo "on-mavericks's permissions moved; keep on-mavericks-macos-tier's the same"; exit 1; }
sed -n '/^  publish:$/,/^  [a-z-]*:$/p' "$w" | grep -Eq 'needs: \[.*on-mavericks-macos-tier.*\]' \
  || { echo "publish must wait for on-mavericks-macos-tier"; exit 1; }
job publish | grep -Eq '^    needs: \[.*fixture-honesty.*\]' \
  || { echo "publish must wait for fixture-honesty: a failed honest rebuild must not publish"; exit 1; }
# spec: INGREDIENTS.md "Conformance deviations", macos-runner -- modern-smoke alone runs on macOS, late, and publish
#       waits for it
[ "$(grep -Ec '^ +runs-on: .*macos' "$w")" -eq 1 ] && job modern-smoke | grep -q '^    runs-on: macos-26$' \
  || { echo "only modern-smoke runs on a macOS runner (macos-26)"; exit 1; }
job modern-smoke | grep -qxF '    needs: [version-check, build, on-mavericks]' || { echo "modern-smoke starts after version-check, build and on-mavericks"; exit 1; }
job modern-smoke | grep -q 'installer' && { echo "modern-smoke expands the pkg; it never installs it on macOS 26"; exit 1; }
job publish | grep -q '^    needs: .*modern-smoke' || { echo "publish needs modern-smoke"; exit 1; }
# spec: shipyard conventions check 39, "Smoke only in a publishing run" -- modern-smoke runs only when publish will
#       run: its if: carries every term of publish's, so a push that releases nothing spends no macOS runner
job modern-smoke | grep -qxF "    if: needs.build.outputs.publish == 'yes' && github.ref == 'refs/heads/main'" \
  || { echo "modern-smoke runs only in a publishing run (publish's own if:)"; exit 1; }
job build | grep -q '^    runs-on: ubuntu-latest$' || { echo "the build job runs on Linux"; exit 1; }
job build | grep -q 'run-repo-tests.sh" --strict-host$' || { echo "the build job runs every host-agnostic test with --strict-host"; exit 1; }
req="$(job required | sed -n 's/^    needs: \[\(.*\)\]$/\1/p' | tr -d ' ' | tr ',' '\n' | LC_ALL=C sort)"
others="$(sed -n '/^jobs:$/,$p' "$w" | grep -E '^  [a-z-]+:$' | sed 's/^  //; s/:$//' | grep -vx required | LC_ALL=C sort)"
[ -n "$req" ] && [ "$req" = "$others" ] || { echo "required (release) must need every other job: needs [$(printf '%s ' $req)], jobs [$(printf '%s ' $others)]"; exit 1; }
# spec: README.md "Tests" -- a release dispatch tests at full depth and honestly; every run proves the release-build
#       fixture's declarations by rebuilding it from them alone and comparing it with the stage the build job shipped
job build | grep -qxF "          RELEASE_RUN: \${{ inputs.repackage || needs.version-check.outputs.publish == 'yes' }}" \
  && job build | grep -qxF '          if [ "$RELEASE_RUN" = true ]; then' \
  && job build | grep -qxF '            SHIPYARD_TEST_DEPTH=full SHIPYARD_FIXTURE_HONESTY=1' \
  && job build | grep -qxF '    needs: [version-check]' \
  || { echo "a publishing run or a release dispatch tests at SHIPYARD_TEST_DEPTH=full with SHIPYARD_FIXTURE_HONESTY=1"; exit 1; }
fh="$(job fixture-honesty)"
[ -n "$fh" ] || { echo "no fixture-honesty job"; exit 1; }
for want in 'needs: \[build\]' 'runs-on: ubuntu-latest' 'uses: Mavergreen/shipyard/\.github/actions/install@v1' 'name: recaulk-tests' \
    'persist-credentials: false' \
    'run: mkdir "\$RUNNER_TEMP/shipped" && tar -xpzf "\$RUNNER_TEMP/recaulk-tests\.tgz" -C "\$RUNNER_TEMP/shipped"' \
    'run: sh build/fixture-honesty\.sh "\$RUNNER_TEMP/shipped/stage" "\$RUNNER_TEMP/shipped/release-build\.explain"'; do
  printf '%s\n' "$fh" | grep -Eq "^ *(- )?$want\$" || { echo "the fixture-honesty job lacks a line $want"; exit 1; }
done
[ "$(printf '%s\n' "$fh" | grep -A2 '^    permissions:$' | sed 1d | tr -d ' ' | tr '\n' ' ')" = 'contents:read steps: ' ] \
  || { echo "fixture-honesty's GITHUB_TOKEN reads contents and nothing else"; exit 1; }
! printf '%s\n' "$fh" | grep -Eq '^    (if|continue-on-error):' || { echo "fixture-honesty runs on every run and must pass"; exit 1; }
e="$(lineof 'sh build/fixture-honesty.sh --print-explain > "\$RUNNER_TEMP/release-build.explain"')"
k="$(lineof 'sh build/fixture-honesty.sh --print-key > "\$RUNNER_TEMP/release-build.key"')"
# spec: build/fixture-honesty.sh same_inputs -- the build job records its key lines right after build-lib.sh, before the
#       tests, as fixture-honesty records its own right after its build: shipyard keys an installed SDK
[ -n "$e" ] && [ -n "$k" ] && [ "$b" -lt "$e" ] && [ "$e" -lt "$t" ] && [ "$k" -lt "$t" ] \
  || { echo "the build job records release-build's key lines and key between build-lib.sh and run-repo-tests.sh"; exit 1; }
job build | grep -qxF '          cp "$RUNNER_TEMP/release-build.explain" "$RUNNER_TEMP/release-build.key" "$B/"' \
  && grep -q 'tar -czf "\$RUNNER_TEMP/recaulk-tests.tgz" stage release-build.explain release-build.key ' "$w" \
  || { echo "recaulk-tests must carry the stage fixture-honesty compares and the key lines of the inputs it was built from"; exit 1; }
! grep -q 'secrets: inherit' "$w"|| { echo "no job inherits every secret"; exit 1; }
stray="$(awk '/^  [a-z-]+:$/ { j = $1 } /^      - / { st = $0 } /SPARKLE_PRIVATE_KEY/ && j != "scan:" && !(j == "build:" && st ~ /- name: EdDSA-sign the .pkg/) { print NR ": " $0 }' "$w")"
[ -z "$stray" ] || { echo "SPARKLE_PRIVATE_KEY may appear only in the build job's signing step and the scan job: $stray"; exit 1; }
sed -n '/^  publish:$/,/^  [a-z-]*:$/p' "$w" | grep -Eq 'needs: \[.*on-mavericks.*\]' \
  || { echo "publish must wait for on-mavericks"; exit 1; }
# spec: electron/tests/probes/guest-run.sh -- the Electron runtime's stage-0 probes run only when a dispatch asks:
#       without the input (push and pull_request have none) every step that serves them is skipped
[ "$(awk '/^      electron_probes:$/ { on = 1; next } on && !/^        / { exit } on' "$w" | tr -d ' ' | tr '\n' ' ')" = \
  'description:"RuntheElectronruntime'"'"'sstage-0probesinthe10.9guest" type:boolean default:false ' ] \
  || { echo "workflow_dispatch needs the boolean input electron_probes, default false"; exit 1; }
# spec: electron/tests/probes/guest-run.sh -- steps NAMES: each step of the job on stdin that mentions NAMES, one per line: "gated" or the step's first line
steps() {
  awk -v want="$1" '
    function judge() { if (step ~ want) print (step ~ /\n        if: inputs\.electron_probes\n/ ? "gated" : first) }
    /^      - / { judge(); step = $0 "\n"; first = $0; next }
    step != "" { step = step $0 "\n" }
    END { judge() }'
}
[ "$(job build | steps 'electron-probes\.tgz' | tr '\n' ' ')" = 'gated gated ' ] \
  || { echo "the build job must pack the probes and upload artifact electron-probes, each only when asked"; exit 1; }
# spec: tests/electron/probes-build.sh -- the probes the guest gets are the build probes-build.sh tested, built once
! grep -q 'build-electron-probes\.sh' "$w" \
  && job build | grep -qxF '          PROBES_BUILD_OUT: ${{ runner.temp }}/electron-probes' \
  && [ "$(job build | steps 'PROBES_BUILD_OUT' | grep -c .)" -eq 1 ] \
  && job build | steps 'PROBES_BUILD_OUT' | grep -qv gated \
  || { echo "probes-build.sh builds the probes once, on every run, into \$RUNNER_TEMP/electron-probes"; exit 1; }
job build | grep -qxF '          (cd "$RUNNER_TEMP/electron-probes" && tar -czf "$RUNNER_TEMP/electron-probes.tgz" wkprobe wkprobe-a.app wkprobe-b.app probes)' \
  && job build | grep -qxF '          name: electron-probes' \
  || { echo "the probes travel as artifact electron-probes, a tarball"; exit 1; }
# spec: tests/electron/probes-build.sh -- run-repo-tests.sh takes only the top level of tests/, so nothing else runs it
job build | grep -qxF '          sh tests/electron/probes-build.sh' && job build | grep -qxF '          sh tests/electron/probes-verify.sh' \
  && [ "$(job build | steps 'tests/electron/probes-' | grep -c .)" -eq 1 ] && ! job build | steps 'tests/electron/probes-' | grep -qx gated \
  || { echo "the build job must run tests/electron/probes-build.sh and probes-verify.sh on every run"; exit 1; }
# spec: tests/electron/accept-c.sh -- likewise
job build | grep -qxF '        run: sh tests/electron/accept-c.sh' && [ "$(job build | steps 'tests/electron/accept-c' | grep -c .)" -eq 1 ] \
  && ! job build | steps 'tests/electron/accept-c' | grep -qx gated \
  || { echo "the build job must run tests/electron/accept-c.sh on every run"; exit 1; }
# spec: tests/electron/loader.sh -- likewise
job build | grep -qxF '        run: sh tests/electron/loader.sh' && [ "$(job build | steps 'tests/electron/loader' | grep -c .)" -eq 1 ] \
  && ! job build | steps 'tests/electron/loader' | grep -qx gated \
  || { echo "the build job must run tests/electron/loader.sh on every run"; exit 1; }
[ "$(printf '%s\n' "$om" | steps 'electron-probe|MavericksShipyard|shipyard/|apt-get' | grep -vxF '      - name: Install this run'"'"'s pkg on Mac OS X 10.9, run the runtime tests against it and launch the updater' | grep -vxF '      - name: Run the probes that need a fresh user, logged in by a restart of the guest' | tr '\n' ' ')" = 'gated gated gated gated gated ' ] \
  || { echo "on-mavericks: the shipyard install and the probes' download, unpack, selection and fetch run only when asked"; exit 1; }
printf '%s\n' "$om" | grep -qxF '          name: electron-probes' \
  && printf '%s\n' "$om" | grep -qxF '        run: mkdir electron-probes && tar -xzf "$RUNNER_TEMP/electron-probes.tgz" -C electron-probes' \
  && printf '%s\n' "$om" | grep -qxF '          sh build/fetch-electron-probe-inputs.sh electron-probe-inputs' \
  || { echo "on-mavericks must unpack the probes into electron-probes/ and fetch electron-probe-inputs"; exit 1; }
printf '%s\n' "$om" | grep -qxF '          RECAULK_ELECTRON_PROBES: ${{ inputs.electron_probes }}' \
  && printf '%s\n' "$om" | grep -qxF '          envs: RECAULK_VERSION RECAULK_KEXT_LOAD RECAULK_ELECTRON_PROBES' \
  || { echo "the guest step must pass RECAULK_ELECTRON_PROBES in"; exit 1; }
# spec: electron/tests/probes/guest-run.sh -- the guest's script runs the probes only when asked, and last: after the
#       runtime tests and the updater, so nothing the probes change in the guest reaches a check publish waits on
[ "$(printf '%s\n' "$om" | grep -A2 'sh tests/guest/run-runtime-tests\.sh || late=' | sed 1d)" = \
  '            sh build/launch-updater.sh || late="$late launch-updater.sh"
            if [ "${RECAULK_ELECTRON_PROBES:-}" = true ]; then sh electron-probes/probes/guest-lanes.sh electron-probe-inputs; fi' ] \
  || { echo "the guest runs launch-updater.sh after run-runtime-tests.sh, then guest-lanes.sh when asked"; exit 1; }
# spec: electron/tests/probes/selection.py -- the runner reads the selection from the build the guest gets, before it boots, so one
#       that build cannot run stops the job there. Only with node selected is there a prepare, before the login, and no sampling of the guest's processes; and
#       no guest is cached after a prepare
[ "$(printf '%s\n' "$om" | grep -A3 '^      - name: Read what the probes run$')" = \
  '      - name: Read what the probes run
        if: inputs.electron_probes
        id: probes
        run: python3 electron-probes/probes/selection.py output >> "$GITHUB_OUTPUT"' ] \
  && [ "$(printf '%s\n' "$om" | grep -e '^      - name: Unpack the probes' -e '^      - name: Read what the probes run' | tail -1)" = '      - name: Read what the probes run' ] \
  && [ "$(printf '%s\n' "$om" | grep -n -e 'id: probes$' -e 'uses: Mavergreen/mavericks-vm@' | sed 's/^[0-9]*: *//' | tr '\n' ' ')" = 'id: probes uses: Mavergreen/mavericks-vm@v1 ' ] \
  && [ "$(printf '%s\n' "$om" | grep -c 'steps\.probes')" -eq 3 ] \
  && printf '%s\n' "$om" | grep -qxF "          prepare: \${{ steps.probes.outputs.node == 'true' && 'sh electron-probes/probes/guest-prepare.sh' || '' }}" \
  && printf '%s\n' "$om" | grep -qxF "          watch-processes: \${{ steps.probes.outputs.node != 'true' }}" \
  && printf '%s\n' "$om" | grep -qxF '          cache-after-prepare: false' \
  || { echo "on-mavericks must read the probes' selection before the guest, and give node its prepare, unwatched and uncached"; exit 1; }
# spec: electron/tests/probes/selection.py FRESH -- what needs the fresh user runs once, in a step after the guest's: exactly when the selection
#       says fresh=true, for which guest-lanes.sh runs nothing before it, and whether or not the runtime tests passed
[ "$(printf '%s\n' "$om" | grep -A2 '^      - name: Run the probes that need a fresh user')" = \
  '      - name: Run the probes that need a fresh user, logged in by a restart of the guest
        if: ${{ !cancelled() && inputs.electron_probes && steps.probes.outputs.fresh == '"'true'"' }}
        run: sh electron-probes/probes/runner-fresh-user.sh electron-probes/probes electron-probe-inputs' ] \
  && [ "$(printf '%s\n' "$om" | grep -e '^      - name: ' -e '^      - uses: ' | tail -1)" = '      - name: Run the probes that need a fresh user, logged in by a restart of the guest' ] \
  || { echo "on-mavericks must end with the step that runs what needs the fresh user"; exit 1; }
# spec: electron/tests/probes/guest-run.sh -- nothing else changes on a probes dispatch: every line of release.yml that
#       reads the input, or a variable it becomes, is one of these, so a use not reviewed here fails
uses="$(grep -E 'electron_probes|ELECTRON_PROBES' "$w" | sed 's/^ *//' | LC_ALL=C sort | uniq -c | sed 's/^ *//')"
[ "$uses" = '1 ELECTRON_PROBES: ${{ inputs.electron_probes }}
1 RECAULK_ELECTRON_PROBES: ${{ inputs.electron_probes }}
1 echo "::error::electron_probes cannot run in a run that publishes: dispatch it from a branch other than main, or without electron_probes"; exit 1
1 electron_probes:
1 envs: RECAULK_VERSION RECAULK_KEXT_LOAD RECAULK_ELECTRON_PROBES
1 if [ "$pub" = yes ] && [ "${ELECTRON_PROBES:-}" = true ]; then
1 if [ "${RECAULK_ELECTRON_PROBES:-}" = true ]; then sh electron-probes/probes/guest-lanes.sh electron-probe-inputs; fi
1 if: ${{ !cancelled() && inputs.electron_probes && steps.probes.outputs.fresh == '"'true'"' }}
7 if: inputs.electron_probes
1 if: needs.version-check.outputs.publish != '"'"'yes'"'"' && !inputs.electron_probes
1 timeout-minutes: ${{ inputs.electron_probes && 120 || 60 }}' ] \
  || { echo "release.yml reads electron_probes where nothing reviewed it does:"; printf '%s\n' "$uses"; exit 1; }
# spec: components/aquawebkit/version -- checks_pin FILE: FILE's build job checks the pinned dmg against its SHA256, by
#       exactly this step, on every run that neither publishes nor runs the probes, so on every pull request; and the
#       dmg's directory is named nowhere else, so no artifact carries it
checks_pin() {
  [ "$(awk '
    function judge() { if (step ~ /--aqua-webkit/) printf "%s", step }
    /^  [a-z-]*:$/ { judge(); step = ""; on = ($0 == "  build:"); next }
    !on || /^ *#/ || /^ *$/ { next }
    /^      - / { judge(); step = "" }
    { step = step $0 "\n" }
    END { judge() }' "$1")" = \
  '      - name: Aqua WebKit'"'"'s pinned SHA256 is its pinned VERSION'"'"'s
        if: needs.version-check.outputs.publish != '"'"'yes'"'"' && !inputs.electron_probes
        run: sh build/fetch-electron-probe-inputs.sh --aqua-webkit "$RUNNER_TEMP/aqua-webkit"' ] \
    && [ "$(grep -c 'aqua-webkit' "$1")" -eq 1 ]
}
checks_pin "$w" || { echo "the build job must check Aqua WebKit's pinned SHA256 on every run that neither publishes nor runs the probes"; exit 1; }
# spec: components/aquawebkit/version -- the check above must see the step gone, and each condition that skips a pull request
sed '/^      - name: Aqua WebKit/,/--aqua-webkit/d' "$w" > "$tmp/no-step.yml"
sed "s/^\( *if: \)\(needs\.version-check\.outputs\.publish != 'yes' && !inputs\.electron_probes\)\$/\1github.event_name != 'pull_request' \&\& \2/" "$w" > "$tmp/no-pr.yml"
sed "s/^\( *if: \)needs\.version-check\.outputs\.publish != 'yes' && !inputs\.electron_probes\$/\1inputs.electron_probes/" "$w" > "$tmp/probes-only.yml"
for m in no-step no-pr probes-only; do
  ! cmp -s "$w" "$tmp/$m.yml" || { echo "mutant $m changed nothing, so it tests nothing"; exit 1; }
  ! checks_pin "$tmp/$m.yml" || { echo "the Aqua WebKit pin check accepts mutant $m"; exit 1; }
done
# spec: tests/electron/sdk-declarations-source.sh -- checks_source FILE: FILE's build job compares the WebKit declarations
#       with WebKit's source by exactly this step, on every run that does not publish, and no other step does
checks_source() {
  [ "$(grep -v '^ *#' "$1" | grep -c 'sdk-declarations-source')" -eq 1 ] && [ "$(awk '
    /^  [a-z-]*:$/ { on = ($0 == "  build:"); show = 0 }
    on && /^      - / { show = /WebKit declarations are/ }
    show && !/^ *#/ && !/^ *$/' "$1")" = \
  '      - name: The Electron runtime'"'"'s WebKit declarations are WebKit'"'"'s
        if: needs.version-check.outputs.publish != '"'"'yes'"'"'
        run: sh tests/electron/sdk-declarations-source.sh' ]
}
checks_source "$w" || { echo "the build job must compare the WebKit declarations with WebKit's source on every run that does not publish, and on no other"; exit 1; }
sed '/sdk-declarations-source/d' "$w" > "$tmp/source-gone.yml"
awk '/WebKit declarations are/ { print; getline; next } { print }' "$w" > "$tmp/source-publishing.yml"
sed "/WebKit declarations are/,/run:/s/publish != 'yes'/publish == 'yes'/" "$w" > "$tmp/source-only-publishing.yml"
for m in source-gone source-publishing source-only-publishing; do
  ! cmp -s "$w" "$tmp/$m.yml" || { echo "mutant $m changed nothing, so it tests nothing"; exit 1; }
  ! checks_source "$tmp/$m.yml" || { echo "the WebKit declarations check accepts mutant $m"; exit 1; }
done
# spec: build/fetch-node24.sh -- checks_node24 FILE: FILE's build job builds the Electron runtime's Node parts by exactly
#       this step, on every run that doesn't publish. Nothing a release ships uses node24, so its host being down must not
#       stop one
checks_node24() {
  [ "$(awk '
    function judge() { if (step ~ /node-facts|runasnode|NODE24_DIR/) printf "%s", step }
    /^  [a-z-]*:$/ { judge(); step = ""; on = ($0 == "  build:"); next }
    !on || /^ *#/ || /^ *$/ { next }
    /^      - / { judge(); step = "" }
    { step = step $0 "\n" }
    END { judge() }' "$1")" = \
  '      - name: The Electron runtime'"'"'s Node parts build against the pinned node24
        if: needs.version-check.outputs.publish != '"'"'yes'"'"'
        env:
          NODE24_DIR: ${{ runner.temp }}/node24
        run: |
          set -eu
          sh tests/electron/node-facts.sh' ] \
    && [ "$(grep -cE 'node-facts|runasnode|fetch-node24' "$1")" -eq 1 ]
}
checks_node24 "$w" || { echo "the build job must build the Electron runtime's Node parts on every run that doesn't publish, and on no other"; exit 1; }
# spec: build/fetch-node24.sh -- the check above must see the step gone, its condition gone, and pull requests skipped
sed "/^      - name: The Electron runtime's Node parts/,/node-facts\.sh/d" "$w" > "$tmp/node24-no-step.yml"
sed "/^      - name: The Electron runtime's Node parts/{n;d;}" "$w" > "$tmp/node24-always.yml"
sed "/^      - name: The Electron runtime's Node parts/{n;s/if: /if: github.event_name != 'pull_request' \&\& /;}" "$w" > "$tmp/node24-no-pr.yml"
for m in node24-no-step node24-always node24-no-pr; do
  ! cmp -s "$w" "$tmp/$m.yml" || { echo "mutant $m changed nothing, so it tests nothing"; exit 1; }
  ! checks_node24 "$tmp/$m.yml" || { echo "the node24 step's check accepts mutant $m"; exit 1; }
done
echo "workflow OK"
