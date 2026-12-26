# platform: host-agnostic -- python3 and its standard library
# spec: electron/content/defaults-table.md, electron/content/grammar.md "Matching" -- a configuration's effective
#       preferences, computed from the defaults table alone, and the class they fall in
import itertools
import os
import re
import unicodedata
import urllib.parse

import contentlib as c


class _Mark:
    def __init__(self, name):
        self.name = name

    def __repr__(self):
        return self.name

    def __copy__(self):
        return self

    def __deepcopy__(self, memo):
        return self


UNRESOLVED = _Mark("UNRESOLVED")
# spec: grammar.md "Switches whose names cannot be read" -- the names the runtime checks as appendSwitch is called
ENFORCED = _Mark("ENFORCED")
# spec: defaults-table.md "Effective values" -- in a set of values, the branch that does not set the preference
ABSENT = _Mark("ABSENT")


class OneOf(tuple):
    """A bounded set of values, such as a ternary between two literals."""


def one_of(*values):
    return OneOf(values)


TYPES = {
    "boolean": lambda v: isinstance(v, bool),
    "list": lambda v: isinstance(v, list),
    "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    "object": lambda v: isinstance(v, dict),
    "string": lambda v: isinstance(v, str),
}
# spec: electron lib/browser/guest-window-manager and guest-view-manager at v4.0.0, v9.4.4, v19.1.9, v28.3.3 and v44.12.2
#       -- a child is given the opener's value only where it is the stricter one; every list has the first three
STRICT_TRUE = ("contextIsolation", "nativeWindowOpen", "sandbox")
# spec: defaults-table.md "Effective values" -- the records a preference can depend on, so no calculation may lack one
APP_RECORDS = ("enable_sandbox", "session_preloads")
# spec: electron, where a rule that a row holds changed: 16.0.0 and 20.0.0 web_contents_preferences.cc IsSandboxed,
#       20.0.0 guest-view-manager.ts createGuest, 22.0.0 guest-window-manager.ts openGuestWindow
CHANGES = ("16.0.0", "20.0.0", "22.0.0")
# spec: electron guest-view-manager.ts createGuest at v20.0.0-beta.11, -beta.12 and -beta.13 -- the hook moved at beta.12,
#       and the sandbox rule only at 20.0.0, so neither row is right about the last two betas
LAST_BEFORE_20 = "20.0.0-beta.12"
GUEST_ATTRIBUTES = {
    "blinkfeatures": ("enableBlinkFeatures", "text"), "disableblinkfeatures": ("disableBlinkFeatures", "text"),
    "disablewebsecurity": ("webSecurity", "inverted-flag"), "enableremotemodule": ("enableRemoteModule", "unless-false"),
    "nodeintegration": ("nodeIntegration", "flag"),
    "nodeintegrationinsubframes": ("nodeIntegrationInSubFrames", "flag"), "partition": ("partition", "text"),
    "plugins": ("plugins", "flag"), "preload": ("preload", "file-url")}
ALWAYS_INHERITED = {"contextIsolation", "nodeIntegration", "sandbox"}


def typed(value, types):
    return any(TYPES[t](value) for t in types)


def same(a, b):
    """Equal as JSON is: false is not 0."""
    return a is b or (type(a) is type(b) and a == b)


def version_row(table, version):
    for row in table["versions"]:
        if c.in_ranges(row["electron"], version):
            return row
    raise c.ContentError("the defaults table does not cover Electron %s" % version)


def _explicit(row, given):
    """GIVEN without what has no effect, and with UNRESOLVED for a value of the wrong type."""
    prefs, ignored = {p["name"]: p for p in row["preferences"]}, {i["name"] for i in row["ignored"]}
    unknown = sorted(set(given) - set(prefs) - ignored)
    if unknown:
        raise c.ContentError("Electron %s's defaults have no %s" % (row["electron"][0][0], ", ".join(unknown)))
    out = {}
    for n, v in given.items():
        if n in ignored or v is ABSENT:
            continue
        if isinstance(v, OneOf):
            raise c.ContentError("%s is a set: take each of its values in turn" % n)
        if v is None and prefs[n]["null"] == "unset":
            continue
        if v is None and prefs[n]["null"] == "false":
            v = False
        if v is not UNRESOLVED and not typed(v, prefs[n]["types"]):
            v = UNRESOLVED
        # spec: electron web_contents_preferences.cc -- "preload script must have absolute path.", and it is not used
        if n == "preload" and v is not UNRESOLVED and not v.startswith("/"):
            continue
        out[n] = v
    return out


def _holds(conditions, value_of):
    """True, False, or None where an unresolved value decides it."""
    unknown = False
    for k in conditions:
        v = value_of(k["name"])
        if v is UNRESOLVED:
            unknown = True
        elif not any(same(v, x) for x in k["in"]):
            return False
    return None if unknown else True


