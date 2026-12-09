#!/bin/sh
# platform: host-agnostic -- runs build/test.sh against a copy of shipyard whose run-repo-tests.sh only reports
# spec: README.md "Tests" -- build/test.sh exports RECAULK_PASS_CLEAN, which every keyed test's "# inputs:" names, only
#       when its caller set no variable a test, the build or shipyard may read (beyond those an ordinary shell, CI
#       runner or run-repo-tests.sh sets); it names each one that stops reuse, and stops it too when it cannot list
#       them. Nothing here runs a test or builds.
set -eu
LC_ALL=C
export LC_ALL
cd "$(dirname "$0")/.."
root="$(pwd)"
. build/lib.sh
fail=0
bad() { echo "FAIL: $*"; fail=1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/pass-clean-env.XXXXXX")"
trap 'chmod -R u+rw "$d" 2>/dev/null; rm -rf "${d:?}"' EXIT

# spec: tests/pass-clean-env.sh header -- a copy of the shipyard in use, so the scan reads what it would, with a
#       run-repo-tests.sh that prints RECAULK_PASS_CLEAN as build/test.sh hands it over
sy="$(cd "$SHIPYARD_SCRIPTS/.." && pwd)"
c="$(recaulk_shipyard_components)" || { echo "FAIL: no shipyard components beside $SHIPYARD_SCRIPTS"; exit 1; }
mkdir "$d/sy"
cp -R "$sy/scripts" "$d/sy/scripts"
cp -R "$c" "$d/sy/components"
printf '%s\n' '#!/bin/sh' '# platform: host-agnostic -- stub: reports what build/test.sh exported' \
  'echo "RECAULK_PASS_CLEAN=${RECAULK_PASS_CLEAN-<unset>}"' > "$d/sy/scripts/run-repo-tests.sh"

# spec: tests/pass-clean-env.sh header -- probe NAME=VALUE...: build/test.sh's output from an ordinary shell's
#       environment plus NAME=VALUE...
probe() {
  env -i PATH="$PATH" HOME="$HOME" TMPDIR="$d/tmp" TERM=xterm-256color SHELL=/bin/sh USER=probe LOGNAME=probe \
    SHIPYARD_SCRIPTS="$d/sy/scripts" "$@" sh "$root/build/test.sh" 2>&1
}
mkdir "$d/tmp"
clean="RECAULK_PASS_CLEAN=$root/build"

# spec: tests/pass-clean-env.sh header -- plain-shell-reuses: an ordinary shell's environment, and a CI runner's,
#       get RECAULK_PASS_CLEAN, and a caller's own RECAULK_PASS_CLEAN is replaced by this checkout's
for how in shell ci stale; do
  case "$how" in
    shell) set -- PWD="$d" OLDPWD=/ SHLVL=2 ;;
    stale) set -- RECAULK_PASS_CLEAN="$d/elsewhere" ;;
    ci) set -- GITHUB_ACTIONS=true RUNNER_OS=macOS SHIPYARD_TEST_DEPTH=full MAVERICKS_TEST_JOBS=4 ;;
  esac
  out="$(probe "$@")" || bad "plain-shell-reuses ($how): build/test.sh failed: $out"
  [ "$out" = "$clean" ] || bad "plain-shell-reuses ($how): not '$clean' alone: $out"
done

# spec: tests/pass-clean-env.sh header -- locale-shell-reuses: a locale, as macOS Terminal sets one, is read by no
#       keyed test, helper, build script or shipyard, so it does not stop reuse
out="$(probe LANG=en_US.UTF-8 LC_CTYPE=UTF-8)" || bad "locale-shell-reuses: build/test.sh failed: $out"
[ "$out" = "$clean" ] || bad "locale-shell-reuses: not '$clean' alone: $out"

# spec: tests/pass-clean-env.sh header -- unkeyed-only-reuses: a variable only a test without "# inputs:" reads
#       (SDK_METADATA_ONLY, tests/sdk-metadata-compile.sh) does not stop reuse: that test runs every time anyway
out="$(probe SDK_METADATA_ONLY=x)" || bad "unkeyed-only-reuses: build/test.sh failed: $out"
[ "$out" = "$clean" ] || bad "unkeyed-only-reuses: not '$clean' alone: $out"

# spec: tests/pass-clean-env.sh header -- override-never-reuses: a variable a build tool, a keyed test, a test helper
#       or shipyard reads unsets RECAULK_PASS_CLEAN and is named; DWARFDUMP is read by one keyed test alone
#       (tests/objc-archive-reproducible.sh)
for v in CL RECAULK_TREE DWARFDUMP SDK RECAULK_TEST_PHASE; do
  out="$(probe "$v=x")" || bad "override-never-reuses ($v): build/test.sh failed: $out"
  case "$out" in *"build/test: not reusing passes: $v is set"*) ;;
    *) bad "override-never-reuses ($v): build/test.sh did not say that $v stops reuse: $out" ;; esac
  case "$out" in *'RECAULK_PASS_CLEAN=<unset>'*) ;;
    *) bad "override-never-reuses ($v): RECAULK_PASS_CLEAN was exported: $out" ;; esac
done

# spec: tests/pass-clean-env.sh header -- unlisted-never-reuses: when the scan fails (grep cannot read a file, or
#       exits 2) RECAULK_PASS_CLEAN is unset and build/test.sh says why
echo 'X=$NOT_A_NAME' > "$d/sy/scripts/unreadable.sh"
chmod 000 "$d/sy/scripts/unreadable.sh"
if [ -r "$d/sy/scripts/unreadable.sh" ]; then
  echo "pass-clean-env: this user reads a mode-000 file, so the unreadable case is left to the failing grep"
else
  out="$(probe)" || bad "unlisted-never-reuses (unreadable): build/test.sh failed: $out"
  case "$out" in *'build/test: not reusing passes: cannot list'*'RECAULK_PASS_CLEAN=<unset>'*) ;;
    *) bad "unlisted-never-reuses (unreadable): not unset with its reason: $out" ;; esac
fi
chmod 644 "$d/sy/scripts/unreadable.sh"
stub="$d/grep-stub"
mkdir "$stub"
printf '%s\n' '#!/bin/sh' '# platform: host-agnostic -- stub: the scan grep fails as on a tree it cannot read' \
  'case "$1" in -rhIoE) echo "grep: stub read error" >&2; exit 2 ;; esac' \
  "exec $(command -v grep) \"\$@\"" > "$stub/grep"
chmod +x "$stub/grep"
out="$(env -i PATH="$stub:$PATH" HOME="$HOME" TMPDIR="$d/tmp" SHIPYARD_SCRIPTS="$d/sy/scripts" \
  sh "$root/build/test.sh" 2>&1)" \
  || bad "unlisted-never-reuses (grep): build/test.sh failed: $out"
case "$out" in *'build/test: not reusing passes: cannot list'*'RECAULK_PASS_CLEAN=<unset>'*) ;;
  *) bad "unlisted-never-reuses (grep): not unset with its reason: $out" ;; esac

[ "$fail" = 0 ] && echo "PASS: pass-clean-env"
exit "$fail"
