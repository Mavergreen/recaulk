# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime/content/EHShape.h -- the types and limits of schemas in the language of schemalib.py, as a C source
#       for the library. schemalib.py checks each first
#   usage: python3 embed-schema.py OUT.c receipt=receipt-schema.json requirements=requirements-schema.json
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "runtime-support", "provisional")))
import schemalib  # noqa: E402

TAKES = {"boolean": 1, "integer": 2, "string": 4}


def text(s):
    if not s.isascii() or not s.isprintable():
        raise SystemExit("%r is not plain ASCII" % s)
    return '"%s"' % s.replace("\\", "\\\\").replace('"', '\\"').replace("?", "\\?")


def main(out, *schemas):
    parts = ['#include "EHShape.h"\n']
    for item in schemas:
        name, _, path = item.partition("=")
        with open(path, encoding="utf-8") as f:
            x = schemalib.check_schema(json.load(f))
        types, title = x["types"], name.capitalize()
        index = {n: i for i, n in enumerate(types)}
        rows = []
        for n, t in types.items():
            kind, own = t["type"], "%s_%s" % (title, n.replace("-", "_"))
            row = {"kind": "EHShape" + kind.capitalize()}
            for k in {"min", "max"} & set(t):
                row[k] = "%d" % t[k]
            named = {"choice": "by", "either": "has", "array": "order", "string": "pattern", "path": "under", "known": "of"}.get(kind)
            if named in t:
                row["text"] = text(t[named])
            fields = None
            if kind == "object":
                fields = [(f, v["type"], v["required"], "null" in v) for f, v in sorted(t["fields"].items())]
            elif kind == "choice":
                fields = [(w, v, True, False) for w, v in sorted(t["of"].items())]
            if fields is not None:
                parts.append("static const EHShapeField %s[] = {\n%s};\n" % (own, "".join(
                    "    {%s, %d, %d, %d},\n" % (text(f), index[v], r, z) for f, v, r, z in fields)))
                row.update(fields=own, count=len(fields))
            if kind == "word":
                parts.append("static const char *const %s[] = {%s};\n" % (own, ", ".join(map(text, t["of"]))))
                row.update(words=own, count=len(t["of"]))
            if kind == "scalar":
                row["first"] = sum(TAKES[i] for i in t["of"]) + (8 if t["several"] else 0)
            for k, to in {"either": (("then", "first"), ("else", "second")), "map": (("keys", "first"), ("values", "second")),
                          "array": (("items", "first"),)}.get(kind, ()):
                row[to] = index[t[k]]
            rows.append("    [%d] = {%s},   // %s\n" % (index[n], ", ".join(".%s = %s" % i for i in row.items()), n))
        parts.append("static const EHShapeType %sTypes[] = {\n%s};\n" % (title, "".join(rows)))
        parts.append("const EHSchema EH%sSchema = {%sTypes, %d, %d, %d, %d};\n" % (
            title, title, index[x["root"]], *(x["limits"][k] for k in ("bytes", "depth", "values"))))
    with open(out, "w") as f:
        f.write("\n".join(parts))


if __name__ == "__main__":
    main(*sys.argv[1:])
