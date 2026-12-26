#!/bin/sh
# platform: host-agnostic
# spec: electron/tests/unit/engine-cases.txt -- engine.m's table has the cases that are listed there, each for the same
#       engines and with the same reason, so that none stops running on an engine without anyone noticing; nor may one be NOTRUN
#       that isn't listed so, and one that waits for a file of the host is listed only until that file is there
#   usage: sh tests/electron/engine-cases.sh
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
  # spec: electron/runtime/host/EHEngineChoice.m -- it lets an app have the engine for WKWebView, and by then nothing may wait
  while read -r _ engine name until file; do
    [ "$until" = until ] || continue
    for there in "$file" EHEngineChoice.m; do
      [ ! -e "$2/$there" ] || echo "$there is there, so $name must run on $engine: take it off the list"
    done
  done < "$D/notrun"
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
LANE=electron/tests/baseline/guest-stage1.sh
VERIFY=electron/tests/probes/verify.py

found="$(check "$U" "$H"; lanes "$H" "$LANE" "$VERIFY")"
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
planted 'only engine-cases.txt has: notrun wk find_hit_and_miss' engine.m '/^    NOTRUN_UNTIL(WK, find_hit_and_miss,/d'
planted 'not a case of that engine, listed twice, or no reason: notrun wk one_session' engine.m \
  's/^    NOTRUN_UNTIL(WK, find_hit_and_miss,/    NOTRUN_UNTIL(WK, one_session,/'
planted 'listed twice, or no reason: notrun wk capture_size' engine.m 's/^    NOTRUN_UNTIL(WK, find_hit_and_miss,/    NOTRUN_UNTIL(WK, capture_size,/'
for there in EHWKPanels.m EHEngineChoice.m; do
  rm -rf "${D:?}/host"
  mkdir "$D/host"
  : > "$D/host/$there"
  check "$U" "$D/host" | grep -F "$there is there, so find_hit_and_miss must run on wk" > /dev/null || bad "a case may wait for $there for ever"
done
sed "s/^UNITS='/&engine-wk:140 /" "$LANE" > "$D/lane"
sed 's/^STAGE1_UNITS = (/&"engine-wk", /' "$VERIFY" > "$D/verify"
[ -z "$(lanes "$D/host" "$D/lane" "$D/verify")" ] || bad "a lane that runs engine-wk is refused"
lanes "$D/host" "$LANE" "$D/verify" | grep -F "UNITS in $LANE" > /dev/null || bad "no lane need run engine-wk"
lanes "$D/host" "$D/lane" "$VERIFY" | grep -F "STAGE1_UNITS in $VERIFY" > /dev/null || bad "no verifier need ask for engine-wk"

[ "$fail" = 0 ] && echo "engine-cases OK"
exit $fail
