#!/bin/sh
# platform: host-agnostic -- builds x86_64 bundles and dylibs linking librecaulk-objc.a, and a host that dlopens and dlcloses them; runs them on 10.9 (RECAULK_TEST_PHASE)
# spec: README.md "Loadable modules and plugins" -- an image whose librecaulk-objc.a added methods to process-wide
#       classes stays loaded after dlclose, so the methods' IMPs never dangle: a bundle, a dylib and a dylib linking
#       the archive hidden (as sdl3 does) each add +[NSTimer timerWithTimeInterval:repeats:block:] and, closed, stay
#       loaded, and the timer still works; the same images where NSTimer already has the methods, as on 10.12 and later,
#       add nothing and so unload. Controls: a bundle with an Objective-C class of its own and no Recaulk, and
#       a plain C bundle, unload, so 10.9's dyld does unload Objective-C images and the host does see it.
set -eu
cd "$(dirname "$0")/.."
. tests/helpers/built.sh
A="$T/lib/librecaulk-objc.a"
ROOT="-Wl,-u,___recaulk_objc_activate_timer"
cc() { "$CC" $FLAGS -arch x86_64 -fno-objc-arc -fblocks -Wall -Wextra -Werror "$@"; }
src=tests/c/objc_dlclose_image.m
if compiling; then
  [ -f "$A" ] || { echo "FAIL: the stage has no lib/librecaulk-objc.a"; exit 1; }
  cc tests/c/objc_dlclose_host.m -framework Foundation -o "$(tbin host)"
  cc -bundle "$src" "$A" $ROOT -framework Foundation -o "$(tbin timer.bundle)"
  cc -dynamiclib -install_name @loader_path/timer.dylib "$src" "$A" $ROOT -framework Foundation -o "$(tbin timer.dylib)"
  hidden="$(tbin timer-hidden.dylib)"
  if cc -dynamiclib -install_name @loader_path/timer-hidden.dylib "$src" -L"$T/lib" -Wl,-hidden-lrecaulk-objc $ROOT \
      -framework Foundation -o "$hidden" 2>"$(tbin hidden.log)"; then
    :
  elif grep -Fq 'unknown option: -hidden-lrecaulk-objc' "$(tbin hidden.log)"; then
    cc -dynamiclib -install_name @loader_path/timer-hidden.dylib "$src" "$A" $ROOT \
      -Wl,-exported_symbol,_image_marker -framework Foundation -o "$hidden"
  else
    cat "$(tbin hidden.log)" >&2
    exit 1
  fi
  "$NM" -gU "$hidden" > "$(tbin hidden.nm)"
  [ "$(awk 'NF >= 3 { print $NF }' "$(tbin hidden.nm)")" = _image_marker ] \
    || { echo "FAIL: expected only _image_marker from $hidden"; cat "$(tbin hidden.nm)"; exit 1; }
  cc -bundle -DOWN_CLASS "$src" -framework Foundation -o "$(tbin objc.bundle)"
  cc -bundle -DPLAIN_C -x c "$src" -o "$(tbin c.bundle)"
  for i in host timer.bundle timer.dylib timer-hidden.dylib objc.bundle c.bundle; do check_loads "$(tbin "$i")"; done
fi
runtime_half
h="$(tbin host)"
fail=0
for v in timer.bundle timer.dylib timer-hidden.dylib preset:timer.bundle preset:timer.dylib objc.bundle c.bundle; do
  case $v in
    preset:*) mode=preset; want=unloaded ;;
    timer*) mode=timer; want="loaded timer ok" ;;
    *) mode=; want=unloaded ;;
  esac
  out="$("$h" "$(tbin "${v#preset:}")" $mode 2>&1)" && rc=0 || rc=$?
  got="$(echo $out)"
  if [ "$rc" = 0 ] && [ "$got" = "$want" ]; then echo "ok $v: $got"; else echo "FAIL $v: exited $rc (139 is a crash), said '$got', want '$want'"; fail=1; fi
done
[ "$fail" = 0 ] && echo "objc-dlclose OK"
exit $fail
