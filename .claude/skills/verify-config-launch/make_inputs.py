"""Write config variants of every committed config.example*.json into a directory (stdlib only).

Usage: make_inputs.py <out dir>
Per example: itself; one file per object key path with that key removed (every nesting level);
one file per object with an unknown key added. Names say what changed.
Arrays are walked into by index, so a key inside routes[0] is covered too.
"""
import copy
import glob
import json
import os
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
EXTRA_KEY = "unknownKeyFromTheFuture"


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


def main(out):
    os.makedirs(out, exist_ok=True)
    for example in sorted(glob.glob(os.path.join(ROOT, "config.example*.json"))):
        name = os.path.basename(example)
        with open(example, encoding="utf-8") as f:
            text = f.read()
        try:
            data = json.loads(text)
        except ValueError:
            # Windows-only examples carry // comments; keep the file as it is and make no variants.
            print(f"note: {name} is not strict JSON, only the file itself is used", file=sys.stderr)
            with open(os.path.join(out, name + ".json"), "w", encoding="utf-8") as f:
                f.write(text)
            continue
        variants = {name: data}
        for path, obj in walk(data):
            for key in obj:
                variant = copy.deepcopy(data)
                del at(variant, path)[key]
                variants[f"{name}-minus-{label(path + (key,))}"] = variant
            variant = copy.deepcopy(data)
            at(variant, path)[EXTRA_KEY] = "x"
            variants[f"{name}-plus-{label(path + (EXTRA_KEY,)) if path else EXTRA_KEY}"] = variant
        for variant_name, variant in variants.items():
            with open(os.path.join(out, variant_name + ".json"), "w", encoding="utf-8") as f:
                json.dump(variant, f, ensure_ascii=False)


if __name__ == "__main__":
    main(sys.argv[1])
