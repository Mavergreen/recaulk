#!/usr/bin/env python3
# platform: host-agnostic -- python 2.7 too, which is all that 10.9 has of its own
# spec: tests/electron/sdk-declarations.sh -- electron/sdk/include declares WebKit's API for the 10.9 SDK, which has
#       none of it; each declaration is WebKit's own, at the line of the commit that sources.json gives
"""usage: declarations.py check SDK [--pin FILE] [--source DIR | --installed DIR]
       declarations.py record SDK --source DIR --commit HASH --version VERSION
       declarations.py headers SDK
       declarations.py stub SDK
       declarations.py hash SDK NAME

SDK is electron/sdk. check compares include/WebKit/*.h with sources.json, webkit-source, WebKit.tbd and SPI.md. With --pin
it also wants webkit-source's VERSION to be FILE's. With --source it also reads each entry's line in DIR, which holds
WebKit's files at the commit, by their paths. With --installed it compares each public declaration with the headers in
DIR, an installed WebKit.framework's.
record finds each declaration of include/WebKit/*.h in DIR's copies of the headers, and writes sources.json,
webkit-source and WebKit.tbd. headers prints "SHA256 COMMIT PATH" for each file of webkit-source. stub prints WebKit.tbd:
the classes and constants to link against. hash prints a declaration's sha256.

webkit-source: "VERSION=", the release; "COMMIT=", its commit; then "SHA256  PATH" for each file that sources.json cites.

A sources.json entry: "name"; "header", its path in WebKit; "line", where it begins; "commit"; and "sha256", of the
declaration's tokens with one space between them, without comments, availability, Swift's macros and the element types of
collections, which the 10.9 SDK can't express. The tokens of an @optional method begin with "@optional", and those of one
outside an assume-nonnull region with "unaudited". Those of one that a Mac has not got begin with the reason in brackets,
which no declaration here may have: WebKit marks it unavailable on macOS, or a build for 10.9 doesn't compile its block.
"""
import argparse
import collections
import hashlib
import io
import json
import os
import re
import sys

TOKEN = re.compile(r'"(?:\\.|[^"\\\n])*"|@?[A-Za-z_]\w*|\d\w*|\S')
WITH_ARGUMENTS = set("""WK_API_AVAILABLE WK_API_UNAVAILABLE WK_API_DEPRECATED WK_API_DEPRECATED_WITH_REPLACEMENT
    WK_CLASS_AVAILABLE WK_CLASS_DEPRECATED_WITH_REPLACEMENT API_AVAILABLE API_UNAVAILABLE NS_SWIFT_NAME
    NS_SWIFT_ASYNC_NAME WK_SWIFT_ASYNC WK_SWIFT_ASYNC_NAME WK_SWIFT_ASYNC_THROWS_ON_FALSE""".split())
BARE = set("WK_SWIFT_UI_ACTOR NS_SWIFT_UI_ACTOR NS_REFINED_FOR_SWIFT NS_DESIGNATED_INITIALIZER".split())
# spec: AquaWebKitSupport/scripts/legacy-sdk-prelude.h, at the pinned commit -- how the installed headers spell what
#       WebKit's source writes without a macro
SPELLED = {"WK_NULLABLE": ["nullable"], "WK_NULLABLE_PROPERTY": ["nullable", ","], "WK_NONNULL": ["nonnull"],
           "WK_NONNULL_PROPERTY": ["nonnull", ","], "WK_NULL_UNSPECIFIED": ["null_unspecified"],
           "WK_NULL_UNSPECIFIED_PROPERTY": ["null_unspecified", ","],
           "WK_NULL_RESETTABLE_PROPERTY": ["null_resettable", ","], "WK_NULLABLE_RESULT": ["_Nullable"],
           "WK_EXTERN": ["extern"]}
