#!/usr/bin/env python3
# platform: host-agnostic -- python3 stdlib only.
# spec: src/objc/providers.json (schema 2) and sdk-metadata/recipes.json -- finds, in the text a recipe's
#       replacements add to a header, each declaration Recaulk provides at run time, keyed by the class that
#       really encloses it: a protocol's method of the same selector is not the class's.
# usage: imported by the gate's tools; load_provided(PROVIDERS_JSON), locate(HEADER_TEXT, RECIPE, PROVIDED),
#        gate(HEADER_TEXT, RECIPE, PROVIDED); as a tool: objc-provider-gate.py --sdk SDK --providers PROVIDERS_JSON
#        --recipes RECIPES_JSON --ids ID... [--generated GENERATED_JSON...]; objc-provider-gate.py --audit ... (below)
import argparse, json, os, re, sys

# spec: build/gen-swift-foundation-recipes.py -- the tool's messages are prefixed with its name; library code raises,
#       only main() turns it into one stderr line and exit 1
class GateError(Exception):
    pass


def fail(msg):
    raise GateError(msg)


# spec: src/objc/providers.json -- legacy_providers carry class/method_kind/selector, providers[] carry
#       class or classes plus methods[{kind, selector}]; each names its activation_root
def load_provided(providers_json):
    """{(class, kind, selector): activation_root}"""
    with open(providers_json) as f:
        d = json.load(f)
    out = {}
    for p in d.get('legacy_providers', []):
        out[(p['class'], p['method_kind'], p['selector'])] = p['activation_root']
    for p in d.get('providers', []):
        # spec: src/objc/providers.json -- an own-absent group (the accessibility bridge) names no class: it adds
        #       methods the 10.9 classes already declare, to whichever classes its table lists, so no recipe
        #       declares them and none is gated
        if 'classes' not in p and 'class' not in p:
            continue
        for cls in p['classes'] if 'classes' in p else [p['class']]:
            for m in p['methods']:
                out[(cls, m['kind'], m['selector'])] = p['activation_root']
    return out


# spec: src/objc/providers.json -- roots are __recaulk_objc_activate (the main group) or
#       __recaulk_objc_activate_<group>
def group_of(root):
    rest = root[len('__recaulk_objc_activate'):] if root.startswith('__recaulk_objc_activate') else root
    return rest.lstrip('_') or 'main'


# spec: Objective-C -- a protocol's definition opens a block (its line may go on with macros, NS_SWIFT_NAME(x) or an
#       attribute, after the <...>); a forward declaration (@protocol P; or @protocol P, Q;) does not
BLOCK = re.compile(r'^[ \t]*@(?:interface\s+(\w+)\s*(?:\(\s*\w*\s*\))?|protocol\s+(\w+)\s*(?:<[^>]*>)?[^;\n]*$|end\b)',
                   re.M)
# spec: Apple's availability markers -- the availability attribute, [__]API_AVAILABLE/DEPRECATED/UNAVAILABLE, the
#       NS_AVAILABLE*, NS_DEPRECATED*, NS_CLASS_AVAILABLE* forms and the older __OSX_/__IOS_AVAILABLE*,
#       AVAILABLE_MAC_OS_X_VERSION_*, DEPRECATED_ATTRIBUTE, DEPRECATED_IN_MAC_OS_X_VERSION_* spellings; no other attribute or macro changes what a
#       declaration means to a deployment target
MARKER = (r'\b(?:__)?API_(?:AVAILABLE|DEPRECATED|UNAVAILABLE)\w*|\bNS_(?:CLASS_)?(?:AVAILABLE|DEPRECATED)\w*'
          r'|\b__(?:OSX|IOS)_AVAILABLE\w*|\bAVAILABLE_MAC_OS_X_VERSION_\w*'
          r'|\bDEPRECATED_(?:ATTRIBUTE|IN_MAC_OS_X_VERSION_\w*)')
# spec: strip_macros removes every marker MARKER recognizes, plus other NS_/API_ macros and
#       __attribute__, so a marker never reaches a property's name; a gate macro is one of them
STRIP = re.compile(r'__attribute__|\b__RECAULK_OBJC_GATE_\w+|\b(?:NS|API)_[A-Z_]+|' + MARKER)


# spec: C -- a comment is not code; its characters become spaces (newlines kept) so offsets stay those of the text.
#       It does not skip string literals: a "/*" or "//" inside one would be taken for a comment.
def strip_comments(t):
    return re.sub(r'/\*.*?\*/|//[^\n]*', lambda m: re.sub(r'[^\n]', ' ', m.group(0)), t, flags=re.S)


