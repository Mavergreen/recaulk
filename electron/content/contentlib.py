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
CONTEXTS = ("main", "node", "preload", "renderer", "service-worker", "utility", "worker")
OPAQUE = "cap:opaque-electron-use"
# spec: grammar.md "Ids" -- they say something of the app, and nothing that a runtime can lack
INFORMING = ("cap:cxx-runtime-relinked", "cap:node-addon-lookup", "cap:node-major", "cap:node-minor")
INTERFACE = 1
# spec: grammar.md "The content's files" -- the files whose format I = 1 freezes; content.json names the others
FILES = ("aliases.json", "classes.json", "constraints.json", "content.json", "defaults-table.json", "inventory.json",
         "preferences.json", "requirements.json", "runtime.json", "vocabulary.json")
# spec: grammar.md "The inventory" -- from best to worst
STATUSES = ("full", "partial", "unverified", "unavailable")
PROVENANCE = ("default", "enforced", "explicit", "unresolved")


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


def parse_provenance(text):
    """spec: grammar.md "Where a value came from" -- the word, and the version a default is for."""
    m = _full(r"(enforced|explicit|unresolved)|(default)\((.*)\)", text, "provenance")
    if m[2]:
        version_key(m[3])
    return m[1] or m[2], m[3]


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


def check_json_set(items):
    """An array that is a set of booleans, numbers, strings or null: in the order of their canonical JSON text."""
    texts = [canonical(i).decode("utf-8") for i in items] if isinstance(items, list) else [""]
    if not isinstance(items, list) or any(a >= b for a, b in zip(texts, texts[1:])):
        raise ContentError("not a set in the order of its JSON text: %r" % (items,))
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

    def _covers(self, version):
        return version_key(self.first) <= version_key(version) <= version_key(self.last)

    def _defined(self, ident, version, context):
        contexts = self.owners[parse_id(ident).owner]["contexts"]
        if context not in contexts or not self._covers(version):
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

    def candidates(self, kind, name, version, contexts):
        """The sorted ids of every event ("event") or member ("api") with this name; no context means all of them."""
        out = set()
        for ident in self.at:
            p = parse_id(ident)
            if p.kind == kind and p.owner and p.name == name:
                out.update(filter(None, (self._defined(strip_context(ident), version, x) for x in contexts or CONTEXTS)))
        return sorted(out)

    def _own(self, owner, version, contexts):
        return sorted(filter(None, (self._defined("api:" + owner, version, x) for x in contexts or CONTEXTS)))

    def _of_owner(self, kind, owner, name, version, context):
        while owner:
            got = self._defined("%s:%s%s" % (kind, owner, name), version, context)
            if got:
                return got
            owner = self.owners[owner]["extends"] if name[0] == "#" else None

    def findings(self, use, version, contexts):
        """What to report for one use, as grammar.md "Findings" says. USE is {"owner", "member"} or {"owner", "event"},
        each None where the analyzer cannot tell; an owner's member has its separator, as in ".quit". CONTEXTS are those
        whose entries reach the file, and none means that no known entry does."""
        if not self._covers(version):
            raise ContentError("the inventory does not cover Electron %s, only %s to %s" % (version, self.first, self.last))
        kind, key = ("event", "event") if "event" in use else ("api", "member")
        owner, name = use["owner"], use[key]
        if owner is None:
            if name is None:
                return [{"id": OPAQUE, "resolved": False}]
            got = self.candidates(kind, name, version, contexts)
            return [{"candidates": got, key: name}] if got else []
        full = name
        if kind == "event" and name:
            full = ("#" if owner[0].isupper() else ".") + name
        elif name:
            name = name[1:]
        # spec: grammar.md "Findings", rule 2 -- a use the analyzer recognized is never dropped (R2)
        if owner not in self.owners or not self._own(owner, version, []):
            return [{"id": OPAQUE, key: name, "resolved": False}]
        if not contexts:
            got = {self._of_owner(kind, owner, full, version, x) for x in CONTEXTS} if full else set()
            got = sorted(got - {None}) or self._own(owner, version, [])
            return [{"candidates": got, key: name}]
        out = []
        for x in contexts:
            got = self._of_owner(kind, owner, full, version, x) if full else None
            own = [] if got else self._own(owner, version, [x]) or self._own(owner, version, [])[:1]
            for f in [{"id": i, "resolved": bool(got)} for i in ([got] if got else own)]:
                if f not in out:
                    out.append(f)
        return out


