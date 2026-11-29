"""Write config variants of every committed config.example*.json into a directory (stdlib only).

Usage: make_inputs.py <out dir> [base examples dir]
Per example (current ones from the repo root, plus the base commit's when given): itself; one file per object key path with that key removed (every nesting level);
one file per object with an unknown key added. Names say what changed.
Arrays are walked into by index, so a key inside routes[0] is covered too.
An example with // or /* */ comments or trailing commas (Windows, read by the C# loader) is used as written, and its variants
are made from it with those stripped. An example with comments also gets a "-trailing-comma" copy: as written, plus a comma
before the last closing brace.
A base variant whose name and content match a current one is not written twice; one that differs is written with a "base-" prefix.
"""
import copy
import glob
import json
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
EXTRA_KEY = "unknownKeyFromTheFuture"
# Why: strings are matched first and kept, so "//" inside a URL such as superwhisper://record is not taken for a comment.
COMMENT = re.compile(r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/', re.DOTALL)
TRAILING_COMMA = re.compile(r'("(?:\\.|[^"\\])*")|,(?=\s*[}\]])')


def keep(match):
    return match.group(1) or ""


def strict_json(text):
    """Return text with comments, then trailing commas, removed outside strings."""
    return TRAILING_COMMA.sub(keep, COMMENT.sub(keep, text))


def walk(node, path=()):
    """Yield (path, object) for every JSON object, with the path as a tuple of keys and indexes."""
    if isinstance(node, dict):
        yield path, node
        for key, value in node.items():
            yield from walk(value, path + (key,))
    elif isinstance(node, list):
        for index, value in enumerate(node):
            yield from walk(value, path + (index,))


def at(root, path):
    for step in path:
        root = root[step]
    return root


def label(path):
    return ".".join(str(step) for step in path)


def variants(name, text):
    """Return {file name: text} for one example: itself, one key removed per key, an unknown key per object."""
    try:
        data = json.loads(strict_json(text))
    except ValueError:
        print(f"note: {name} is not JSON even with comments stripped, only the file itself is used", file=sys.stderr)
        return {name + ".json": text}
    out = {name: data}
    for path, obj in walk(data):
        for key in obj:
            variant = copy.deepcopy(data)
            del at(variant, path)[key]
            out[f"{name}-minus-{label(path + (key,))}"] = variant
        variant = copy.deepcopy(data)
        at(variant, path)[EXTRA_KEY] = "x"
        out[f"{name}-plus-{label(path + (EXTRA_KEY,)) if path else EXTRA_KEY}"] = variant
    files = {k + ".json": json.dumps(v, ensure_ascii=False) for k, v in out.items()}
    files[name + ".json"] = text  # the example itself as committed, comments included
    if COMMENT.sub(keep, text) != text:
        # Why: the C# loader reads a trailing comma only while AllowTrailingCommas is on, and no committed example has one.
        with_comma = re.sub(r"(\S)(\s*\}\s*)$", r"\1,\2", text, count=1)
        assert re.search(r",\s*\}\s*$", COMMENT.sub(keep, with_comma)), f"{name}: the trailing comma landed in a comment"
        files[name + "-trailing-comma.json"] = with_comma
    return files


def examples(directory):
    for path in sorted(glob.glob(os.path.join(directory, "config.example*.json"))):
        with open(path, encoding="utf-8") as f:
            yield os.path.basename(path), f.read()


def main(out, base_examples=None):
    os.makedirs(out, exist_ok=True)
    files = {}
    for name, text in examples(ROOT):
        files.update(variants(name, text))
    # Why: an example deleted or edited on the current side must still be checked as the base had it.
    for name, text in examples(base_examples) if base_examples else ():
        for file_name, content in variants(name, text).items():
            if files.get(file_name) != content:
                files["base-" + file_name] = content
    for file_name, content in files.items():
        with open(os.path.join(out, file_name), "w", encoding="utf-8") as f:
            f.write(content)


if __name__ == "__main__":
    main(*sys.argv[1:3])
