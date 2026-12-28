#!/usr/bin/env python3
# platform: host-agnostic
# spec: electron/tests/unit/outside.m -- what the host calls that shows, starts or changes something outside a test is stood in for
#       there, or is in outside.txt with a reason. So is all that can't: a call that is in neither fails, whatever it does.
#       Looked at: each C function, each class, and each message that AppKit's headers have, or those of Foundation's that ACTS
#       names. Not looked at: a message that a class of Foundation's that isn't in ACTS has too (setObject:forKey:), so whoever lists
#       a class in outside.txt has to think of those; and WebKit's, which are about a page, and a page is a test's own.
#       Each test program that links the host has to call standInForOutside too, itself or by a function of another file here that does.
#       A name that is looked up at run time has to be a literal, or outside.txt has its "lookup".
#       Include the constructor linked into the test core.
#   usage: outside.py NM SDK OUTSIDE.txt OUTSIDE.o SOURCES OBJECT...     prints "KIND NAME: WHERE" for each that is in neither
#          NM: llvm-nm. SOURCES: the directory of the host's sources, for the names that are looked up at run time
import glob
import os
import re
import struct
import subprocess
import sys

ACTS = """NSAppleEventManager NSAppleScript NSConnection NSDistributedNotificationCenter NSFileHandle NSFileManager
 NSHTTPCookieStorage NSProcessInfo NSTask NSURLCache NSURLConnection NSURLCredentialStorage NSURLDownload NSURLSession
 NSUbiquitousKeyValueStore NSUserDefaults NSUserNotification NSUserScriptTask NSXPCConnection""".split()
# What acts, though a class that only holds a value has it too
ACTS_ANYWHERE = """archiveRootObject:toFile: setResourceValue:forKey:error: setResourceValues:error: setValue:forKey: setValue:forKeyPath:
 setValuesForKeysWithDictionary: writeData:""".split()
FRAMEWORKS = "/System/Library/Frameworks/%s.framework/Headers/%s.h"


def symbols(nm, name, *options):
    out = subprocess.run([nm, *options, name], stdout=subprocess.PIPE, universal_newlines=True, check=True).stdout
    return {line.split()[-1].split("$DARWIN")[0].split("$INODE")[0] for line in out.splitlines() if line.strip()}