# spec: tools/recaulk-materialize (src/materialize/apply.c) -- every replacement's old text occurs exactly once in
#       the pristine header, replacements do not overlap, and all apply to the pristine text at once
def apply(header, recipe):
    """(result, [(start, end) of each replacement's new text in result, by index])"""
    eds = []
    for k, r in enumerate(recipe['replacements']):
        old = r['old']
        n = header.count(old)
        if n != 1:
            fail('%s replacements[%d]: its old text occurs %d times (needs exactly once)' % (recipe['id'], k, n))
        at = header.index(old)
        eds.append((at, at + len(old), k, r['new']))
    eds.sort()
    for a, b in zip(eds, eds[1:]):
        if b[0] < a[1]:
            fail('%s: replacements[%d] and replacements[%d] overlap' % (recipe['id'], a[2], b[2]))
    out, spans, pos, length = [], {}, 0, 0
    for s, e, k, new in eds:
        out.append(header[pos:s])
        length += s - pos
        spans[k] = (length, length + len(new))
        out.append(new)
        length += len(new)
        pos = e
    out.append(header[pos:])
    return ''.join(out), [spans[k] for k in range(len(eds))]


def blocks(text):
    """[(start, end, name)] of each @interface/@protocol ... @end"""
    found, open_ = [], None
    for m in BLOCK.finditer(text):
        if m.group(0).lstrip().startswith('@end'):
            if open_:
                found.append((open_[0], m.end(), open_[1]))
                open_ = None
        elif m.group(1) or m.group(2):
            open_ = (m.start(), m.group(1) or m.group(2))
    return found


def skip_parens(s, i):
    """index just past the balanced (...) opening at s[i]"""
    depth = 0
    while i < len(s):
        depth += (s[i] == '(') - (s[i] == ')')
        i += 1
        if not depth:
            return i
    return i


def strip_macros(s):
    """s without __attribute__((...)) and NS_/API_ macros, with their arguments"""
    out, i = [], 0
    for m in STRIP.finditer(s):
        if m.start() < i:
            continue
        out.append(s[i:m.start()])
        i = m.end()
        k = re.compile(r'\s*\(').match(s, i)
        if k:
            i = skip_parens(s, k.end() - 1)
    out.append(s[i:])
    return ''.join(out)


# spec: Objective-C method declarations -- the selector is the keyword parts joined; a property's is its getter
#       (getter=X, else its name), and unless readonly it also provides its setter (setter=Y:, else set<Name>:);
#       a block or function-pointer property is named inside its (^name) / (*name)
def selectors_of(decl):
    """[(kind, selector)] one declaration statement provides"""
    d = decl.strip()
    if d.startswith('@property'):
        rest = d[len('@property'):].lstrip()
        kind, attrs = '-', ''
        if rest.startswith('('):
            end = skip_parens(rest, 0)
            attrs, rest = rest[1:end - 1], rest[end:]
            kind = '+' if re.search(r'\bclass\b', attrs) else '-'
        rest = strip_macros(rest).rstrip().rstrip(';')
        m = re.search(r'\(\s*[\^*]\s*(\w+)\s*\)', rest)
        names = [m.group(1)] if m else re.findall(r'\w+', rest)
        if not names:
            return []
        name = names[-1]
        getter = re.search(r'\bgetter\s*=\s*(\w+)', attrs)
        setter = re.search(r'\bsetter\s*=\s*(\w+:)', attrs)
        out = [(kind, getter.group(1) if getter else name)]
        if setter:
            out.append((kind, setter.group(1)))
        elif not re.search(r'\breadonly\b', attrs):
            out.append((kind, 'set%s%s:' % (name[0].upper(), name[1:])))
        return out
    if d[:1] in '-+':
        kind, i = d[0], 1
        while d[i:i + 1].isspace():
            i += 1
        if d[i:i + 1] == '(':
            i = skip_parens(d, i)
        parts = []
        while True:
            m = re.compile(r'\s*(\w+)(\s*:)?').match(d, i)
            if not m:
                break
            if not m.group(2):
                if not parts:
                    parts.append(m.group(1))
                break
            parts.append(m.group(1) + ':')
            i = m.end()
            while d[i:i + 1].isspace():
                i += 1
            if d[i:i + 1] == '(':
                i = skip_parens(d, i)
            m2 = re.compile(r'\s*\w+').match(d, i)
            if not m2:
                break
            i = m2.end()
        return [(kind, ''.join(parts))] if parts else []
    return []


def statements(text, base):
    """(offset in result, line index in text, statement) for each +/-/@property statement of text"""
    pos = 0
    while pos < len(text):
        nl = text.find('\n', pos)
        end = len(text) if nl < 0 else nl + 1
        if re.match(r'\s*(?:[-+]\s*\(|@property\b)', text[pos:end]):
            semi = text.find(';', pos)
            semi = len(text) - 1 if semi < 0 else semi
            yield base + pos, text.count('\n', 0, pos), text[pos:semi + 1]
            end = max(end, semi + 1)
        pos = end


