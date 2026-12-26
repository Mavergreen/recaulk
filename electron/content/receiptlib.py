# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/schemas/ -- the reference reader of a receipt and an observation, and of the content's
#       requirements.json and vocabulary.json. The runtime's own reader is held to it
import bisect
import hashlib
import json
import math
import os
import re
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import schemalib as s  # noqa: E402
import defaultslib as d  # noqa: E402
import hfsnames  # noqa: E402

c = s.c
RECEIPT_PATH = "Contents/Resources/drydock-electron/receipt.json"
ROOTS = ("app", "app.asar", "app.asar.unpacked")
MEASURED = ("os.release", "process.getSystemVersion", "process.versions.node")


def load(name):
    with open(os.path.join(HERE, "schemas", name), "rb") as f:
        return json.loads(f.read().decode("utf-8"), object_pairs_hook=c._pairs)


RECEIPT, OBSERVATION, REQUIREMENTS, VOCABULARY = [s.check_schema(load(n + "-schema.json")) for n in (
    "receipt", "observation", "requirements", "vocabulary")]


def _parses(parse):
    def shaped(text):
        try:
            return len(text) <= 128 and parse(text) is not None
        except c.ContentError:
            return False
    return shaped


def _never(text):
    return False


class Content:
    """FILES are a content's, by name. REQUIREMENTS and VOCABULARY, if given, are read in place of its own."""

    def __init__(self, files, requirements=None, vocabulary=None):
        requirements, vocabulary = requirements or files["requirements.json"], vocabulary or files["vocabulary.json"]
        self.entries = {x["name"]: x for x in vocabulary["entries"]}
        self.contexts = {x["name"]: x["bare_context"] for x in files["inventory.json"]["owners"]}
        self.files = files
        self.revision = files["content.json"]["content"]
        self.table = files["defaults-table.json"]
        # spec: Drydock's amendment 10, B -- none of these is recorded, so within I = 1 none may be constrained; nor isolation,
        #       which is compared in the same way
        compared = {x["name"]: x["class"] for x in files["preferences.json"]["preferences"] if x["class"] != "inert"}
        for x in [x for v in self.table["versions"] for x in v["preferences"] if x["name"] in set(compared) - {"session"}]:
            if not set(x["types"]) <= {"boolean", "string"}:
                raise c.ContentError("%s is %s, and no receipt can record it" % (x["name"], compared[x["name"]]))
        names = {x["name"] for x in files["preferences.json"]["preferences"]} - {"session"}
        attributes = {a["name"] for v in self.table["versions"] for a in v["webview"]["attributes"]} | {"webpreferences"}
        self.known = s.Known({
            "app-record": set(files["constraints.json"]["app"]), "attribute": attributes,
            "capability": {x["name"] for x in requirements["capabilities"]},
            "class": {x["id"] for x in files["classes.json"]["classes"]}, "creation": set(files["constraints.json"]["creations"]),
            "fuse": set(c.FUSES) | set(c.LATER_FUSES), "inventory-id": {e["id"] for e in files["inventory.json"]["entries"]},
            "preference": names, "vocabulary": set(self.entries)}, {
            "app-record": _never, "attribute": _parses(lambda t: re.fullmatch("[a-z]+", t)), "capability": _never,
            "class": _parses(c.parse_class_id), "creation": _never, "fuse": _parses(lambda t: re.fullmatch("[a-z0-9_]+", t)),
            "inventory-id": _parses(c.parse_id), "preference": _parses(lambda t: re.fullmatch("[A-Za-z][A-Za-z0-9]*", t)),
            "vocabulary": _parses(lambda t: re.fullmatch("[a-z][0-9a-z]*(-[0-9a-z]+)*", t))})


CONTENT = Content({n: c.load(n) for n in c.FILES})


def _refuse(rule, why):
    raise s.Refused("%s: %s" % (rule, why))


def _need(truth, rule, why):
    if not truth:
        _refuse(rule, why)


def _within(value, limits):
    """Whether VALUE is within the limits of depth and of values, found without recursion."""
    level, depth, count = [value], 0, 0
    while level:
        depth, count = depth + 1, count + len(level)
        if depth > limits["depth"] or count > limits["values"]:
            return False
        level = [v for x in level if isinstance(x, (dict, list)) for v in (x.values() if isinstance(x, dict) else x)]
    return True


def _parse(data, schema):
    _need(0 < len(data) <= schema["limits"]["bytes"], "file", "it has %d bytes" % len(data))
    try:
        value = c.loads_canonical(data)
    except (c.ContentError, RecursionError) as e:
        _refuse("file", str(e))
    _need(_within(value, schema["limits"]), "file", "it is nested too deep, or has too many values")
    return value


def _shape(schema, value, content):
    try:
        s.check(schema, value, content.known)
    except s.Refused as e:
        _refuse("shape", str(e))