def messages(name):
    """The selectors that an object file sends or names, by its __objc_selrefs. A protocol's or its own methods aren't there."""
    with open(name, "rb") as f:
        data = f.read()
    sections, table = [], None
    at = 32
    for _ in range(struct.unpack_from("<I", data, 16)[0]):
        command, size = struct.unpack_from("<II", data, at)
        if command == 0x19:                                     # LC_SEGMENT_64
            for i in range(struct.unpack_from("<I", data, at + 64)[0]):
                start = at + 72 + 80 * i
                sections.append((data[start:start + 16].rstrip(b"\0"),) + struct.unpack_from("<QQIIII", data, start + 32))
        elif command == 2:                                      # LC_SYMTAB
            table = struct.unpack_from("<I", data, at + 8)[0]
        at += size

    def text(address):
        for _, start, size, offset, _, _, _ in sections:
            if start <= address < start + size:
                begin = offset + address - start
                return data[begin:data.index(b"\0", begin)].decode("ascii")
        raise ValueError("%s: no selector at %d" % (name, address))
    found = set()
    for section, start, size, offset, _, relocations, count in sections:
        if section != b"__objc_selrefs":
            continue
        if count != size // 8:
            raise ValueError("%s: %d selectors, %d relocations" % (name, size // 8, count))
        for i in range(count):
            where, what = struct.unpack_from("<iI", data, relocations + 8 * i)
            address = struct.unpack_from("<Q", data, offset + where)[0]
            if what >> 27 & 1:
                address += struct.unpack_from("<Q", data, table + 16 * (what & 0xffffff) + 8)[0]
            found.add(text(address))
    return found


def code(name):
    """A source without its comments."""
    with open(name) as f:
        return re.sub(r'("(?:\\.|[^"\\\n])*"|\'(?:\\.|[^\'\\\n])+\')|//[^\n]*|/\*.*?\*/', lambda m: m.group(1) or " ", f.read(), flags=re.S)


def classes(header):
    """Those that it declares, and not the ones that it only adds to."""
    with open(header, encoding="latin-1") as f:
        return set(re.findall(r"^\s*@interface\s+(\w+)\s*(?:<[^>]*>\s*)?:", f.read(), re.M))


def declared(headers):
    found = set()
    for name in headers:
        with open(name, encoding="latin-1") as f:
            text = re.sub(r"/\*.*?\*/|//[^\n]*|^\s*#[^\n]*", "", f.read(), flags=re.S | re.M)
        for method in re.findall(r"^\s*[-+]\s*(\(.*?);", text, re.M | re.S):
            while re.search(r"\([^()]*\)", method):
                method = re.sub(r"\([^()]*\)", " ", method)
            words = re.findall(r"(\w*)\s*:", method)
            found.add("".join(w + ":" for w in words) if words else method.split()[0])
        for property in re.findall(r"@property\s*(?:\([^)]*\))?([^;]*);", text):
            property = re.findall(r"\w+", re.sub(r"\b(NS_|AVAILABLE|DEPRECATED).*", "", property, flags=re.S))[-1]
            found |= {property, "set%s%s:" % (property[0].upper(), property[1:])}
    return found


def reasons(name):
    """outside.txt's names by kind."""
    kinds = {"program": set(), "function": set(), "class": set(), "message": set(), "lookup": set()}
    kind = None
    with open(name) as f:
        for line in f:
            line = line.split("#")[0].rstrip()
            head = re.match(r"(program|function|class|message|lookup): (.{10,})$", line)
            if head:
                kind = head.group(1)
            elif line and (not line.startswith("  ") or not kind):
                raise ValueError("outside.txt: %s" % line)
            elif line:
                kinds[kind] |= set(line.split())
    return kinds


def main(nm, sdk, excused, stands_in, sources, *objects):
    excuse = reasons(excused)
    defined = set()
    for each in objects:
        defined |= symbols(nm, each, "--defined-only")
    fakes = {"program": set(), "function": {s[1:] for s in symbols(nm, stands_in, "--defined-only")}, "class": set(), "message": set(), "lookup": set()}
    with open(os.path.join(os.path.dirname(excused), "outside.m")) as f:
        table = re.search(r"kStandIns\[\] = \{(.*?)\n\};", f.read(), re.S).group(1)
    fakes["message"] = set(re.findall(r'"([\w:]+)"', re.sub(r'\{"(?:\+?\w+|\*)", \{', "", table)))
    foundation = {h for h in glob.glob(sdk + FRAMEWORKS % ("Foundation", "*"))}
    acting = {sdk + FRAMEWORKS % ("Foundation", c) for c in ACTS}
    missing = [h for h in acting if h not in foundation]
    appkit = glob.glob(sdk + FRAMEWORKS % ("AppKit", "*"))
    if missing or len(appkit) < 100:
        raise ValueError("headers of this SDK: %s, %d of AppKit" % (missing, len(appkit)))
    # A header of a class that the host never names hides nothing: NSURLHandle's writeData: isn't what is sent here
    named = {s[len("_OBJC_CLASS_$_"):] for each in objects for s in symbols(nm, each, "-u") if s.startswith("_OBJC_CLASS_$_")}
    plain = declared(h for h in foundation - acting if not classes(h) or classes(h) & named)
    candidates = (declared(appkit) | declared(acting)) - plain | {m for m in plain if m.startswith("writeTo")} | set(ACTS_ANYWHERE)
    used = {}
    here = os.path.dirname(excused)
    texts = {each: code(each) for each in glob.glob(os.path.join(here, "*.m")) + glob.glob(os.path.join(here, "../loader/*.m")) + [os.path.join(sources, "main.m")]}
    takers = {"standInForOutside"}
    for text in texts.values():
        takers |= {name for name, body in re.findall(r"^(?!static)\w[^\n;=]*?\b(\w+)\([^\n;]*\) \{\n(.*?)^\}", text, re.M | re.S)
                   if name != "main" and re.search(r"\bstandInForOutside\(", body)}
    for each, text in texts.items():
        if re.search(r"^int main\(|^__attribute__\(\(constructor\)\)", text, re.M) and not re.search(r"\b(%s)\(" % "|".join(takers), text):
            used[("program", os.path.basename(each)[:-2])] = {"it has no standInForOutside"}
    for each in objects:
        where = os.path.basename(each)[:-2]
        for name in symbols(nm, each, "-u") - defined:
            part = re.match(r"_OBJC_(?:META)?CLASS_\$_(.*)", name)
            if part:
                used.setdefault(("class", part.group(1)), set()).add(where)
            elif not name.startswith("_OBJC_EHTYPE"):
                used.setdefault(("function", name[1:]), set()).add(where)
        for name in messages(each) & candidates:
            used.setdefault(("message", name), set()).add(where)
        source = os.path.join(sources, where + ".m")
        if os.path.exists(source):
            text = code(source)
            for kind, name in re.findall(r'\bNS(Class|Selector)FromString\(\s*@"([^"]+)"\s*\)', text):
                kind = "class" if kind == "Class" else "message"
                if kind == "class" or name in candidates:
                    used.setdefault((kind, name), set()).add(where)
            for rest in re.findall(r'\bNS(?:Class|Selector)FromString\b(?!\(\s*@"[^"]+"\s*\))([^\n]*)', text):
                depth, end = 0, 0
                for end, c in enumerate(rest):
                    depth += (c == "(") - (c == ")")
                    if depth == 0:
                        break
                used.setdefault(("lookup", where + re.sub(r"\s", "", rest[:end + 1])), set()).add(where)
    bad = ["%s %s: %s" % (kind, name, " ".join(sorted(where))) for (kind, name), where in used.items()
           if name not in fakes[kind] and name not in excuse[kind]]
    for kind in excuse:
        both = sorted(excuse[kind] & fakes[kind])
        bad += ["%s %s: it is stood in for, so outside.txt needn't excuse it" % (kind, n) for n in both]
    print("\n".join(sorted(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
