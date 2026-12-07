#!/usr/bin/env python3
# platform: host-agnostic -- python3 stdlib only.
# spec: src/objc/providers.json (schema 2) and sdk-metadata/recipes.json -- finds, in the text a recipe's
#       replacements add to a header, each declaration Recaulk provides at run time, keyed by the class that
#       really encloses it: a protocol's method of the same selector is not the class's.
# usage: imported by the gate's tools; load_provided(PROVIDERS_JSON), locate(HEADER_TEXT, RECIPE, PROVIDED)
import json, re, sys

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


BLOCK = re.compile(r'^[ \t]*@(?:interface\s+(\w+)\s*(?:\(\s*\w*\s*\))?|protocol\s+(\w+)\s*(?:<[^>]*>)?\s*$|end\b)', re.M)
# spec: Apple's availability markers -- the availability attribute, [__]API_AVAILABLE/DEPRECATED/UNAVAILABLE, the
#       NS_AVAILABLE*, NS_DEPRECATED*, NS_CLASS_AVAILABLE* forms and the older __OSX_/__IOS_AVAILABLE*,
#       AVAILABLE_MAC_OS_X_VERSION_*, DEPRECATED_ATTRIBUTE, DEPRECATED_IN_MAC_OS_X_VERSION_* spellings; no other attribute or macro changes what a
#       declaration means to a deployment target
MARKER = (r'\b(?:__)?API_(?:AVAILABLE|DEPRECATED|UNAVAILABLE)\w*|\bNS_(?:CLASS_)?(?:AVAILABLE|DEPRECATED)\w*'
          r'|\b__(?:OSX|IOS)_AVAILABLE\w*|\bAVAILABLE_MAC_OS_X_VERSION_\w*'
          r'|\bDEPRECATED_(?:ATTRIBUTE|IN_MAC_OS_X_VERSION_\w*)')
AVAIL = re.compile(r'\bavailability\s*\(|' + MARKER)
# spec: one pattern for both -- strip_macros removes every marker AVAIL recognizes, plus other NS_/API_ macros and
#       __attribute__, so a marker never reaches a property's name
STRIP = re.compile(r'__attribute__|\b(?:NS|API)_[A-Z_]+|' + MARKER)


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
#       plain is False only when the statement carries an availability marker. A statement that also occurs, by
#       its words, in the replacement's old text is retained, not added.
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
                    decls.append((k, line, key[0], kind, sel, provided[key], not AVAIL.search(stmt)))
    return decls


# usage: objc-provider-gate.py HEADER RECIPES_JSON RECIPE_ID PROVIDERS_JSON -- prints each Decl as a JSON line
def main(argv):
    if len(argv) != 5:
        sys.exit('usage: objc-provider-gate.py HEADER RECIPES_JSON RECIPE_ID PROVIDERS_JSON')
    try:
        with open(argv[1]) as f:
            header = f.read()
        with open(argv[2]) as f:
            recipes = [r for r in json.load(f)['recipes'] if r['id'] == argv[3]]
        if len(recipes) != 1:
            fail('recipe %s: %d found' % (argv[3], len(recipes)))
        for d in locate(header, recipes[0], load_provided(argv[4])):
            print(json.dumps(d))
    except GateError as e:
        sys.exit('objc-provider-gate: ' + str(e))


if __name__ == '__main__':
    main(sys.argv)