# spec: the gate's design -- Decl = (rep_index, line_in_new (0-based), cls, kind, selector, root, plain);
#       plain is False only when the statement or its enclosing @interface/@protocol is post109_marked/block_marked
#       (the audit's one definition of marked: introduced at 10.10 or later, or unavailable on macOS). A statement
#       that also occurs, by its words, in the replacement's old text is retained, not added.
def locate(header_text, recipe, provided):
    """Decls, in replacement order, for each provided declaration the recipe's replacements add"""
    result, spans = apply(header_text, recipe)
    result = strip_comments(result)
    bl = blocks(result)
    decls = []
    for k, (s, e) in enumerate(spans):
        old = strip_comments(recipe['replacements'][k]['old'])
        kept = {' '.join(st.split()) for _, _, st in statements(old, 0)}
        for off, line, stmt in statements(result[s:e], s):
            enc = [b for b in bl if b[0] <= off < b[1]]
            if not enc or ' '.join(stmt.split()) in kept:
                continue
            for kind, sel in selectors_of(stmt):
                key = (enc[-1][2], kind, sel)
                if key in provided:
                    marked = post109_marked(stmt) or block_marked(result, enc[-1][0])
                    decls.append((k, line, key[0], kind, sel, provided[key], not marked))
    return decls


GATE_WORD = '__RECAULK_OBJC_GATE_'


# spec: the design's "Gating a declaration" and "Referencing the roots" -- every macro definition sits under #ifndef or
#       the root's own per-translation-unit guard, so two headers carrying one group's prelude redefine nothing,
#       even under -Wall -Werror; the -u symbol has one more leading underscore than the C root (the Mach-O name);
#       the root reference is never emitted for Swift, whose overlays carry the providers; the extern has C
#       linkage under __cplusplus (platform: Objective-C++ -- else the undefined symbol is C++-mangled and the
#       -u symbol never matches)
def prelude(group, root):
    return (
        '#ifndef __RECAULK_OBJC_GATE_{g}\n'
        '#if !defined(RECAULK_OBJC_PROVIDER_{g}) && !defined(RECAULK_OBJC_PROVIDERS)\n'
        '#define __RECAULK_OBJC_GATE_{g} __attribute__((unavailable( \\\n'
        '  "Recaulk provides this on 10.9 in librecaulk-objc.a: define RECAULK_OBJC_PROVIDER_{g} and link " \\\n'
        '  "librecaulk-objc.a with -Wl,-u,_{r}")))\n'
        '#else\n'
        '#define __RECAULK_OBJC_GATE_{g}\n'
        '#endif\n'
        '#endif\n'
        '#if (defined(RECAULK_OBJC_PROVIDER_{g}) || defined(RECAULK_OBJC_PROVIDERS)) && '
        '!defined(__RECAULK_OBJC_ROOT_{g}) && !defined(__swift__)\n'
        '#define __RECAULK_OBJC_ROOT_{g}\n'
        '#ifdef __cplusplus\n'
        'extern "C" {{\n'
        '#endif\n'
        'extern void {r}(void);\n'
        '#ifdef __cplusplus\n'
        '}}\n'
        '#endif\n'
        'static void (*const __recaulk_objc_root_{g})(void) __attribute__((used)) = {r};\n'
        '#endif\n').format(g=group, r=root)


# spec: the design's "Gating a declaration" -- only plain declarations, as locate reports them, get the gate, once
#       per declaration line (a readwrite property is a getter and a setter on one line); the macro goes before the
#       statement's semicolon; the groups' preludes ride on the earliest replacement, widened back over the
#       @interface/@protocol line when it starts inside one (an extern is not valid there). Idempotent: a gated
#       statement and a present prelude are left alone. Returns the recipe itself when nothing changes.
def gate(header_text, recipe, provided):
    """recipe with each plain provided declaration gated, and the preludes its groups need"""
    todo, roots = {}, {}
    for k, line, _, _, _, root, plain in locate(header_text, recipe, provided):
        if plain:
            todo.setdefault(k, {})[line] = group_of(root)
            roots[group_of(root)] = root
    reps = [dict(r) for r in recipe['replacements']]
    # the groups every gated statement needs, whether gated now or already: a recipe gated by hand, or whose prelude
    # was lost, still gets its prelude
    gated = set(roots)
    changed = False
    for k, lines in todo.items():
        new = reps[k]['new']
        found = {line: (off, stmt) for off, line, stmt in statements(strip_comments(new), 0)}
        for line in sorted(lines, key=lambda l: -found[l][0]):
            off, stmt = found[line]
            if GATE_WORD in stmt:
                continue
            if not stmt.endswith(';'):
                fail('%s replacements[%d]: the statement on line %d has no semicolon' % (recipe['id'], k, line))
            end = off + len(stmt) - 1
            at = end
            while new[at - 1].isspace():
                at -= 1
            new = '%s %s%s%s' % (new[:at], GATE_WORD, lines[line], new[end:])
            changed = True
        reps[k]['new'] = new
    present = ''.join(r['new'] for r in reps)
    need = [g for g in sorted(gated) if prelude(g, roots[g]) not in present]
    changed = changed or bool(need)
    if need:
        # the earliest replacement precedes every added declaration; when it starts inside a block, its old text is
        # widened back to the block's first line so the roots land before the @interface, not in it
        at, k = min((header_text.index(r['old']), k) for k, r in enumerate(reps))
        inside = [b for b in blocks(strip_comments(header_text)) if b[0] < at < b[1]]
        head = header_text[inside[-1][0]:at] if inside else ''
        # spec: C -- the prelude's extern and #defines belong at file scope: not in a brace body (an enum), and any
        #       conditional open where they land must stay open through the last gated declaration (an include
        #       guard or #if __OBJC2__ is fine; an #else, #elif or #endif that ends it first is not)
        ins = at - len(head)
        before = strip_comments(header_text[:ins])
        if sum(before.count(c) * d for c, d in (('{', 1), ('}', -1))) != 0:
            fail('%s: the roots would land inside a brace body, not at file scope' % recipe['id'])
        last = max(header_text.index(reps[j]['old']) + len(reps[j]['old']) for j in todo)
        rel = 0
        for ln in strip_comments(header_text[ins:last]).split('\n'):
            m = re.match(r'\s*#\s*(if|else|elif|endif)', ln)
            if not m:
                continue
            if m.group(1) == 'if':
                rel += 1
            elif rel == 0:
                fail('%s: the roots would land in a conditional that #%s ends before the last gated declaration'
                     % (recipe['id'], m.group(1)))
            elif m.group(1) == 'endif':
                rel -= 1
        reps[k] = {'old': head + reps[k]['old'], 'new': ''.join(prelude(g, roots[g]) for g in need) + head + reps[k]['new']}
    return dict(recipe, replacements=reps) if changed else recipe


