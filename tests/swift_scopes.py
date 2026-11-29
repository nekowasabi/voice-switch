"""The Swift scope scanner the boundary checks share: which declaration encloses each place in a Swift file.

Strings and comments are blanked first, then braces are tracked. A scope is the dotted path of the types,
functions and properties around a place ("Outer.Inner.method"); local lets and closures belong to their function.
A brace inside a function's parameter list (a closure default value such as `= { true }`) is not its body.
Not seen: #if branches that open a brace twice, and result builders that declare members inside a closure.
"""

import re


def string_end(src, i):
    """Return the index after the Swift string literal starting at src[i] (# or quote)."""
    hashes = len(src[i:]) - len(src[i:].lstrip("#"))
    i += hashes
    quote = '"""' if src.startswith('"""', i) else '"'
    close, escape = quote + "#" * hashes, "\\" + "#" * hashes
    i += len(quote)
    while i < len(src) and not src.startswith(close, i):
        if src.startswith(escape + "(", i):
            i, depth = i + len(escape) + 1, 1
            while i < len(src) and depth:
                if src[i] in "\"#" and re.match(r'#*"', src[i:]):
                    i = string_end(src, i)
                    continue
                depth += {"(": 1, ")": -1}.get(src[i], 0)
                i += 1
        elif src.startswith(escape, i):
            i += len(escape) + 1
        else:
            i += 1
    return i + len(close)


def swift_code(src):
    """The source with comments and string literals blanked, same length and line breaks."""
    out, i = [], 0
    while i < len(src):
        if src.startswith("//", i):
            j = src.find("\n", i)
            j = len(src) if j < 0 else j
        elif src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = len(src) if j < 0 else j + 2
        elif re.match(r'#*"', src[i:i + 8]) and (src[i] == '"' or not re.match(r"\w", src[i - 1:i])):
            j = min(string_end(src, i), len(src))
        else:
            out.append(src[i])
            i += 1
            continue
        out.append(re.sub(r"[^\n]", " ", src[i:j]))
        i = j
    return "".join(out)


TOKEN = (
    r"(?P<type>\b(?:struct|class|enum|extension|protocol|actor)\s+(?!(?:func|var|let|subscript|init)\b)(?P<tname>[\w.]+))"
    r"|(?P<func>\b(?:func\s+(?P<fname>[^\s(<]+)|(?<!\.)\binit\b|deinit\b|subscript\b))"
    r"|(?P<prop>\b(?:var|let)\s+(?P<pname>\w+))"
    r"|(?P<open>\{)|(?P<close>\})|(?P<nl>\n)"
)


def scan(src, sites=None):
    """Return (bodies, hits) for one Swift file.

    bodies: the scope of every function and property that opens a body.
    hits: (match, scope, line) for each match of `sites`, a regex alternation with named groups.
    """
    code = swift_code(src)
    token = re.compile(TOKEN + (f"|(?P<site>{sites})" if sites else ""))
    stack, pending, start, bodies, hits = [], None, 0, set(), []

    def scope():
        return [name for name, _ in stack if name] + ([pending[0]] if pending and pending[1] != "type" else [])

    for m in token.finditer(code):
        in_type = not stack or stack[-1][1] == "type"
        if m["type"]:
            pending = (m["tname"], "type")
        elif m["func"]:
            pending, start = (m["fname"] or m["func"].split()[0], "func"), m.end()
        elif m["prop"] and in_type:  # only properties name a scope; a local let is part of its function
            pending = (m["pname"], "prop")
        elif m["open"] and pending and pending[1] == "func" and code.count("(", start, m.start()) > code.count(")", start, m.start()):
            stack.append((None, "default"))  # a closure default value inside the parameter list, not the body
        elif m["close"] and stack and stack[-1][1] == "default":
            stack.pop()
        elif m["open"]:
            if pending and pending[1] != "type":
                bodies.add(".".join(scope()))
            stack.append(pending or (None, "block"))
            pending = None
        elif m["close"]:
            if stack:
                stack.pop()
            pending = None
        elif m["nl"] and pending and pending[1] == "prop":
            pending = None  # a stored property ends at its line; a computed one opens { on it
        elif sites and m["site"]:
            hits.append((m, ".".join(scope()) or "<top level>", code.count("\n", 0, m.start()) + 1))
    return bodies, hits
