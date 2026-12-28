# platform: host-agnostic -- python 2.7 or 3, standard library only
# spec: electron/launcher/strings.txt -- every string in the launcher's constant and initialized data, sorted, one per
#       line: all of __cstring and __data; __const must hold only pointers into the image. A Mach-O reader of its own, so
#       that a short string (strings(1) skips those) or one in a section nobody expected still shows
from __future__ import print_function
import struct
import sys


def main(path):
    with open(path, "rb") as f:
        b = f.read()
    magic, _, _, _, ncmds = struct.unpack_from("<5I", b)
    if magic != 0xfeedfacf:
        sys.exit("read_strings: %s is not a thin 64-bit Mach-O" % path)
    known = ("__text", "__stubs", "__stub_helper", "__unwind_info", "__got", "__la_symbol_ptr", "__bss")
    found, at = set(), 32
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<2I", b, at)
        if cmd == 0x19:
            for s in range(at + 72, at + 72 + 80 * struct.unpack_from("<I", b, at + 64)[0], 80):
                name = b[s:s + 16].rstrip(b"\0").decode("ascii")
                length, offset = struct.unpack_from("<QI", b, s + 40)
                if name == "__const":
                    words = struct.unpack_from("<%dQ" % (length // 8), b, offset)
                    if length % 8 or [w for w in words if w and not 0x100000000 <= w < 0x100010000]:
                        sys.exit("read_strings: __const holds more than pointers")
                elif name in ("__cstring", "__data"):
                    found.update(p for p in b[offset:offset + length].split(b"\0") if p)
                elif name not in known:
                    sys.exit("read_strings: a section this does not read: %s" % name)
        at += size
    for p in sorted(found):
        print(p.decode("ascii", "backslashreplace") if sys.version_info[0] > 2 else p)


main(sys.argv[1])