def _values(row, explicit, app):
    """{name: value} for every preference of the row, from what _explicit returned."""
    prefs, out = {p["name"]: p for p in row["preferences"]}, {}
    for name in APP_RECORDS:
        if name not in app or not (app[name] is UNRESOLVED or isinstance(app[name], bool)):
            raise c.ContentError("the app-wide record %s is missing, or neither a boolean nor unresolved" % name)

    def value_of(name):
        if name not in prefs:
            return app[name]
        if name not in out:
            if name in explicit:
                out[name] = explicit[name]
            else:
                out[name] = prefs[name]["default"]
                for w in prefs[name]["when"]:
                    held = _holds(w["if"], value_of)
                    if held is None or held:
                        out[name] = w["default"] if held else UNRESOLVED
                        break
        return out[name]

    def put(held, values):
        for name, v in values.items():
            if held or (held is None and not same(out[name], v)):
                out[name] = v if held else UNRESOLVED

    for name in prefs:
        value_of(name)
    for step in row["after_defaults"]:
        put(_holds(step["if"], value_of), step["set"])
    for step in row["app"]:
        called = app[step["if"]]
        put(None if called is UNRESOLVED else called, step["set"])
    return out


def partition_kind(prefs):
    if prefs["session"] is UNRESOLVED or (prefs["session"] is None and prefs["partition"] is UNRESOLVED):
        return UNRESOLVED
    p = prefs["partition"]
    if prefs["session"] is not None:
        p = prefs["session"].get("partition", UNRESOLVED)
        if isinstance(p, OneOf):
            raise c.ContentError("a session's partition is a set: take each of its values in turn")
        if p is not None and not isinstance(p, str):
            return UNRESOLVED
    return "default" if not p else "persist" if p.startswith("persist:") else "memory"


def effective(table, version, explicit, app):
    """{name: value} for every preference of VERSION, with partition its kind and remote "available" or "unavailable".
    APP has every app-wide record of APP_RECORDS, one value of each."""
    row = version_row(table, version)
    out = _values(row, _explicit(row, explicit), app)
    remote = row["remote"]["preference"]
    on = out[remote] if remote else False
    out["remote"] = UNRESOLVED if on is UNRESOLVED else "unavailable" if on is False else "available"
    out["partition"] = partition_kind(out)
    return out


def _inherit(prefs, inherit, parent):
    for i in inherit:
        if parent[i["name"]] is UNRESOLVED:
            if not same(prefs.get(i["name"]), i["value"]):
                prefs[i["name"]] = UNRESOLVED
        elif same(parent[i["name"]], i["value"]):
            prefs[i["name"]] = i["value"]


def child(table, version, opener, features, overrides, app, how="window_open", opener_kind="browser-window",
          decided=None):
    """The preferences of a window a page opened, as a creation that sets them: FEATURES from the page, OVERRIDES
    {hook: preferences} from the app. APP is as for effective, and HOW is window_open or link_open.
    DECIDED, a set, gets the names whose value the table decided and not the page or a hook, for check_recorded."""
    row = version_row(table, version)
    w, opener = row[how], _explicit(row, opener)
    parent = _values(row, opener, app)
    strange = set(overrides) - {h["name"] for h in w["handlers"]}
    if strange:
        raise c.ContentError("Electron %s has no %s" % (version, sorted(strange)))
    prefs = {}
    if w["base"] == "opener":
        prefs = dict(opener if opener_kind in ("browser-window", "window-open") else parent)
    # spec: grammar.md "Where a value came from" -- what the app set on the opener is still the app's in the copy
    ours = set(prefs) - set(features) - set(opener)
    prefs.update((n, v) for n, v in features.items() if n in w["features"])
    _inherit(prefs, w["inherit"], parent)
    ours |= {i["name"] for i in w["inherit"] if same(parent[i["name"]], i["value"])}
    if w["session"] == "own" and prefs.get("session") is not None:
        prefs["session"] = UNRESOLVED
    for h in w["handlers"]:
        if h["preferences"]:
            prefs.update(overrides.get(h["name"], {}))
            ours -= set(overrides.get(h["name"], {}))
    if w["session"] == "opener":
        for name in ("partition", "session"):
            prefs.pop(name, None)
            if name in opener:
                prefs[name] = opener[name]
    if decided is not None:
        decided.update((ours & set(prefs)) - {"partition", "preload", "session"})
    return prefs


def _hooked(before, paths, names):
    """spec: grammar.md "Matching", the hook rule -- the value each preference has after will-attach-webview."""
    out = dict(before)
    for n in names:
        values = []
        for p in paths:
            v = p.get(n, before.get(n, ABSENT))
            for x in v if isinstance(v, OneOf) else (v,):
                if not any(same(x, y) for y in values):
                    values.append(x)
        if any(v is UNRESOLVED for v in values):
            out[n] = UNRESOLVED
        elif len(values) > 1:
            out[n] = OneOf(values)
        elif values[0] is ABSENT:
            out.pop(n, None)
        else:
            out[n] = values[0]
    return out