def _interface(schema, holder):
    i = holder.get("interface") if isinstance(holder, dict) else None
    _need(type(i) is int and i == schema["interface"], "interface", "it is of I = %r, and this reader's is %d" % (i, schema["interface"]))


def read_receipt(data, checksum, content=CONTENT, schema=RECEIPT):
    """The receipt, or Refused with the rule's id first. DATA and CHECKSUM are the bytes of its two files."""
    _need(checksum == (hashlib.sha256(data).hexdigest() + "\n").encode(), "file", "it is not the one its checksum is of")
    r = _parse(data, schema)
    _interface(schema, r)
    own = r.get("content")
    if type(own) is int:
        _need(own <= content.revision, "content", "it is of C = %d, and this reader's is C = %d" % (own, content.revision))
        for f in r["findings"] if isinstance(r.get("findings"), list) else []:
            its = f.get("content", own) if isinstance(f, dict) else own
            _need(type(its) is not int or its == own, "content", "a finding is of C = %r, and the receipt of C = %d" % (its, own))
    _shape(schema, r, content)
    for rule, check in RULES:
        try:
            check(r, content)
        except c.ContentError as e:
            _refuse(rule, str(e))
    return r


def _fuses(r, content):
    items = r["input"]["fuses"]
    _need(items == r["configurations"]["app"]["fuses"]["value"], "fuses", "the input's and the configurations' differ")
    c.check_fuses(r["input"]["electron"]["version"], items)


def _environment(r, content):
    _need(r["environment"]["process.versions.electron"] == r["input"]["electron"]["version"], "environment",
          "it presents an Electron that the original isn't")


def _provenance(r, content):
    own = r["input"]["electron"]["version"]
    app, creations = r["configurations"]["app"], r["configurations"]["creations"]

    def need(truth, name, x):
        _need(truth, "provenance", "%s is recorded as %r, %s" % (name, x["value"], x["provenance"]))
    strict = [(n, x) for n, x in app.items() if n not in ("fuses", "scheme_privileges", "switches")]
    for creation in creations:
        strict += list(creation["handlers"].items()) + list(creation.get("attributes", {}).items())
        for n, x in creation["values"].items():
            word, version = c.parse_provenance(x["provenance"])
            need(word != "default" or version == own, n, x)
            need(word == "explicit" or not isinstance(x["value"], list), n, x)
            need(word != "unresolved" or x["value"] is None, n, x)
    switches = app["switches"]
    need(switches["provenance"] == "enforced" or all("=" in i for i in switches["value"]), "switches", switches)
    for n, x in strict:
        need((x["provenance"] == "explicit") == (x["value"] is not None), n, x)


def _several(x):
    """Each value that X, a recorded one, may have; none if it is unresolved."""
    return x["value"] if isinstance(x["value"], list) else [] if x["provenance"] == "unresolved" else [x["value"]]


def _nullable(row):
    """The preferences that ROW can itself decide to be null. A popup's and a guest's `inherit` never do."""
    out = {p["name"] for p in row["preferences"] if p["default"] is None or any(w["default"] is None for w in p["when"])}
    return {"preload"} | (out - {"partition"})


# spec: receipt-schema.json, rule records
MAX_COMBINATIONS = 4096


def _records(r, content):
    version = r["input"]["electron"]["version"]
    row = d.version_row(content.table, version)
    here, nullable = {x["name"]: x["types"] for x in row["preferences"]}, _nullable(row)
    inert = {x["name"] for x in content.files["preferences.json"]["preferences"] if x["class"] == "inert"}
    for item in r["configurations"]["app"]["scheme_privileges"]["value"]:
        c.check_privileges(item)
    absent = {n: "" for n in d.guest_attributes(content.table, version)}
    for n in absent:
        if d.GUEST_ATTRIBUTES.get(n, ("", ""))[1] in ("flag", "inverted-flag"):
            absent[n] = False
    absent.update(allowpopups=False, httpreferrer="", src="", useragent="", instanceId=0)
    for creation in r["configurations"]["creations"]:
        missing = (set(d.MUST_RECORD) & set(here)) - inert - set(creation["values"])
        _need(not missing, "records", "a %s lacks %s" % (creation["kind"], sorted(missing)))
        for n, x in creation["values"].items():
            _need(set(here.get(n, [])) <= {"boolean", "string"}, "records",
                  "%s may be more than a boolean or a string, so it is never recorded" % n)
            for v in _several(x) if n in here else ():
                _need(n in nullable if v is None else d.typed(v, here[n]), "records", "%s is recorded as %r" % (n, v))
        lists = [x["value"] for n in ("values", "handlers") for x in creation[n].values() if isinstance(x["value"], list)]
        count = math.prod(map(len, lists))
        _need(count <= MAX_COMBINATIONS, "records", "a %s has %d combinations of values" % (creation["kind"], count))
        if creation["kind"] == "webview":
            # spec: electron/content/defaultslib.py check_guest_attributes -- a request with nothing in it leaves its checks
            #       of the record alone
            d.check_guest_attributes(content.table, version, creation["attributes"], absent)


