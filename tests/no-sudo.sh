#!/bin/sh
# platform: host-agnostic -- reads the tests as text
# spec: electron/tests/node-probes/test_run_node_probes.py Unprivileged -- no test may become root on somebody's Mac. The driver's
#       own tests stop at the start of sudo; this finds the source that could start it. A program for the disposable guest calls
#       sudo by its bare name, so that a test's PATH can put a stand-in there: by a path it would be the real one. The one path is
#       run_node_probes.py's privileged(), which gives it only where guest-macosx-shutdown is
set -eu
cd "$(dirname "$0")/.."
D="$(mktemp -d "${TMPDIR:-/tmp}/no-sudo.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT
fail=0
# the programs that call it, for the guest or with RECAULK_KEXT_LOAD=1, and the tests that put a stand-in in its place
allowed='electron/tests/baseline/guest-baseline.sh
electron/tests/node-probes/guest-node.sh
electron/tests/node-probes/run_node_probes.py
electron/tests/node-probes/test_run_node_probes.py
electron/tests/probes/guest-run.sh
electron/tests/probes/guest_dialogs.py
electron/tests/probes/test_guest_baseline.py
electron/tests/probes/test_guest_run.py
tests/guest-job-script.sh
tests/guest/install-macos-tier.sh
tests/kext-runtime-test.sh
tests/workflow.sh'
word='(^|[^A-Za-z0-9_.-])sudo([^A-Za-z0-9_.-]|$)'
path='(^|[^A-Za-z0-9_./-])/([A-Za-z0-9_.-]+/)*sudo([^A-Za-z0-9_.-]|$)'
# without whole-line comments
code() { grep -vE '^[[:space:]]*(#|//)' "$1" || :; }

for seen in 'sudo -n true' '["sudo", "-n"]' '"/usr/bin/sudo"' '$(sudo id)'; do
  printf '%s\n' "$seen" | grep -qE "$word" || { echo "FAIL: the control '$seen' is not seen"; exit 1; }
done
for other in 'sudoers' 'no-sudo.sh' 'NODE_SUDO=no'; do
  ! printf '%s\n' "$other" | grep -qE "$word" || { echo "FAIL: the control '$other' is taken for sudo"; exit 1; }
done

find tests electron/tests -type f \( -name '*.sh' -o -name '*.py' -o -name '*.js' \) ! -path tests/no-sudo.sh | sort > "$D/files"
while IFS= read -r file; do
  code "$file" | grep -qE "$word" || continue
  printf '%s\n' "$allowed" | grep -qxF "$file" || { echo "FAIL: $file can start sudo, and is not known to do so in the guest only"; fail=1; }
  case "$file" in
    electron/tests/node-probes/run_node_probes.py)      # privileged()'s own words, and its one line
      [ "$(code "$file" | grep -cE "$word")" = 2 ] &&
        sed -n '/^def privileged(/,/^$/p' "$file" | grep -q '^    return \["/usr/bin/sudo", "-n"\] + command if os.access(GUEST, os.X_OK) else command$' ||
        { echo "FAIL: $file names sudo outside of privileged(), or that gives it outside the guest"; fail=1; } ;;
    electron/tests/node-probes/test_run_node_probes.py) ;;      # it says what the driver would start; Unprivileged stops it
    *) ! code "$file" | grep -nE "$path" || { echo "FAIL: $file names sudo by its path, which no stand-in can replace"; fail=1; } ;;
  esac
done < "$D/files"
[ "$fail" = 0 ] || exit 1
echo 'no-sudo OK'
