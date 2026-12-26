"""A reused build folder must not report strings from sources this checkout lacks."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

COMMON = Path(__file__).resolve().parents[1] / "l10n/strings-common.sh"


class StringsdataLeftovers(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        (self.root / "Scripts/l10n").mkdir(parents=True)
        shutil.copy(COMMON, self.root / "Scripts/l10n")

    def add(self, name, *, source_exists):
        source = self.root / f"Sources/App/{name}.swift"
        source.parent.mkdir(parents=True, exist_ok=True)
        if source_exists:
            source.touch()
        data = (self.root / "build/out/Intermediates.noindex/KeyPath.build/Debug/App-t.build"
                / f"{name}.stringsdata")
        data.parent.mkdir(parents=True, exist_ok=True)
        data.write_text(json.dumps({"source": str(source), "tables": {}}))

    def files(self):
        return subprocess.run(
            ["bash", "-c", 'set -euo pipefail; source Scripts/l10n/strings-common.sh; L10N_MODULES=App; '
                           'l10n_stringsdata_files "$PWD/build"'],
            cwd=self.root, capture_output=True, text=True)

    def test_skips_only_files_whose_source_is_gone(self):
        self.add("Kept", source_exists=True)
        self.add("FromAnotherBranch", source_exists=False)
        result = self.files()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([Path(line).stem for line in result.stdout.splitlines()], ["Kept"])

    def test_nothing_current_or_a_missing_module_fails(self):
        self.assertNotEqual(self.files().returncode, 0)
        self.add("FromAnotherBranch", source_exists=False)
        self.assertNotEqual(self.files().returncode, 0)


if __name__ == "__main__":
    unittest.main()
