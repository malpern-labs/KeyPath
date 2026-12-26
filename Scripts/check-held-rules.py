#!/usr/bin/env python3
"""Fail if a public page or changelog names a rule that public builds leave out.

The list is in Sources/KeyPathRulesCore/HeldRules.swift. Its texts wait in docs/held.
"""
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[1]
CORE = "Sources/KeyPathRulesCore"
PUBLIC = ("CHANGELOG.md", "README.md", "docs.md", "release-notes", "guides", "getting-started", "migration", "_includes")


def held_words(root):
    """Each held rule's name in the catalog, and the words people would know it by."""
    source = (root / CORE / "HeldRules.swift").read_text()
    block = re.search(r"let rules: \[UUID: \[String\]\] = \[(.*?)(?:\n    |(?<=:))\]\n", source, re.S)
    if not block:
        raise ValueError("cannot find the list in HeldRules.swift")
    models = (root / CORE / "RuleCollectionModels.swift").read_text()
    catalog = json.loads((root / CORE / "Resources/rule-collection-catalog.json").read_text())
    names = {rule["id"].upper(): rule["name"] for rule in catalog}
    words = {}
    for line in re.sub(r"//.*", "", block[1]).splitlines():
        if line.strip() in ("", ":"):
            continue
        entry = re.fullmatch(r"\s*RuleCollectionIdentifier\.(\w+): (\[.*\]),?\s*", line)
        if not entry:
            raise ValueError(f"cannot read this line of HeldRules.swift: {line.strip()}")
        identifier = re.search(rf'let {entry[1]} = UUID\(uuidString: "([^"]+)"', models)
        name = names[identifier[1].upper()]
        words[name] = [name, *json.loads(entry[2])]
    return words


def promises(root):
    found = []
    for rule, words in held_words(root).items():
        # A name can wrap onto the next line, or be written as a link.
        pattern = re.compile("|".join(r"[\s-]+".join(map(re.escape, word.split())) for word in words), re.I)
        for public in PUBLIC:
            path = root / public
            if not path.exists():
                raise ValueError(f"{public} is missing")
            for file in [path] if path.is_file() else sorted(path.rglob("*")):
                if file.suffix not in (".md", ".html"):
                    continue
                relative, text = file.relative_to(root), file.read_text()
                found += [f"{relative}:{text.count(chr(10), 0, match.start()) + 1}: names {rule}, which is held back"
                          for match in pattern.finditer(text)]
                if pattern.search(file.name):
                    found.append(f"{relative}: is about {rule}, which is held back")
    return found


if __name__ == "__main__":
    try:
        problems = promises(ROOT)
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(f"❌ Could not check for held rules: {error}")
    if problems:
        sys.exit("\n".join(["❌ Public builds leave these rules out. Move the text to docs/held:", *problems]))
    print("✅ No public page names a held rule")