def _follow(path, links):
    """The names of what PATH leads to, from the bundle's root, or None if it leaves Contents or goes round in a circle.
    LINKS has each target by its path's hfsnames.fold_path."""
    at, left, followed = [], path.split("/"), 0
    while left:
        name = left.pop(0)
        if name in ("", "."):
            continue
        if name == "..":
            at.pop()
        else:
            at.append(name)
        if not at:
            return None
        target = links.get(tuple(hfsnames.fold(n) for n in at))
        if target is not None:
            # platform: MAXSYMLINKS is 32 on 10.9 (sys/param.h)
            followed += 1
            if followed > 32:
                return None
            at.pop()
            left = target.split("/") + left
    return at


def _paths(r, content):
    outputs = {f["path"]: f for f in r["files"]["outputs"]}
    files = {n for n, f in outputs.items() if f["state"] not in ("directory", "linked")}
    creations = r["configurations"]["creations"]
    wanted = ["Contents/MacOS/" + r["input"]["bundle"]["executable"],
              "Contents/Resources/%s/%s" % (r["entry"]["payload"], r["entry"]["main"])]
    addons = [a["path"] for a in r["requirements"]["node"]]
    loads = r["files"]["load_before"]
    wanted += addons + [i for x in loads for i in x["images"]]
    wanted += [x["source"]["path"] for x in creations] + [i["path"] for f in r["findings"] for i in f["places"]]
    _need(set(wanted) <= files, "paths", "these are no files of files.outputs: %s" % sorted(set(wanted) - files))
    strange = sorted({x["addon"] for x in loads} - set(addons))
    _need(not strange, "paths", "these are no addons of requirements.node: %s" % strange)
    edited = {a["path"] for a in r["adaptations"]}
    _need(all(outputs.get(n, {}).get("state") == "adapted" for n in edited), "paths", "an adaptation is of a file that isn't adapted")
    _need(all(f.get("original") != n for n, f in outputs.items()), "paths", "an original is given that is the path")
    fold = hfsnames.fold_path
    folded = {fold(n) for n in outputs}
    _need(len(folded) == len(outputs), "paths", "two outputs are one on a Mac's disk")
    _need(not {fold(RECEIPT_PATH), fold(RECEIPT_PATH + ".sha256")} & folded, "paths", "it lists itself")
    for n, f in outputs.items():
        names = fold(n)
        _need(not any(names[:i] in folded for i in range(1, len(names))), "paths", "%r is under another output" % n)
    links = {fold(n): f["target"] for n, f in outputs.items() if f["state"] == "linked"}
    for n in sorted(n for n, f in outputs.items() if f["state"] == "linked"):
        _need(_follow(n, links), "paths", "the link %r leaves Contents, or goes round in a circle" % n)

    # spec: electron/content/grammar.md "The recorded set", rule 6 -- a creation takes two names as one if their NFC is the
    #       same, and a disk may have both, so neither way of comparing covers the other
    spelled, composed = {}, {}
    for n in sorted(outputs):
        names = n.split("/")
        for keys, known in ((fold(n), spelled), (tuple(unicodedata.normalize("NFC", i) for i in names), composed)):
            for i in range(1, len(names) + 1):
                here = "/".join(names[:i])
                have = known.setdefault(keys[:i], here)
                _need(have == here, "paths", "one path is spelled %r and %r" % (have, here))

    def real(path):
        # platform: a link may spell a name in another letter case than the disk has it, and the runtime gets the disk's
        names = _follow(path, links) or ["nowhere"]
        key = fold("/".join(names))
        known = max((i for i in range(1, len(key) + 1) if key[:i] in spelled), default=0)
        return "/".join([spelled[key[:i]] for i in (known,) if i] + names[known:])
    # spec: electron/content/grammar.md "The recorded set", rule 6 -- the runtime compares what payload_path gives, so a preload
    #       that it would name otherwise matches nothing
    for v in {v for x in creations if "preload" in x["values"] for v in _several(x["values"]["preload"])} - {None}:
        at = "Contents/Resources/" + v
        _need(real(at) in files and d.payload_path(at, "Contents/Resources", ROOTS, real) == v, "paths",
              "the preload %r is no file of the payload, or not as the runtime names it" % v)