COLLECTIONS = {"WK_ARRAY": "NSArray", "WK_SET": "NSSet", "WK_DICTIONARY": "NSDictionary"}
UNAVAILABLE = set(["WK_API_UNAVAILABLE", "API_UNAVAILABLE"])
# platform: what a build for 10.9 gives the names that WebKit's headers test; None is one that isn't defined. A condition
#           on any other name can't be judged, and a declaration inside it is refused
MACROS = {"TARGET_OS_MAC": 1, "TARGET_OS_OSX": 1, "TARGET_OS_IPHONE": 0, "TARGET_OS_IOS": 0, "TARGET_OS_TV": 0,
          "TARGET_OS_WATCH": 0, "TARGET_OS_VISION": 0, "TARGET_OS_MACCATALYST": 0, "TARGET_OS_SIMULATOR": 0,
          "__MAC_OS_X_VERSION_MIN_REQUIRED": 1090, "__MAC_OS_X_VERSION_MAX_ALLOWED": 1090, "__OBJC__": 1, "__LP64__": 1,
          "__swift__": None, "WK_LEGACY_SDK_COMPATIBILITY": None}
FEATURES = set(["__has_feature(objc_class_property)"])   # clang22 has them
INSTALL_NAME = "/System/Library/Frameworks/WebKit.framework/Versions/A/WebKit"
BEGIN = set(["NS_ASSUME_NONNULL_BEGIN", "WK_ASSUME_NONNULL_BEGIN", "#pragma clang assume_nonnull begin"])
END = set(["NS_ASSUME_NONNULL_END", "WK_ASSUME_NONNULL_END", "#pragma clang assume_nonnull end"])

Declaration = collections.namedtuple("Declaration", "name line text")


def read(path):
    with io.open(path, encoding="utf-8") as f:
        return f.read()


