#!/usr/bin/env python3
"""Tests for gen-layouts.sh, on a small project of its own. Needs forge. Run: python3 script/test_gen_layouts.py"""

import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "gen-layouts.sh"
IMPORT = 'import "./Foo_Layout.sol"; // DO NOT DELETE'


class GenLayouts(unittest.TestCase):
    def generate(self, import_line):
        """Runs the script on a contract with the given import line. Returns its result and the layout file."""
        with tempfile.TemporaryDirectory() as root:
            src = Path(root, "src")
            src.mkdir()
            Path(root, "foundry.toml").write_text(
                '[profile.default]\nsolc = "0.8.17"\nextra_output = ["storageLayout"]\n'
            )
            (src / "Foo_Layout.sol").write_text("// SPDX-License-Identifier: MIT\npragma solidity ^0.8.17;\n")
            (src / "Foo.sol").write_text(
                "// SPDX-License-Identifier: MIT\npragma solidity ^0.8.17;\n"
                f"{import_line}\ncontract Foo {{ uint256 public bar; }}\n"
            )
            result = subprocess.run(
                [str(SCRIPT), "src/Foo.sol:Foo"], cwd=root, capture_output=True, text=True, check=False
            )
            return result, (src / "Foo_Layout.sol").read_text()

    def test_imported_layout_is_generated(self):
        result, layout = self.generate(IMPORT)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(layout, r"//\s+bar\s+\| uint256\s+\| Slot: 0")

    def test_layout_that_is_not_compiled_in_fails(self):
        for import_line in ("", f"// {IMPORT}", f"/*\n{IMPORT}\n*/"):
            with self.subTest(import_line=import_line):
                result, layout = self.generate(import_line)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("must import ./Foo_Layout.sol", result.stdout)
                self.assertNotIn("bar", layout)


if __name__ == "__main__":
    unittest.main()
