# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/hfs-names.json -- when two names are one on a Mac's disk, which is HFS+'s own
#       case folding. PROVISIONAL, as schemalib.py says
#
# fold is what 10.9.5's kernel does (xnu-2422.115.4): utf8_decodestr with UTF_DECOMPOSED and UTF_ESCAPE_ILLEGAL, in
# bsd/vfs/vfs_utfconv.c, writes the name in the catalog, and FastUnicodeCompare, in bsd/hfs/hfscommon/Unicode/
# UnicodeWrappers.c, compares it. Both work on UTF-16 units, so nothing outside the BMP folds.
#
# "python3 -I hfsnames.py DIR" writes hfs-names.json from the two headers with the tables, UCStringCompareData.h and
# vfs_utfconvdata.h, which DIR must have at the digests below
import hashlib
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
NAME = "hfs-names.json"
URL = "https://github.com/apple-oss-distributions/xnu/blob/xnu-2422.115.4/bsd/"
SOURCES = [
    {"path": "hfs/hfscommon/Unicode/UCStringCompareData.h",
     "sha256": "a83c100fdf617588db743a45d34818e4c40c800b46d15f64f0fce8c2b36185d5"},
    {"path": "vfs/vfs_utfconvdata.h", "sha256": "4cc13af1bb28186cfe8f4ac9d3d1eb8801e5ac81f93db10e77e1c89150517c81"}]
NOTICE = "The tables are from files that are Copyright (c) 1997-2005 Apple Computer, Inc., under the Apple Public Source " \
    "License Version 2.0, http://www.opensource.apple.com/apsl/"
HANGUL, L, V, T = range(0xAC00, 0xD7A4), 0x1100, 0x1161, 0x11A7


def _sort(units, count, classes):
    """priortysort, on the last COUNT of UNITS."""
    first = len(units) - count
    changed = count > 1
    while changed:
        changed = False
        for n in range(first, len(units) - 1):
            a, b = classes.get(units[n], 0), classes.get(units[n + 1], 0)
            if a > b and b:
                units[n], units[n + 1], changed = units[n + 1], units[n], True


