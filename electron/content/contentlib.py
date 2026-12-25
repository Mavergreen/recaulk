# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/grammar.md -- the ids, versions, canonical JSON and content records it defines, for the tests
#       and the content's builders. The runtime and Drydock write their own readers; this one is the reference they
#       can be compared with
import collections
import hashlib
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
C0 = os.path.join(HERE, "I1-C0")
CONTEXTS = ("main", "preload", "renderer", "service-worker", "utility")


class ContentError(ValueError):
    pass


def _full(rule, text, what):
    m = re.match(r"(?:%s)\Z" % rule, text, re.ASCII) if isinstance(text, str) else None
    if not m:
        raise ContentError("not a %s: %r" % (what, text))
    return m


SLUG = r"[a-z0-9]+(?:-[a-z0-9]+)*"
MODULE = r"[a-z][A-Za-z0-9]*"
CLASS = r"[A-Z][A-Za-z0-9]*"
MEMBER = r"[A-Za-z][A-Za-z0-9_]*"
CONTEXT = r"(?:@(?P<context>%s))?" % "|".join(CONTEXTS)
API = r"(?:(?P<m>%s)(?:\.(?P<mm>%s))?|(?P<c>%s)(?:(?P<s>[.#])(?P<cm>%s))?)" % (MODULE, MEMBER, CLASS, MEMBER)
Id = collections.namedtuple("Id", "kind owner sep name context")


def parse_id(text):
    """An Id, or ContentError. An api id of an owner alone has sep and name None; a cap id has owner and sep None."""
    if not isinstance(text, str) or len(text.encode("utf-8", "surrogatepass")) > 128:
        raise ContentError("not an inventory id: %r" % (text,))
    kind = text.partition(":")[0]
    if kind == "api":
        m = _full("api:" + API + CONTEXT, text, "api id")
        if m["m"]:
            return Id(kind, m["m"], "." if m["mm"] else None, m["mm"], m["context"])
        return Id(kind, m["c"], m["s"], m["cm"], m["context"])
    if kind == "event":
        m = _full(r"event:(?:(?P<c>%s)#|(?P<m>%s)\.)(?P<e>%s)" % (CLASS, MODULE, SLUG) + CONTEXT, text, "event id")
        return Id(kind, m["c"] or m["m"], "#" if m["c"] else ".", m["e"], m["context"])
    m = _full("cap:(?P<n>%s)" % SLUG + CONTEXT, text, "inventory id")
    return Id("cap", None, None, m["n"], m["context"])


def format_id(i):
    return "%s:%s%s%s%s" % (i.kind, i.owner or "", i.sep or "", i.name or "", "@" + i.context if i.context else "")


def strip_context(text):
    return format_id(parse_id(text)._replace(context=None))


def parse_class_id(text):
    return _full(r"([AB])([1-9][0-9]*)-(%s)" % SLUG, text, "class id").groups()


def parse_test_ref(text):
    seg = r"(?!\.{1,2}(?:/|#))[A-Za-z0-9._-]+"
    return _full(r"(recaulk|drydock):(%s(?:/%s)*)#(%s)(?:@sha256:([0-9a-f]{64}))?" % (seg, seg, SLUG), text,
                 "test reference").groups()


NUM = r"(?:0|[1-9][0-9]*)"


def version_key(text):
    """A key that sorts Electron versions by SemVer 2.0.0 precedence."""
    pre = r"(?:%s|[0-9]*[A-Za-z-][0-9A-Za-z-]*)" % NUM
    m = _full(r"(%s)\.(%s)\.(%s)(?:-(%s(?:\.%s)*))?" % (NUM, NUM, NUM, pre, pre), text, "version")
    rest = (1,)
    if m[4]:
        rest = (0, tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in m[4].split(".")))
    return tuple(int(m[n]) for n in (1, 2, 3)) + (rest,)


def check_ranges(ranges):
    """[[first, first not matched or null], ...]: not empty, in order, with a gap between neighbours."""
    if not isinstance(ranges, list) or not ranges:
        raise ContentError("no version range: %r" % (ranges,))
    prev = None
    for n, r in enumerate(ranges):
        if not isinstance(r, list) or len(r) != 2:
            raise ContentError("not a version range: %r" % (r,))
        lo = version_key(r[0])
        if n and (prev is None or lo <= prev):
            raise ContentError("version ranges out of order, or touching: %r" % (ranges,))
        prev = None if r[1] is None else version_key(r[1])
        if prev is not None and prev <= lo:
            raise ContentError("empty version range: %r" % (r,))
    return ranges