def _ranges(r, content):
    sources = [x["source"] for x in r["configurations"]["creations"]]
    for x in sources + [i for f in r["findings"] for i in f["places"]]:
        _need(x["start"] < x["end"], "ranges", "%s has %d to %d" % (x["path"], x["start"], x["end"]))
    for a in r["adaptations"]:
        start, end = a["original"]["start"], a["original"]["end"]
        _need(start <= end and a["output"]["start"] <= a["output"]["end"], "ranges",
              "an adaptation of %s ends before it starts" % a["path"])
        for x in sources:
            _need(x["path"] != a["path"] or end <= x["start"] or start >= x["end"], "ranges",
                  "an adaptation of %s is in a creation's source" % a["path"])
    last = {}
    for a in sorted(r["adaptations"], key=lambda a: [a[n][m] for n in ("original", "output") for m in ("start", "end")]):
        before = last.get(a["path"], a)
        _need(before is a or all(before[n]["end"] <= a[n]["start"] for n in ("original", "output")), "ranges",
              "two adaptations of %s overlap, or change places" % a["path"])
        last[a["path"]] = a


def _names(r, content):
    for f in r["findings"]:
        n = len({"event", "member"} & set(f))
        _need(n < 2 and (n or "id" in f), "names", "a finding has %d names" % n)


def _support(r, content):
    for f in r["findings"]:
        _need(f["outcome"] != "supported" or f["status"] in ("full", "partial"), "support",
              "%s is supported, and its status is %s" % (f.get("id"), f.get("status")))
        _need(f["outcome"] not in ("unresolved", "unsupported") or f["note"] is not None or r["mode"] != "strict", "support",
              "an %s finding of a strict receipt doesn't say what may happen" % f["outcome"])


# spec: electron/content/grammar.md "Contexts" -- the page's own world is the context renderer
CONTEXT_OF = {"main": "main", "page": "renderer", "preload": "preload"}


def fits(ident, world, content):
    """Whether what IDENT, an inventory id, names runs in WORLD, one of the vocabulary's."""
    i = c.parse_id(ident)
    # spec: grammar.md "Contexts" -- a cap: with no context is of the whole app
    return i.context == CONTEXT_OF[world] if i.context else i.kind == "cap" or content.contexts[i.owner] == CONTEXT_OF[world]


def _vocabulary(r, content):
    exact, edits = {}, {}
    for a in r["adaptations"]:
        entry, start, end = content.entries[a["entry"]], a["original"]["start"], a["original"]["end"]
        _need(a["world"] == entry["world"], "vocabulary", "%s is defined in %s, not in %s" % (a["entry"], entry["world"], a["world"]))
        _need(r["content"] < entry.get("withdrawn", r["content"] + 1), "vocabulary",
              "%s was withdrawn before the app was converted" % a["entry"])
        _need(a["output"]["start"] < a["output"]["end"], "vocabulary", "an adaptation of %s leaves nothing" % a["path"])
        exact[a["path"], start, end] = entry
        edits.setdefault(a["path"], []).append((start, end, entry["world"]))
    for v in edits.values():
        v.sort()    # the rule ranges was checked, so none of a file's edits overlap
    used = set()
    for f in r["findings"]:
        ids = f["candidates"] if "candidates" in f else [f["id"]]
        for x in f["places"]:
            path, start, end = place = x["path"], x["start"], x["end"]
            if f["outcome"] == "will-adapt":
                _need(place in exact, "vocabulary", "%s is will-adapt, and no adaptation is of its use at %d in %s" % (ids[0], start, path))
                _need(ids[0] in exact[place]["implements"], "vocabulary", "%s doesn't implement %s" % (exact[place]["name"], ids[0]))
                used.add(place)
                continue
            _need(place not in exact, "vocabulary", "%s at %d is edited, and %s is %s there" % (path, start, " or ".join(ids), f["outcome"]))
            here = edits.get(path, [])
            for n in range(max(bisect.bisect_right(here, (start,)) - 1, 0), len(here)):
                if here[n][0] >= end:
                    break
                first, last, world = here[n]
                if last <= start:
                    continue
                _need(first <= start and end <= last or start <= first and last <= end, "vocabulary",
                      "the use of %s at %d in %s crosses an edge of an adaptation" % (ids[0], start, path))
                # spec: grammar.md "Findings", rule 2 -- a use whose owner its code doesn't have names that owner's own id, which
                #       may be of any context. In a file that runs elsewhere too, the edited use has a finding for that
                #       context as well, on exactly the edit's range, and that is refused above
                absent = "id" in f and f["outcome"] == "unresolved" and c.parse_id(ids[0]).name is None
                _need(absent or all(fits(i, world, content) for i in ids), "vocabulary",
                      "%s is edited at %d, in code that runs outside %s, as %s says" % (path, first, world, ids))
    left = sorted(set(exact) - used)
    _need(not left, "vocabulary", "these adaptations are of no use that a finding names: %s" % left[:3])