def file_url(text, page):
    """The path that a preload attribute's TEXT names on the embedder's PAGE, a URL: None where Electron blanks it, and
    UNRESOLVED where this cannot tell. defaults-table.md "Guests" has the rule."""
    if not text:
        return None
    text = re.sub(r"[\t\n\r]", "", text.strip("".join(map(chr, range(33)))))
    text = re.split("[?#]", text)[0].replace("\\", "/")
    scheme = re.match(r"([A-Za-z][A-Za-z0-9+.-]*):(.*)\Z", text, re.S)
    if scheme and scheme[1].lower() != "file":
        return None
    rest, base = scheme[2] if scheme else text, "/"
    if not (scheme and rest.startswith("/")):
        if page is UNRESOLVED:
            return UNRESOLVED
        if page.lower().startswith("file:///"):
            base = re.split("[?#]", page[7:])[0]
        elif not scheme:
            # platform: new URL() throws where the page's URL has no path to resolve against, as about:blank's has none
            return None if "://" in page and not page.lower().startswith("file:") else UNRESOLVED
    host = ""
    if rest.startswith("//"):
        host, _, rest = rest[2:].partition("/")
        rest = "/" + rest
    steps = (rest if rest.startswith("/") else base if not rest else base.rpartition("/")[0] + "/" + rest).split("/")[1:]
    # platform: a drive letter and an encoded separator have rules of their own, in URLs and in net::FileURLToFilePath
    if host.lower() not in ("", "localhost") or re.match("/?[A-Za-z][:|]", rest) or \
            re.search("%(2f|5c|00)", "/".join(steps), re.I):
        return UNRESOLVED
    out = []
    for n, step in enumerate(steps):
        plain = re.sub("%2e", ".", step, flags=re.I)
        if plain == "..":
            del out[-1:]
        elif plain != ".":
            out.append(step)
        if plain in (".", "..") and n + 1 == len(steps):
            out.append("")
    return urllib.parse.unquote("/" + "/".join(out))


def guest_attributes(table, version):
    """The attributes a receipt records for every <webview>: those that set a preference, and webpreferences."""
    return sorted([a["name"] for a in version_row(table, version)["webview"]["attributes"]] + ["webpreferences"])


def check_guest_attributes(table, version, recorded, request):
    """spec: grammar.md "Where a value came from" -- what the runtime does before will-attach-webview. RECORDED is the
    receipt's {attribute: {"provenance", "value"}}. REQUEST is the attach request's {attribute: value}, with the element's
    instanceId, and is not trusted."""
    names = guest_attributes(table, version)
    c.fields(recorded, names, "a <webview>'s recorded attributes")
    kinds = {n: "flag" if n in GUEST_ATTRIBUTES and GUEST_ATTRIBUTES[n][1] in ("flag", "inverted-flag") else "text"
             for n in names}
    kinds.update(allowpopups="flag", httpreferrer="text", src="text", useragent="text")
    c.fields(request, sorted(kinds) + ["instanceId"], "a <webview>'s attach request")
    if type(request["instanceId"]) is not int:
        raise c.ContentError("a <webview>'s attach request has instanceId, %r" % (request["instanceId"],))

    def present(n, v):
        if not typed(v, ["boolean" if kinds[n] == "flag" else "string"]):
            raise c.ContentError("a <webview>'s %s is %r" % (n, v))
        return v is True or (v is not False and v != "")

    here = {n for n in kinds if present(n, request[n])}
    for n in names:
        r = c.fields(recorded[n], ["provenance", "value"], n)
        word, value = c.parse_provenance(r["provenance"])[0], r["value"]
        values = c.check_json_set(value) if isinstance(value, list) else [value]
        if (word == "explicit") != (values != [None]) or (isinstance(value, list) and len(values) < 2) or \
                not all(v is None or present(n, v) for v in values):
            raise c.ContentError("%s is recorded as %r, %s" % (n, value, word))
        # spec: grammar.md "Where a value came from" -- an unresolved one may be there or not; the hook's result is compared
        if value is None and word != "unresolved" and n in here:
            raise c.ContentError("this <webview> has %s, which its receipt records as absent" % n)


def guest(table, version, embedder, attributes, paths, app, page=UNRESOLVED, decided=None):
    """(preferences, whether it may have unknown keys) for a <webview>'s guest, or None where every path cancels.
    ATTRIBUTES is {attribute: its text}, with webpreferences as {name: value}, and None for one that is absent. APP is
    as for effective. PAGE is the embedder's URL. PATHS has, for each path through the app's will-attach-webview hook, the
    preferences it assigns, or None where it cancels. DECIDED is as for child, where no attribute is a set."""
    if any(isinstance(v, OneOf) for v in attributes.values()):
        # spec: grammar.md "Where a value came from" -- a guest for each combination, and then each preference's values
        each = [guest(table, version, embedder, a, paths, app, page) for a in _each(attributes)]
        if each[0] is None:
            return None
        return _hooked({}, [p for p, _ in each], set().union(*(p for p, _ in each))), any(u for _, u in each)
    row = version_row(table, version)
    w, parent = row["webview"], _values(row, _explicit(row, embedder), app)
    strange = set(attributes) - {a["name"] for a in w["attributes"]} - {"webpreferences"}
    if strange:
        raise c.ContentError("Electron %s's <webview> has no %s" % (version, sorted(strange)))
    paths = [p for p in paths if p is not None]
    if not paths:
        return None
    known, ignored = {p["name"] for p in row["preferences"]}, {i["name"] for i in row["ignored"]}
    text, prefs, unknown = attributes.get("webpreferences") or {}, {}, False
    for a in w["attributes"]:
        v = attributes.get(a["name"])
        if v is UNRESOLVED:
            prefs[a["preference"]] = UNRESOLVED
        elif a["value"] == "text":
            if v:
                prefs[a["preference"]] = v
        elif a["value"] == "file-url":
            path = file_url(v, page)
            if path is not None:
                prefs[a["preference"]] = path
        else:
            prefs[a["preference"]] = {"flag": v is not None, "inverted-flag": v is None, "unless-false": v != "false"}[
                a["value"]]
    if text is UNRESOLVED:
        prefs, unknown = {n: UNRESOLVED for n in known}, True
    else:
        if "preload" in text and "preload" in prefs:
            text = dict(text, preload=UNRESOLVED)
        prefs.update((n, v) for n, v in text.items() if n not in ignored)
    _inherit(prefs, w["inherit"], parent)
    if decided is not None and text is not UNRESOLVED and not any(p is UNRESOLVED for p in paths):
        ours = {a["preference"] for a in w["attributes"] if attributes.get(a["name"]) is None} - set(text)
        ours |= {i["name"] for i in w["inherit"] if same(parent[i["name"]], i["value"])}
        decided.update((ours & set(prefs)) - set().union(*paths) - {"partition", "preload", "session"})
    if any(p is UNRESOLVED for p in paths):
        prefs, unknown = {n: UNRESOLVED for n in known}, True
    else:
        prefs = _hooked(prefs, paths, set().union(*paths))
    if w["partition"] == "attribute":
        # spec: these versions create the guest, with its attribute's partition, before the hook runs
        prefs.pop("session", None)
        prefs["partition"] = attributes.get("partition") or ABSENT
    return prefs, unknown


