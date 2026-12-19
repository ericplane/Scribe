"""Build the playground's assets from the gloss docs model.

`build_playground` needs the API members the editor completes and shows on
hover. This script reads them from `gloss build` (gloss.toml at the repository
root); `npm run generate` in docs-site runs it after `gloss emit`:

- the declarators (tagged `Field Types` or `Visibility`), `Scribe.Short` and
  `Scribe.SetShortSuffixes`;
- every `Value` and `BigValue` member.

Each entry has the member's signature as the gloss API pages show it, and the
first paragraph of its description as plain text.

    python docgen/playground/gloss_api.py              # runs `gloss build`
    python docgen/playground/gloss_api.py model.json   # reads a saved model

GLOSS names the gloss binary when it is not on PATH. Files that come out the
same are left alone, so a dev server watching them doesn't reload for nothing.
"""
from pathlib import Path
import json
import os
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
DESTINATION = ROOT / "docs-site" / "public" / "assets" / "playground"

sys.path.insert(0, str(ROOT / "docgen"))
from playground.build import build_playground  # noqa: E402


def tags(item):
    return (item.get("attrs") or {}).get("tags") or []


# The containers the playground completes, and which of their members.
CLASSES = (
    ("Scribe", lambda item: bool({"Field Types", "Visibility"} & set(tags(item)))
     or item["name"] in ("Short", "SetShortSuffixes")),
    ("Value", lambda item: True),
    ("BigValue", lambda item: True),
)
# gloss's item kinds, as api.json names them.
KINDS = {"function": "function", "method": "method", "property": "prop"}


def load_model(saved):
    if saved:
        return json.loads(Path(saved).read_text(encoding="utf-8"))
    gloss = os.environ.get("GLOSS") or "gloss"
    try:
        result = subprocess.run([gloss, "build", str(ROOT)], cwd=ROOT, stdout=subprocess.PIPE)
    except OSError as error:
        sys.exit(f"[playground] can't run {gloss}: {error}")
    if result.returncode:
        sys.exit(f"[playground] gloss build failed (exit {result.returncode})")
    return json.loads(result.stdout.decode("utf-8"))


def scribe_package(model):
    """The package that holds every container the playground completes."""
    wanted = {cls for cls, _ in CLASSES}
    for package in model["packages"]:
        if wanted <= set(package["containers"]):
            return package
    sys.exit(f"[playground] no package in the gloss model has the containers {sorted(wanted)}")


def position(item):
    """Where the member's docs are, so entries keep the order of the source."""
    where = item.get("doc") or item.get("code") or {}
    return where.get("file") or "", where.get("line") or 0


def signature(item, cls):
    """The signature gloss shows, or `Class.field: type` for a field.

    The editor cuts `Class.name` (`Class:name` for a method) off the front to
    get the completion's detail, so every signature has to start with it. A
    generic function's type parameters follow the name: `Scribe.Shared<T>(`.
    """
    name = item["name"]
    if item["kind"] == "property":
        return f"{cls}.{name}: {item['ty']}" if item.get("ty") else f"{cls}.{name}"
    prefix = f"{cls}{':' if item['kind'] == 'method' else '.'}{name}"
    text = (item.get("signature") or {}).get("text") or ""
    if not text.startswith((prefix + "(", prefix + "<")):
        sys.exit(f"[playground] {prefix}: the signature {text!r} doesn't start with {prefix}(")
    return text


def summary(text):
    """gloss's one-line summary as plain text: links and bold lose their markup."""
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text or "")
    text = re.sub(r"\[([A-Za-z_.:]+)\]", r"\1", text)
    return re.sub(r"\*\*([^*]+)\*\*", r"\1", text).strip()


def playground_api(package):
    items = package["items"].values()
    entries = []
    for cls, wanted in CLASSES:
        members = [item for item in items
                   if item.get("parent") == cls and item["kind"] in KINDS and wanted(item)]
        for item in sorted(members, key=position):
            entries.append({
                "class": cls, "name": item["name"], "kind": KINDS[item["kind"]], "tags": tags(item),
                "signature": signature(item, cls), "summary": summary(item.get("summary")),
            })
    return entries


def publish(staged, destination):
    """Copy the files that changed; returns how many did."""
    destination.mkdir(parents=True, exist_ok=True)
    changed = 0
    for source in sorted(staged.iterdir()):
        target = destination / source.name
        data = source.read_bytes()
        if not target.is_file() or target.read_bytes() != data:
            target.write_bytes(data)
            changed += 1
    return changed


def main(args):
    if len(args) > 1:
        sys.exit("usage: gloss_api.py [model.json]")
    package = scribe_package(load_model(args[0] if args else None))
    api = playground_api(package)
    with tempfile.TemporaryDirectory(prefix="scribe-playground-") as directory:
        staged = Path(directory)
        build_playground(ROOT, staged, package.get("version") or "0.0.0", api)
        changed = publish(staged, DESTINATION)
    counts = ", ".join(f"{cls}({sum(entry['class'] == cls for entry in api)})" for cls, _ in CLASSES)
    print(f"[playground] API: {counts}; {changed} changed files")


if __name__ == "__main__":
    main(sys.argv[1:])