RULES = (("fuses", _fuses), ("environment", _environment), ("provenance", _provenance), ("records", _records),
         ("paths", _paths), ("ranges", _ranges), ("names", _names), ("support", _support),
         ("vocabulary", _vocabulary))


def _value(x):
    if x["provenance"] == "unresolved":
        return d.UNRESOLVED
    return d.one_of(*x["value"]) if isinstance(x["value"], list) else x["value"]


def records(r):
    """(the app-wide records, the recorded set) of a receipt that was read, as defaultslib.check_recorded takes them."""
    app = {n: list(x["value"]) if isinstance(x["value"], list) else _value(x) for n, x in r["configurations"]["app"].items()}
    if r["configurations"]["app"]["switches"]["provenance"] == "enforced":
        app["switches"].append(d.ENFORCED)
    return app, [{"kind": x["kind"], "values": {n: {"provenance": v["provenance"], "value": _value(v)} for n, v in x["values"].items()}}
                 for x in r["configurations"]["creations"]]


def read_requirements(x, content=CONTENT):
    """X, the value of a requirements.json, for the content that has CONTENT's other files; or Refused."""
    _interface(REQUIREMENTS, x)
    _shape(REQUIREMENTS, x, content)
    _need(x["content"] == content.revision, "file", "it is of C = %d, and the content of C = %d" % (x["content"], content.revision))
    for i in x["presentations"]:
        c.parse_test_ref(i["test"])
    for i in x["capabilities"]:
        c.parse_test_ref(i["test"])
    for what in (major, lambda n: n["modules"]):
        _need(len({what(n) for n in x["node"]}) == len(x["node"]), "nodes", "two are of one major version, or of one modules")
    own = content.files["runtime.json"]["cxx_runtime"]
    lowest = min(x["node"], key=major)
    _need(lowest["cxx_runtime"] == own, "nodes", "node%d isn't on runtime.json's C++ runtime, %s" % (major(lowest), own))
    _need(all(n["cxx_runtime"]["product"] != "system" for n in x["node"]), "nodes", "system is no product, and has no release")
    return x


def check_next_node(old, new, left=()):
    """spec: requirements-schema.json, rule kept -- Refused, unless NEW, a later content's requirements, keeps every major of
    OLD's node but those in LEFT, which the maintainer decided to drop."""
    there = {major(n): n for n in new["node"]}
    for n in old["node"]:
        now = there.get(major(n))
        if now is None and major(n) in left:
            continue
        _need(now is not None, "kept", "node%d is gone" % major(n))
        before, after = c.product_key(n["floor"]), c.product_key(now["floor"])
        _need(before <= after, "kept", "node%d's floor was %s, and is %s" % (major(n), n["floor"], now["floor"]))
        _need(n["napi"] <= now["napi"], "kept", "node%d's napi was %d, and is %d" % (major(n), n["napi"], now["napi"]))
        changed = sorted(k for k in n if n[k] != now[k])
        _need(before < after or not changed, "kept", "node%d has another %s, and the same floor" % (major(n), ", ".join(changed)))


def check_next_requirements(old, new, left=()):
    """spec: requirements-schema.json, rule kept -- Refused, unless NEW, a later content's, keeps what OLD's node and
    capabilities promise. LEFT is as for check_next_node."""
    check_next_node(old, new, left)
    there = {x["name"]: x["meaning"] for x in new["capabilities"]}
    for x in old["capabilities"]:
        _need(x["name"] in there, "kept", "the capability %s is gone" % x["name"])
        _need(there[x["name"]] == x["meaning"], "kept", "the capability %s has another meaning" % x["name"])


def major(node):
    """The major version of an item of requirements.json's node."""
    return c.product_key(node["floor"])[0][0]


def node_for(nodes, original, strict):
    """spec: requirements-schema.json, rule converted -- the item of NODES that an app whose own Node is ORIGINAL is converted
    for."""
    own = [n for n in nodes if major(n) == int(original.split(".")[0])]
    _need(own or not strict, "converted", "the app has Node %s, and this content has %s" % (original, sorted(map(major, nodes))))
    return max(own or nodes, key=major)


# platform: every key that share/node/embedding.json of nodejs-24.24.0-mavericks.15 has, and what each is
EMBEDDING_KEYS = {"schema": int, "release": str, "node_version": str, "module_version": int, "napi_version": int, "arch": str,
                  "min_macos": str, "dylib": str, "install_name": str, "startup_snapshot": str, "headers": str,
                  "cxx_runtime": {"product": str, "min_version": str}, "defines": [str], "cxxflags": [str]}


def _is(value, kind):
    if isinstance(kind, list):
        return type(value) is list and all(_is(v, kind[0]) for v in value)
    return type(value) is kind and (value > 0 if kind is int else value != "")