def meets(k, value):
    """Whether a value meets a constraint: True, False, or None where an unresolved value decides it."""
    kind = k["kind"]
    if kind == "any":
        return True
    if value is UNRESOLVED:
        return None
    if kind == "none":
        return value is None or value is False or same(value, [])
    if kind == "equals":
        return same(value, k["value"])
    if kind == "one-of":
        return any(same(value, v) for v in k["values"])
    if kind == "subset":
        if any(v is not UNRESOLVED and v not in k["values"] for v in value):
            return False
        return None if any(v is UNRESOLVED for v in value) else True
    return value in k["allowed"]


def _switches(k, items):
    """meets, for the switches record: an item is the switch as the app gives it."""
    if k["kind"] != "subset" or items is UNRESOLVED:
        return meets(k, items)
    got = [None if i is UNRESOLVED else c.switch_listed(k["values"], *(i.split("=", 1) if "=" in i else (i, None)))
           for i in items if i is not ENFORCED]
    return False if False in got else None if None in got else True


def _against(cls, eff, plain, names, creation, app):
    """(the names that do not match, the names that cannot be told) for one class and one configuration."""
    checks = [("kind", creation["kind"] in cls["creations"])]
    checks += [(n, meets(k, eff[n])) for n, k in cls["preferences"].items() if n in eff]
    checks += [(n, (_switches if n == "switches" else meets)(k, app[n])) for n, k in cls["app"].items()]
    checks += [(n, meets(k, creation["handlers"][n])) for n, k in cls["handlers"].items()]
    checks += [("partition", meets(cls["partition"], eff["partition"])), ("remote", meets(cls["remote"], eff["remote"]))]
    # spec: grammar.md "Matching" -- a session preload for frames runs in the page as its own preload does
    p, s = eff["preload"], app["session_preloads"]
    has = True if s is True or p not in (None, UNRESOLVED) else None if UNRESOLVED in (p, s) else False
    checks.append(("preload", None if has is None else has == (cls["preload"] is not None)))
    for n in names:
        unknown = any(x[n] is UNRESOLVED for x in (eff, plain))
        checks.append((n, None if unknown else same(eff[n], plain[n])))
    return [n for n, ok in checks if ok is False], [n for n, ok in checks if ok is None]


def _each(record):
    """RECORD once for each combination of its sets of values, a session's partition included."""
    session = record.get("session")
    if isinstance(session, dict) and isinstance(session.get("partition"), OneOf):
        record = dict(record, session=OneOf(dict(session, partition=p) for p in session["partition"]))
    sets = [n for n in record if isinstance(record[n], OneOf)]
    for combo in itertools.product(*(record[n] for n in sets)):
        yield dict(record, **dict(zip(sets, combo)))


def classify(classes, constraints, preferences, table, version, creation, app):
    """("refused", [kind]), ("supported", class id), ("unsupported", names) or ("unresolved", names). grammar.md
    "Matching" has the order."""
    c.check_disjoint(classes["classes"])
    c.check_refused_kinds(classes)
    c.fields(creation, ["handlers", "kind", "preferences", "unknown_keys"], "a creation")
    c.one_of(creation["kind"], c.CREATIONS, "a creation's kind")
    for given, types, what in ((app, constraints["app"], "the app-wide records"),
                               (creation["handlers"], constraints["handlers"], "the handlers")):
        c.fields(given, types, what)
        for n, v in given.items():
            if given is app and isinstance(v, OneOf):
                raise c.ContentError("the app-wide record %s is a set of alternatives" % n)
            for x in v if isinstance(v, OneOf) else (v,):
                if n == "switches" and isinstance(x, list):
                    x = [i for i in x if i is not ENFORCED]
                c.check_record(n, types[n], x, (UNRESOLVED,))
    c.check_fuses(version, app["fuses"])
    if creation["kind"] in classes["always_refused"]:
        return "refused", [creation["kind"]]
    row, given = version_row(table, version), creation["preferences"]
    here = {p["name"] for p in row["preferences"]}
    strange = set(given) - here - {i["name"] for i in row["ignored"]}
    if creation["kind"] == "webview":
        # spec: electron guest-view-manager makeWebPreferences -- Electron itself sets it, from allowpopups
        strange.discard("disablePopups")
    given = {n: v for n, v in given.items() if n in here}
    isolation = [p["name"] for p in preferences["preferences"] if p["class"] == "isolation" and p["name"] in here]
    varies = [n for n, v in list(given.items()) + list(creation["handlers"].items())
              if isinstance(v, OneOf)]
    found, bad, unsure = set(), set(), set(strange)
    for one, handlers in itertools.product(_each(given), _each(creation["handlers"])):
        eff = effective(table, version, one, app)
        plain = effective(table, version, {n: v for n, v in one.items() if n not in isolation}, app)
        left, misses = [], []
        for x in classes["classes"]:
            no, maybe = _against(x, eff, plain, isolation, dict(creation, handlers=handlers), app)
            if creation["kind"] in x["creations"] and not c.enforces(x, creation["kind"]):
                no = no + ["fixtures"]
            if no:
                misses.append(no)
            else:
                left.append((x["id"], maybe))
        if not left:
            bad.update(min(misses, key=len))
        elif len(left) == 1 and not left[0][1]:
            found.add(left[0][0])
        else:
            unsure.update(n for _, maybe in left for n in maybe)
    if len(found) > 1:
        bad.update(varies)
    if bad:
        return "unsupported", sorted(bad)
    if unsure or creation["unknown_keys"]:
        return "unresolved", sorted(unsure)
    return "supported", found.pop()