def in_ranges(ranges, version):
    v = version_key(version)
    return any(version_key(a) <= v and (b is None or v < version_key(b)) for a, b in ranges)


def check_set(items):
    """An array that is a set: strings in code-point order, none twice."""
    if not isinstance(items, list) or not all(isinstance(i, str) for i in items) or \
            any(a >= b for a, b in zip(items, items[1:])):
        raise ContentError("not a sorted set: %r" % (items[:10] if isinstance(items, list) else items,))
    return items


def canonical(value):
    """RFC 8785 bytes. The content has no floats, so numbers are integers that a double holds exactly."""
    def order(v):
        if isinstance(v, dict):
            if not all(isinstance(k, str) for k in v):
                raise ContentError("a key is not a string")
            return {k: order(v[k]) for k in sorted(v, key=lambda k: k.encode("utf-16-be", "surrogatepass"))}
        if isinstance(v, (list, tuple)):
            return [order(x) for x in v]
        if isinstance(v, float) or (isinstance(v, int) and not isinstance(v, bool) and abs(v) > 2 ** 53 - 1):
            raise ContentError("not an integer a double holds exactly: %r" % v)
        return v
    try:
        return json.dumps(order(value), ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    except UnicodeEncodeError as e:
        raise ContentError(str(e))


def _pairs(pairs):
    d = dict(pairs)
    if len(d) != len(pairs):
        raise ContentError("a key appears twice")
    return d


def loads_canonical(data):
    try:
        value = json.loads(data.decode("utf-8"), object_pairs_hook=_pairs)
    except (UnicodeDecodeError, json.JSONDecodeError) as e:
        raise ContentError(str(e))
    if canonical(value) != data:
        raise ContentError("not in RFC 8785 canonical form")
    return value


def load(name, directory=C0):
    with open(os.path.join(directory, name), "rb") as f:
        return loads_canonical(f.read())


def fields(record, names, what):
    """spec: interfaces design "Unknowns fail closed" -- a missing or an unknown field refuses."""
    if not isinstance(record, dict) or set(record) != set(names):
        raise ContentError("%s has fields %s, not %s" % (
            what, sorted(record) if isinstance(record, dict) else record, sorted(names)))
    return record


def one_of(value, allowed, what):
    if value not in allowed:
        raise ContentError("%s is %r, not one of %s" % (what, value, sorted(allowed)))


def check_superset(earlier, later):
    lost = sorted(set(earlier) - set(later))
    if lost:
        raise ContentError("a later content lost ids that receipts may name: %s" % ", ".join(lost[:10]))


class Inventory:
    """Looks uses up in an inventory and its aliases, as grammar.md "Aliases" and "Findings" say."""

    def __init__(self, inventory, aliases):
        self.at = {e["id"]: e["electron"] for e in inventory["entries"]}
        self.owners = {o["name"]: o for o in inventory["owners"]}
        self.alias = {a["from"]: a["to"] for a in aliases["aliases"]}
        self.first, self.last = inventory["releases"][0], inventory["releases"][-1]

    def _defined(self, ident, version, context):
        contexts = self.owners[parse_id(ident).owner]["contexts"]
        if context not in contexts or not \
                version_key(self.first) <= version_key(version) <= version_key(self.last):
            return None
        full = ident + ("" if context == self.owners[parse_id(ident).owner]["bare_context"] else "@" + context)
        return full if full in self.at and in_ranges(self.at[full], version) else None

    def canonical_api(self, steps, version, context):
        """The id of a member path that starts at an owner, or None. "#" before a step reads it from an instance."""
        owner, name = steps[0], None
        sep = "."
        for n, step in enumerate(steps[1:]):
            if step.startswith("#"):
                sep, step = "#", step[1:]
            holder = owner
            while holder and not self._defined("api:%s%s%s" % (holder, sep, step), version, context):
                holder = self.owners[holder]["extends"] if sep == "#" else None
            if not holder:
                return None
            name = "%s%s%s" % (holder, sep, step)
            if n + 2 < len(steps):
                if name not in self.alias:
                    return None
                owner = self.alias[name]
                sep = "." if owner[0].islower() else "#"
        return self._defined("api:" + (name or owner), version, context)

    def candidates(self, event, version, contexts):
        out = set()
        for ident in self.at:
            p = parse_id(ident)
            if p.kind == "event" and p.name == event:
                out.update(filter(None, (self._defined(strip_context(ident), version, x) for x in contexts)))
        return sorted(out)


CONSTRAINT_FIELDS = {"any": [], "equals": ["value"], "none": [], "one-of": ["values"], "partition": ["allowed"],
                     "subset": ["values"]}
PARTITIONS = ("default", "memory", "persist")


def check_constraint(k, kinds, what):
    one_of(k.get("kind") if isinstance(k, dict) else None, kinds, what + "'s constraint kind")
    fields(k, ["kind"] + CONSTRAINT_FIELDS[k["kind"]], what)
    for f in ("allowed", "values"):
        if f in k:
            check_set(k[f])
    if k["kind"] == "partition":
        for p in k["allowed"]:
            one_of(p, PARTITIONS, what)
    if k["kind"] == "equals" and not isinstance(k["value"], (bool, str)):
        raise ContentError("%s: equals takes a boolean or a string" % what)


def validate_classes(classes, constraints, preferences):
    fields(classes, ["classes", "content", "interface"], "classes.json")
    fields(constraints, ["app", "content", "handlers", "interface", "kinds"], "constraints.json")
    kinds = [k["kind"] for k in constraints["kinds"]]
    check_set(kinds)
    if set(kinds) != set(CONSTRAINT_FIELDS):
        raise ContentError("constraints.json's kinds are not this reader's: %s" % kinds)
    for k in constraints["kinds"]:
        fields(k, ["fields", "kind", "meaning"], k["kind"])
        if k["fields"] != CONSTRAINT_FIELDS[k["kind"]]:
            raise ContentError("%s's fields are %s" % (k["kind"], k["fields"]))
    want = {p["name"] for p in preferences["preferences"] if p["class"] == "constrained"} - \
        {"enableRemoteModule", "partition", "preload", "session"}
    check_set([x["id"] for x in classes["classes"]])
    for x in classes["classes"]:
        w = x["id"] if isinstance(x.get("id"), str) else "a class"
        fields(x, ["app", "fixtures", "handlers", "id", "partition", "preferences", "preload", "remote", "worlds"], w)
        parse_class_id(x["id"])
        fields(x["preferences"], want, w + "'s preferences")
        fields(x["app"], constraints["app"], w + "'s app")
        fields(x["handlers"], constraints["handlers"], w + "'s handlers")
        for part in ("app", "handlers", "preferences"):
            for n, k in x[part].items():
                check_constraint(k, kinds, "%s's %s" % (w, n))
        check_constraint(x["partition"], kinds, w + "'s partition")
        check_constraint(x["remote"], kinds, w + "'s remote")
        for n in check_set(x["worlds"]):
            one_of(n, ("page", "page+preload", "preload"), w + "'s world")
        if x["preload"] is not None:
            fields(x["preload"], ["frames", "surface"], w + "'s preload")
            one_of(x["preload"]["frames"], ("all", "main"), w + "'s preload frames")
            one_of(x["preload"]["surface"], ("node", "sandboxed-for-original-version"), w + "'s preload surface")
        for f in fields(x["fixtures"], ["negative", "positive"], w + "'s fixtures").values():
            for t in check_set(f):
                parse_test_ref(t)


def validate_inventory(inv, aliases):
    fields(inv, ["content", "entries", "interface", "owners", "releases", "sources"], "inventory.json")
    fields(aliases, ["aliases", "content", "interface"], "aliases.json")
    check_set([e["id"] for e in inv["entries"]])
    check_set([o["name"] for o in inv["owners"]])
    owners = {o["name"]: o for o in inv["owners"]}
    for o in inv["owners"]:
        fields(o, ["bare_context", "contexts", "extends", "kind", "name"], o["name"])
        if o["bare_context"] is not None and o["bare_context"] not in o["contexts"]:
            raise ContentError("%s's bare_context is not one of its contexts" % o["name"])
        one_of(o["kind"], ("class", "module"), o["name"])
        if (o["kind"] == "class") != o["name"][0].isupper():
            raise ContentError("%s is not spelled as a %s" % (o["name"], o["kind"]))
        for x in check_set(o["contexts"]):
            one_of(x, CONTEXTS, o["name"] + "'s context")
        if not o["contexts"] or (o["extends"] is not None and o["extends"] not in owners):
            raise ContentError("%s has no context, or an unknown parent" % o["name"])
    for e in inv["entries"]:
        names = ["electron", "failure", "id", "status", "tests"] + (["notes"] if e.get("status") == "partial" else [])
        fields(e, names, e["id"])
        p = parse_id(e["id"])
        if p.kind != "cap":
            o = owners.get(p.owner, {"bare_context": None, "contexts": []})
            if p.context == o["bare_context"] and p.context or (p.context or o["bare_context"]) not in o["contexts"]:
                raise ContentError("%s: its owner's contexts are %s" % (e["id"], o["contexts"]))
        one_of(e["status"], ("full", "partial", "unavailable", "unverified"), e["id"])
        one_of(e["failure"], ("absent", "degrade", "error", "terminate"), e["id"])
        check_ranges(e["electron"])
        for t in check_set(e["tests"]):
            parse_test_ref(t)
    ids = {strip_context(e["id"]) for e in inv["entries"]}
    check_set([a["from"] for a in aliases["aliases"]])
    for a in aliases["aliases"]:
        fields(a, ["from", "to", "via"], a["from"])
        if "api:" + a["from"] not in ids or a["to"] not in owners:
            raise ContentError("alias %s names something the inventory lacks" % a["from"])
        for v in a["via"]:
            one_of(v, ("await", "call", "class", "each", "property"), a["from"])


def validate_preferences(prefs):
    fields(prefs, ["content", "interface", "preferences"], "preferences.json")
    check_set([p["name"] for p in prefs["preferences"]])
    for p in prefs["preferences"]:
        fields(p, ["class", "electron", "name"], p["name"])
        one_of(p["class"], ("constrained", "inert", "isolation"), p["name"])
        check_ranges(p["electron"])


def product_key(text):
    """A Mavergreen product release, X.Y.Z-mavericks.N, compared number by number."""
    m = _full(r"(%s(?:\.%s)*)-mavericks\.(%s)" % (NUM, NUM, NUM), text, "product release")
    return tuple(int(n) for n in m[1].split(".")), int(m[2])


def check_cxx_runtime(required, own):
    """spec: grammar.md "The C++ runtime" -- REQUIRED is a receipt's field, OWN what the runtime reports for itself."""
    if required.get("product") == "system":
        fields(required, ["product"], "cxx_runtime")
        ok = own["product"] == "system"
    else:
        fields(required, ["min_version", "product"], "cxx_runtime")
        need = product_key(required["min_version"])
        ok = own["product"] == required["product"] and product_key(own["version"]) >= need
    if not ok:
        raise ContentError("this app's addon needs the C++ runtime %s; this runtime's is %s" % (required, own))


def validate_content(directory):
    import defaultslib
    d = {n: load(n, directory) for n in sorted(os.listdir(directory))}
    m = fields(d["content.json"], ["content", "defaults_table", "files", "interface"], "content.json")
    for n, sha in m["files"].items():
        with open(os.path.join(directory, n), "rb") as f:
            if hashlib.sha256(f.read()).hexdigest() != sha:
                raise ContentError("%s is not the file content.json names" % n)
    if set(m["files"]) != set(d) - {"content.json"}:
        raise ContentError("content.json does not name every file")
    fields(m["defaults_table"], ["file", "sha256", "stand_in"], "content.json's defaults_table")
    if m["files"].get(m["defaults_table"]["file"]) != m["defaults_table"]["sha256"]:
        raise ContentError("content.json's defaults_table is not the file it names")
    validate_inventory(d["inventory.json"], d["aliases.json"])
    validate_preferences(d["preferences.json"])
    validate_classes(d["classes.json"], d["constraints.json"], d["preferences.json"])
    fields(d["runtime.json"], ["content", "cxx_runtime", "interface"], "runtime.json")
    fields(d["runtime.json"]["cxx_runtime"], ["min_version", "product"], "runtime.json's cxx_runtime")
    product_key(d["runtime.json"]["cxx_runtime"]["min_version"])
    defaultslib.validate(d["defaults-table.json"], d["preferences.json"])