def without_comments(text):
    """The text with each comment blanked, its lines kept. A string is not searched for one."""
    def blank(match):
        found = match.group(0)
        return found if found.startswith('"') else re.sub(r"[^\n]", " ", found)
    return re.sub(r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', blank, text, flags=re.S)


def tokens_of(text):
    """[(token, line)]; a preprocessor line is one token."""
    found = []
    lines = without_comments(text).split("\n")
    i = 0
    while i < len(lines):
        start, line = i, lines[i]
        if line.lstrip().startswith("#"):
            while line.endswith("\\") and i + 1 < len(lines):
                i += 1
                line = line[:-1] + " " + lines[i]
            found.append((" ".join(line.split()), start + 1))
        else:
            found.extend((m.group(0), start + 1) for m in TOKEN.finditer(line))
        i += 1
    return found


def closing(tokens, i, opens="(", closes=")"):
    """The index after the one that closes tokens[i]."""
    depth = 0
    while i < len(tokens):
        depth += {opens: 1, closes: -1}.get(tokens[i][0], 0)
        i += 1
        if depth == 0:
            return i
    raise ValueError("no %s closes line %d" % (closes, tokens[-1][1]))


def holds(condition):
    """What a preprocessor condition is on 10.9: true, false, or None where MACROS can't tell."""
    words = re.findall(r"\w+|&&|\|\||[<>=!]=|\S", condition)

    def either(a, b):
        return True if a or b else None if a is None or b is None else False

    def negated(a):
        return None if a is None else not a

    def value():
        word = words.pop(0)
        if word == "!":
            return negated(value())
        if word == "(":
            inside = any_of()
            words.pop(0)
            return inside
        if word == "defined":
            name = words.pop(0)
            if name == "(":
                name = words.pop(0)
                words.pop(0)
            return MACROS[name] is not None if name in MACROS else None
        if words and words[0] == "(":   # __has_include and its like
            depth, call = 0, word
            while True:
                depth += {"(": 1, ")": -1}.get(words[0], 0)
                call += words.pop(0)
                if depth == 0:
                    return True if call in FEATURES else None
        return int(word) if word.isdigit() else (MACROS[word] or 0) if word in MACROS else None

    def compared():
        left = value()
        if words and words[0] in ("<", ">", "<=", ">=", "==", "!="):
            sign, right = words.pop(0), value()
            if left is None or right is None:
                return None
            return {"<": left < right, ">": left > right, "<=": left <= right, ">=": left >= right,
                    "==": left == right, "!=": left != right}[sign]
        return left

    def all_of():
        result = compared()
        while words and words[0] == "&&":
            words.pop(0)
            result = negated(either(negated(result), negated(compared())))
        return result

    def any_of():
        result = all_of()
        while words and words[0] == "||":
            words.pop(0)
            result = either(result, all_of())
        return result

    try:
        result = any_of()
    except IndexError:
        return None
    return None if words or result is None else bool(result)


def left_out(tokens):
    """For each token, the directive that keeps it from a build for 10.9, or may; "" where none does."""
    out, blocks = [], []   # a block: [its directive, whether it is compiled, whether an earlier branch of it was]
    for token, _ in tokens:
        directive = re.match(r"# ?(ifdef|ifndef|if|elif|else|endif)\b ?(.*)", token)
        if directive:
            word, rest = directive.groups()
            if word in ("if", "ifdef", "ifndef"):
                blocks.append([token, holds({"if": "", "ifdef": "defined ", "ifndef": "!defined "}[word] + rest), False])
            elif not blocks:
                raise ValueError("%s closes nothing" % token)
            elif word == "endif":
                blocks.pop()
            else:
                block = blocks[-1]
                before = True if block[1] or block[2] else None if None in block[1:] else False
                now = holds(rest) if word == "elif" else True
                blocks[-1] = [token + " of " + block[0].split(" of ")[-1],
                              False if before or now is False else None if before is None else now, before]
        out.append(next((block[0] for block in blocks if not block[1]), ""))
    return out


def plain(tokens):
    """Without availability, Swift's macros and element types, and with the installed headers' macros spelled out; and
    the indexes of the tokens that follow a macro saying that macOS hasn't got something."""
    out, unavailable, i = [], set(), 0
    while i < len(tokens):
        token, line = tokens[i]
        follows = tokens[i + 1][0] if i + 1 < len(tokens) else ""
        if token in WITH_ARGUMENTS and follows == "(":
            after = closing(tokens, i + 1)
            if token in UNAVAILABLE and any(t in ("macos", "macosx") for t, _ in tokens[i:after]):
                unavailable.add(len(out))
            i = after
        elif token in COLLECTIONS and follows == "(":
            out.append((COLLECTIONS[token], line))
            i = closing(tokens, i + 1)
        elif token in COLLECTIONS.values() and follows == "<":
            out.append((token, line))
            i = closing(tokens, i + 1, "<", ">")
        else:
            if token not in BARE:
                out.extend((t, line) for t in SPELLED.get(token, [token]))
            i += 1
    return out, unavailable


def selector(words):
    """The selector of a method's tokens, which begin after the type it returns."""
    depth, parts, last = 0, "", ""
    for word in words:
        if word in "([{":
            depth += 1
        elif word in ")]}":
            depth -= 1
        elif depth == 0 and word == ":":
            parts += last + ":"
            last = ""
        elif depth == 0 and word != ";":
            # platform: an argument's name stands between the last ")" and the next word, so only a word before ":" counts
            last = word
    return parts or last


def attributes(words):
    """A property's tokens with its attributes in one order: the installed headers move "nullable" to the front."""
    if words[1] != "(":
        return words
    end = words.index(")")
    return words[:2] + [" , ".join(sorted(a.strip() for a in " ".join(words[2:end]).split(",")))] + words[end:]


def declarations_of(text):
    """(declarations, what else there is), each in the order of the text."""
    tokens, unavailable = plain(tokens_of(text))
    missing = left_out(tokens)
    found, rest = [], []
    owner, optional, audited, i = None, False, False, 0
    ended = 0             # where the last thing before this one ended: a class's own macros stand before its @interface
    owner_lacks = False   # whether the class or protocol is itself unavailable

    def add(name, start, end, words=None, since=None):
        body = " ".join(words or [t for t, _ in tokens[start:end]])
        if tokens[start][0] in ("-", "+", "@property", "extern"):
            body = ("" if audited else "unaudited ") + body
        body = ("@optional " if owner and optional else "") + body
        if owner_lacks or unavailable.intersection(range(start if since is None else since, end)):
            body = "[unavailable on macOS] " + body
        if missing[start]:
            body = "[in %s] " % missing[start] + body
        found.append(Declaration(name, tokens[start][1], body))

    while i < len(tokens):
        token, line = tokens[i]
        start = i
        if token in BEGIN or token in END:
            audited = token in BEGIN
            i += 1
        elif token.startswith("#"):
            rest.append((token, line))
            i += 1
        elif token in ("@class", "@protocol") and (token == "@class" or tokens[i + 2][0] in ",;"):
            while tokens[i][0] != ";":
                i += 1
            i += 1
            ended = i
        elif token in ("@interface", "@protocol"):
            while i < len(tokens) and tokens[i][1] == line:
                i += 1
            owner, optional = tokens[start + 1][0], False
            category = " (%s)" % tokens[start + 3][0] if tokens[start + 2][0] == "(" else ""
            owner_lacks = bool(unavailable.intersection(range(ended, i)))
            add("%s %s%s" % (token, owner, category), start, i, since=ended)
        elif token in ("@optional", "@required"):
            optional = token == "@optional"
            i += 1
        elif token == "@end":
            owner, owner_lacks = None, False
            i += 1
            ended = i
        elif token in ("-", "+", "@property") and owner or token in ("typedef", "extern"):
            while i < len(tokens) and tokens[i][0] != ";":
                i += 1
            i += 1
            ended = i
            words = [t for t, _ in tokens[start:i]]
            if token == "@property":
                add("%s.%s" % (owner, words[-2]), start, i, attributes(words))
            elif token in "-+":
                after = closing(tokens, start + 1)
                add("%s[%s %s]" % (token, owner, selector([t for t, _ in tokens[after:i]])), start, i)
            elif words[1] in ("NS_ENUM", "NS_OPTIONS"):
                add(words[5], start, i)
            elif token == "extern":
                add(words[-2], start, i)
            else:
                rest.append((" ".join(words), line))
        else:
            rest.append((token, line))
            i += 1
    return found, rest


def digest(declaration):
    return hashlib.sha256(declaration.text.encode("utf-8")).hexdigest()


def file_digest(path):
    with io.open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def theirs(declarations, name):
    return " / ".join("line %d: %s" % (d.line, d.text) for d in declarations if d.name == name) or "nothing of that name"


class Check(object):
    def __init__(self, sdk):
        self.failed = False
        self.sdk = sdk
        self.ours = collections.OrderedDict()   # name: (file, declaration)
        include = os.path.join(sdk, "include", "WebKit")
        names = sorted(os.listdir(include)) if os.path.isdir(include) else []
        for name in names:
            if not name.endswith(".h"):
                continue
            found, rest = declarations_of(read(os.path.join(include, name)))
            for what, line in rest:
                if not re.match(r"#import <[\w/.]+>$", what):
                    self.bad("%s:%d: %s: only imports and declarations of WebKit's may be here" % (name, line, what))
            for d in found:
                if d.text.startswith("["):
                    self.bad("%s: %s may not be here: %s" % (name, d.name, d.text))
                if d.name in self.ours:
                    self.bad("%s is declared twice, in %s and %s" % (d.name, self.ours[d.name][0], name))
                self.ours[d.name] = (name, d)
        if not self.ours:
            self.bad("%s declares nothing" % include)

    def bad(self, why):
        print("FAIL: " + why)
        self.failed = True

    def entries(self):
        with io.open(os.path.join(self.sdk, "sources.json"), encoding="utf-8") as f:
            return json.load(f)

    def source_of(self):
        """webkit-source: (version, commit, {path: sha256})."""
        lines = read(os.path.join(self.sdk, "webkit-source")).splitlines()
        if len(lines) < 2 or not lines[0].startswith("VERSION=") or not lines[1].startswith("COMMIT="):
            raise ValueError("webkit-source must begin with VERSION= and COMMIT=")
        files = {}
        for line in lines[2:]:
            if not re.match(r"[0-9a-f]{64}  \w[\w./-]*$", line) or line[66:] in files or ".." in line:
                raise ValueError("webkit-source: %s: not a file's SHA-256 and path, given once" % line)
            files[line[66:]] = line[:64]
        return lines[0][8:], lines[1][7:], files

    def one_release(self, pin):
        version, commit, files = self.source_of()
        entries = self.entries()
        if set(e["commit"] for e in entries) != set([commit]):
            self.bad("webkit-source's COMMIT, %s, is not the commit that sources.json cites" % commit)
        for path in sorted(set(files).symmetric_difference(e["header"] for e in entries)):
            self.bad("%s is in only one of webkit-source and sources.json" % path)
        if pin:
            pinned = re.findall(r"^VERSION=(.*)$", read(pin), flags=re.M)
            if pinned != [version]:
                self.bad("these declarations are WebKit %s's, and %s pins %s: record them again from that release's "
                         "commit (INGREDIENTS.md)" % (version, pin, ", ".join(pinned) or "nothing"))

    def stub(self):
        classes, constants = [], []
        for name, (_, d) in self.ours.items():
            if name.startswith("@interface ") and "(" not in name:
                classes.append(name.split()[1])
            elif re.search(r"(^|unaudited )extern ", d.text):
                constants.append("_" + name)
        return u"\n".join(
            ["--- !tapi-tbd", "tbd-version: 4", "targets: [ x86_64-macos ]", "install-name: '%s'" % INSTALL_NAME,
             "exports:", "  - targets: [ x86_64-macos ]",
             "    symbols:", "      [ " + ",\n        ".join(sorted(constants)) + " ]",
             "    objc-classes:", "      [ " + ",\n        ".join(sorted(classes)) + " ]", "...", ""])

    def stub_is_current(self):
        if read(os.path.join(self.sdk, "WebKit.tbd")) != self.stub():
            self.bad("WebKit.tbd is not what the headers declare; `declarations.py stub` prints that")

    def entry_for_each(self):
        entries, seen = self.entries(), set()
        commits = sorted(set(e["commit"] for e in entries))
        if len(commits) != 1 or not re.match(r"[0-9a-f]{40}$", commits[0]):
            self.bad("sources.json must cite one commit, by its full hash, not %s" % (", ".join(commits) or "none"))
        for e in entries:
            if e["name"] in seen:
                self.bad("sources.json has %s twice" % e["name"])
            seen.add(e["name"])
            if e["name"] not in self.ours:
                self.bad("sources.json has %s, which no header here declares" % e["name"])
            elif digest(self.ours[e["name"]][1]) != e["sha256"]:
                self.bad("%s: %s is not the declaration that sources.json cites; it reads: %s" % (
                    self.ours[e["name"]][0], e["name"], self.ours[e["name"]][1].text))
        for name, (header, _) in self.ours.items():
            if name not in seen:
                self.bad("%s: %s has no entry in sources.json" % (header, name))

    def private(self):
        listed = set()
        for line in read(os.path.join(self.sdk, "SPI.md")).splitlines():
            row = re.match(r"\| `([^`]+)` \|", line)
            if row:
                listed.add(row.group(1))
        for e in self.entries():
            name, header = e["name"], os.path.basename(e["header"])
            if "(" in name:
                continue   # a category's own name; its members are looked up
            if re.match(r"\w+\.\w+$", name):
                getter = re.search(r"getter = (\w+)", self.ours[name][1].text) if name in self.ours else None
                owner, _, prop = name.partition(".")
                name = "-[%s %s]" % (owner, getter.group(1) if getter else prop)
            hidden = header.endswith("Private.h") or header.startswith("_") or re.search(r"(^|[ \[])_", name)
            if hidden and name not in listed:
                self.bad("%s is private, and no row of SPI.md has it" % name)

    def at_commit(self, source):
        read_already, sums = {}, self.source_of()[2]
        for e in self.entries():
            path = os.path.join(source, e["header"])
            if path not in read_already:
                if not os.path.isfile(path):
                    self.bad("%s: not in %s" % (e["header"], source))
                elif file_digest(path) != sums.get(e["header"]):
                    self.bad("%s in %s is not the file whose SHA-256 webkit-source has" % (e["header"], source))
                read_already[path] = declarations_of(read(path))[0] if os.path.isfile(path) else []
            if not any(d.name == e["name"] and d.line == e["line"] and digest(d) == e["sha256"]
                       for d in read_already[path]):
                self.bad("%s:%d at %s is not where WebKit declares %s this way; that file has: %s" % (
                    e["header"], e["line"], e["commit"][:8], e["name"], theirs(read_already[path], e["name"])))

    def as_installed(self, headers):
        """The number compared. Every public header is searched: legacy-sdk-prelude.h goes into WKFoundation.h."""
        theirs, compared = collections.defaultdict(list), 0
        for name in sorted(os.listdir(headers)):
            if name.startswith("WK") and name.endswith(".h"):
                for d in declarations_of(read(os.path.join(headers, name)))[0]:
                    theirs[d.name].append(d.text)
        for e in self.entries():
            if e["header"].endswith("Private.h") or e["name"] not in self.ours:
                continue
            compared += 1
            text = self.ours[e["name"]][1].text
            if text not in theirs[e["name"]]:
                self.bad("%s: ours reads: %s; the installed headers have: %s" % (
                    e["name"], text, " / ".join(theirs[e["name"]]) or "nothing"))
        if not compared:
            self.bad("no public declaration was compared with %s" % headers)
        return compared

    def record(self, source, commit, version):
        """Finds each declaration in the copy of a header of the same name, or in legacy-sdk-prelude.h."""
        files = collections.defaultdict(list)
        for directory, _, names in os.walk(source):
            for name in names:
                if name.endswith(".h"):
                    files[name].append(os.path.join(directory, name))
        entries, cited = [], {}
        for name, (header, ours) in self.ours.items():
            seen = []
            for path in files[header] + files["legacy-sdk-prelude.h"]:
                seen += declarations_of(read(path))[0]
                match = [d for d in declarations_of(read(path))[0] if d.name == name and d.text == ours.text]
                if match:
                    cited[os.path.relpath(path, source)] = file_digest(path)
                    entries.append(collections.OrderedDict([
                        ("name", name), ("header", os.path.relpath(path, source)), ("line", match[0].line),
                        ("commit", commit), ("sha256", digest(ours))]))
                    break
            else:
                self.bad("%s: WebKit does not declare %s this way: %s; it has: %s" % (
                    header, name, ours.text, theirs(seen, name)))
        if not self.failed:
            with io.open(os.path.join(self.sdk, "sources.json"), "w", encoding="utf-8") as f:
                f.write(u"[\n" + u",\n".join(u"  " + u"%s" % json.dumps(e) for e in entries) + u"\n]\n")
            with io.open(os.path.join(self.sdk, "webkit-source"), "w", encoding="utf-8") as f:
                f.write(u"VERSION=%s\nCOMMIT=%s\n" % (version, commit))
                f.write(u"".join(u"%s  %s\n" % (cited[path], path) for path in sorted(cited)))
            with io.open(os.path.join(self.sdk, "WebKit.tbd"), "w", encoding="utf-8") as f:
                f.write(self.stub())


def main():
    parser = argparse.ArgumentParser(usage=__doc__)
    parser.add_argument("command", choices=("check", "record", "headers", "stub", "hash"))
    parser.add_argument("sdk")
    parser.add_argument("name", nargs="?")
    parser.add_argument("--source")
    parser.add_argument("--installed")
    parser.add_argument("--commit")
    parser.add_argument("--version")
    parser.add_argument("--pin")
    a = parser.parse_args()
    check = Check(a.sdk)
    if a.command == "record":
        if not a.source or not a.commit or not a.version:
            parser.error("record needs --source, --commit and --version")
        check.record(a.source, a.commit, a.version)
    elif a.command == "headers":
        _, commit, files = check.source_of()
        for path in sorted(files):
            print("%s %s %s" % (files[path], commit, path))
    elif a.command == "stub":
        sys.stdout.write(check.stub())
    elif a.command == "hash":
        print(digest(check.ours[a.name][1]))
    else:
        check.entry_for_each()
        check.one_release(a.pin)
        check.stub_is_current()
        check.private()
        if a.source:
            check.at_commit(a.source)
        compared = check.as_installed(a.installed) if a.installed else 0
        if not check.failed:
            print("%d declarations agree with sources.json%s%s" % (
                len(check.ours), " and WebKit's source at its commit" if a.source else "",
                "; %d of them with the installed headers" % compared if a.installed else ""))
    return 1 if check.failed else 0


if __name__ == "__main__":
    sys.exit(main())