def payload_path(path, directory, roots, resolve=os.path.realpath):
    """spec: grammar.md "The recorded set" -- the absolute PATH as one relative to DIRECTORY, which holds the payload's
    ROOTS ("app", "app.asar", "app.asar.unpacked"), or None outside them. RESOLVE follows symbolic links and "..", and
    the runtime's gives the names as the disk spells them, and so does the answer. Of two roots that are one directory, the first by name wins."""
    real = resolve(path)
    for r in sorted(roots):
        base = resolve(os.path.join(directory, r)) + "/"
        if real.startswith(base):
            return r + "/" + real[len(base):]
    return None


def _takes_unread(cls, name, app):
    """Whether CLS accepts NAME unresolved, so that a receipt can hold it so."""
    if name == "preload":
        return cls["preload"] is not None and app["session_preloads"] is True
    k = cls["partition"] if name == "partition" else cls["preferences"].get(name)
    return k is not None and meets(k, UNRESOLVED) is True


# spec: grammar.md "The recorded set", rule 7 -- frozen for I = 1
MUST_RECORD = ("partition", "preload", "webviewTag", "sandbox", "contextIsolation", "webSecurity",
               "allowRunningInsecureContent", "nodeIntegration", "nodeIntegrationInSubFrames", "nodeIntegrationInWorker")


def check_app_use(app, name, item=None):
    """spec: grammar.md "The recorded set", rule 1 -- what the runtime does inside a call that the app-wide record NAME
    is about, before the call takes effect. APP has the receipt's records. ITEM is the scheme's whole privilege list,
    or the `type` that registerPreloadScript is given, None where there is none."""
    c.one_of(name, ["remote_package", "scheme_privileges", "session_preloads"], "a use the receipt must record")
    has = app[name]
    if name == "scheme_privileges":
        c.check_privileges(item)
        known = isinstance(has, list) and item in has
    else:
        # the record is about frames only, so it cannot let another type pass
        if name == "session_preloads" and item not in (None, "frame"):
            raise c.ContentError("a session preload of type %r is not available" % (item,))
        # a class with a preload of its own takes an unresolved session preload, so a receipt may hold one
        known = has is True or (name == "session_preloads" and has is UNRESOLVED)
    if not known:
        raise c.ContentError("the receipt does not record %s" % (name if item is None else "%s %r" % (name, item)))