CONSTRAINT_FIELDS = {"any": [], "equals": ["value"], "none": [], "one-of": ["values"], "partition": ["allowed"],
                     "subset": ["values"]}
PARTITIONS = ("default", "memory", "persist")
CREATIONS = ("browser-view", "browser-window", "utility-process", "web-contents-view", "webview", "window-open")
# spec: grammar.md "App-wide records" -- a receipt has every one, so another needs a new I
RECORDS = {"app": {"enable_sandbox": "boolean", "fuses": "strings", "remote_package": "boolean",
                   "scheme_privileges": "strings", "session_preloads": "boolean", "switches": "strings",
                   "web_contents_created": "boolean", "will_attach_webview": "boolean"},
           "handlers": {"navigation": "boolean", "permission": "boolean", "window_open": "boolean"}}
# spec: grammar.md "Family A" -- what every A class has, and no later C may loosen
FAMILY_A = {"allowRunningInsecureContent": False, "contextIsolation": True, "nodeIntegration": False,
            "nodeIntegrationInWorker": False, "sandbox": True, "webSecurity": True}
# spec: grammar.md "Kinds that are always refused" -- the entries that make each kind; a browser-window is never refused
REFUSABLE = {"browser-view": ("api:BrowserView",), "utility-process": ("api:utilityProcess", "api:utilityProcess.fork"),
             "web-contents-view": ("api:WebContentsView",), "webview": ("api:WebviewTag@preload", "api:WebviewTag@renderer"),
             "window-open": ("cap:window-open",)}
# spec: grammar.md "Switches whose names cannot be read" -- these take a list of anything, so a class lists only values
SWITCH = r"[a-z0-9][a-z0-9_-]*"
VALUED_SWITCHES = ("blink-settings", "disable-blink-features", "disable-features", "enable-blink-features",
                   "enable-features", "js-flags")


def check_privileges(item):
    """spec: grammar.md "App-wide records" -- one scheme's whole privilege list, or "none", or "built-in"."""
    parts = _full(r"[A-Za-z]+(?:\+[A-Za-z]+)*|built-in", item, "scheme's privileges")[0].split("+")
    check_set(parts)
    if "none" in parts and len(parts) > 1:
        raise ContentError("a scheme with no privileges has others: %r" % item)


# spec: electron build/fuses/fuses.json5 (fuses.json in 12.x) at each of the 307 releases in electron-api.pins -- each fuse
#       and the first of those releases that has it. grammar.md "Fuses" freezes this list for I = 1
FUSES = {"run_as_node": "12.0.0", "cookie_encryption": "13.1.0", "node_options": "15.0.0", "node_cli_inspect": "15.0.0",
         "embedded_asar_integrity_validation": "15.0.0", "only_load_app_from_asar": "15.0.0",
         "load_browser_process_specific_v8_snapshot": "20.3.0", "grant_file_protocol_extra_privileges": "29.0.0",
         "wasm_trap_handlers": "41.0.0"}
# {name: (first version, its stricter state)} for the fuses that a later C learned of
LATER_FUSES = {}


def check_fuse_item(item):
    """spec: grammar.md "Fuses" -- (name, state) of an item such as "run_as_node=on"."""
    name, _, state = item.partition("=") if isinstance(item, str) else (None, None, None)
    if (name not in FUSES and name not in LATER_FUSES) or state not in ("off", "on", "removed"):
        raise ContentError("%r is not a fuse and its state" % (item,))
    return name, state


def check_fuses(version, items):
    """spec: grammar.md "Fuses" -- ({name: state}, [the ones to write an observation for]) of a receipt's `fuses`."""
    pairs, v = [check_fuse_item(i) for i in check_set(items)], version_key(version)
    states = dict(pairs)
    if len(states) != len(pairs):
        raise ContentError("a fuse has two states: %r" % (items,))
    frozen = {n for n, since in FUSES.items() if version_key(since) <= v}
    later = {n: strict for n, (since, strict) in LATER_FUSES.items() if version_key(since) <= v}
    if frozen - set(states) or set(states) - frozen - set(later):
        raise ContentError("Electron %s's fuses are not recorded as they are: it has no record of %s, and one of %s" % (
            version, sorted(frozen - set(states)), sorted(set(states) - frozen - set(later))))
    observed = sorted(set(later) - set(states))
    return dict(states, **{n: later[n] for n in observed}), observed


