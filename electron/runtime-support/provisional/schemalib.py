# platform: host-agnostic -- python3 and its standard library
# spec: electron/runtime-support/provisional/receipt-schema.json, observation-schema.json -- the reference for how both
#       are read. PROVISIONAL: a proposal to Drydock, which has not agreed it. Nothing here is conformance
#
# A schema file has a root type and named types. A type is one of these, with exactly these keys:
#   object   fields: {name: {type, required, about, and null: true if null is allowed too}}. No other field may be there
#   choice   by, of: the text of the field BY picks the object, choice or either for the rest of the fields
#   either   has, then, else: an object with the field HAS is of the type THEN, and one without it of ELSE
#   map      keys (a known type), values, min, max
#   array    items, min, max, order: "code-point" (strings), "json-text", "by:NAME" (strings of that field), each with none
#            twice; or "kept", an order that means something
#   string   min, max: bytes of UTF-8, no NUL. pattern: a POSIX extended regular expression for the whole string, as bytes
#   path     under, max: "/" between names, none empty, "." or ".."; the first is UNDER, unless that is ""
#   word     of: exactly one of these
#   known    of: a name that the content defines, of this sort
#   scalar   of ("boolean", "integer", "string"), max; several: or an array of two or more of them and null, by JSON text
#   ranges   max: from one to MAX version ranges, as contentlib.py's check_ranges takes them
#   integer  min, max
#   boolean
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.normpath(os.path.join(HERE, "..", "..", "content")))
import contentlib as c  # noqa: E402

KEYS = {"object": {"fields"}, "choice": {"by", "of"}, "either": {"else", "has", "then"},
        "map": {"keys", "max", "min", "values"}, "array": {"items", "max", "min", "order"}, "string": {"max", "min"},
        "path": {"max", "under"}, "word": {"of"}, "known": {"of"}, "scalar": {"max", "of", "several"},
        "integer": {"max", "min"}, "boolean": set(),
        "ranges": {"max"}}
SCALARS = ("boolean", "integer", "string")
READERS = ("drydock", "report", "runtime")
WHEN = ("launch", "reading", "writing")
MAX_INTEGER = 2 ** 53 - 1


class Refused(ValueError):
    pass


class Known:
    """The content's names: SETS has those of this content, and SHAPES what any later content's could be."""

    def __init__(self, sets, shapes, unknown=None):
        """UNKNOWN, a set, gets each name that only a later content can have."""
        self.sets, self.shapes, self.unknown = sets, shapes, unknown

    def has(self, sort, text, newer):
        if text in self.sets[sort]:
            return True
        later = newer and bool(self.shapes[sort](text))
        if later and self.unknown is not None:
            self.unknown.add(text)
        return later


def _need(truth, where, why):
    if not truth:
        raise Refused("%s: %s" % (where or "the document", why))


def _exactly(record, names, where):
    _need(isinstance(record, dict) and set(record) == set(names), where, "has %s, not %s" % (
        sorted(record) if isinstance(record, dict) else repr(record), sorted(names)))


def _whole(n):
    return type(n) is int and 0 <= n <= MAX_INTEGER


def _check_pattern(p, where):
    # platform: 10.9's regcomp knows none of Perl's extensions, and a repeat count of at most 255 (RE_DUP_MAX)
    _need(isinstance(p, str) and p.isascii(), where, "its pattern is not ASCII")
    bare = re.sub(r"\[\^?[^]]*\]", "x", p)
    _need(not re.search(r"\\[A-Za-z0-9]|\(\?|[*+?}][*+?]|[\^$]", bare), where, "its pattern is not a plain ERE for the whole string")
    _need(all(int(n) <= 255 for n in re.findall(r"[{,]([0-9]+)", bare)), where, "its pattern repeats more than 255 times")
    try:
        re.compile(p)
    except re.error as e:
        raise Refused("%s: its pattern: %s" % (where, e))


