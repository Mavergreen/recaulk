#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/unit/engine-cases.txt -- engine.m's table has the cases that are listed there, each for the same
#       engines and with the same reason, so that none stops running on an engine without anyone noticing; nor may one be NOTRUN
#       that isn't listed so, and one that waits for a file of the host is listed only until that file is there
#   usage: sh tests/electron/engine-cases.sh [--none-waits]
#          --none-waits: only fails, and names them, if any case waits. build/electron-core.sh --ship asks it, as an app gets the
#          engine from what that ships
set -eu
cd "$(dirname "$0")/../.."
U=electron/tests/unit
H=electron/runtime/host
fail=0
bad() { echo "FAIL: $*"; fail=1; }
D="$(mktemp -d "${TMPDIR:-/tmp}/engine-cases.XXXXXX")"
trap 'rm -rf "${D:?}"' EXIT

# spec: electron/tests/unit/engine-cases.txt -- the table in its form; a line of no known form stays as it is, and so is found
table() {
  sed -n '/^#define CASES /,/[^\\]$/p' "$1/engine.m" | sed -e 1d -e 's/ *\\$//' -e 's/^ *//' \
    -e 's/^BOTH(\([a-z0-9_]*\))$/\1 both/' -e 's/^WEBKIT1(\([a-z0-9_]*\), "\(.*\)")$/\1 webkit1 \2/' \
    -e 's/^HOST(\([a-z0-9_]*\), "\(.*\)")$/\1 host \2/' -e 's/^WK\(_ALONE\)*(\([a-z0-9_]*\), "\(.*\)")$/\2 wk \3/'
  sed -n '/^#define NOTRUNS /,/[^\\]$/p' "$1/engine.m" | sed -e 1d -e 's/ *\\$//' -e 's/^ *//' -e 's/(WEBKIT1, /(webkit1, /' \
    -e 's/(WK, /(wk, /' -e 's/^MAY_NOTRUN(\([a-z0-9]*\), \([a-z0-9_]*\), "\(.*\)")$/notrun \1 \2 \3/' \
    -e 's/^NOTRUN_UNTIL(\([a-z0-9]*\), \([a-z0-9_]*\), "\(.*\)")$/notrun \1 \2 until \3/'
}
waiting() { table "$1" | sed -n 's/^notrun \([a-z0-9]*\) \([a-z0-9_]*\) until \(.*\)$/\1 \2 \3/p'; }
none_waits() {   # none_waits DIR: prints each case that waits; one that can't be read as such counts as waiting too
  [ "$(table "$1" | wc -l)" -gt 60 ] || echo "engine.m's table was not read"
  waiting "$1" | sed 's/^\([^ ]*\) \([^ ]*\) \(.*\)$/\2 does not run on \1: it waits for \3/'
}
written() { sed -n 's/^void \([a-z0-9_]*\)(void) {.*/\1/p' "$1" | sort; }

check() {   # check DIR HOST-DIR: prints what is wrong with the table, the list and the cases in DIR
  table "$1" > "$D/all"
  grep -v '^#' "$1/engine-cases.txt" > "$D/list" || :
  grep -v '^notrun ' "$D/all" > "$D/table" || :
  grep '^notrun ' "$D/all" > "$D/notrun" || :
  [ "$(wc -l < "$D/table")" -gt 60 ] || echo "engine.m's table was not read: $(wc -l < "$D/table") cases"
  diff "$D/all" "$D/list" | sed -n -e "s/^</only engine.m's table has:/p" -e 's/^>/only engine-cases.txt has:/p'
  cut -d ' ' -f 1 "$D/table" | sort | uniq -d | sed 's/^/twice: /'
  grep -vE '^[a-z0-9_]+ (both|(webkit1|wk|host) .)' "$D/table" | sed 's/^/not a case, or no reason: /' || :
  awk 'NR == FNR { on[$1] = $2; next }
    NF < 4 || !($3 in on) || (on[$3] != $2 && on[$3] != "both" && on[$3] != "host") || seen[$2, $3]++ {
      print "not a case of that engine, listed twice, or no reason: " $0 }' "$D/table" "$D/notrun"
  waiting "$1" | while read -r engine name file; do
    [ ! -e "$2/$file" ] || echo "$file is there, so $name must run on $engine: take it off the list"
  done
  for file in 'shared:both|host' webkit1:webkit1 wk:wk; do
    awk -v engines="^(${file#*:})\$" '$2 ~ engines { print $1 }' "$D/table" | sort > "$D/wanted"
    written "$1/engine_${file%:*}.m" | diff "$D/wanted" - |
      sed -n -e "s/^</not in engine_${file%:*}.m:/p" -e "s/^>/in engine_${file%:*}.m, and not run as such:/p"
  done
  # spec: electron/runtime/host/EHEngine.h -- what serves both engines knows them by that alone, and doesn't count turns
  for file in engine_shared.m engine_host.m engine_host.h; do
    sed 's|^//.*||; s|\([^:]\)//.*|\1|' "$1/$file" |
      grep -nE '(^|[^A-Za-z0-9_])(Web[A-Z]|WK[A-Z]|EHWebKit1|EHBridge|__electron[A-Z])|NSURL(Cache|Protocol)|NSHTTPCookie' |
      sed "s/^/$file knows one engine: /"
  done
  sed 's|\([^:]\)//.*|\1|' "$1/engine_shared.m" | grep -nE 'settle\(|gDefers|turn\([^;]*nil\)' | sed 's/^/engine_shared.m waits for turns: /'
}