def check_record(name, kind, value, holes=()):
    """An app-wide or handler record's value against its type. HOLES are the values that stand for an unresolved one."""
    if any(value is h for h in holes):
        return
    if kind == "boolean":
        if not isinstance(value, bool):
            raise ContentError("%s is not a boolean: %r" % (name, value))
        return
    known = [v for v in value if not any(v is h for h in holes)] if isinstance(value, list) else value
    check_set(known)
    if name == "scheme_privileges":
        for v in known:
            check_privileges(v)


def check_constraint(k, kinds, what):
    one_of(k.get("kind") if isinstance(k, dict) else None, kinds, what + "'s constraint kind")
    fields(k, ["kind"] + CONSTRAINT_FIELDS[k["kind"]], what)
    for f in ("allowed", "values"):
        if f in k:
            (check_json_set if k["kind"] == "one-of" else check_set)(k[f])
    if k["kind"] == "one-of" and not (k["values"] and all(v is None or isinstance(v, (bool, str)) for v in k["values"])):
        raise ContentError("%s: one-of takes booleans, strings and null, and at least one" % what)
    if k["kind"] == "partition":
        for p in k["allowed"]:
            one_of(p, PARTITIONS, what)
    if k["kind"] == "equals" and not isinstance(k["value"], (bool, str)):
        raise ContentError("%s: equals takes a boolean or a string" % what)


def _finite(k):
    """The only values that meet a constraint, as canonical JSON, or None where they cannot be listed."""
    if k["kind"] == "none":
        values = [False, None, []]
    elif k["kind"] in ("equals", "one-of", "partition"):
        values = [k["value"]] if k["kind"] == "equals" else k.get("values", k.get("allowed"))
    else:
        return None
    return {canonical(v) for v in values}


def check_disjoint(classes):
    """spec: grammar.md "Matching" -- no configuration can fall in two classes, whatever it holds."""
    for n, a in enumerate(classes):
        for b in classes[n + 1:]:
            pairs = [(a["partition"], b["partition"])]
            for part in ("app", "handlers", "preferences"):
                pairs += [(a[part][k], b[part][k]) for k in a[part]]
            sets = [(_finite(x), _finite(y)) for x, y in pairs]
            if not (any(x is not None and y is not None and not x & y for x, y in sets) or
                    not set(a["creations"]) & set(b["creations"]) or (a["preload"] is None) != (b["preload"] is None)):
                raise ContentError("a configuration could fall in both %s and %s" % (a["id"], b["id"]))


def fixture_kind(ref):
    """The kind of creation that a class's fixture is for: its slug is the kind, or starts with it and a "-"."""
    parse_test_ref(ref)
    slug = ref.partition("@")[0].partition("#")[2]
    return next((k for k in CREATIONS if slug == k or slug.startswith(k + "-")), None)


def enforces(cls, kind):
    """spec: grammar.md "A class record" -- only with a positive and a negative fixture for that kind of creation."""
    return kind in cls["creations"] and all(
        any(fixture_kind(t) == kind for t in cls["fixtures"][side]) for side in ("negative", "positive"))


def check_family_a(x):
    """spec: grammar.md "Family A" -- every A class keeps A1's values, and differs only where the text says it may."""
    w, p = x["id"], x["preferences"]
    for n, v in FAMILY_A.items():
        if p[n] != {"kind": "equals", "value": v}:
            raise ContentError("%s does not have %s equal to %s" % (w, n, v))
    for n in ("nodeIntegrationInSubFrames", "webviewTag"):
        if p[n]["kind"] != "equals":
            raise ContentError("%s does not fix %s" % (w, n))
    if x["app"]["remote_package"] != {"kind": "none"}:
        raise ContentError("%s accepts @electron/remote" % w)
    # a process has no page, so a class that covers nothing else has no world of one
    if x["creations"] != ["utility-process"] and x["worlds"] != (
            ["page"] if x["preload"] is None else ["page", "preload"]):
        raise ContentError("%s's worlds are not the page's and an isolated one for its preload" % w)
    if x["preload"] is not None and x["preload"] != {
            "frames": "all" if p["nodeIntegrationInSubFrames"]["value"] else "main",
            "surface": "sandboxed-for-original-version"}:
        raise ContentError("%s's preload is not the sandboxed one, in the frames its preferences give" % w)


def got_worse(before, after):
    """spec: grammar.md "The inventory" -- whether an entry's status did; None is no entry for the app's version."""
    order = STATUSES + (None,)
    for s in (before, after):
        if s not in order:
            raise ContentError("%r is not a status" % (s,))
    return order.index(after) > order.index(before)


