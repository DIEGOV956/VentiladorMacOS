#!/usr/bin/env python3
"""Validate the shipped graph's integrity and absence of authoring paths."""

import hashlib
import json
from pathlib import Path
import unittest


ASSET = Path(__file__).resolve().parents[2] / "Assets/CoreAI/ThermalShadow.aimodel"


class CoreAIShadowAssetTests(unittest.TestCase):
    def test_compiler_bytecode_matches_its_unmodified_sha256(self):
        bytecode = (ASSET / "main.mlirb").read_bytes()
        self.assertEqual((ASSET / "main.hash").read_bytes(), hashlib.sha256(bytecode).digest())

    def test_asset_has_no_personal_machine_paths(self):
        for path in ASSET.rglob("*"):
            self.assertFalse(path.is_symlink())
            if path.is_file():
                content = path.read_bytes()
                for forbidden in (b"/Users/", b"/var/folders/", b"com~apple~CloudDocs", b"C:\\Users\\"):
                    self.assertNotIn(forbidden, content, str(path.relative_to(ASSET)))

    def test_weight_free_input_contract_and_bounded_payload(self):
        metadata = json.loads((ASSET / "metadata.json").read_text())
        self.assertEqual(
            metadata["creatorDefinedMetadata"]["ventiladorInputContract"],
            "features10-parameters321-float32-v1",
        )
        self.assertEqual(metadata["license"], "MIT")
        files = [path for path in ASSET.rglob("*") if path.is_file()]
        self.assertEqual({path.name for path in files}, {"main.hash", "main.mlirb", "metadata.json"})
        self.assertLess(sum(path.stat().st_size for path in files), 32 * 1024)


if __name__ == "__main__":
    unittest.main()