def stored(name, table):
    """The UTF-16 units that a disk stores for NAME."""
    units, run = [], 0
    for ch in name:
        u = ord(ch)
        if u > 0xFFFF:
            # platform: the kernel goes on without ending the run of combining characters, so that run stays unsorted
            u -= 0x10000
            units += [0xD800 + (u >> 10), 0xDC00 + (u & 0x3FF)]
            continue
        if u in (0xFFFE, 0xFFFF):
            _sort(units, run, table["class"])
            run = 0
            units += [ord(i) for i in "".join("%%%02X" % b for b in ch.encode("utf-8"))]
            continue
        parts = table["decompose"].get(u)
        if u in HANGUL:
            n = u - HANGUL[0]
            parts = [L + n // 588, V + n % 588 // 28] + ([T + n % 28] if n % 28 else [])
        if parts:
            _sort(units, run, table["class"])
            units += parts
            run = len(parts) - 1
            continue
        if u in table["combining"]:
            run += 1
        else:
            _sort(units, run, table["class"])
            run = 0
        units.append(u)
    _sort(units, run, table["class"])
    return units


def _fold(name, table):
    return tuple(i for i in (table["fold"].get(u, u) for u in stored(name, table)) if i)


def read(x):
    """hfs-names.json's value, with numbers for its hexadecimal."""
    ranges = [[int(i, 16) for i in r.split("-")] for r in x["combining"]]
    return {"fold": {int(k, 16): int(v, 16) if v else 0 for k, v in x["fold"].items()},
            "decompose": {int(k, 16): [int(i, 16) for i in v.split()] for k, v in x["decompose"].items()},
            "class": {int(k, 16): v for k, v in x["class"].items()},
            "combining": {n for r in ranges for n in range(r[0], r[-1] + 1)}}


def fold(name):
    """What NAME is compared by: two names in one directory are one on the disk if this is the same."""
    global _TABLE
    if _TABLE is None:
        with open(os.path.join(HERE, NAME), encoding="ascii") as f:
            _TABLE = read(json.load(f))
    return _fold(name, _TABLE)


def fold_path(path):
    return tuple(fold(n) for n in path.split("/"))


_TABLE = None


def extract(directory):
    """The value of hfs-names.json, from Apple's two headers."""
    text = ""
    for s in SOURCES:
        with open(os.path.join(directory, os.path.basename(s["path"])), "rb") as f:
            data = f.read()
        if hashlib.sha256(data).hexdigest() != s["sha256"]:
            raise SystemExit("%s is another file" % s["path"])
        text += re.sub(r"/\*.*?\*/|//[^\n]*", "", data.decode("latin-1"), flags=re.S)

    def array(name):
        found = re.search(r"\b%s\s*\[\]\s*=\s*\{(.*?)\}" % name, text, re.S)
        return [int(i, 16) for i in re.findall(r"0x[0-9A-Fa-f]+", found.group(1))]
    latin, lower = array("gLatinCaseFold"), array("gLowerCaseTable")
    folds = {}
    for u in range(0x10000):
        to = latin[u] if u < 0x100 else lower[lower[u >> 8] + (u & 0xFF)] if lower[u >> 8] else u
        if to != u and u:
            folds[u] = to

    def bits(name):
        m = array(name)

        def has(u):
            v = m[u >> 8]
            return v == 0xFF or bool(v and m[(v - 1) * 32 + 256 + (u & 0xFF) // 8] & 1 << u % 8)
        return has
    flat, many = array("__CFUniCharDecompositionTable"), array("__CFUniCharMultipleDecompositionTable")
    single = dict(zip(flat[::2], flat[1::2]))

    def parts(u):
        # spec: vfs_utfconvdata.h -- the count is in bits 12 to 14, and bit 15 says that the first is decomposed again
        value = single[u]
        count, first = value >> 12 & 7, value & 0xFFF
        out = [first] if count == 1 else many[first:first + count]
        return parts(out[0]) + out[1:] if value & 0x8000 else out
    combining, decomposable = bits("__CFUniCharCombiningBitmap"), bits("__CFUniCharDecomposableBitmap")
    composed = {u: parts(u) for u in range(0xC0, 0x10000) if decomposable(u) and u not in HANGUL}
    c = array("__CFUniCharCombiningPropertyBitmap")
    classes = {u: c[c[u >> 8] * 256 + (u & 0xFF)] for u in range(0x10000) if c[u >> 8]}
    marks, ranges = [u for u in range(0x300, 0x10000) if combining(u)], []
    for u in marks:
        if ranges and ranges[-1][1] == u - 1:
            ranges[-1][1] = u
        else:
            ranges.append([u, u])
    return {
        "schema": 1, "status": "provisional", "notice": NOTICE, "source": [dict(s, path=URL + s["path"]) for s in SOURCES],
        "fold": {"%04X" % k: "%04X" % v if v else "" for k, v in sorted(folds.items())},
        "decompose": {"%04X" % k: " ".join("%04X" % i for i in v) for k, v in sorted(composed.items())},
        "combining": ["-".join(sorted({"%04X" % i for i in r})) for r in ranges],
        "class": {"%04X" % k: v for k, v in sorted(classes.items()) if v}}


if __name__ == "__main__":
    out = json.dumps(extract(sys.argv[1]), indent=0, ensure_ascii=True)
    # each table's entries, several to a line
    lines, row = [], ""
    for i in out.split("\n"):
        if re.match(r'"[0-9A-F]{4}', i):
            row = row + " " + i if row else i
            if len(row) < 110:
                continue
            i, row = row, ""
        elif row:
            lines.append(row)
            row = ""
        lines.append(i)
    with open(os.path.join(HERE, NAME), "w", encoding="ascii") as f:
        f.write("\n".join(lines) + "\n")