def check_recorded(classes, constraints, preferences, table, version, creation, app, records, relative, decided=(),
                   applied=(), sandboxed=False, observed=None):
    """spec: grammar.md "The recorded set" -- what the runtime does at a creation: the id of the class it falls in, or
    ContentError. CREATION is classify's, as it really is, and APP has the receipt's app-wide records:
    check_app_use has refused any use they lack. RECORDS are the receipt's, {"kind", "values"}, each value {"provenance",
    "value"}, with a partition's name and a preload's payload-relative path. RELATIVE is payload_path for this app's
    payload. DECIDED has the names in CREATION that the table decided, as child and guest give them.
    APPLIED has the switches applied so far, each "name=value", and SANDBOXED is whether the app has called enableSandbox.
    OBSERVED, a set, gets the names that the matching records lack, for an observation."""
    # spec: grammar.md "The recorded set", rule 1 -- the receipt's records, and what the app has done
    app = dict(app)
    if sandboxed:
        app["enable_sandbox"] = True
    if applied and isinstance(app.get("switches"), list):
        marks = [i for i in app["switches"] if not isinstance(i, str)]
        app["switches"] = sorted({i for i in app["switches"] if isinstance(i, str)} | set(applied)) + marks
    outcome, found = classify(classes, constraints, preferences, table, version, creation, app)
    if outcome != "supported":
        raise c.ContentError("this %s is %s: %s" % (creation["kind"], outcome, found))
    cls = [x for x in classes["classes"] if x["id"] == found][0]
    row = version_row(table, version)
    here = {p["name"] for p in row["preferences"]}
    explicit = _explicit(row, {n: v for n, v in creation["preferences"].items() if n in here})
    real = _values(row, explicit, app)
    # spec: grammar.md "Where a value came from" -- what the table fills in, inherits or forces, over an explicit value too
    tables = {n for n in real if n not in explicit or n in decided or not same(real[n], explicit[n])}
    compared = {p["name"]: p["class"] != "inert" for p in preferences["preferences"] if p["name"] != "session"}
    session = real["session"]
    name = real["partition"] if session is None else session.get("partition", UNRESOLVED) if isinstance(
        session, dict) else UNRESOLVED
    if name is not None and not isinstance(name, str):
        raise c.ContentError("this %s's session is from neither fromPartition nor the default one" % creation["kind"])
    real["partition"] = name or ""
    if real["preload"] is not None:
        if real["preload"] is not UNRESOLVED:
            real["preload"] = relative(real["preload"])
        if real["preload"] is None or real["preload"] is UNRESOLVED:
            raise c.ContentError("this %s's preload is not in the app's payload" % creation["kind"])

    def matches(record):
        c.fields(record, ["kind", "values"], "a recorded creation")
        strange = sorted(set(record["values"]) - set(compared))
        if strange:
            raise c.ContentError("a recorded creation has %s" % strange)
        missing = {n for n in real if compared.get(n)} - set(record["values"])
        if missing & set(MUST_RECORD):
            raise c.ContentError("a recorded creation lacks %s" % sorted(missing & set(MUST_RECORD)))
        fit = all([fits(n, r) for n, r in record["values"].items()]) and record["kind"] == creation["kind"]
        if fit and observed is not None:
            observed.update(missing)
        return fit

    def equal(n, a, b):
        # spec: grammar.md "The recorded set", rule 6 -- a disk may give a name decomposed that the receipt has composed
        if n == "preload" and isinstance(a, str) and isinstance(b, str):
            a, b = unicodedata.normalize("NFC", a), unicodedata.normalize("NFC", b)
        return same(a, b)

    def fits(n, r):
        word, of = c.parse_provenance(c.fields(r, ["provenance", "value"], n)["provenance"])
        values = r["value"] if isinstance(r["value"], OneOf) else (r["value"],)
        if word == "enforced" or (word == "default" and of != version) or \
                any((v is UNRESOLVED) != (word == "unresolved") for v in values):
            raise c.ContentError("%s is recorded as %r, %s" % (n, r["value"], r["provenance"]))
        if not compared[n] or n not in real or any(equal(n, v, real[n]) for v in values):
            return True
        if word == "unresolved":
            return _takes_unread(cls, n, app)
        # a later C may correct what the table decides. Not a store or a preload: a session object that the app gives leaves
        # `partition` itself unset, so its store would count as the table's, and would match a record of the default one
        return word == "default" and n in tables and n not in ("partition", "preload")

    if not any([matches(r) for r in records]):
        raise c.ContentError("this %s is not in the receipt's recorded set" % creation["kind"])
    return found


def _acyclic(prefs):
    state = {}

    def visit(name):
        if state.get(name) == 1:
            raise c.ContentError("%s's default depends on itself" % name)
        if name not in state:
            state[name] = 1
            for w in prefs[name]["when"]:
                for k in w["if"]:
                    if k["name"] in prefs:
                        visit(k["name"])
            state[name] = 2
    for name in prefs:
        visit(name)


