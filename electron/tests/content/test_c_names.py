# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/schemas/ -- the C that reads a receipt and the content's requirements.json and vocabulary.json names
#       only fields that they have, and each reading rule once. EHReceiptRules.h has F(TYPE, "FIELD"), which C ignores the
#       type of, for this
import json
import os
import re
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ELECTRON = os.path.normpath(os.path.join(HERE, "..", ".."))
# names that the content has, and no schema
CONTENTS = {"preload", "webpreferences"}


def read(*path):
    with open(os.path.join(ELECTRON, *path), encoding="utf-8") as f:
        return f.read()


SCHEMAS = [json.loads(read("content", "schemas", n + "-schema.json")) for n in ("receipt", "requirements", "vocabulary")]
SOURCES = {n: read("runtime", "content", n) for n in ("EHReceipt.c", "EHReceiptRules.c", "EHLaunch.c")}


def strange(text):
    """The names in TEXT, a C source, that no schema has where the source says."""
    def has(name, field):
        types = [s["types"][name] for s in SCHEMAS if name in s["types"]]
        return any(field in t.get("fields", {}) or field in (t.get("by"), t.get("has")) for t in types)
    out = [(t, f) for t, f in re.findall(r'\bF\(([a-z-]+), "([^"]*)"\)', text) if not has(t, f)]
    # every other use of F, and every name that is looked up without it
    out += [x for x in re.findall(r'\bF\([^)]*\)', text) if not re.fullmatch(r'F\([a-z-]+, "[^"]*"\)', x)]
    bare = re.sub(r"\bF\([^)]*\)", "F", text)
    for m in re.finditer(r"\bEH(?:Text)?At\(", bare):
        depth, end = 1, m.end()
        while depth:
            depth += {"(": 1, ")": -1}.get(bare[end], 0)
            end += 1
        last = re.search(r'"([^"]*)"\)$', bare[m.end():end])
        if last and last.group(1) not in CONTENTS:
            out.append(last.group(1))
    return out


class CNames(unittest.TestCase):
    def test_every_field(self):
        for n, text in SOURCES.items():
            self.assertEqual(strange(text), [], n)
        named = {x for text in SOURCES.values() for x in re.findall(r'\bF\(([a-z-]+), "([^"]*)"\)', text)}
        self.assertGreater(len(named), 60)

    def test_a_wrong_one_is_found(self):
        for text in ('EHAt(r, F(receipt, "fnidings"))', 'EHAt(r, F(input, "findings"))', 'EHAt(r, F(noType, "x"))', 'EHAt(r, F(no-type, "x"))',
                     'EHAt(r, "findings")', 'EHTextAt(EHAt(r, F(receipt, "input")), "electron")'):
            self.assertEqual(len(strange(text)), 1, text)

    def test_the_rules_are_in_the_schemas_order(self):
        table = re.search(r"\brules\[\] = \{(.*?)\};", SOURCES["EHReceiptRules.c"], re.S).group(1)
        first = [i for i in ("file", "interface", "content", "shape") if re.search(r'"%s: ' % i, SOURCES["EHReceipt.c"])]
        said = [x["id"] for x in SCHEMAS[0]["rules"] if x["when"] == "reading"]
        self.assertEqual(sorted(first + re.findall(r'\{"([a-z]+)", \1\}', table)), sorted(said))
        self.assertEqual(re.findall(r'\{"([a-z]+)", \1\}', table), [i for i in said if i not in first])


if __name__ == "__main__":
    unittest.main()