def _has(value, keys, wanted, within=""):
    """Refused, unless VALUE is an object with each of KEYS, of its type. A key that KEYS doesn't have is passed over."""
    _need(type(value) is dict, "installed", "embedding.json's %s is no object: %s" % (within or "value", wanted))
    for name, kind in keys.items():
        _need(name in value, "installed", "embedding.json has no %s%s: %s" % (within, name, wanted))
        if isinstance(kind, dict):
            _has(value[name], kind, wanted, name + ".")
        else:
            _need(_is(value[name], kind), "installed", "embedding.json's %s%s is %r: %s" % (within, name, value[name], wanted))


def check_installed(node, embedding, library):
    """spec: requirements-schema.json, rule installed -- Refused, unless EMBEDDING, the value of an installed Node's
    embedding.json or None if it has none, is of a Node that will do for NODE, and LIBRARY, the product and version of the C++
    library that its libnode leads to, or None, will do for that Node. EHNodeFacts.c reads the files."""
    wanted = "node%d %s or later is needed" % (major(node), node["floor"])
    _need(embedding is not None, "installed", "no embedding.json: " + wanted)
    # the schema comes first, because another one's keys may be others, or mean something else
    _has(embedding, {"schema": int}, wanted)
    _need(embedding["schema"] == 1, "installed", "embedding.json is of schema %d, and this runtime reads 1: %s" % (embedding["schema"], wanted))
    _has(embedding, EMBEDDING_KEYS, wanted)
    runtime = embedding["cxx_runtime"]
    try:
        release = c.product_key(embedding["release"])
        c.product_key(runtime["min_version"])
    except c.ContentError as e:
        _refuse("installed", "embedding.json's release or min_version: %s: %s" % (e, wanted))
    _need(embedding["release"].split("-")[0] == embedding["node_version"], "installed", "release %s is not of node_version %s: %s" % (
        embedding["release"], embedding["node_version"], wanted))
    _need(embedding["arch"] == "x86_64", "installed", "its arch is %s, not x86_64: %s" % (embedding["arch"], wanted))
    _need(release[0][0] == major(node) and release >= c.product_key(node["floor"]), "installed", "%s: %s" % (embedding["release"], wanted))
    _need(embedding["module_version"] == node["modules"] and embedding["napi_version"] >= node["napi"], "installed",
          "it has modules %d and N-API %d, not %d and %d: %s" % (embedding["module_version"], embedding["napi_version"], node["modules"],
                                                              node["napi"], wanted))
    _need(runtime["product"] == node["cxx_runtime"]["product"], "installed", "its product for C++ is %s, not %s: %s" % (
        runtime["product"], node["cxx_runtime"]["product"], wanted))
    try:
        c.check_cxx_runtime({n: runtime[n] for n in EMBEDDING_KEYS["cxx_runtime"]}, c.fields(library, ["product", "version"], "the C++ library"))
    except c.ContentError:
        _refuse("installed", "node%d needs %s %s or later, and what it would load is %s" % (
            major(node), runtime["product"], runtime["min_version"], library))


def addons_lack(r, modules, napi, cxx):
    """What each addon of R needs that a Node with these numbers, on the C++ runtime that is the product CXX, doesn't have, as
    text. Whether the release of CXX that is loaded will do is contentlib.check_cxx_runtime's."""
    lack = ["%s needs %s" % (a["path"], "N-API %d" % a["napi"] if "napi" in a else "modules %d" % a["modules"])
            for a in r["requirements"]["node"] if (a["napi"] > napi if "napi" in a else a["modules"] != modules)]
    return lack + ["%s needs the C++ runtime %s" % (a["path"], a["cxx_runtime"]["product"])
                   for a in r["requirements"]["node"] if a.get("cxx_runtime", {"product": cxx})["product"] != cxx]


def choose_node(nodes, r, installed):
    """spec: requirements-schema.json, rule chosen -- the item of NODES that R's app runs on, or Refused. INSTALLED has the value
    of each installed Node's embedding.json and its C++ library, as check_installed takes them, by major."""
    recorded, why, good = int(r["environment"]["process.versions.node"].split(".")[0]), [], {}
    for n in nodes:
        try:
            _need(major(n) in installed, "installed", "node%d %s or later is needed" % (major(n), n["floor"]))
            check_installed(n, *installed[major(n)])
            has = installed[major(n)][0]
            lack = addons_lack(r, has["module_version"], has["napi_version"], has["cxx_runtime"]["product"])
            _need(not lack, "addons", "node%d won't do, because %s" % (major(n), ", ".join(lack)))
            good[major(n)] = n
        except s.Refused as e:
            why.append(str(e))
    _need(good, "chosen", "; ".join(why))
    if recorded not in map(major, nodes):
        why.append("this runtime takes no Node %d" % recorded)
    _need(recorded in good or r["mode"] != "strict", "chosen", "the app was converted for Node %d: %s" % (recorded, "; ".join(why)))
    return good.get(recorded) or good[max(good)]


