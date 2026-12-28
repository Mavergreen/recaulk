# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/grammar.md "The content's files" -- one content's files, byte for byte, as a C source for the
#       library. EHContentBuiltIn checks them against content.json's hashes again
# spec: electron/runtime/loader/EHSchema.h -- or only the files named, under another name than EHContentEmbedded
#   usage: python3 embed-content.py electron/content/I1-C0 OUT.c
#          python3 embed-content.py DIRECTORY OUT.c NAME FILE...
import os
import sys


def literal(data):
    """C string literals of a line each. A "?" is escaped because -std=c11 has trigraphs."""
    out = []
    for n in range(0, len(data), 96):
        text = "".join(chr(b) if 32 <= b < 127 and b not in b'"\\?' else "\\%03o" % b for b in data[n:n + 96])
        out.append('     "%s"' % text)
    return "\n".join(out)


def main(directory, out, array="EHContentEmbedded", *files):
    names = sorted(files or os.listdir(directory))
    parts = []
    for name in names:
        with open(os.path.join(directory, name), "rb") as f:
            data = f.read()
        parts.append('    {"%s", %d,\n%s},\n' % (name, len(data), literal(data)))
    with open(out, "w") as f:
        f.write('#include "EHContent.h"\n\nconst EHEmbedded %s[] = {\n%s};\nconst size_t %sCount = %d;\n'
                % (array, "".join(parts), array, len(names)))


if __name__ == "__main__":
    main(*sys.argv[1:])