def check_next_inventory(old, new):
    """spec: grammar.md "Ids are never removed", "Ids" -- NEW, a later content's, has every id of OLD, no status of INFORMING
    got worse, and each owner's ids mean the context that they did."""
    before, after = [{e["id"]: e for e in x["entries"]} for x in (old, new)]
    check_superset(set(before), set(after))
    for i in INFORMING:
        if i in before and (got_worse(before[i]["status"], after[i]["status"]) or before[i]["electron"] != after[i]["electron"]):
            raise ContentError("%s got worse, or is for other versions" % i)
    bare = {o["name"]: o["bare_context"] for o in new["owners"]}
    for o in old["owners"]:
        if o["name"] not in bare or bare[o["name"]] != o["bare_context"]:
            raise ContentError("%s's bare_context was %s, and is %s" % (o["name"], o["bare_context"], bare.get(o["name"])))


def check_refused_kinds(classes):
    """spec: grammar.md "Kinds that are always refused" -- none that a class enforces."""
    if not isinstance(classes["always_refused"], list):
        raise ContentError("always_refused is not a list")
    for kind in check_set(classes["always_refused"]):
        one_of(kind, REFUSABLE, "an always refused kind")
        for x in classes["classes"]:
            if enforces(x, kind):
                raise ContentError("%s is always refused, and %s covers it" % (kind, x["id"]))


def check_refused_entries(classes, inventory):
    status = {e["id"]: e["status"] for e in inventory["entries"]}
    for kind in classes["always_refused"]:
        for i in REFUSABLE[kind]:
            if status.get(i) != "unavailable":
                raise ContentError("%s is always refused, and %s is %s" % (kind, i, status.get(i)))


def switch_listed(values, name, value):
    """Whether a class's list VALUES allows the switch. A VALUE of None is one that could not be read: it is the runtime's
    to check at the call, if the list has the name in any form."""
    if not isinstance(name, str) or not re.match(SWITCH + r"\Z", name):
        return False
    if value is None:
        return any(v.split("=", 1)[0] == name for v in values)
    return name in values or name + "=" + value in values


def check_switch(classes, ids, name, value=None):
    """What the runtime does inside appendSwitch, before NAME takes effect. Both are
    text already, as Electron's String() makes them, and VALUE is None for undefined, which is Chromium's empty value. IDS are the classes the receipt's sites use."""
    by = {x["id"]: x["app"]["switches"].get("values", []) for x in classes["classes"]}
    if value is not None and not isinstance(value, str):
        raise ContentError("a switch's value is a string, not %r" % (value,))
    if not ids or not all(i in by and switch_listed(by[i], name, value or "") for i in ids):
        raise ContentError("the switch %r, %r is not in the list of every class this app uses" % (name, value))


def check_switch_items(items, what):
    """spec: grammar.md "Switches whose names cannot be read" -- a class's list."""
    for v in items:
        name, valued, _ = v.partition("=")
        _full(SWITCH, name, "switch's name")
        if name in VALUED_SWITCHES and not valued:
            raise ContentError("%s lists the switch %s, which some value makes harmful" % (what, v))
        if valued and name in items:
            raise ContentError("%s lists %s, and every value of %s too" % (what, v, name))


def check_argument(classes, ids, text):
    """What the runtime does inside appendArgument: TEXT that starts with "-" is a switch, and is checked as one."""
    if not isinstance(text, str):
        raise ContentError("an argument is a string, not %r" % (text,))
    if text.startswith("-"):
        name, _, value = text[2 if text.startswith("--") else 1:].partition("=")
        check_switch(classes, ids, name, value)


