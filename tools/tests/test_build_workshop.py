import hashlib
import importlib.util
import json
from pathlib import Path
import struct
import tempfile
import unittest
import zipfile
from unittest.mock import patch

script = Path(__file__).resolve().parents[1] / "build_workshop.py"
spec = importlib.util.spec_from_file_location("builder", script)
builder = importlib.util.module_from_spec(spec)
spec.loader.exec_module(builder)


class WorkshopBuildTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ("First", "Second"):
            mod = self.root / "mods" / name / "Contents/mods" / name
            (mod / "common").mkdir(parents=True)
            (mod / "42/media/lua").mkdir(parents=True)
            (mod / "42/mod.info").write_text(f"name={name}\nid={name}\n")
            (mod / "42/media/lua/main.lua").write_text("return true\n")
            (self.root / "mods" / name / "tests").mkdir()
            (self.root / "mods" / name / "tests/secret.lua").write_text("not for upload")
            (mod / ".DS_Store").write_bytes(b"junk")
        (self.root / "upstream").mkdir()
        (self.root / "upstream/reference.lua").write_text("not for upload")
        (self.root / "workshop").mkdir()
        self.config = {"name": "ZondreExtra", "version": "0.1.0", "preview": "preview.png",
                       "mods": [{"id": n, "source": f"mods/{n}/Contents/mods/{n}"} for n in ("First", "Second")]}
        (self.root / "workshop/package.json").write_text(json.dumps(self.config))
        self.metadata = b"version=1\ntitle=ZondreExtra\nvisibility=unlisted\n"
        (self.root / "workshop/workshop.txt").write_bytes(self.metadata)
        # Minimal header fixture; production preview is a complete existing PNG.
        (self.root / "preview.png").write_bytes(b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + struct.pack(">II", 512, 512))

    def collect(self, item_id=None):
        return builder.collect(self.root, self.config, self.metadata, item_id)

    def test_single_item_two_mod_ids_and_empty_common(self):
        files, dirs, manifest = self.collect()
        self.assertEqual(manifest["mods"], ["First", "Second"])
        self.assertIn("ZondreExtra/Contents/mods/First/common/", dirs)
        self.assertIn("ZondreExtra/Contents/mods/Second/42/mod.info", files)
        self.assertIsNone(manifest["workshop_id"])
        self.assertNotIn(b"id=", files["ZondreExtra/workshop.txt"])

    def test_excludes_dev_upstream_and_hidden_files(self):
        files, _, _ = self.collect()
        self.assertFalse(any("upstream" in p or "tests" in p or ".DS_Store" in p for p in files))

    def test_third_mod_keeps_both_numeric_version_branches(self):
        source = "mods/Third/Contents/mods/Third"
        mod = self.root / source
        (mod / "common").mkdir(parents=True)
        for branch in ("42.20", "42.21"):
            (mod / branch).mkdir()
            (mod / branch / "mod.info").write_text("name=Third\nid=Third\n")
        self.config["mods"].append({"id": "Third", "source": source})
        files, dirs, manifest = self.collect("3812237939")
        self.assertEqual(manifest["mods"], ["First", "Second", "Third"])
        for branch in ("common", "42.20", "42.21"):
            for folder in ("AnimSets", "actiongroups"):
                self.assertIn(f"ZondreExtra/Contents/mods/Third/{branch}/media/{folder}/", dirs)
        for branch in ("42.20", "42.21"):
            self.assertIn(f"ZondreExtra/Contents/mods/Third/{branch}/mod.info", files)
        (mod / "42.20/mod.info").write_text("id=Wrong\n")
        with self.assertRaisesRegex(ValueError, "Unexpected Mod ID"):
            self.collect()

    def test_adds_one_id_for_subsequent_updates(self):
        files, _, manifest = self.collect("1234567890")
        self.assertEqual(manifest["workshop_id"], "1234567890")
        self.assertEqual(files["ZondreExtra/workshop.txt"].count(b"id=1234567890"), 1)

    def test_renamed_mod_guid_namespace_and_targets_validated(self):
        mod = self.root / self.config["mods"][0]["source"]
        self.config["mods"][0]["validate_guid_namespace"] = True
        (mod / "common/media").mkdir()
        guid = "03df4811-fa10-4668-bd7e-7d34e9b61f54"
        (mod / "common/media/fileGuidTable.xml").write_text(
            f"<fileGuidTable><files><path>media/base.xml</path><guid>{guid}</guid></files></fileGuidTable>")
        target = mod / "42/media/base.xml"
        target.write_text("<animNode/>")
        child = mod / "42/media/child.xml"
        child.write_text(f'<animNode x_extends="First-{guid}"/>')
        self.collect()
        child.write_text(f'<animNode x_extends="OldMod-{guid}"/>')
        with self.assertRaisesRegex(ValueError, "Wrong GUID namespace"):
            self.collect()
        child.write_text(f'<animNode x_extends="First-{guid}"/>')
        target.unlink()
        with self.assertRaisesRegex(ValueError, "GUID target missing"):
            self.collect()

    def test_invalid_zero_or_non_numeric_id_rejected(self):
        for value in ("0", "-1", "invalid", str(2**64)):
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.collect(value)

    def test_mismatched_mod_id_rejected(self):
        self.config["mods"][0]["id"] = "Wrong"
        with self.assertRaisesRegex(ValueError, "Unexpected Mod ID"):
            self.collect()

    def test_duplicate_mod_rejected(self):
        self.config["mods"].append(self.config["mods"][0])
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            self.collect()

    def test_symlink_rejected(self):
        source = self.root / self.config["mods"][0]["source"]
        (source / "42/media/secret").symlink_to(self.root / "upstream/reference.lua")
        with self.assertRaisesRegex(ValueError, "Symlink"):
            self.collect()

    def test_external_source_rejected(self):
        self.config["mods"][0]["source"] = "../outside"
        with self.assertRaisesRegex(ValueError, "outside"):
            self.collect()

    def test_shell_script_in_content_rejected(self):
        source = self.root / self.config["mods"][0]["source"]
        (source / "42/unsafe.sh").write_text("exit 0")
        with self.assertRaisesRegex(ValueError, "forbidden"):
            self.collect()

    def test_preview_dimensions_rejected(self):
        (self.root / "preview.png").write_bytes(b"\x89PNG\r\n\x1a\n" + b"\x00\x00\x00\rIHDR" + struct.pack(">II", 512, 256))
        with self.assertRaisesRegex(ValueError, "256x256"):
            self.collect()

    def test_manifest_mismatch_preserves_previous_archive(self):
        output = self.root / "dist/ZondreExtra.zip"
        builder.build(self.root, output)
        previous = output.read_bytes()
        files, dirs, manifest = self.collect()
        files["ZondreExtra/workshop.txt"] += b"title=Changed\n"
        with patch.object(builder, "collect", return_value=(files, dirs, manifest)):
            with self.assertRaisesRegex(ValueError, "does not match manifest: ZondreExtra/workshop.txt"):
                builder.build(self.root, output)
        self.assertEqual(output.read_bytes(), previous)

    def test_deterministic_zip_and_previous_build_survives_failure(self):
        output = self.root / "dist/ZondreExtra.zip"
        manifest = builder.build(self.root, output)
        first = output.read_bytes()
        builder.build(self.root, output)
        self.assertEqual(first, output.read_bytes())
        with zipfile.ZipFile(output) as archive:
            self.assertIsNone(archive.testzip())
            self.assertIn("ZondreExtra/Contents/mods/First/common/", archive.namelist())
            for path, digest in manifest["files"].items():
                self.assertEqual(hashlib.sha256(archive.read(path)).hexdigest(), digest)
        (self.root / "preview.png").write_bytes(b"bad")
        with self.assertRaises(ValueError):
            builder.build(self.root, output)
        self.assertEqual(first, output.read_bytes())


if __name__ == "__main__":
    unittest.main()
