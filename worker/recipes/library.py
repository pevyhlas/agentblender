"""Assemble trusted Python fragments locally for a single scene_exec call."""

import argparse
from pathlib import Path


_ROOT = Path(__file__).resolve().parent
_MODULES = ("relief", "presets", "studio", "stylize")
_EXAMPLES = {
    "sheet": (("relief", "studio"), ("sheet.py",)),
    "relief": (("relief", "presets", "studio"), ("tile.py",)),
    "stylized": (("relief", "presets", "studio", "stylize"), ("tile.py", "bands.py")),
    "recolor": (("stylize",), ("recolor.py",)),
}


def compose(modules, body):
    """Return one portable script. Body is trusted source; data belongs in params."""
    selected = set(modules)
    if "studio" in selected:
        selected.add("presets")
    unknown = selected.difference(_MODULES)
    if unknown:
        raise ValueError(f"Unknown recipe modules: {sorted(unknown)}")
    parts = []
    for name in _MODULES:
        if name in selected:
            parts.append(f"# {name}\n" + (_ROOT / f"{name}.py").read_text(encoding="utf-8"))
    source = "\n\n".join([*parts, body])
    compile(source, "<recipe>", "exec")
    return source


def example(name):
    modules, filenames = _EXAMPLES[name]
    body = "\n".join((_ROOT / "examples" / f).read_text(encoding="utf-8") for f in filenames)
    return compose(modules, body)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", choices=_EXAMPLES)
    print(example(parser.parse_args().name), end="")