VID = re.compile(r'^(.*)-v(\d+)$')

# spec: the design's "Audit" -- the raw 10.9 SDK's own declarations, read from every header of the frameworks a
#       recipe touches plus Foundation's, AppKit's and objc's: per class, its @interface and categories' selectors,
#       its superclass and the protocols it adopts; per protocol, its @required selectors and the protocols it
#       adopts. Conservative: a class, superclass or protocol not found here declares nothing, and a protocol's
#       @optional methods are the protocol's own (a recipe retyping one is not adding it) but not an adopting
#       class's, so the audit sees more declarations as new, never fewer.
DECL_RE = re.compile(r'[ \t]*@(interface|protocol)\s+(\w+)\s*(?:<([^>]*)>)?\s*(\(\s*\w*\s*\))?\s*'
                     r'(?::\s*(\w+)\s*(?:<([^>]*)>)?)?\s*(?:<([^>]*)>)?')


# spec: Objective-C -- @interface C<TypeParams> (Category) : Super<TypeArgs> <Protocols>, and
#       @protocol P <Protocols>: a class's lightweight-generic parameters (and its superclass's type arguments,
#       which name only those parameters, a class, or a pointer type such as NSString *) are not protocols; a root
#       class (no superclass, no category) takes its protocols straight after its name, as NSObject <NSObject> does
class Head:
    def __init__(self, m, is_class=None):
        kind, self.name, first, cat, self.sup, after_sup, last = m.groups()
        self.kind, self.end = kind, m.end()
        words = lambda t: re.findall(r'\w+', t or '')
        params = set(words(first)) - {'__covariant', '__contravariant'}
        if kind == 'protocol' or not (cat or self.sup):
            protos = words(first) + words(last)
        elif after_sup is not None and last is None and not (
                '*' in after_sup or params and set(words(after_sup)) <= params
                or is_class and any(is_class(w) for w in words(after_sup))):
            protos = words(after_sup)
        else:
            protos = words(last)
        self.protos = protos


def decl(text, at, is_class=None):
    m = DECL_RE.match(text, at)
    return Head(m, is_class) if m else None


