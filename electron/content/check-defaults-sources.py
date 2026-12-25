#!/usr/bin/env python3
# platform: host-agnostic -- python3 and its standard library, with the network
# spec: electron/content/defaults-table.md "Sources" -- each source the table cites has its digest, and holds the text
#       each row quotes from it
"""usage: check-defaults-sources.py ELECTRON-API-DIR

ELECTRON-API-DIR is fetch-electron-api.sh's OUTDIR; an electron-api.json is read from there and not fetched again.
"""
import hashlib
import json
import os
import re
import sys
import urllib.request

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import contentlib as c  # noqa: E402


def cited(node):
    if isinstance(node, dict):
        if set(node) == {"document", "text"}:
            yield node["document"], node["text"]
        for v in node.values():
            yield from cited(v)
    elif isinstance(node, list):
        for v in node:
            yield from cited(v)


JSON_TYPES = {"boolean": "boolean", "integer": "number", "number": "number", "string": "string"}


def types(doc):
    """{name: its documented types} for webPreferences, in the table's words."""
    props = [x["properties"] for x in doc if x["name"] == "WebPreferences"]
    if not props:
        window = [x for x in doc if x["name"] == "BrowserWindow"][0]["constructorMethod"]["parameters"][0]["properties"]
        props = [q["properties"] for q in window if q["name"] == "webPreferences"]
    out = {}
    for p in props[0]:
        out[p["name"]] = sorted({"list" if t.get("collection") else JSON_TYPES.get(t["type"].lower(), "object")
                                 for t in (p["type"] if isinstance(p["type"], list) else [p])})
    return out


def main(directory):
    table = c.load("defaults-table.json")
    text = {}
    for name, s in table["sources"].items():
        m = re.match(r"electron-api\.json@v(.*)\Z", name)
        if m:
            with open(os.path.join(directory, m[1] + ".json"), "rb") as f:
                data = f.read()
        else:
            data = urllib.request.urlopen(s["url"], timeout=60).read()
        if hashlib.sha256(data).hexdigest() != s["sha256"]:
            raise c.ContentError("%s is not the file %s names" % (s["url"], name))
        text[name] = data.decode("utf-8")
    quotes = set(cited(table["versions"]))
    for name, quote in sorted(quotes):
        if name.startswith("electron-api.json@"):
            quote = json.dumps(quote, ensure_ascii=False)[1:-1]
        if quote not in text[name]:
            raise c.ContentError("%s does not hold %r" % (name, quote))
    # spec: defaults-table.md "A version's row" -- the source reads no ignored name, and the types are the documented ones
    for row in table["versions"]:
        v = row["electron"][0][0]
        read = text["web_contents_preferences.cc@v" + v]
        for i in row["ignored"]:
            constant = "options::k" + i["name"][0].upper() + i["name"][1:]
            if '"%s"' % i["name"] in read or re.search(re.escape(constant) + r"\b", read):
                raise c.ContentError("Electron %s reads %s" % (v, i["name"]))
        with open(os.path.join(directory, v + ".json"), "rb") as f:
            documented = types(json.loads(f.read().decode("utf-8")))
        for p in row["preferences"]:
            if p["types"] != documented[p["name"]]:
                raise c.ContentError("Electron %s documents %s as %s" % (v, p["name"], documented[p["name"]]))
    print("check-defaults-sources: %d quotes found in %d sources" % (len(quotes), len(text)))


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (c.ContentError, OSError) as e:
        sys.exit("check-defaults-sources: %s" % e)
