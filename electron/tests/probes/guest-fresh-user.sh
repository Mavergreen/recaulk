#!/bin/sh
# platform: macOS-only -- the disposable 10.9.5 CI guest: it makes a user and changes who is logged in at the next boot; POSIX sh
# spec: electron/tests/probes/fresh_user.py -- for the runs whose storage or keychain must start empty (selection.py FRESH)
#   usage: guest-fresh-user.sh make GUEST_AQUA
#          As the guest's own user, over ssh. Makes a standard user of fresh_user.py's name and has GUEST_AQUA, mavericks-vm's
#          scripts/guest-aqua.sh, give it a password and the automatic login, and point guest-macosx-aqua at it. The login itself
#          is at the next boot, which runner-fresh-user.sh starts. Exits 1, saying why, when any of it fails: nothing then runs.
#          RECAULK_ELECTRON_PROBES must be true and GUEST_MARKER there, as for guest-run.sh
set -u
say() { echo "electron guest-fresh-user: $*"; }
fail() { say "$*"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
[ "$#:${1:-}" = 2:make ] && [ -f "$2" ] || fail "usage: guest-fresh-user.sh make GUEST_AQUA, so nothing was changed"
[ -x "${GUEST_MARKER:-/usr/local/sbin/guest-macosx-shutdown}" ] || fail "not a disposable mavericks-vm guest, so nothing was changed"
[ "${RECAULK_ELECTRON_PROBES:-}" = true ] || fail "no probes run asked for this, so nothing was changed"
name="$("${PYTHON:-/usr/bin/python}" "$HERE/fresh_user.py" name)" && [ -n "$name" ] || fail "fresh_user.py gave no name, so nothing was changed"
uid=791
home="/Users/$name"
! id "$name" >/dev/null 2>&1 || fail "there is a $name already, so it would not be fresh"
[ -z "$(sudo -n dscl . -search /Users UniqueID "$uid")" ] || fail "uid $uid is taken"
# platform: Drydock's runner-check/prepare.sh (bcf7d20) made a standard user so, and it logged in to Aqua on this guest
sudo -n dscl . -create "$home" || fail "making the user failed"
for field in "UniqueID $uid" "PrimaryGroupID 20" "UserShell /bin/bash" "RealName Fresh Probe" "NFSHomeDirectory $home"; do
  sudo -n dscl . -create "$home" "${field%% *}" "${field#* }" || fail "making the user failed: $field"
done
sudo -n mkdir -m 700 "$home" && sudo -n chown "$name:staff" "$home" || fail "making its home failed"
sudo -n sh "$2" "$name" || fail "guest-aqua.sh failed"
echo "$name" | sudo -n tee "${FRESH_USER_MADE:-/private/var/db/recaulk-fresh-user}" > /dev/null || fail "could not write that it was made"
say "made $name, uid $uid, which the next boot logs in"
