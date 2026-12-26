# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/schemas/hfs-names.json -- its tables as a C source for the library, with the notice
#       that README.md's "Licences" describes, because they are Apple's under the APSL 2.0
# spec: electron/runtime/content/make-nfc-names.py -- and the characters that HFS+ leaves whole, which are not Apple's
#   usage: python3 embed-names.py electron/content/schemas/hfs-names.json electron/runtime/content/nfc-names.json OUT.c
import json
import sys


def rows(items):
    out, line = [], "   "
    for i in items:
        if len(line) + len(i) > 118:
            out.append(line)
            line = "   "
        line += " " + i + ","
    return "\n".join(out + [line])


def characters(source, table):
    parts = {k: v.split() for k, v in sorted(table.items())}
    if any(len(v) > 4 for v in parts.values()):
        raise SystemExit("%s: a character has more than four parts" % source)
    return ["{0x%s, {%s}}" % (k, ", ".join("0x" + i for i in v)) for k, v in parts.items()]


def main(source, more, out):
    with open(source, encoding="ascii") as f:
        x = json.load(f)
    with open(more, encoding="ascii") as f:
        whole = characters(more, json.load(f)["decompose"])
    pair = "{0x%04X, 0x%04X}"
    folds = [pair % (int(k, 16), int(v or "0", 16)) for k, v in sorted(x["fold"].items())]
    classes = [pair % (int(k, 16), v) for k, v in sorted(x["class"].items())]
    ranges = [[int(i, 16) for i in r.split("-")] for r in x["combining"]]
    combining = [pair % (r[0], r[-1]) for r in ranges]
    if any(a[-1] >= b[0] for a, b in zip(ranges, ranges[1:])):
        raise SystemExit("%s: its combining ranges are not in order" % source)
    decomposed = characters(source, x["decompose"])
    urls = [s["path"] for s in x["source"]]
    notice = (
        "The Recaulk Electron runtime contains Covered Code from %s (Copyright (c) 1997-2005 Apple Computer, Inc.). Source "
        "Code of the Covered Code is available under the terms of the Apple Public Source License Version 2.0 "
        "(https://opensource.apple.com/apsl/) at %s. Recaulk's own source is with each Recaulk release at "
        "https://github.com/Mavergreen/recaulk/releases" % (", ".join(u.split("/bsd/")[1] for u in urls), " and ".join(urls)))
    if set('"\\\n') & set(notice):
        raise SystemExit("%s: a source's path has a character that the notice can't hold" % source)
    with open(out, "w") as f:
        f.write('#include "EHNames.h"\n\n#ifdef __APPLE__\n'
                '__attribute__((used, section("__TEXT,__recaulk_apsl")))\n#else\n__attribute__((used))\n#endif\n'
                'static const char recaulk_apsl_notice[] = "%s";\n' % notice)
        for name, count, kind, items in (
                ("EHNameFolds", "EHNameFoldCount", "EHNameUnit", folds), ("EHNameClasses", "EHNameClassCount", "EHNameUnit", classes),
                ("EHNameCombining", "EHNameCombiningCount", "EHNameUnit", combining),
                ("EHNameDecomposed", "EHNameDecomposedCount", "EHNameParts", decomposed),
                ("EHNameLeftWhole", "EHNameLeftWholeCount", "EHNameParts", whole)):
            f.write("\nconst %s %s[] = {\n%s\n};\nconst size_t %s = %d;\n" % (kind, name, rows(items), count, len(items)))


if __name__ == "__main__":
    main(*sys.argv[1:])