class Sdk:
    def __init__(self, sdk, headers):
        self.sel, self.opt, self.sup, self.adopts, self.mark = {}, {}, {}, {}, set()
        # spec: the design's "Audit" -- the superclasses a recipe's new classes name, for the audit's lookups
        self.extra_sup, self._conforms = {}, {}
        if sdk is None:
            return
        dirs = {os.path.dirname(os.path.join(sdk, h)) for h in headers}
        dirs |= {os.path.join(sdk, 'System/Library/Frameworks/%s.framework/Versions/C/Headers' % f)
                 for f in ('Foundation', 'AppKit')}
        dirs.add(os.path.join(sdk, 'usr/include/objc'))
        for d in sorted(dirs):
            for n in sorted(os.listdir(d)) if os.path.isdir(d) else []:
                if n.endswith('.h'):
                    with open(os.path.join(d, n), 'rb') as f:
                        self.read(strip_comments(f.read().decode('latin-1')))

    def read(self, text, protocols_only=False):
        for s, e, _ in blocks(text):
            m = decl(text, s)
            if not m or protocols_only and m.kind != 'protocol':
                continue
            kind, name = m.kind, m.name
            key = (kind == 'protocol', name)
            if m.sup:
                self.sup[name] = m.sup
            self.adopts.setdefault(key, set()).update(m.protos)
            body = text[m.end:e]
            # spec: Objective-C -- a protocol's @optional section runs to the next @required or its @end
            cut = [(mm.start(), mm.group(1)) for mm in re.finditer(r'@(optional|required)\b', body)]
            for off, _, stmt in statements(body, 0):
                section = [w for o, w in cut if o < off]
                into = self.opt if kind == 'protocol' and section and section[-1] == 'optional' else self.sel
                marked = kind == 'protocol' and (post109_marked(stmt) or block_marked(text, s))
                for k, sel in selectors_of(stmt):
                    into.setdefault(key, set()).add((k, sel))
                    if marked:
                        self.mark.add((name, k, sel))

    def has(self, is_proto, name, kind, sel, seen=None, optional=None):
        seen = set() if seen is None else seen
        optional = is_proto if optional is None else optional
        while name and (is_proto, name) not in seen:
            seen.add((is_proto, name))
            if (kind, sel) in self.sel.get((is_proto, name), ()) or \
                    optional and (kind, sel) in self.opt.get((is_proto, name), ()):
                return True
            for p in self.adopts.get((is_proto, name), ()):
                if self.has(True, p, kind, sel, seen, optional):
                    return True
            name = None if is_proto else self.super_of(name)
        return False

    def super_of(self, cls):
        return self.sup.get(cls) or self.extra_sup.get(cls)

    def classes(self):
        return {n for p, n in list(self.adopts) + list(self.sel) if not p} | set(self.sup)

    def conformers(self, p):
        """every class the SDK declares that conforms to protocol p"""
        return sorted(c for c in self.classes() if p in self.conforms(c))

    def conforms(self, cls):
        """every protocol cls, its categories or its superclasses adopt, with the protocols those inherit"""
        if cls in self._conforms and cls not in self.extra_sup:
            return self._conforms[cls]
        key, out, todo, seen = cls, set(), [], set()
        while cls and cls not in seen:
            seen.add(cls)
            todo += list(self.adopts.get((False, cls), ()))
            cls = self.super_of(cls)
        while todo:
            p = todo.pop()
            if p not in out:
                out.add(p)
                todo += list(self.adopts.get((True, p), ()))
        if key not in self.extra_sup:
            self._conforms[key] = out
        return out

    def protocol_closure(self, p):
        """p and every protocol it inherits"""
        out, todo = set(), [p]
        while todo:
            q = todo.pop()
            if q not in out:
                out.add(q)
                todo += list(self.adopts.get((True, q), ()))
        return out


# spec: Objective-C -- what adopting protocol P lets a caller send to the class with no diagnostic: P's @required and
#       @optional methods and those of the protocols P inherits (clang checks neither section at a call), from the
#       raw SDK and from the view (a recipe may define P); each with whether its declaration is availability-marked;
#       known is False when neither defines P. A protocol in skip (one the class already conforms to in 10.9) adds
#       nothing.
def members(p, tables, seen=None, skip=()):
    seen = set(skip) if seen is None else seen
    out, known = {}, False
    if p in seen:
        return out, True
    seen.add(p)
    for t in tables:
        if (True, p) in t.sel or (True, p) in t.adopts or (True, p) in t.opt:
            known = True
        for ks in t.sel.get((True, p), set()) | t.opt.get((True, p), set()):
            out[ks] = out.get(ks, True) and (p,) + ks in t.mark
        for q in t.adopts.get((True, p), ()):
            for ks, mk in members(q, tables, seen, skip)[0].items():
                out[ks] = out.get(ks, True) and mk
    return out, known


# spec: README.md "Stand-in classes" (build/standins.txt) and "libRecaulkObjC.dylib" (build/objc-dylib-aliases.txt) -- a class
#       libRecaulkAppKit.dylib or libRecaulkObjC.dylib stands in for is bound at link time, so its declarations are
#       link-enforced; both lists are <Recaulk's class> <the class it stands in for>
def load_standins(paths):
    out = set()
    for path in [paths] if isinstance(paths, str) else paths:
        with open(path) as f:
            out |= {ln.split()[1] for ln in f if ln.strip() and not ln.startswith('#')}
    return out


# spec: sdk-metadata/objc-declared-for-overriding.txt and objc-implemented-by-10.9.txt --
#       CLASS<TAB>KIND<TAB>SELECTOR<TAB>REASON, # comments
def load_listed(path):
    out = {}
    with open(path) as f:
        for n, ln in enumerate(f, 1):
            ln = ln.rstrip('\n')
            if not ln.strip() or ln.startswith('#'):
                continue
            parts = ln.split('\t')
            if len(parts) != 4 or not parts[3].strip() or parts[1] not in '+-' or len(parts[1]) != 1:
                fail('%s:%d: want CLASS<TAB>KIND<TAB>SELECTOR<TAB>REASON' % (path, n))
            if tuple(parts[:3]) in out:
                fail('%s:%d: %s %s %s is listed twice' % ((path, n) + tuple(parts[:3])))
            out[tuple(parts[:3])] = parts[3]
    return out


