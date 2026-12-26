# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/grammar.md "The recorded set", rule 6 -- a creation's name and the receipt's are one if their NFC is
#       the same. HFS+'s table (electron/content/schemas/hfs-names.json) leaves some characters whole that Unicode takes apart.
#       This finds them in Python's unicodedata, which the reference reader uses
#   usage: python3 make-nfc-names.py electron/content/schemas/hfs-names.json electron/runtime/content/nfc-names.json
import json
import sys
import unicodedata

HANGUL = range(0xAC00, 0xD7A4)      # taken apart by a rule, in both


def left_whole(hfs):
    """What Unicode takes each character apart into, for those in the BMP that the value HFS leaves whole. In UTF-16."""
    found = {}
    for u in range(1, 0x10000):
        parts = unicodedata.normalize("NFD", chr(u))
        if parts != chr(u) and "%04X" % u not in hfs["decompose"] and u not in HANGUL:
            found["%04X" % u] = parts.encode("utf-16-be").hex(" ", 2).upper()
    return found


if __name__ == "__main__":
    with open(sys.argv[1], encoding="ascii") as f:
        rows = ['"%s": "%s"' % i for i in sorted(left_whole(json.load(f)).items())]
    with open(sys.argv[2], "w", encoding="ascii") as f:
        f.write('{\n"unicode": "%s",\n"decompose": {\n%s\n}\n}\n' % (
            unicodedata.unidata_version, ",\n".join(", ".join(rows[n:n + 6]) for n in range(0, len(rows), 6))))
