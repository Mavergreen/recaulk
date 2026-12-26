#!/usr/bin/env python3
# platform: host-agnostic -- python3; no Mac tool
# spec: verify.py "THE LOG FORMAT", n8 -- signs a launcher ad hoc with an identifier, as 10.9's codesign does, since a stock
#       10.9 guest has no codesign_allocate and Linux builds these. The Mach-O alone: no bundle is sealed. On 10.9 with the
#       Command Line Tools, tests/electron/node-probes-build.sh holds the result beside codesign's own
"""usage: sign.py [--named] IDENTIFIER MACHO [INFO.PLIST]    signs MACHO, a thin x86_64 executable without a signature, in place

INFO.PLIST, the bundle's, is bound by the signature when it is given. --named adds an explicit designated requirement: `identifier
"IDENTIFIER"`, and nothing else. Without one, an ad hoc signature's is its own cdhash.

What 10.9.5 made of these signatures. "Here" is a Mac with 10.9.5, 2026-12-25 and 26; "guest" is run 51919168244, 2026-12-26, a stock
10.9.5 whose log has codesign's description of each app; the names are those of the Node Keys apps in it.

codesign
- It reads every one: `Signature=adhoc`, flags=0x2, the identifier, and `Sealed Resources=none` (guest).
- A program in a bundle whose Info.plist it doesn't bind, or binds another's: `Info.plist=not bound`, and `codesign -v` refuses the
  file, "invalid Info.plist (plist or signature have been modified)" (E, C; guest).
- One that binds it: `Info.plist entries=8`, and `codesign -v` still refuses the file, "code has no resources but signature indicates
  they must be present" (all the others; guest). That only a sealed bundle would satisfy it is an inference; this makes none.
- `codesign -v PID` accepts the running process of a program that doesn't bind its Info.plist (here). For one that does it is not
  recorded.
- The requirement of --named reads back as `designated => identifier "IDENTIFIER"`, and without it as `cdhash H"..."` (guest). Its
  bytes are what 10.9.5's csreq compiles from `identifier "..."`, for identifiers of each length modulo 4, 0 included (here). They are
  laid out as in 10.9.5's own /bin/ls.

The kernel ran every one that was started: by exec from a parent (guest), and by `open` one that binds no Info.plist. H never ran, for
its file was not executable; that says nothing of its signature.

The Keychain, an item of securityd's default access, with interaction off (guest)
- A program that doesn't bind its Info.plist can't read its own item: -25293, errSecAuthFailed (E). So bind it.
- One that does can (A, B), also after a library that it loads has changed; another program can't (B, A's). An exact copy of the whole
  bundle can (A copied); the same program in a bundle with another Info.plist can't (C).
- The same program signed anew for an Info.plist with another version can't read the old one's item (F): its cdhash is another.
- With --named, an update signed the same way can (G updated), and a program that claims neither can't (A). Whether another program
  that claims the same identifier and requirement can is not measured (H, whose file was not executable): assume that it can.

Not tried: Gatekeeper and quarantine, a sealed bundle, entitlements, any flag but adhoc, a version of the code directory but 0x20100,
hashes but SHA-1 (Drydock has measured SHA-256 on 10.9.5, for its drydock-codesign), pages but 4096, a library or a bundle instead of
a program, a universal file, a program that is signed already (refused here), and any system but 10.9.5.

The file needs 16 free bytes after its load commands, for LC_CODE_SIGNATURE: build-electron-node-probes.sh links with -headerpad."""
import hashlib
import struct
import sys

PAGE = 4096
LC_SEGMENT_64, LC_CODE_SIGNATURE = 0x19, 0x1d
ADHOC = 2


def blob(magic, body):
    return struct.pack(">II", magic, len(body) + 8) + body


def named(identifier):
    """The requirements: one, the designated (3), an expression (1) that asks for the identifier (2)."""
    text = identifier.encode()
    one = blob(0xfade0c00, struct.pack(">III", 1, 2, len(text)) + text + bytes(-len(text) % 4))
    return blob(0xfade0c01, struct.pack(">III", 1, 3, 20) + one)


def signature(code, identifier, plist=None, requirements=None):
    """The superblob: a code directory of SHA-1 page hashes, the requirements, empty unless given, and the empty CMS wrapper."""
    requirements = requirements or blob(0xfade0c01, struct.pack(">I", 0))
    pages = [hashlib.sha1(code[at:at + PAGE]).digest() for at in range(0, len(code), PAGE)]
    special = [hashlib.sha1(requirements).digest(),                 # slots -2 and -1; the second is Info.plist
               bytes(20) if plist is None else hashlib.sha1(plist).digest()]
    name = identifier.encode() + b"\0"
    head = 48                                       # a code directory of version 0x20100, magic and length included
    hashes = head + len(name) + 20 * len(special)
    directory = blob(0xfade0c02, struct.pack(">IIIIIIIBBBBII", 0x20100, ADHOC, hashes, head, len(special), len(pages), len(code),
                                             20, 1, 0, 12, 0, 0) + name + b"".join(special + pages))
    parts = [(0, directory), (2, requirements), (0x10000, blob(0xfade0b01, b""))]
    at, index, body = 12 + 8 * len(parts), b"", b""
    for slot, part in parts:
        index += struct.pack(">II", slot, at + len(body))
        body += part
    return blob(0xfade0cc0, struct.pack(">I", len(parts)) + index + body)


def signed(data, identifier, plist=None, requirements=None):
    data = bytearray(data)
    magic, cpu, _, kind, count, size = struct.unpack_from("<IIIIII", data)
    if (magic, cpu, kind) != (0xfeedfacf, 0x01000007, 2):
        raise ValueError("not a thin x86_64 executable")
    at, linkedit, first = 32, None, len(data)
    for _ in range(count):
        command, length = struct.unpack_from("<II", data, at)
        if command == LC_CODE_SIGNATURE:
            raise ValueError("signed already")
        if command == LC_SEGMENT_64:
            if data[at + 8:at + 24].rstrip(b"\0") == b"__LINKEDIT":
                linkedit = at
            for section in range(struct.unpack_from("<I", data, at + 64)[0]):
                offset = struct.unpack_from("<I", data, at + 72 + 80 * section + 48)[0]
                first = min(first, offset or first)
        at += length
    if linkedit is None or at + 16 > first or any(data[at:at + 16]):
        raise ValueError("no room for the load command")
    data += bytes(-len(data) % 16)
    limit = len(data)
    room = (len(signature(bytes(limit), identifier, plist, requirements)) + 15) // 16 * 16
    struct.pack_into("<IIII", data, at, LC_CODE_SIGNATURE, 16, limit, room)
    struct.pack_into("<II", data, 16, count + 1, size + 16)
    start = struct.unpack_from("<Q", data, linkedit + 40)[0]
    length = limit + room - start
    struct.pack_into("<Q", data, linkedit + 48, length)
    struct.pack_into("<Q", data, linkedit + 32, (length + PAGE - 1) // PAGE * PAGE)
    return bytes(data) + signature(bytes(data), identifier, plist, requirements).ljust(room, b"\0")


def main(arguments):
    by_name = arguments[:1] == ["--named"]
    arguments = arguments[by_name:]
    if len(arguments) not in (2, 3):
        print(__doc__)
        return 2
    with open(arguments[1], "rb") as f:
        data = f.read()
    plist = None
    if len(arguments) == 3:
        with open(arguments[2], "rb") as f:
            plist = f.read()
    with open(arguments[1], "r+b") as f:
        f.write(signed(data, arguments[0], plist, named(arguments[0]) if by_name else None))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