class _Row:
    """One version's row under validation."""

    def __init__(self, row, source, preferences, constraints):
        c.fields(row, ["after_defaults", "app", "electron", "ignored", "link_open", "preferences", "remote", "webview",
                       "window_open"], "a version's row")
        self.row, self.source, self.w = row, source, "Electron %s" % row["electron"][0][0]
        # spec: defaults-table.md "A version's row" -- a boolean record's name has an underscore and no preference's does
        self.records = {n for n, t in constraints["app"].items() if t == "boolean"}
        self.one_side()
        for p in row["preferences"]:
            c.fields(p, ["default", "name", "null", "source", "types", "when"], "%s's %s" % (self.w, p.get("name")))
        self.prefs = {p["name"]: p for p in row["preferences"]}
        self.names(preferences)
        for p in row["preferences"]:
            self.preference(p)
        self.sandbox()
        _acyclic(self.prefs)
        for s in row["after_defaults"]:
            c.fields(s, ["if", "set", "source"], self.w + "'s after_defaults")
            self.conditions(s["if"], self.w + "'s after_defaults")
            self.sets(s["set"], self.w + "'s after_defaults")
            source(s["source"], self.w + "'s after_defaults")
        # spec: grammar.md "App-wide records" -- app.enableSandbox() is the only one that changes a preference
        if [(s.get("if"), s.get("set")) for s in row["app"]] != [("enable_sandbox", {"sandbox": True})]:
            raise c.ContentError("%s's app is not enable_sandbox turning sandbox on" % self.w)
        for s in row["app"]:
            c.fields(s, ["if", "set", "source"], self.w + "'s app")
            source(s["source"], self.w + "'s app")
        r = c.fields(row["remote"], ["preference", "source"], self.w + "'s remote")
        source(r["source"], self.w + "'s remote")
        if r["preference"] != ("enableRemoteModule" if "enableRemoteModule" in self.prefs else None):
            raise c.ContentError("%s: remote names the wrong preference" % self.w)
        for how in ("link_open", "window_open"):
            self.opened(row[how], "%s's %s" % (self.w, how))
        self.link(row["link_open"], row["window_open"])
        self.webview(row["webview"], self.w + "'s webview")

    def since(self, change):
        return c.version_key(self.row["electron"][0][0]) >= c.version_key(change)

    def one_side(self):
        """Every range of the row is on the same side of each change, so one row can be right about all it covers."""
        for change in CHANGES:
            edge = c.version_key(change)
            for lo, hi in self.row["electron"]:
                if change == "20.0.0" and c.version_key(lo) < edge:
                    if hi is None or c.version_key(hi) > c.version_key(LAST_BEFORE_20):
                        raise c.ContentError("%s is on both sides of %s, or covers %s or later before it" % (
                            self.w, change, LAST_BEFORE_20))
                    continue
                for end in (lo, hi):
                    # spec: grammar.md "The inventory" -- a range that ends at a release covers that release's prereleases
                    if end is not None and c.version_key(end)[:3] == edge[:3] and c.version_key(end) != edge:
                        raise c.ContentError("%s begins or ends at %s, a prerelease of a change" % (self.w, end))
                late = c.version_key(lo) >= edge
                if late is not self.since(change) or (not late and (hi is None or c.version_key(hi) > edge)):
                    raise c.ContentError("%s is on both sides of %s" % (self.w, change))

    def sandbox(self):
        """spec: electron web_contents_preferences.cc IsSandboxed -- Drydock read it: 16.0.0-alpha.1 to 20.0.0-beta.13
        turn the sandbox off for a preload, the page's or its session's; 15.x and 20.0.0 do not (S2)"""
        if not self.since("16.0.0") or self.since("20.0.0"):
            return
        p = self.prefs["sandbox"]
        for w in p["when"]:
            ifs = {k["name"]: k["in"] for k in w["if"]}
            if w["default"] is True and (ifs.get("preload") != [None] or ifs.get("session_preloads") != [False]):
                raise c.ContentError("%s's sandbox is on beside a preload" % self.w)
        if p["default"] is not False:
            raise c.ContentError("%s's sandbox is on by default, whatever preload there is" % self.w)

    def names(self, preferences):
        """Every documented name is a preference or ignored, and none comes or goes inside a range."""
        c.check_set([p["name"] for p in self.row["preferences"]])
        ignored = c.check_set([c.fields(i, ["name", "source"], self.w + "'s ignored")["name"] for i in self.row["ignored"]])
        for i in self.row["ignored"]:
            self.source(i["source"], "%s's ignored %s" % (self.w, i["name"]))
        every = {p["name"] for p in preferences["preferences"]}
        for lo, hi in self.row["electron"]:
            want = {p["name"] for p in preferences["preferences"] if c.in_ranges(p["electron"], lo)}
            if set(self.prefs) != want - set(ignored) or not set(ignored) <= every:
                raise c.ContentError("%s's names are not preferences.json's" % self.w)
            for p in preferences["preferences"]:
                for edge in (e for r in p["electron"] for e in r if e is not None):
                    if c.version_key(lo) < c.version_key(edge) and (
                            hi is None or c.version_key(edge) < c.version_key(hi)):
                        raise c.ContentError("%s: %s comes or goes at %s, inside its range" % (self.w, p["name"], edge))

    def value(self, name, v, what, unset=False):
        """V is one of NAME's types, or null where that means "not set"."""
        p = self.prefs[name]
        if v is None and unset and "boolean" not in p["types"]:
            return
        if not typed(v, p["types"]) or isinstance(v, (float, list, dict)):
            raise c.ContentError("%s: %r is not a value of %s" % (what, v, name))

    def preference(self, p):
        what = "%s's %s" % (self.w, p["name"])
        for t in c.check_set(p["types"]):
            c.one_of(t, TYPES, what + "'s type")
        c.one_of(p["null"], ("false", "unresolved", "unset"), what + "'s null")
        if p["null"] == "false" and "boolean" not in p["types"]:
            raise c.ContentError("%s: null is false only for a boolean" % what)
        if not p["types"]:
            raise c.ContentError("%s has no type" % what)
        self.value(p["name"], p["default"], what, True)
        self.source(p["source"], what)
        c.check_json_set(sorted((k.get("if") for k in p["when"]), key=c.canonical))
        for k in p["when"]:
            c.fields(k, ["default", "if", "source"], what)
            self.conditions(k["if"], what)
            self.value(p["name"], k["default"], what, True)
            self.source(k["source"], what)

    def conditions(self, ks, what):
        if not ks:
            raise c.ContentError("%s has no condition" % what)
        c.check_set([c.fields(k, ["in", "name"], what)["name"] for k in ks])
        for k in ks:
            if k["name"] not in self.prefs and k["name"] not in self.records or not c.check_json_set(k["in"]):
                raise c.ContentError("%s: unknown condition %r" % (what, k))
            for v in k["in"]:
                if k["name"] in self.prefs:
                    self.value(k["name"], v, what, True)
                elif not isinstance(v, bool):
                    raise c.ContentError("%s: %r is not a value of %s" % (what, v, k["name"]))

    def sets(self, s, what):
        if not s:
            raise c.ContentError("%s sets nothing" % what)
        for n, v in s.items():
            if n not in self.prefs:
                raise c.ContentError("%s sets %s, which this version lacks" % (what, n))
            self.value(n, v, what)

    def cited(self, sources, what):
        if not isinstance(sources, list) or not sources:
            raise c.ContentError("%s has no source" % what)
        for s in sources:
            self.source(s, what)

    def inherited(self, inherit, what):
        c.check_set([c.fields(i, ["name", "value"], what)["name"] for i in inherit])
        for i in inherit:
            self.sets({i["name"]: i["value"]}, what)
            if i["value"] is not (i["name"] in STRICT_TRUE):
                raise c.ContentError("%s: a child inherits only the stricter value of %s" % (what, i["name"]))
        if not ALWAYS_INHERITED <= {i["name"] for i in inherit}:
            raise c.ContentError("%s does not inherit %s" % (what, sorted(ALWAYS_INHERITED)))

    def opened(self, o, what):
        c.fields(o, ["base", "features", "handlers", "inherit", "session", "sources"], what)
        c.one_of(o["base"], ("features", "opener"), what)
        c.one_of(o["session"], ("opener", "own"), what)
        self.cited(o["sources"], what)
        if not set(c.check_set(o["features"])) <= set(self.prefs):
            raise c.ContentError("%s lets a page set a name this version lacks" % what)
        for h in o["handlers"]:
            c.one_of(c.fields(h, ["name", "preferences"], what)["name"], ("new-window", "setWindowOpenHandler"), what)
            if not isinstance(h["preferences"], bool):
                raise c.ContentError("%s: whether a hook sets preferences is a boolean" % what)
        # spec: electron v12.2.3 to v21.4.4 -- setWindowOpenHandler runs first, and new-window from openGuestWindow
        if [h["name"] for h in o["handlers"]] not in (["new-window"], ["setWindowOpenHandler"],
                                                      ["setWindowOpenHandler", "new-window"]):
            raise c.ContentError("%s's hooks are not Electron's, in its order" % what)
        if o["inherit"] or what.endswith("window_open"):
            self.inherited(o["inherit"], what)

    def link(self, o, w):
        """A link's window is a new BrowserWindow, or else it is opened as script opens one."""
        what = self.w + "'s link_open"
        if o["session"] == "opener" and any(o[f] != w[f] for f in ("base", "handlers", "inherit")):
            raise c.ContentError("%s has the opener's session, and is not window_open" % what)
        # spec: electron guest-window-manager.ts openGuestWindow -- it stopped using makeWebPreferences at v22.0.0
        if not o["inherit"] and not self.since("22.0.0"):
            raise c.ContentError("%s inherits nothing, which no version before 22.0.0 does" % what)

    def webview(self, o, what):
        c.fields(o, ["attributes", "handlers", "inherit", "partition", "sources"], what)
        self.cited(o["sources"], what)
        # spec: electron guest-view-manager.ts createGuest -- v19.1.0 makes the guest before the hook, v20.0.0 after it
        c.one_of(o["partition"], ("preferences" if self.since("20.0.0") else "attribute",), what + "'s partition")
        if o["handlers"] != ["will-attach-webview"]:
            raise c.ContentError("%s's only hook is will-attach-webview" % what)
        c.check_set([c.fields(a, ["name", "preference", "value"], what)["name"] for a in o["attributes"]])
        # spec: electron web-view-attributes and guest-view-manager, the last release of each major from 4 to 45 -- they
        #       read these attributes and no other, each one while Electron has its preference
        want = {n: x for n, x in GUEST_ATTRIBUTES.items() if x[0] in self.prefs}
        if {a["name"]: (a["preference"], a["value"]) for a in o["attributes"]} != want:
            raise c.ContentError("%s's attributes are not the ones that set a preference" % what)
        self.inherited(o["inherit"], what)