# spec: the design's "Audit" -- a declaration is in exactly one class: the two lists and the provided set are
#       disjoint
def check_disjoint(provided, overriding, implemented):
    for name, a, b in (('declared for overriding', overriding, provided),
                       ('implemented by 10.9', implemented, provided),
                       ('declared for overriding', overriding, implemented)):
        both = sorted(set(a) & set(b))
        if both:
            other = 'implemented by 10.9' if b is implemented else 'provided'
            fail('%s %s %s is both %s and %s' % (both[0] + (name, other)))


# spec: the design's "Audit" -- availability-marked means introduced at macOS 10.10 or later, or unavailable, so
#       clang's availability checking applies on a 10.9 target; a 10.9-or-earlier or deprecation-only marker does not,
#       and of __OSX_AVAILABLE_STARTING/__OSX_AVAILABLE_BUT_DEPRECATED only the first (introduction) __MAC_ counts;
#       likewise the first argument of NS_DEPRECATED*/NS_CLASS_DEPRECATED* is the introduction, and NA is unavailable
INTRODUCED = re.compile(r'\bavailability\s*\(\s*macosx?\s*,[^)]*?introduced\s*=\s*(\d+)(?:[._](\d+))?'
                        r'|\bmacos(?:x)?\s*\(\s*(\d+)[._](\d+)'
                        r'|\bNS_(?:CLASS_)?(?:AVAILABLE|DEPRECATED)(?:_MAC)?\s*\(\s*(\d+)_(\d+)'
                        r'|\b__OSX_AVAILABLE\s*\(\s*(?:__MAC_)?(\d+)[._](\d+)'
                        r'|\b__OSX_AVAILABLE_(?:STARTING|BUT_DEPRECATED\w*)\s*\(\s*__MAC_(\d+)_(\d+)'
                        r'|AVAILABLE_MAC_OS_X_VERSION_(\d+)_(\d+)_AND_LATER')
UNAVAILABLE = re.compile(r'\bavailability\s*\(\s*macosx?\s*,\s*unavailable\b|\bunavailable\s*\('
                         r'|\b(?:__)?API_UNAVAILABLE\s*\([^)]*\bmacos|\bNS_UNAVAILABLE\b|\b__OSX_UNAVAILABLE\b'
                         r'|\bNS_(?:CLASS_)?(?:AVAILABLE|DEPRECATED)(?:_MAC)?\s*\(\s*NA\b'
                         r'|\b__OSX_AVAILABLE_(?:STARTING|BUT_DEPRECATED\w*)\s*\(\s*__MAC_NA\b')


def post109_marked(s):
    if UNAVAILABLE.search(s):
        return True
    for m in INTRODUCED.finditer(s):
        major, minor = [int(x or 0) for x in [g for g in m.groups() if g is not None] + ['0']][:2]
        if (major, minor) >= (10, 10):
            return True
    return False


# spec: the design's "Audit" -- an enclosing @interface/@protocol marked with availability marks what it encloses;
#       the marker may sit on its line, or alone on the line before it (one macro or attribute and nothing else:
#       an unrelated declaration's marker there does not count)
LONE_MARKER = re.compile(r'\s*(?:__attribute__\s*\(\(.*\)\)|\w+\s*\(.*\)|\w+)\s*$')


def block_marked(text, start):
    end = text.find('\n', start)
    if post109_marked(text[start:len(text) if end < 0 else end]):
        return True
    prev = text[text.rfind('\n', 0, max(start - 1, 0)) + 1:max(start - 1, 0)]
    return bool(LONE_MARKER.match(prev)) and post109_marked(prev)


# spec: the design's "Audit" -- each Objective-C method or property a recipe adds that the raw 10.9 SDK's class
#       (with its categories, superclasses and adopted protocols' required methods) lacks must be gated (provided,
#       carrying the gate), availability-marked (the statement or its @interface/@protocol), declared for
#       overriding (listed), implemented by 10.9.5's own class though its SDK does not declare it (listed; the
#       audit test's runtime half proves it on 10.9), or a stand-in class's (link-enforced; a protocol of the same
#       name is not the class). A protocol adoption a recipe adds to a class's @interface line adds every method
#       the protocol requires to that class: the overriding list cannot cover those, as the class now claims them;
#       a protocol neither the SDK nor the view defines is reported as CLASS ? <P>. A statement outside any
#       @interface/@protocol is reported with class ?.
#       Returns (unclassified [(cls, kind, sel, recipe id)], availability-marked unprovided [same],
#       every (cls, kind, sel) the recipes add that the raw SDK lacks).
def audit(sdk_root, recipes, provided, overriding, implemented, standins, raw=None):
    raw = raw or Sdk(sdk_root, {r['header'] for r in recipes})
    view = Sdk(None, ())
    known = raw.classes()
    is_class = lambda n: n in known
    done, extra = [], {}
    for r in recipes:
        with open(os.path.join(sdk_root, r['header']), 'rb') as f:
            header = f.read().decode('latin-1')
        result, spans = apply(header, r)
        result = strip_comments(result)
        view.read(result, protocols_only=True)
        for b in blocks(result):
            m = decl(result, b[0], is_class)
            if m and m.kind == 'interface' and m.sup and m.name not in known:
                extra[m.name] = m.sup
        done.append((r, result, spans))
    raw.extra_sup = extra
    try:
        return _audit(done, raw, view, is_class, provided, overriding, implemented, standins)
    finally:
        raw.extra_sup = {}


