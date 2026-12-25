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
    print("check-defaults-sources: %d quotes found in %d sources" % (len(quotes), len(text)))


if __name__ == "__main__":
    try:
        main(*sys.argv[1:])
    except (c.ContentError, OSError) as e:
        sys.exit("check-defaults-sources: %s" % e)
