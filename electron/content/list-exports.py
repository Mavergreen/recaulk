#!/usr/bin/env python3
# platform: host-agnostic -- python3 and its standard library, so every host makes the same list
# spec: electron/content/schemas/requirements-schema.json, rule imports -- the names that a dylib's x86_64 slice exports, one on
#       a line, in byte order: what "nm -gU" lists
#   usage: python3 -I electron/content/list-exports.py DYLIB > LIST
import struct
import sys

# platform: mach-o/loader.h, mach-o/fat.h, mach-o/nlist.h
FAT, MH64, X86_64, LC_SYMTAB = 0xCAFEBABE, 0xFEEDFACF, 0x01000007, 2
STAB, PRIVATE, TYPE, EXTERNAL = 0xE0, 0x10, 0x0E, 0x01


def x86_64(data):
    if struct.unpack_from(">I", data)[0] != FAT:
        return data
    for i in range(struct.unpack_from(">I", data, 4)[0]):
        cpu, _, at, size, _ = struct.unpack_from(">5I", data, 8 + 20 * i)
        if cpu == X86_64:
            return data[at:at + size]
    raise ValueError("no x86_64 slice")


def exports(data):
    data = x86_64(data)
    magic, cpu, _, _, count = struct.unpack_from("<5I", data)
    if (magic, cpu) != (MH64, X86_64):
        raise ValueError("no x86_64 Mach-O")
    names, at, tables = set(), 32, 0
    for _ in range(count):
        command, size = struct.unpack_from("<2I", data, at)
        if command == LC_SYMTAB:
            tables += 1
            symbols, n, strings, length = struct.unpack_from("<4I", data, at + 8)
            text = data[strings:strings + length]
            for where, kind, _, _, _ in struct.iter_unpack("<IBBHQ", data[symbols:symbols + 16 * n]):
                if kind & EXTERNAL and kind & TYPE and not kind & (STAB | PRIVATE):
                    names.add(text[where:text.index(b"\0", where)])
        at += size
    if tables != 1:
        raise ValueError("%d symbol tables" % tables)
    return sorted(names)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: list-exports.py DYLIB")
    with open(sys.argv[1], "rb") as f:
        try:
            found = exports(f.read())
        except (ValueError, struct.error) as e:
            sys.exit("list-exports: %s: %s" % (sys.argv[1], e))
    sys.stdout.buffer.write(b"".join(n + b"\n" for n in found))
