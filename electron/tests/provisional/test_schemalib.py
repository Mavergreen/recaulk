# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/schemalib.py -- the checker itself: what each kind of type refuses, and that
#       a schema it doesn't wholly understand is refused, not read in part
import copy
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "runtime-support", "provisional")))
import schemalib as s  # noqa: E402


def schema(types, root="root"):
    return {"document": "test", "file": ["x"], "interface": 1, "limits": {"bytes": 1000, "depth": 9, "values": 99},
            "root": root, "rules": [], "schema": 1, "status": "provisional", "types": types, "wrong": "refuse"}


def field(kind, required=True, **more):
    return dict({"about": "x", "required": required, "type": kind}, **more)


WORLD = s.Known({"fruit": {"apple", "pear"}}, {"fruit": str.isalpha})


class Dialect(unittest.TestCase):
    def good(self, types, *values, **more):
        for v in values:
            s.check(s.check_schema(schema(types)), v, WORLD, **more)

    def bad(self, types, *values, **more):
        checked = s.check_schema(schema(types))
        for v in values:
            with self.assertRaises(s.Refused, msg="%r was accepted" % (v,)):
                s.check(checked, v, WORLD, **more)

    def test_object(self):
        t = {"root": {"type": "object", "fields": {"a": field("n"), "b": field("n", False), "c": field("n", null=True)}},
             "n": {"type": "integer", "min": 0, "max": 5}}
        self.good(t, {"a": 1, "c": None}, {"a": 0, "b": 5, "c": 2})
        self.bad(t, {"c": 1}, {"a": 1}, {"a": 1, "c": 1, "d": 1}, {"a": None, "c": 1}, {"a": 1, "b": None, "c": 1}, [], None)

    def test_integer(self):
        t = {"root": {"type": "integer", "min": 1, "max": 5}}
        self.good(t, 1, 5)
        self.bad(t, 0, 6, True, 1.0, "1", None)

    def test_boolean(self):
        self.good({"root": {"type": "boolean"}}, True, False)
        self.bad({"root": {"type": "boolean"}}, 0, 1, "true", None)

    def test_string(self):
        t = {"root": {"type": "string", "min": 2, "max": 4, "pattern": "[a-z\u00e9]+"}}
        self.good({"root": {"type": "string", "min": 2, "max": 4}}, "ab", "\u00e9", "a\nb")
        self.bad({"root": {"type": "string", "min": 2, "max": 4}}, "a", "\u00e9\u00e9a", "a\0b", 12, None)
        with self.assertRaises(s.Refused, msg="a pattern that isn't ASCII"):
            s.check_schema(schema(t))
        t["root"]["pattern"] = "[a-z]+"
        self.good(t, "ab", "abcd")
        self.bad(t, "aB", "ab\n", "\nab", "a b")
        # platform: regexec's "." matches a newline unless REG_NEWLINE is given
        self.good({"root": {"type": "string", "min": 0, "max": 9, "pattern": "a.*"}}, "a\nb", "ab\n")

    def test_path(self):
        t = {"root": {"type": "path", "under": "Contents", "max": 20}}
        self.good(t, "Contents/a", "Contents/a b/..c", "Contents/Icon\r")
        self.bad(t, "Contents", "Contents/", "/Contents/a", "Contents//a", "Contents/./a", "Contents/../a", "Contents/a/",
                 "Contents/a/..", "Other/a", "ContentsX/a", "Contents/a\0", "Contents/" + "a" * 12, "", 1)
        t = {"root": {"type": "path", "under": "", "max": 20}}
        self.good(t, "a", "a/b")
        self.bad(t, "", "/a", "a/", "..", "~/a/..")

    def test_word_and_known(self):
        self.good({"root": {"type": "word", "of": ["a", "b"]}}, "a")
        self.bad({"root": {"type": "word", "of": ["a", "b"]}}, "c", "A", None, 1)
        t = {"root": {"type": "known", "of": "fruit"}}
        self.good(t, "apple")
        self.bad(t, "plum", "", 3, None)
        # spec: 2026-12-25-electron-interfaces proposal, "drydock-electron report" may hold an older C than the writer's
        self.good(t, "plum", newer=True)
        self.bad(t, "p1um", newer=True)

    def test_scalar(self):
        t = {"root": {"type": "scalar", "of": ["boolean", "string"], "max": 3, "several": True}}
        self.good(t, True, "abc", "", ["a", False], ["a", None], ["a", "b", False])
        self.bad(t, None, 1, "abcd", {}, [], ["a"], [False, "a"], ["a", "a"], ["a", 1], ["a", ["b", "c"]])
        t["root"]["several"] = False
        self.bad(t, ["a", False])

    def test_array(self):
        t = {"root": {"type": "array", "items": "o", "min": 1, "max": 3, "order": "by:p"},
             "o": {"type": "object", "fields": {"p": field("n"), "q": field("n", False)}},
             "n": {"type": "string", "min": 0, "max": 9}}
        self.good(t, [{"p": "a"}], [{"p": "a"}, {"p": "b"}])
        self.bad(t, [], [{"p": "b"}, {"p": "a"}], [{"p": "a"}, {"p": "a", "q": "x"}], [{"p": c} for c in "abcd"], {}, None)
        t = {"root": {"type": "array", "items": "n", "min": 0, "max": 3, "order": "code-point"}, "n": t["n"]}
        self.good(t, [], ["B", "a"], ["\uffff", "\U00010000"])
        self.bad(t, ["a", "B"], ["a", "a"], ["\U00010000", "\uffff"])
        t["root"]["order"] = "kept"
        self.good(t, ["b", "a", "a"])
        t["root"]["order"] = "json-text"
        self.good(t, ["a b", "a"])
        self.bad(t, ["b", "a"], ["a", "a b"])

    def test_map(self):
        t = {"root": {"type": "map", "keys": "k", "values": "n", "min": 1, "max": 1}, "k": {"type": "known", "of": "fruit"},
             "n": {"type": "boolean"}}
        self.good(t, {"apple": True})
        self.bad(t, {}, {"plum": True}, {"apple": 1}, {"apple": True, "pear": True}, [])

    def test_choice(self):
        t = {"root": {"type": "choice", "by": "kind", "of": {"a": "a", "b": "b"}}, "n": {"type": "boolean"},
             "a": {"type": "object", "fields": {"x": field("n")}}, "b": {"type": "object", "fields": {}}}
        self.good(t, {"kind": "a", "x": True}, {"kind": "b"})
        self.bad(t, {"kind": "a"}, {"kind": "b", "x": True}, {"kind": "c"}, {"x": True}, {"kind": ["a"]}, "a")

    def test_either(self):
        t = {"root": {"type": "either", "has": "x", "then": "a", "else": "b"}, "n": {"type": "boolean"},
             "a": {"type": "object", "fields": {"x": field("n")}}, "b": {"type": "object", "fields": {"y": field("n")}}}
        self.good(t, {"x": True}, {"y": True})
        self.bad(t, {}, {"x": True, "y": True}, None)

    def test_the_place_is_named(self):
        t = {"root": {"type": "object", "fields": {"a": field("l")}}, "n": {"type": "boolean"},
             "l": {"type": "array", "items": "n", "min": 0, "max": 9, "order": "kept"}}
        with self.assertRaisesRegex(s.Refused, r"a\[1\]"):
            s.check(s.check_schema(schema(t)), {"a": [True, 3]}, WORLD)