# spec: electron/runtime/host/EHEngineChoice.m -- from then on a lane must run the WKWebView cases in the guest, and its verifier ask
#       for them
lanes() {   # lanes HOST-DIR GUEST-STAGE1 VERIFY: prints which of the two leaves engine-wk out
  [ -e "$1/EHEngineChoice.m" ] || return 0
  grep -qE "^UNITS='([^']* )?engine-wk:" "$2" || echo "EHEngineChoice.m is there, so UNITS in $2 must name engine-wk"
  grep -qE '^STAGE1_UNITS = \(.*"engine-wk"' "$3" || echo "EHEngineChoice.m is there, so STAGE1_UNITS in $3 must name engine-wk"
}
# spec: electron/tests/probes/verify.py STAGE1_NOTRUN -- what may be NOTRUN there is what the table says may always be
always() {   # always VERIFY DIR
  table "$2" | sed -n '/ until /d; s/^notrun wk \([a-z0-9_]*\) .*/\1/p' | sort | xargs > "$D/always"
  sed -n 's/^STAGE1_NOTRUN = {"engine-wk": "\(.*\)"}$/\1/p' "$1" | cmp -s - "$D/always" ||
    echo "STAGE1_NOTRUN in $1 isn't the table's: $(cat "$D/always")"
}
# spec: build/electron-core.sh --ship -- nothing else in build/ or a workflow may make the core for an app to use
shippers() {   # shippers FILE...: prints each call of it that lets a case wait
  # The acceptance fixture uses synthetic content in a temporary directory.
  # Match its entire invocation so another call on the same line stays visible.
  grep -n 'electron-core[.]sh' "$@" /dev/null | grep -v '^[^:]*:[0-9]*: *#' |
    grep -vE '^build/electron-final-app[.]sh:[0-9]+: *sh build/electron-core[.]sh --test "[$]work/test" "[$]work/programs" [0-9]+[.][0-9]+ "[$]D/deps"$' |
    grep -v 'electron-core[.]sh"* --ship ' | sed 's/^/ships a core whose cases may wait: /'
}
LANE=electron/tests/baseline/guest-stage1.sh
VERIFY=electron/tests/probes/verify.py

if [ "${1:-}" = --none-waits ]; then
  found="$(none_waits "$U")"
  [ -n "$found" ] || exit 0
  echo "$found" >&2
  echo "engine-cases: the core can't ship while a case waits: $(echo "$found" | wc -l | tr -d ' ')" >&2
  exit 1
fi

