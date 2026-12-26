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

# every text file, whatever its suffix, since tests have many and some have none; but prose, which nothing runs
grep -rlIE "$word" tests electron/tests electron/runtime build | grep -vE '^tests/no-sudo\.sh$|\.md$' | sort > "$D/files"
grep -qxF tests/workflow.sh "$D/files" || { echo "FAIL: this search finds nothing"; exit 1; }
while IFS= read -r file; do
  code "$file" | grep -qE "$word" || continue
  printf '%s\n' "$allowed" | grep -qxF "$file" || { echo "FAIL: $file can start sudo, and is not known to do so in the guest only"; fail=1; }
  case "$file" in
    electron/tests/node-probes/run_node_probes.py)      # privileged()'s own words, and its one line
      [ "$(code "$file" | grep -cE "$word")" = 2 ] &&
        sed -n '/^def privileged(/,/^$/p' "$file" | grep -q '^    return \["/usr/bin/sudo", "-n"\] + command if os.access(GUEST, os.X_OK) else command$' ||
        { echo "FAIL: $file names sudo outside of privileged(), or that gives it outside the guest"; fail=1; }
      grep -qE '^GUEST = "/usr/local/sbin/guest-macosx-shutdown"( |$)' "$file" ||
        { echo "FAIL: $file takes something else for the mark of the guest"; fail=1; } ;;
    electron/tests/node-probes/test_run_node_probes.py) ;;      # it says what the driver would start; Unprivileged stops it
    *) ! code "$file" | grep -nE "$path" || { echo "FAIL: $file names sudo by its path, which no stand-in can replace"; fail=1; } ;;
  esac
done < "$D/files"
# the tests among them, with each line that names it: the stand-ins, and text that is only compared. Another line, or another text, must
# be looked at, for it may be a call that no stand-in catches
cat > "$D/known" <<'END'
electron/tests/node-probes/test_run_node_probes.py: if [one for one in words if os.path.basename(str(one)) == "sudo"]:
electron/tests/node-probes/test_run_node_probes.py: self.assertEqual(r.privileged(["/sbin/pfctl", "-si"]), ["/usr/bin/sudo", "-n", "/sbin/pfctl", "-si"])
electron/tests/node-probes/test_run_node_probes.py: lambda: subprocess.call("sudo -n true", shell=True)):
electron/tests/node-probes/test_run_node_probes.py: self.assertEqual(asked, [["/usr/bin/sudo", "-n", "/usr/bin/syslog", "-F", "bsd", "-k", "Time", "ge", "%d" % (probes.began - 5)]])
electron/tests/node-probes/test_run_node_probes.py: """guest-node.sh, with a PATH of stand-ins alone: no sudo, installer, pfctl or keychain of this machine's is in reach."""
electron/tests/node-probes/test_run_node_probes.py: for name, says in (("sudo", "[ $2:$3 != pfctl:-E ] || echo 'Token : 42'"), ("defaults", ""), ("python", 'case $1 in */bound.py) exec "%s" "$@" ;; esac; echo "$NODE_PROBES_BUDGET"' % sys.executable),
electron/tests/node-probes/test_run_node_probes.py: self.assertEqual([one.split()[0] for one in calls], ["defaults", "sudo", "sudo", "python", "started", "sudo", "security", "python"])
electron/tests/probes/test_guest_baseline.py: "sudo": '[ "$1" != -n ] || shift\nexec "$@"',
electron/tests/probes/test_guest_run.py: "sudo": '[ "$1" != -n ] || shift\nexec "$@"',
tests/guest-job-script.sh: grep -q 'sudo installer' "$D/script" || { echo "FAIL: this found no guest script in release.yml"; exit 1; }
tests/guest-job-script.sh: stub bin/sudo 'case "$1" in -n) shift ;; esac; exec "$@"'
tests/workflow.sh: 'sudo installer -pkg "dist/recaulk-\$RECAULK_VERSION.pkg" -target /' \
tests/workflow.sh: sudo installer -pkg "dist/recaulk-$RECAULK_VERSION.pkg" -target /' ] \
END
sed 's/: .*//' "$D/known" | uniq | while IFS= read -r file; do
  code "$file" | grep -E "$word" | sed "s|^[[:space:]]*|$file: |"
done > "$D/now"
diff "$D/known" "$D/now" ||
  { echo 'FAIL: these lines of the tests name sudo in another way than was looked at: is each a stand-in, or caught by one?'; fail=1; }
[ "$fail" = 0 ] || exit 1
echo 'no-sudo OK'