def _check_type(name, t, types):
    kind = t.get("type") if isinstance(t, dict) else None
    _need(isinstance(kind, str) and kind in KEYS, name, "is no kind of type")
    extra = {"about", "pattern"} if kind == "string" else {"about"}
    _exactly({k: v for k, v in t.items() if k not in extra}, KEYS[kind] | {"type"}, name)
    uses = []
    if {"min", "max"} & KEYS[kind]:
        _need(_whole(t["max"]) and _whole(t.get("min", 0)) and t.get("min", 0) <= t["max"], name, "its limits")
    if "pattern" in t:
        _check_pattern(t["pattern"], name)
    if kind == "object":
        _need(isinstance(t["fields"], dict), name, "its fields")
        for n, f in t["fields"].items():
            at = "%s.%s" % (name, n)
            _exactly({k: v for k, v in f.items() if k != "null"}, ["about", "required", "type"], at)
            _need(isinstance(f["about"], str) and f["about"], at, "says nothing about itself")
            _need(isinstance(f["required"], bool) and f.get("null", True) is True, at, "required or null")
            uses.append(f["type"])
    elif kind == "choice":
        _need(isinstance(t["by"], str) and isinstance(t["of"], dict) and t["of"], name, "its choices")
        uses += t["of"].values()
    elif kind == "either":
        uses += [t["then"], t["else"]]
    elif kind == "map":
        _need(types.get(t["keys"], {}).get("type") == "known", name, "its keys are not known names")
        uses += [t["keys"], t["values"]]
    elif kind == "array":
        _need(re.fullmatch("code-point|json-text|kept|by:[a-z_]+", str(t["order"])), name, "its order")
        uses.append(t["items"])
    elif kind in ("word", "scalar"):
        _need(isinstance(t["of"], list) and t["of"] and all(isinstance(w, str) for w in t["of"]) and
              t["of"] == sorted(set(t["of"])) and (kind == "word" or set(t["of"]) <= set(SCALARS)), name, "its words")
    for u in uses:
        _need(isinstance(u, str) and u in types, name, "uses %r, which is no type here" % (u,))
        _need(kind not in ("choice", "either") or types[u].get("type") in ("choice", "either", "object"), name,
              "%s is no object" % u)
    return uses


def check_schema(x):
    """X, or Refused for a schema that this does not understand whole."""
    _exactly(x, ["document", "file", "interface", "limits", "root", "rules", "schema", "status", "types", "wrong"], "the schema")
    _need(x["schema"] == 1 and x["status"] == "provisional", "the schema", "is not schema 1, provisional")
    _exactly(x["limits"], ["bytes", "depth", "values"], "limits")
    _need(all(_whole(v) for v in x["limits"].values()), "limits", "not whole numbers")
    left, seen = [x["root"]], set()
    while left:
        n = left.pop()
        _need(n in x["types"], "the schema", "uses %r, which is no type here" % (n,))
        if n not in seen:
            seen.add(n)
            left += _check_type(n, x["types"][n], x["types"])
    _need(seen == set(x["types"]), "the schema", "has types that nothing uses: %s" % sorted(set(x["types"]) - seen))
    for r in x["rules"]:
        _exactly(r, ["by", "id", "says", "when", "wrong"], "a rule")
        _need(set(r["by"]) <= set(READERS) and r["by"] and r["when"] in WHEN and r["says"] and r["wrong"], r["id"], "by or when")
    ids = [r["id"] for r in x["rules"]]
    _need(len(ids) == len(set(ids)), "the schema", "has two rules of one name")
    return x


def _text(v, where, low, high):
    _need(isinstance(v, str), where, "is not a string")
    _need("\0" not in v, where, "has a NUL")
    size = len(v.encode("utf-8", "surrogatepass"))
    _need(low <= size <= high, where, "has %d bytes, not %d to %d" % (size, low, high))


def _check_path(t, v, where):
    _text(v, where, 1, t["max"])
    names = v.split("/")
    _need(not set(names) & {"", ".", ".."}, where, "%r is not a plain relative path" % v)
    _need(not t["under"] or (names[0] == t["under"] and len(names) > 1), where, "%r is not in %s" % (v, t["under"]))