found="$(check "$U" "$H"; lanes "$H" "$LANE" "$VERIFY"; always "$VERIFY" "$U"
  shippers $(ls build/*.sh .github/workflows/*.yml | grep -v '^build/electron-core[.]sh$') || :)"
[ -z "$found" ] || bad "$found"

planted() {   # planted WANTED FILE SED-SCRIPT
  rm -rf "${D:?}/unit"
  mkdir "$D/unit"
  cp "$U"/engine*.[hm] "$U/engine-cases.txt" "$D/unit/"
  sed "$3" "$U/$2" > "$D/unit/$2"
  ! cmp -s "$U/$2" "$D/unit/$2" || bad "this changes nothing in $2: $3"
  check "$D/unit" "$H" | grep -F "$1" > /dev/null || bad "not found in $2: $3"
}
planted 'only engine-cases.txt has: history both' engine.m '/^    BOTH(history) /d'
planted 'only engine-cases.txt has: history both' engine.m 's/^    BOTH(history) /    WEBKIT1(history, "x") /'
planted 'only engine-cases.txt has: windowless_pdf wk' engine.m '/^    WK_ALONE(windowless_pdf,/d'
planted "only engine.m's table has: history both" engine-cases.txt '/^history /d'
planted "only engine.m's table has: history both" engine-cases.txt 's/^history both$/history webkit1 x/'
planted 'only engine-cases.txt has: history both' engine.m 's/^    BOTH(history) /    OTHER(history) /'
planted 'twice: history' engine.m 's/^    BOTH(push) /    BOTH(history) /'
planted 'no reason: draws_background' engine.m 's/^    WEBKIT1(draws_background_by_default, .*") /    WEBKIT1(draws_background_by_default, "") /'
planted 'not run as such: lost' engine_shared.m 's/^void history(void) {/void lost(void) {/'
planted 'not in engine_shared.m: history' engine_shared.m 's/^void history(void) {/void lost(void) {/'
planted 'engine_shared.m knows one engine' engine_shared.m '$s/$/ static WebView *view;/'
planted 'engine_shared.m knows one engine' engine_shared.m 's/unit[.]got()/__electronRuntime.got()/'
planted 'engine_host.m knows one engine' engine_host.m '$s/$/ static EHWebKit1View *view;/'
planted 'engine_shared.m waits for turns' engine_shared.m 's/letPass(0.3);/turn(0.3, nil);/'
planted "only engine.m's table has: app_goes_first host" engine-cases.txt 's/^app_goes_first host .*/app_goes_first both/'
planted "only engine.m's table has: notrun webkit1 cookies_round_trip" engine-cases.txt '/^notrun webkit1 cookies_round_trip /d'
planted 'only engine-cases.txt has: notrun wk cache' engine.m '/^    MAY_NOTRUN(WK, cache,/d'
planted 'not a case of that engine, listed twice, or no reason: notrun wk one_session' engine.m \
  's/^    MAY_NOTRUN(WK, cache,/    MAY_NOTRUN(WK, one_session,/'
planted 'listed twice, or no reason: notrun webkit1 cookies_round_trip' engine.m 's/^    MAY_NOTRUN(WK, cache,/    MAY_NOTRUN(WEBKIT1, cookies_round_trip,/'
mkdir "$D/host"
: > "$D/host/EHWKPlanted.m"
sed 's/"EHWK[A-Za-z]*[.]m")/"EHWKPlanted.m")/' "$U/engine.m" > "$D/unit/engine.m"
sed 's/until EHWK[A-Za-z]*[.]m$/until EHWKPlanted.m/' "$U/engine-cases.txt" > "$D/unit/engine-cases.txt"
if [ -n "$(waiting "$U")" ]; then
  check "$D/unit" "$D/host" | grep -F "EHWKPlanted.m is there, so " > /dev/null || bad "a case may wait for a file for ever"
fi
: > "$D/host/EHEngineChoice.m"
sed '/^UNITS=/s/engine-wk:[0-9]* //' "$LANE" > "$D/lane"
sed '/^STAGE1_UNITS = /s/"engine-wk", //' "$VERIFY" > "$D/verify"
lanes "$D/host" "$D/lane" "$VERIFY" | grep -F "UNITS in $D/lane" > /dev/null || bad "no lane need run engine-wk"
lanes "$D/host" "$LANE" "$D/verify" | grep -F "STAGE1_UNITS in $D/verify" > /dev/null || bad "no verifier need ask for engine-wk"
sed 's/^STAGE1_NOTRUN = {"engine-wk": "/&find_hit_and_miss /' "$VERIFY" > "$D/verify"
[ -n "$(always "$D/verify" "$U")" ] || bad "the verifier may let a case be NOTRUN that has to run"

# spec: tests/electron/engine-cases.sh --none-waits -- a table with one that waits, and one with none
sed 's/^    MAY_NOTRUN(WK, cache, .*")/    NOTRUN_UNTIL(WK, cache, "EHWKPlanted.m")/' "$U/engine.m" > "$D/unit/engine.m"
none_waits "$D/unit" | grep -Fx 'cache does not run on wk: it waits for EHWKPlanted.m' > /dev/null || bad "a core can ship with a case that waits"
sed '/^    NOTRUN_UNTIL(/d' "$U/engine.m" > "$D/unit/engine.m"
[ -z "$(none_waits "$D/unit")" ] || bad "a core can't ship though nothing waits: $(none_waits "$D/unit")"
: > "$D/unit/engine.m"
[ -n "$(none_waits "$D/unit")" ] || bad "a core can ship with a table that can't be read"
printf 'sh build/electron-core.sh "$OUT" "$V"\n' > "$D/ships"
[ -n "$(shippers "$D/ships")" ] || bad "a script may ship a core whose cases wait"
printf '# electron-core.sh is not called here\nsh "$R/build/electron-core.sh" --ship "$OUT" "$V"\n' > "$D/ships"
[ -z "$(shippers "$D/ships")" ] || bad "--ship isn't seen"

# Only Run C builds a test core inside build/. A normal core from that
# script, or a test core from a shipping script, must still be caught.
mkdir "$D/build"
fixture='  sh build/electron-core.sh --test "$work/test" "$work/programs" 20261226.1 "$D/deps"'
printf '%s\n' "$fixture" > "$D/build/electron-final-app.sh"
cp "$D/build/electron-final-app.sh" "$D/build/ships.sh"
[ -z "$(cd "$D" && shippers build/electron-final-app.sh)" ] || bad "Run C's test core counted as a shipment"
[ -n "$(cd "$D" && shippers build/ships.sh)" ] || bad "a shipping script may take Run C's test core"
for line in 'sh build/electron-core.sh "$OUT" "$V"' "$fixture; sh build/electron-core.sh prod 1"; do
  printf '%s\n' "$line" > "$D/build/electron-final-app.sh"
  [ -n "$(cd "$D" && shippers build/electron-final-app.sh)" ] || bad "a shipping call was missed in Run C"
done

[ "$fail" = 0 ] && echo "engine-cases OK"
exit $fail