# spec: the design's "Audit" -- a change to a protocol a 10.9 class already conforms to (an added method, or an
#       added adoption's members) is added to every such class, beyond the overriding list's reach
def _audit(done, raw, view, is_class, provided, overriding, implemented, standins):
    bad, marked, seen = [], [], set()

    def add(to, row):
        if row not in to:
            to.append(row)

    def note(cls, is_proto, kind, sel, rid, is_marked, stmt, adopted):
        if raw.has(is_proto, cls, kind, sel):
            return
        key = (cls, kind, sel)
        seen.add(key)
        if key in provided and re.search(r'\b%s%s\b' % (GATE_WORD, re.escape(group_of(provided[key]))), stmt):
            return
        if is_marked:
            if key not in provided:
                add(marked, key + (rid,))
            return
        if key in implemented or key in overriding and not adopted or not is_proto and cls in standins:
            return
        add(bad, key + (rid,))

    def adopt(classes, p, rid, block_mark, have):
        mem, known = members(p, (raw, view), skip=have)
        if not known:
            for cls in classes:
                add(bad, (cls, '?', '<%s>' % p, rid))
        for (kind, sel), mk in sorted(mem.items()):
            for cls in classes:
                note(cls, False, kind, sel, rid, block_mark or mk, '', True)

    for r, result, spans in done:
        bl = blocks(result)
        for k, (s, e) in enumerate(spans):
            kept = {' '.join(st.split()) for _, _, st in statements(strip_comments(r['replacements'][k]['old']), 0)}
            for off, _, stmt in statements(result[s:e], s):
                if ' '.join(stmt.split()) in kept:
                    continue
                enc = [b for b in bl if b[0] <= off < b[1]]
                if not enc:
                    for kind, sel in selectors_of(stmt):
                        add(bad, ('?', kind, sel, r['id']))
                    continue
                m = decl(result, enc[-1][0], is_class)
                is_proto = bool(m) and m.kind == 'protocol'
                name = enc[-1][2]
                is_marked = post109_marked(stmt) or block_marked(result, enc[-1][0])
                for kind, sel in selectors_of(stmt):
                    note(name, is_proto, kind, sel, r['id'], is_marked, stmt, False)
                    if is_proto and not raw.has(True, name, kind, sel):
                        for cls in raw.conformers(name):
                            note(cls, False, kind, sel, r['id'], is_marked, stmt, True)
        for b in bl:
            m = decl(result, b[0], is_class)
            if not m or not m.protos or not any(s < m.end and b[0] < e for s, e in spans):
                continue
            if m.kind == 'interface':
                have, classes = raw.conforms(m.name), [m.name]
            else:
                have, classes = raw.protocol_closure(m.name), raw.conformers(m.name)
            for p in m.protos:
                if p not in have and classes:
                    adopt(classes, p, r['id'], block_marked(result, b[0]), have)
    return bad, marked, seen


# spec: the design's "Scope" -- the audit covers each profile's members and the newest id of every lineage
def audit_ids(recipes, profiles):
    ids = set()
    for p in profiles['profiles'].values():
        ids |= set(p['recipes'])
    top = {}
    for r in recipes:
        m = VID.match(r['id'])
        if m and int(m.group(2)) > top.get(m.group(1), (0, ''))[0]:
            top[m.group(1)] = (int(m.group(2)), r['id'])
    return ids | {v[1] for v in top.values()}