def _scalar(t, v, where):
    kind = "boolean" if isinstance(v, bool) else "integer" if type(v) is int else "string" if isinstance(v, str) else None
    _need(kind in t["of"], where, "%r is not one of %s" % (v, t["of"]))
    if kind == "string":
        _text(v, where, 0, t["max"])
    _need(kind != "integer" or abs(v) <= MAX_INTEGER, where, "is too large")


def _ordered(t, v, where):
    if t["order"] == "kept":
        return
    key = {"code-point": lambda i: i, "json-text": lambda i: c.canonical(i).decode("utf-8")}.get(
        t["order"], lambda i: i.get(t["order"][3:]))
    keys = [key(i) for i in v]
    _need(all(isinstance(k, str) for k in keys), where, "its order needs strings")
    _need(all(a < b for a, b in zip(keys, keys[1:])), where, "is not sorted, or has one twice (%s)" % t["order"])


def check(schema, value, known, newer=False, name=None, where=""):
    """Refused, unless VALUE is of the schema's type NAME. NEWER: the content VALUE was written by is later than KNOWN."""
    t = schema["types"][name or schema["root"]]
    kind = t["type"]

    def inner(v, n, at):
        check(schema, v, known, newer, n, at)

    def dot(n):
        return "%s.%s" % (where, n) if where else n
    if kind in ("object", "choice", "either", "map"):
        _need(isinstance(value, dict), where, "is not an object")
    if kind == "object":
        fields = t["fields"]
        for n in value:
            _need(n in fields, dot(n), "is no field of this schema")
        for n, f in fields.items():
            _need(n in value or not f["required"], dot(n), "is missing")
            if n in value and not (value[n] is None and f.get("null")):
                inner(value[n], f["type"], dot(n))
    elif kind == "choice":
        word = value.get(t["by"])
        _need(isinstance(word, str) and word in t["of"], dot(t["by"]), "is %r, not one of %s" % (word, sorted(t["of"])))
        inner({n: v for n, v in value.items() if n != t["by"]}, t["of"][word], where)
    elif kind == "either":
        inner(value, t["then" if t["has"] in value else "else"], where)
    elif kind == "map":
        _need(t["min"] <= len(value) <= t["max"], where, "has %d members" % len(value))
        for n, v in value.items():
            inner(n, t["keys"], dot(n))
            inner(v, t["values"], dot(n))
    elif kind == "array":
        _need(isinstance(value, list), where, "is not an array")
        _need(t["min"] <= len(value) <= t["max"], where, "has %d items, not %d to %d" % (len(value), t["min"], t["max"]))
        for n, v in enumerate(value):
            inner(v, t["items"], "%s[%d]" % (where, n))
        _ordered(t, value, where)
    elif kind == "string":
        _text(value, where, t["min"], t["max"])
        _need("pattern" not in t or re.fullmatch(
            t["pattern"].encode(), value.encode("utf-8", "surrogatepass"), re.DOTALL), where,
              "%r is not of the form %s" % (value, t.get("pattern")))
    elif kind == "path":
        _check_path(t, value, where)
    elif kind == "word":
        _need(isinstance(value, str) and value in t["of"], where, "is %r, not one of %s" % (value, t["of"]))
    elif kind == "known":
        _need(isinstance(value, str) and known.has(t["of"], value, newer), where, "%r is no %s of the content" % (value, t["of"]))
    elif kind == "scalar":
        if t["several"] and isinstance(value, list):
            _need(len(value) > 1, where, "an array of fewer than two values")
            for v in value:
                if v is not None:
                    _scalar(t, v, where)
            _ordered({"order": "json-text"}, value, where)
        else:
            _scalar(t, value, where)
    elif kind == "ranges":
        try:
            c.check_ranges(value)
        except (c.ContentError, TypeError) as e:
            raise Refused("%s: %s" % (where, e))
        _need(len(value) <= t["max"], where, "has %d ranges" % len(value))
        for v in [i for r in value for i in r if i is not None]:
            _text(v, where, 1, 128)
    elif kind == "integer":
        _need(type(value) is int and t["min"] <= value <= t["max"], where, "%r is not a whole number from %d to %d" % (
            value, t["min"], t["max"]))
    else:
        _need(isinstance(value, bool), where, "is not a boolean")