def validate_classes(classes, constraints, preferences):
    fields(classes, ["always_refused", "classes", "content", "interface"], "classes.json")
    fields(constraints, ["app", "content", "creations", "handlers", "interface", "kinds", "provenance"], "constraints.json")
    if constraints["provenance"] != list(PROVENANCE):
        raise ContentError("constraints.json's provenance is not this reader's")
    kinds = [k["kind"] for k in constraints["kinds"]]
    check_set(kinds)
    if set(kinds) != set(CONSTRAINT_FIELDS):
        raise ContentError("constraints.json's kinds are not this reader's: %s" % kinds)
    for k in constraints["kinds"]:
        fields(k, ["fields", "kind", "meaning"], k["kind"])
        if k["fields"] != CONSTRAINT_FIELDS[k["kind"]]:
            raise ContentError("%s's fields are %s" % (k["kind"], k["fields"]))
    if constraints["creations"] != sorted(CREATIONS):
        raise ContentError("constraints.json's creations are not this reader's")
    for part in ("app", "handlers"):
        if constraints[part] != RECORDS[part]:
            raise ContentError("constraints.json's %s records are not this reader's" % part)
    want = {p["name"] for p in preferences["preferences"] if p["class"] == "constrained"} - \
        {"enableRemoteModule", "partition", "preload", "session"}
    check_set([x["id"] for x in classes["classes"]])
    for x in classes["classes"]:
        w = x["id"] if isinstance(x.get("id"), str) else "a class"
        fields(x, ["app", "creations", "fixtures", "handlers", "id", "partition", "preferences", "preload", "remote", "worlds"], w)
        parse_class_id(x["id"])
        for n in check_set(x["creations"]):
            one_of(n, CREATIONS, w + "'s creation")
        if not x["creations"]:
            raise ContentError("%s covers no kind of creation" % w)
        fields(x["preferences"], want, w + "'s preferences")
        fields(x["app"], constraints["app"], w + "'s app")
        fields(x["handlers"], constraints["handlers"], w + "'s handlers")
        for part in ("app", "handlers", "preferences"):
            for n, k in x[part].items():
                check_constraint(k, kinds, "%s's %s" % (w, n))
        for n, k in x["preferences"].items():
            one_of(k["kind"], ("any", "equals", "none", "one-of"), n + "'s constraint")
        for part in ("app", "handlers"):
            for n, k in x[part].items():
                strings = constraints[part][n] == "strings"
                one_of(k["kind"], ("any", "none", "subset") if strings else ("any", "equals", "none"), n + "'s constraint")
                if k["kind"] == "equals" and not isinstance(k["value"], bool):
                    raise ContentError("%s's %s is a boolean" % (w, n))
        # spec: grammar.md "Switches whose names cannot be read" -- `any` would let every switch past the runtime's check
        one_of(x["app"]["switches"]["kind"], ("none", "subset"), w + "'s switches")
        check_switch_items(x["app"]["switches"].get("values", []), w)
        for v in x["app"]["fuses"].get("values", []):
            check_fuse_item(v)
        for v in x["app"]["scheme_privileges"].get("values", []):
            check_privileges(v)
            if v == "built-in":
                raise ContentError("%s allows privileges for a scheme that is not the app's" % w)
        check_constraint(x["partition"], kinds, w + "'s partition")
        one_of(x["partition"]["kind"], ("any", "partition"), w + "'s partition constraint")
        # spec: grammar.md "remote" -- Drydock's amendment 3 refuses it in every mode
        if x["remote"] != {"kind": "equals", "value": "unavailable"}:
            raise ContentError("%s does not refuse remote" % w)
        for n in check_set(x["worlds"]):
            one_of(n, ("page", "page+preload", "preload"), w + "'s world")
        if x["preload"] is not None:
            fields(x["preload"], ["frames", "surface"], w + "'s preload")
            one_of(x["preload"]["frames"], ("all", "main"), w + "'s preload frames")
            one_of(x["preload"]["surface"], ("node", "sandboxed-for-original-version"), w + "'s preload surface")
        for f in fields(x["fixtures"], ["negative", "positive"], w + "'s fixtures").values():
            for t in check_set(f):
                if fixture_kind(t) not in x["creations"]:
                    raise ContentError("%s's fixture %s names no kind of creation it covers" % (w, t))
        if parse_class_id(x["id"])[0] == "A":
            check_family_a(x)
    check_disjoint(classes["classes"])
    check_refused_kinds(classes)


def validate_inventory(inv, aliases):
    fields(inv, ["content", "entries", "interface", "owners", "releases", "sources"], "inventory.json")
    fields(aliases, ["aliases", "content", "interface"], "aliases.json")
    check_set([e["id"] for e in inv["entries"]])
    check_set([o["name"] for o in inv["owners"]])
    releases = [version_key(v) for v in inv["releases"]]
    if any(a >= b for a, b in zip(releases, releases[1:])):
        raise ContentError("inventory.json's releases are not in version order")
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
        one_of(e["status"], STATUSES, e["id"])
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
    m = _full(r"(%s\.%s\.%s)-mavericks\.(%s)" % (NUM, NUM, NUM, NUM), text, "product release")
    return tuple(int(n) for n in m[1].split(".")), int(m[2])