def validate(table, preferences, constraints):
    c.fields(table, ["format", "sources", "stand_in", "versions"], "the defaults table")
    if not same(table["format"], 1) or not isinstance(table["stand_in"], bool) or not table["versions"]:
        raise c.ContentError("not a defaults table of format 1")
    used = set()

    def source(s, what):
        c.fields(s, ["document", "text"], what + "'s source")
        if s["document"] not in table["sources"] or not isinstance(s["text"], str) or not s["text"]:
            raise c.ContentError("%s cites nothing in the table's sources: %r" % (what, s))
        used.add(s["document"])

    for n, s in table["sources"].items():
        c.fields(s, ["sha256", "url"], n)
        c._full(r"[0-9a-f]{64}", s["sha256"], "SHA-256")
        c._full(r"https://\S+", s["url"], "https URL")
    everything = [r for row in table["versions"] for r in row["electron"]]
    ordered = [c.check_ranges(row["electron"]) for row in table["versions"]]
    if ordered != sorted(ordered, key=lambda r: c.version_key(r[0][0])):
        raise c.ContentError("the versions are out of order")
    everything.sort(key=lambda r: c.version_key(r[0]))
    for a, b in zip(everything, everything[1:]):
        if a[1] is None or c.version_key(a[1]) > c.version_key(b[0]):
            raise c.ContentError("two rows cover Electron %s" % b[0])
    for row in table["versions"]:
        _Row(row, source, preferences, constraints)
    if used != set(table["sources"]):
        raise c.ContentError("sources nothing cites: %s" % sorted(set(table["sources"]) - used))