class Schemas(unittest.TestCase):
    """spec: 2026-12-22-electron-interfaces-design.md "Unknowns fail closed" -- of a schema too"""
    BASE = {"root": {"type": "object", "fields": {"a": field("n")}}, "n": {"type": "string", "min": 0, "max": 9}}

    def refused(self, change):
        x = schema(copy.deepcopy(self.BASE))
        s.check_schema(copy.deepcopy(x))
        change(x)
        with self.assertRaises(s.Refused):
            s.check_schema(x)

    def test_what_a_schema_may_not_be(self):
        def on(name, **new):
            return lambda x: x["types"][name].update(new)

        def on_field(**new):
            return lambda x: x["types"]["root"]["fields"]["a"].update(new)
        for change in (
                lambda x: x.update(more=1), lambda x: x.pop("wrong"), lambda x: x.update(status="agreed"),
                lambda x: x.update(schema=2), lambda x: x.update(root="none"), lambda x: x["limits"].pop("bytes"),
                on("n", type="text"), on("n", pattern=r"\d+"), on("n", pattern="(?:a)"), on("n", pattern="a{1,256}"),
                on("n", pattern="^a"), on("n", pattern="a$"), on("n", pattern="a*?"), on("n", pattern="("),
                on("n", min=10), on("n", min=None), on("n", maximum=3), on_field(type="gone"), on_field(about=""),
                on_field(required="yes"), on_field(null=False), on_field(default=1),
                lambda x: x["types"].update(unused={"type": "boolean"}),
                lambda x: x["types"].update(n={"type": "word", "of": []}),
                lambda x: x["types"].update(n={"type": "word", "of": ["b", "a"]}),
                lambda x: x["types"].update(n={"type": "array", "items": "m", "min": 0, "max": 1, "order": "any"},
                                            m={"type": "boolean"}),
                lambda x: x["types"].update(n={"type": "choice", "by": "k", "of": {"a": "m"}}, m={"type": "boolean"}),
                lambda x: x["rules"].append({"id": "a"}),
                lambda x: x["rules"].append({"by": ["someone"], "id": "a", "says": "x", "when": "reading", "wrong": "x"})):
            self.refused(change)


if __name__ == "__main__":
    unittest.main()