def read_vocabulary(data, content=CONTENT):
    """The value of a vocabulary.json, whose bytes are DATA, for the content that has CONTENT's other files; or Refused."""
    x = _parse(data, VOCABULARY)
    _interface(VOCABULARY, x)
    _shape(VOCABULARY, x, content)
    _need(x["content"] == content.revision, "file", "it is of C = %d, and the content of C = %d" % (x["content"], content.revision))
    for e in x["entries"]:
        names = [i["name"] for i in e["parameters"]]
        _need(len(set(names)) == len(names), "entries", "%s has two parameters of one name" % e["name"])
        for i in e["implements"]:
            _need(fits(i, e["world"], content), "entries", "%s is in %s, where %s isn't" % (e["name"], e["world"], i))
        for i in e["tests"]:
            try:
                c.parse_test_ref(i)
            except c.ContentError as error:
                _refuse("entries", str(error))
        _need(e.get("withdrawn", 0) <= x["content"], "entries", "%s is withdrawn by a later content" % e["name"])
        # spec: vocabulary-schema.json, rule worlds -- until a run on 10.9 has measured what the other two can promise
        _need(e["world"] == "main", "worlds", "%s is in %s, where nothing is promised yet" % (e["name"], e["world"]))
    return x


def check_content(files):
    """Refused, unless the requirements.json and the vocabulary.json of FILES, a content's by name, are right."""
    none = {"capabilities": []}, {"entries": []}
    read_requirements(files["requirements.json"], Content(files, *none))
    read_vocabulary(c.canonical(files["vocabulary.json"]), Content(files, *none))
    Content(files)


def check_next_vocabulary(old, new):
    """spec: vocabulary-schema.json, rule kept -- Refused, unless NEW, a later content's, keeps every entry of OLD."""
    there = {e["name"]: e for e in new["entries"]}
    for e in old["entries"]:
        _need(e["name"] in there, "kept", "%s is gone" % e["name"])
        now = there[e["name"]]
        changed = sorted(n for n in e if n != "tests" and e[n] != now.get(n))
        _need(not changed, "kept", "%s has another %s" % (e["name"], ", ".join(changed)))
        _need("withdrawn" in e or now.get("withdrawn", old["content"] + 1) > old["content"], "kept",
              "%s was withdrawn at C = %s, and C = %d hasn't said so" % (e["name"], now.get("withdrawn"), old["content"]))


def check_configurations(r, content=CONTENT):
    """spec: receipt-schema.json, rule configurations -- Refused, unless CONTENT, the runtime's own, enforces a class that
    takes each record of R, a receipt that was read."""
    f, version, app = content.files, r["input"]["electron"]["version"], records(r)[0]
    row, classes = d.version_row(content.table, version), f["classes.json"]["classes"]
    here = {p["name"] for p in row["preferences"]}
    isolation = {p["name"] for p in f["preferences.json"]["preferences"] if p["class"] == "isolation"}

    def judge(creation, among):
        return d.classify(dict(f["classes.json"], classes=among), f["constraints.json"], f["preferences.json"], content.table,
                          version, creation, app)

    def absolute(v):
        # a recorded null is no preload, and a null that an app gives is one that nobody can tell
        return d.OneOf(map(absolute, v)) if isinstance(v, d.OneOf) else "/" + v if isinstance(v, str) else d.ABSENT if v is None else v
    for x in r["configurations"]["creations"]:
        # spec: electron/content/grammar.md "The recorded set", rule 4 -- the table never excuses partition and preload
        given = {n: _value(v) for n, v in x["values"].items() if n in here and (
            n in ("partition", "preload") or not v["provenance"].startswith("default("))}
        # a null that the table gives is a preference that nobody set
        whole = {n: d.ABSENT if v["value"] is None and n not in given else _value(v) for n, v in x["values"].items() if n in here}
        for values in (given, whole):
            if "preload" in values:
                values["preload"] = absolute(values["preload"])
        creation = {"handlers": {n: _value(v) for n, v in x["handlers"].items()}, "kind": x["kind"], "preferences": given,
                    "unknown_keys": False}
        inherits = x["kind"] in ("webview", "window-open")
        try:
            outcome, why = judge(dict(creation, preferences=whole) if inherits else creation, classes)
            if outcome != "supported" and inherits and r["content"] < content.revision:
                # a default may have been corrected since, and may be from an opener or a page that the record doesn't have, so
                # the check at creation decides those
                left = here - set(given)
                remote = {"remote": {"kind": "any"}} if row["remote"]["preference"] in left else {}
                loose = [dict(k, preferences={n: v for n, v in k["preferences"].items() if n not in left}, **remote) for k in classes]
                # the others stay, because what an isolation preference would be unset can hang on them
                context = {n: v for n, v in whole.items() if n in given or n not in isolation}
                if any(judge(dict(creation, preferences=context), [k])[0] == "supported" for k in loose):
                    outcome = "supported"
        except c.ContentError as e:
            _refuse("configurations", str(e))
        _need(outcome == "supported", "configurations", "a %s at %s is %s: %s" % (x["kind"], x["source"]["path"], outcome, why))


