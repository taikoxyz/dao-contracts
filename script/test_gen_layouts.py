#!/usr/bin/env python3
"""Tests for gen-layouts.sh, on a small project of its own. Needs forge. Run: python3 script/test_gen_layouts.py"""

import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent / "gen-layouts.sh"
HEADER = "// SPDX-License-Identifier: MIT\npragma solidity ^0.8.17;\n"
IMPORT = 'import "./Foo_Layout.sol"; // DO NOT DELETE'


class GenLayouts(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.layout_file = self.root / "src" / "Foo_Layout.sol"
        self.layout_file.parent.mkdir()
        self.layout_file.write_text(HEADER)
        (self.root / "foundry.toml").write_text(
            '[profile.default]\nsolc = "0.8.17"\nextra_output = ["storageLayout"]\n'
        )

    def write_contract(self, import_line, variables="uint256 public bar;"):
        (self.root / "src" / "Foo.sol").write_text(f"{HEADER}{import_line}\ncontract Foo {{ {variables} }}\n")

    def run_in_project(self, *command):
        return subprocess.run(command, cwd=self.root, capture_output=True, text=True, check=False)

    def generate(self):
        return self.run_in_project(str(SCRIPT), "src/Foo.sol:Foo")

    def assert_generated(self, variable):
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertRegex(self.layout_file.read_text(), rf"//\s+{variable}\s+\| uint256\s+\| Slot: ")

    def test_layout_is_generated_without_a_build(self):
        self.write_contract(IMPORT)
        self.assert_generated("bar")

    def test_layout_is_updated_when_the_contract_changed_after_a_build(self):
        self.write_contract(IMPORT)
        build = self.run_in_project("forge", "build")
        self.assertEqual(build.returncode, 0, build.stdout + build.stderr)
        self.write_contract(IMPORT, "uint256 public bar; uint256 public baz;")
        self.assert_generated("baz")

    def test_layout_that_is_not_compiled_in_fails(self):
        for import_line in ("", f"// {IMPORT}", f"/*\n{IMPORT}\n*/"):
            with self.subTest(import_line=import_line):
                self.write_contract(import_line)
                result = self.generate()
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("must import ./Foo_Layout.sol", result.stdout)
                self.assertEqual(self.layout_file.read_text(), HEADER)


if __name__ == "__main__":
    unittest.main()
