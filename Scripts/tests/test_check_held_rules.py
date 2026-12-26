"""check-held-rules.py against a throwaway copy of the list, the catalog and the public pages."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("check_held_rules", REPO / "Scripts/check-held-rules.py")
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

LIST = """    private static let rules: [UUID: [String]] = [
        RuleCollectionIdentifier.windowManagerMenu: ["AeroSpace", "Spaceman"]
    ]
"""


class HeldRulesTests(unittest.TestCase):
    def problems(self, page="CHANGELOG.md", text="", rules=LIST):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            files = {f"{check.CORE}/HeldRules.swift": rules, page: text}
            for name in ("RuleCollectionModels.swift", "Resources/rule-collection-catalog.json"):
                files[f"{check.CORE}/{name}"] = (REPO / check.CORE / name).read_text()
            for name in check.PUBLIC:
                files.setdefault(name if "." in name else f"{name}/other.md", "Nothing here")
            for name, contents in files.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(contents)
            return check.promises(root)

    def test_public_pages_cannot_name_a_held_rule(self):
        for page, text, line in [
            ("CHANGELOG.md", "## [Unreleased]\n- **Window Manager Shortcuts.** New", ":2"),
            ("release-notes/KeyPath-1.7.0.html", "<li>window manager\nshortcuts</li>", ":1"),
            ("guides/packs.md", "See Spaceman's shortcuts", ":1"),
            ("_includes/sidebar.html", '<a href="/guides/window-manager-shortcuts/">', ":1"),
            ("guides/window-manager-shortcuts.md", "Nothing here", ""),
            ("guides/packs.md", "Window Snapping, and KeyPath's shortcuts", None),
        ]:
            with self.subTest(text):
                found = self.problems(page, text)
                self.assertEqual([item.split(": ")[0] for item in found], [] if line is None else [page + line])

    def test_an_empty_list_holds_nothing_and_an_unreadable_one_fails(self):
        text = "Window Manager Shortcuts"
        self.assertEqual(self.problems(text=text, rules="let rules: [UUID: [String]] = [:]\n"), [])
        for broken in ("", LIST.replace("windowManagerMenu", "gone"), LIST.replace("RuleCollectionIdentifier.", "ID.")):
            with self.assertRaises((ValueError, KeyError, TypeError)):
                self.problems(rules=broken)

    def test_this_repository_promises_no_held_rule(self):
        self.assertEqual(check.promises(REPO), [])


if __name__ == "__main__":
    unittest.main()