def check_withdrawn(r, content=CONTENT):
    """spec: receipt-schema.json, rule withdrawn -- the names of the entries that the adaptations of R, a receipt that was read,
    call and that CONTENT, the runtime's own, has withdrawn. Refused, if there is one and R is strict."""
    marks = {a["entry"]: content.entries[a["entry"]].get("withdrawn") for a in r["adaptations"]}
    names = sorted(n for n, mark in marks.items() if mark is not None)
    _need(not names or r["mode"] != "strict", "withdrawn",
          "the app calls %s, which this runtime has withdrawn: convert it again, with a Drydock whose content is C = %d or later" % (
              ", ".join(names), max([marks[n] for n in names], default=0)))
    return names


def check_statuses(r, content=CONTENT):
    """spec: receipt-schema.json, rule statuses -- (id, status then, status now) for each entry that R, a receipt that was read,
    relied on, and whose status is worse in CONTENT, the runtime's own. None is no entry for the app's version. An adapted
    use relies on the vocabulary's entry, which is check_withdrawn's, and an unsupported one on nothing. Refused, if there is one and R is strict."""
    version = r["input"]["electron"]["version"]
    now = {e["id"]: e["status"] for e in content.files["inventory.json"]["entries"] if c.in_ranges(e["electron"], version)}
    worse = sorted({(f["id"], f["status"], now.get(f["id"])) for f in r["findings"]
                    if "id" in f and f["outcome"] not in ("unsupported", "will-adapt") and c.got_worse(f["status"], now.get(f["id"]))}, key=c.canonical)
    _need(not worse or r["mode"] != "strict", "statuses", "these got worse since the app was converted: %s" % ", ".join(
        "%s was %s, and is %s" % (i, then, status or "gone") for i, then, status in worse))
    return worse


def check_presented(r, requirements, real):
    """spec: receipt-schema.json, rule presented -- Refused, unless REQUIREMENTS present what R's analysis assumed. REAL has
    the measured values, by the receipt's names for them."""
    said = r["environment"]
    pair = said["process.versions.electron"], said["process.versions.chrome"]
    _need(any(c.in_ranges(i["electron"], pair[0]) and i["chrome"] in (None, pair[1]) for i in requirements["presentations"]),
          "presented",
          "this runtime doesn't present Electron %s with Chrome %s" % pair)
    for n in MEASURED:
        value = real.get(n)
        _need(isinstance(value, str), "presented", "the runtime couldn't read its own %s" % n)
        if n == "process.versions.node" and value.split(".")[0] != said[n].split(".")[0]:
            continue    # check_node's
        _need((value + ".").startswith(said[n] + "."), "presented", "%s is %s, and the app was converted for %s" % (n, value, said[n]))


def check_node(r, real):
    """spec: receipt-schema.json, rule node -- whether the major of the running Node, in REAL as for check_presented, is another
    than the original's or than the one R's app was converted for. Refused, if it is and R is strict."""
    value = real.get("process.versions.node")
    _need(isinstance(value, str) and re.fullmatch(r"[0-9]+\..*", value, re.S), "node",
          "the runtime couldn't read its own Node's version")
    original, recorded = r["input"]["electron"]["node"], r["environment"]["process.versions.node"]
    differs = any(v.split(".")[0] != value.split(".")[0] for v in (original, recorded))
    _need(not differs or r["mode"] != "strict", "node",
          "this runtime has Node %s; the app was made for %s, and converted for %s" % (value, original, recorded))
    return differs


def read_line(data, content=CONTENT, schema=OBSERVATION, unknown=None):
    """The observation in one line, or Refused with the rule's id first. UNKNOWN, a set, gets the names that CONTENT lacks,
    which report marks as unknown."""
    _need(data.endswith(b"\n"), "file", "the line has no end")
    _need(len(data) <= schema["limits"]["bytes"], "file", "it has %d bytes" % len(data))
    x = _parse(data[:-1], schema)
    runtime = x.get("runtime") if isinstance(x, dict) else None
    _interface(schema, runtime)
    revision = runtime.get("content")
    try:
        s.check(schema, x, s.Known(content.known.sets, content.known.shapes, unknown),
                type(revision) is int and revision > content.revision)
    except s.Refused as e:
        _refuse("shape", str(e))
    e = x["event"]
    _need(e["kind"] != "status-worse" or c.got_worse(e["before"], e["now"]), "worse", "the status didn't get worse")
    return x