def webkit_key(text):
    """spec: grammar.md "The schemas" -- a WebKit.framework's CFBundleVersion, as a key that sorts older ones first."""
    _full(r"9[0-9]{3}(?:\.(?:0|[1-9][0-9]*))+", text, "WebKit version that has an order")
    # with no leading zero the longer number is the larger, whatever its length
    return [(len(n), n) for n in text.split(".")]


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


def check_addon_links(required, links):
    """spec: grammar.md "The C++ runtime" -- REQUIRED is the receipt's cxx_runtime for an addon, or None. LINKS are the
    install names in the load commands of the addon and of the payload's libraries that it loads."""
    # platform: libc++abi alone is a C++ runtime too. Mavericks Paseo's pty.node links it and no libc++
    cxx = sorted(n for n in links if n.rpartition("/")[2].startswith(("libc++", "libstdc++")))
    if required is None and cxx:
        raise ContentError("an addon has no cxx_runtime in the receipt, and links %s" % ", ".join(cxx))


def validate_content(directory):
    import defaultslib
    import receiptlib
    # spec: interfaces design "Unknowns fail closed" -- a file this reader does not know would go unread
    if sorted(os.listdir(directory)) != sorted(FILES):
        raise ContentError("the content's files are %s, not %s" % (sorted(os.listdir(directory)), sorted(FILES)))
    d = {n: load(n, directory) for n in FILES}
    revision = d["content.json"].get("content")
    if type(revision) is not int or revision < 0:
        raise ContentError("the content's number is %r" % (revision,))
    for n in FILES:
        # the defaults table has neither number: content.json pins it by its digest, and it has a format of its own
        if n != "defaults-table.json" and [(type(d[n].get(k)), d[n].get(k)) for k in ("interface", "content")] != [
                (int, INTERFACE), (int, revision)]:
            raise ContentError("%s is not of I = %d, C = %d" % (n, INTERFACE, revision))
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
    check_refused_entries(d["classes.json"], d["inventory.json"])
    fields(d["runtime.json"], ["content", "cxx_runtime", "interface"], "runtime.json")
    fields(d["runtime.json"]["cxx_runtime"], ["min_version", "product"], "runtime.json's cxx_runtime")
    product_key(d["runtime.json"]["cxx_runtime"]["min_version"])
    defaultslib.validate(d["defaults-table.json"], d["preferences.json"], d["constraints.json"])
    try:
        receiptlib.check_content(d)
    except receiptlib.s.Refused as e:
        raise ContentError(str(e))


# spec: requirements-schema.json, rule kept -- the majors of Node that the maintainer decided, on record, to drop
LEFT_NODES = frozenset()


def validate_all(directory):
    """DIRECTORY holds each content of this I, I1-C0 and on, and node-exports/. Each is valid whole, each keeps what the one
    before it promised to receipts, and there is a list for each Node of any of them, and no other."""
    import receiptlib
    prefix, found, floors, before = "I%d-C" % INTERFACE, {}, set(), None
    for n in os.listdir(directory):
        if n.startswith(prefix):
            found[int(_full("0|[1-9][0-9]*", n[len(prefix):], "content's number")[0])] = os.path.join(directory, n)
    if 0 not in found:
        raise ContentError("there is no %s0" % prefix)
    for revision, d in sorted(found.items()):
        validate_content(d)
        now = {n: load(n, d) for n in FILES}
        if now["content.json"]["content"] != revision:
            raise ContentError("%s holds C = %d" % (d, now["content.json"]["content"]))
        if before:
            check_next_inventory(before["inventory.json"], now["inventory.json"])
            check_superset(*[{x["id"] for x in y["classes.json"]["classes"]} for y in (before, now)])
            try:
                receiptlib.check_next_requirements(before["requirements.json"], now["requirements.json"], LEFT_NODES)
                receiptlib.check_next_vocabulary(before["vocabulary.json"], now["vocabulary.json"])
            except receiptlib.s.Refused as e:
                raise ContentError(str(e))
        floors |= {x["floor"] + ".txt" for x in now["requirements.json"]["node"]}
        before = now
    lists = set(os.listdir(os.path.join(directory, "node-exports")))
    if lists != floors:
        raise ContentError("node-exports lacks %s, and has %s that no content names" % (sorted(floors - lists), sorted(lists - floors)))