# usage: objc-provider-gate.py --sdk SDK --providers PROVIDERS_JSON --recipes RECIPES_JSON --ids ID...
#        [--generated GENERATED_JSON...] -- appends, for each named recipe the gate changes, its v-next entry to
#        RECIPES_JSON and prints "old -> new"; a recipe in a --generated file is the generator's to gate, not this
#        tool's
# usage: objc-provider-gate.py --audit --sdk SDK --providers PROVIDERS_JSON --recipes RECIPES_JSON
#        --profiles PROFILES_JSON --overriding LIST --implemented LIST --standins STANDINS... [--ids ID...] -- prints
#        "CLASS KIND SELECTOR RECIPE" for each unclassified declaration of the named recipes (by default each
#        profile's members and each lineage's newest id), and "CLASS KIND SELECTOR stale:LIST" for each listed entry
#        no audited recipe declares (without --ids), and exits 1 if any
# usage: objc-provider-gate.py --marked --sdk SDK --providers PROVIDERS_JSON --recipes RECIPES_JSON
#        --profiles PROFILES_JSON [--ids ID...] -- prints "CLASS KIND SELECTOR RECIPE" for each availability-marked,
#        unprovided declaration the recipes add (the list swift is told of)
def main(argv):
    ap = argparse.ArgumentParser(prog='objc-provider-gate')
    ap.add_argument('--sdk', required=True)
    ap.add_argument('--providers', required=True)
    ap.add_argument('--recipes', required=True)
    ap.add_argument('--ids', nargs='+')
    ap.add_argument('--generated', nargs='*', default=[])
    ap.add_argument('--audit', action='store_true')
    ap.add_argument('--marked', action='store_true')
    ap.add_argument('--profiles')
    ap.add_argument('--overriding')
    ap.add_argument('--implemented')
    ap.add_argument('--standins', nargs='+')
    o = ap.parse_args(argv[1:])
    if o.audit and not (o.profiles and o.overriding and o.implemented and o.standins):
        ap.error('--audit needs --profiles, --overriding, --implemented and --standins')
    if o.marked and not o.profiles:
        ap.error('--marked needs --profiles')
    if not (o.audit or o.marked) and not o.ids:
        ap.error('--ids is required')
    try:
        provided = load_provided(o.providers)
        with open(o.recipes) as f:
            data = json.load(f)
        if o.audit or o.marked:
            with open(o.profiles) as f:
                profiles = json.load(f)
            by_id = {r['id']: r for r in data['recipes']}
            ids = o.ids or audit_ids(data['recipes'], profiles)
            missing = [i for i in ids if i not in by_id]
            if missing:
                fail('recipe %s: not in %s' % (missing[0], o.recipes))
            if o.marked:
                _, marked, _ = audit(o.sdk, [by_id[i] for i in sorted(ids)], provided, {}, {}, set())
                for row in marked:
                    print('%s %s %s %s' % row)
                sys.exit(0)
            overriding, implemented = load_listed(o.overriding), load_listed(o.implemented)
            check_disjoint(provided, overriding, implemented)
            chosen = [by_id[i] for i in sorted(ids)]
            raw = Sdk(o.sdk, {r['header'] for r in chosen})
            # spec: the design's "Audit" -- the overriding list holds what no 10.9 class answers: a protocol some
            #       10.9 class conforms to has that class answer its methods
            for key in sorted(overriding):
                if (True, key[0]) in raw.adopts or (True, key[0]) in raw.sel or (True, key[0]) in raw.opt:
                    if raw.conformers(key[0]):
                        fail('%s %s %s: %s is a protocol 10.9 classes conform to' % (key + (key[0],)))
            bad, _, seen = audit(o.sdk, chosen, provided, overriding, implemented, load_standins(o.standins), raw)
            # spec: the design's "Audit" -- a listed entry no audited recipe declares (or the raw SDK already
            #       declares) is stale; only the full audit (no --ids) can tell
            if not o.ids:
                for path, listed in ((o.overriding, overriding), (o.implemented, implemented)):
                    for key in sorted(set(listed) - seen):
                        bad.append(key + ('stale:' + os.path.basename(path),))
            for row in bad:
                print('%s %s %s %s' % row)
            sys.exit(1 if bad else 0)
        generated = set()
        for g in o.generated:
            with open(g) as f:
                generated |= set(json.load(f)['generated'])
        by_id = {r['id']: r for r in data['recipes']}
        out = []
        for rid in o.ids:
            if rid not in by_id:
                fail('recipe %s: not in %s' % (rid, o.recipes))
            if rid in generated:
                fail('recipe %s is generated: gen-swift-foundation-recipes.py gates it' % rid)
            r = by_id[rid]
            with open(os.path.join(o.sdk, r['header']), 'rb') as f:
                header = f.read().decode('latin-1')
            g = gate(header, r, provided)
            if g == r:
                continue
            m = VID.match(rid)
            if not m:
                fail('recipe id %s has no -vN' % rid)
            top = max(int(VID.match(x).group(2)) for x in by_id if VID.match(x) and VID.match(x).group(1) == m.group(1))
            nid = '%s-v%d' % (m.group(1), top + 1)
            g = dict(g, id=nid)
            out.append((rid, g))
            by_id[nid] = g
        if out:
            data['recipes'] += [r for _, r in out]
            with open(o.recipes, 'w') as f:
                f.write(json.dumps(data, indent=2) + '\n')
        for rid, r in out:
            print('%s -> %s' % (rid, r['id']))
    except GateError as e:
        sys.exit('objc-provider-gate: ' + str(e))


if __name__ == '__main__':
    main(sys.argv)
