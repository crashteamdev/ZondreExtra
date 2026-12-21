"""Build a single Workshop upload folder in a ZIP; never upload or touch a server."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import struct
import tempfile
import zipfile
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parent.parent
BLOCKED = {".exe", ".dll", ".bat", ".app", ".dylib", ".sh", ".so", ".zip",
           ".py", ".java", ".class", ".pyc"}


def source_path(root, relative):
    candidate = root / relative
    if not candidate.resolve().is_relative_to(root.resolve()):
        raise ValueError(f"Source outside repository: {relative}")
    if candidate.is_symlink():
        raise ValueError(f"Symlink is not allowed: {relative}")
    return candidate


def properties(data):
    return dict(line.split("=", 1) for line in data.decode("utf-8-sig").splitlines()
                if "=" in line and not line.startswith("#"))


def validate_guid_namespace(source, mod_id, infos):
    """PZ prefixes fileGuidTable keys with the active Mod ID, not Lua namespace."""
    guid_pattern = re.compile(r"([A-Za-z0-9_-]+)-([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})")
    branches = [info.parent for info in infos if info.parent.name != "common"]
    for branch in branches:
        roots = [source / "common", branch]
        entries = {}
        for root in roots:
            table = root / "media/fileGuidTable.xml"
            if not table.exists():
                continue
            for node in ET.parse(table).getroot().findall("files"):
                guid, path = node.findtext("guid"), node.findtext("path")
                if not guid or not path:
                    raise ValueError(f"Invalid GUID table entry in {table}")
                entries[guid.lower()] = path
        for guid, path in entries.items():
            # Match the game's common/version overlay, never accept an outside path.
            candidates = [root / path for root in roots]
            if not any(p.is_file() and p.resolve().is_relative_to(source.resolve()) for p in candidates):
                raise ValueError(f"GUID target missing in {branch.name}: {guid} -> {path}")
        for root in roots:
            for xml in root.rglob("*.xml"):
                for prefix, guid in guid_pattern.findall(xml.read_text(errors="strict")):
                    if guid.lower() in entries and prefix != mod_id:
                        raise ValueError(f"Wrong GUID namespace in {xml}: {prefix}, expected {mod_id}")


def collect(root, config, metadata, workshop_id=None):
    name = config["name"]
    if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
        raise ValueError("Package name must be a simple directory name")
    files, dirs, ids, names = {}, set(), set(), set()
    for mod in config["mods"]:
        source = source_path(root, mod["source"])
        expected = mod["id"]
        if not source.is_dir() or not (source / "common").is_dir():
            raise ValueError(f"Missing mod folder/common: {source}")
        infos = [p for p in source.glob("*/mod.info")
                 if p.parent.name == "common" or re.fullmatch(r"\d+(?:\.\d+)*", p.parent.name)]
        if not infos or not any(p.parent.name.startswith("42") for p in infos):
            raise ValueError(f"Missing B42 mod.info: {source}")
        for info in infos:
            if properties(info.read_bytes()).get("id", "").strip() != expected:
                raise ValueError(f"Unexpected Mod ID in {info}")
        if mod.get("validate_guid_namespace"):
            validate_guid_namespace(source, expected, infos)
        if expected.casefold() in ids or source.name.casefold() in names:
            raise ValueError(f"Duplicate Mod ID/folder: {expected}")
        ids.add(expected.casefold())
        names.add(source.name.casefold())
        prefix = f"{name}/Contents/mods/{source.name}"
        # The 42.22 dedicated server walks both paths in every active mod layer.
        layers = {"common"} | {info.parent.name for info in infos}
        for layer in layers:
            for folder in ("AnimSets", "actiongroups"):
                dirs.add(f"{prefix}/{layer}/media/{folder}/")
        dirs.add(f"{prefix}/common/")
        for path in sorted(source.rglob("*")):
            relative = path.relative_to(source)
            if path.is_symlink():
                raise ValueError(f"Symlink is not allowed: {path}")
            if any(part.startswith(".") or part == "__pycache__" for part in relative.parts):
                continue
            archive_path = f"{prefix}/{relative.as_posix()}"
            if path.is_dir():
                dirs.add(archive_path + "/")
            elif path.is_file():
                if path.suffix.lower() in BLOCKED:
                    raise ValueError(f"Non-game/forbidden file in mod: {path}")
                files[archive_path] = path.read_bytes()
    if not ids:
        raise ValueError("Package contains no mods")
    preview = source_path(root, config["preview"]).read_bytes()
    if len(preview) < 24 or preview[:8] != b"\x89PNG\r\n\x1a\n" or preview[12:16] != b"IHDR":
        raise ValueError("Preview must be a PNG")
    width, height = struct.unpack(">II", preview[16:24])
    # Verified against SteamWorkshopItem.validatePreviewImage in PZ 42.21.
    if width != height or width not in (256, 512) or len(preview) > 1_024_000:
        raise ValueError("Preview must be 256x256 or 512x512, at most 1,024,000 bytes")
    text = metadata.decode("utf-8-sig")
    values = properties(metadata)
    if values.get("version") != "1" or values.get("visibility") not in {
        "public", "friendsOnly", "private", "unlisted"
    }:
        raise ValueError("Invalid workshop.txt version/visibility")
    item_id = workshop_id if workshop_id is not None else values.get("id", "").strip()
    if item_id and (not re.fullmatch(r"[1-9][0-9]*", item_id) or int(item_id) >= 2**64):
        raise ValueError("Workshop ID must be a positive Steam item ID; omit it for first upload")
    lines = [line for line in text.splitlines() if not line.startswith("id=")]
    if item_id:
        lines.insert(1, "id=" + item_id)
    files[f"{name}/workshop.txt"] = ("\n".join(lines) + "\n").encode("utf-8")
    files[f"{name}/preview.png"] = preview
    hashes = {path: hashlib.sha256(data).hexdigest() for path, data in sorted(files.items())}
    digest = hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()
    manifest = {"package": name, "version": config["version"], "workshop_id": item_id or None,
                "mods": [m["id"] for m in config["mods"]], "content_sha256": digest,
                "files": hashes, "publication_permissions": "not verified"}
    files[f"{name}/build-manifest.json"] = (json.dumps(manifest, indent=2) + "\n").encode()
    for path in files:
        for parent in PurePosixPath(path).parents:
            if str(parent) != ".":
                dirs.add(str(parent) + "/")
    # Only Contents/mods is uploaded. Helpers/credits stay beside Contents.
    files[f"{name}/PUBLISHING.txt"] = (
        "Local package; uploading is a separate manual action.\n"
        "Obtain original authors' permissions before republishing forks/assets, even unlisted.\n"
        "https://projectzomboid.com/blog/modding-policy/\n"
        "Extract ZondreExtra into %UserProfile%\\Zomboid\\Workshop\\ on the Steam/PZ PC.\n"
        "In PZ: Workshop > Create and update items > ZondreExtra.\n"
        "First upload: no id field. Later: build with --workshop-id YOUR_ZONDREEXTRA_ITEM_ID.\n"
        "Keep the same ID on updates; do not use an original author's ID or White Choir's ID.\n"
        "Original mods must not be enabled together with their Zondre forks.\n"
        "See workshop.txt for the complete included mod list and original credits.\n"
    ).encode()
    return files, dirs, manifest


def archived_sha256(archive_path, member):
    digest = hashlib.sha256()
    with zipfile.ZipFile(archive_path) as archive, archive.open(member) as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def build(root, output, workshop_id=None):
    if output.suffix.lower() != ".zip":
        raise ValueError("Output must be a generated .zip archive")
    config = json.loads((root / "workshop/package.json").read_text())
    files, dirs, manifest = collect(root, config, (root / "workshop/workshop.txt").read_bytes(), workshop_id)
    output.parent.mkdir(parents=True, exist_ok=True)
    # A failed build leaves the previous archive intact. Only replace this generated ZIP.
    with tempfile.NamedTemporaryFile(dir=output.parent, prefix=".workshop-", suffix=".zip", delete=False) as temp:
        temporary = Path(temp.name)
    try:
        with zipfile.ZipFile(temporary, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for path in sorted(dirs | set(files)):
                info = zipfile.ZipInfo(path, date_time=(1980, 1, 1, 0, 0, 0))
                info.create_system = 3
                info.external_attr = ((0o40755 if path.endswith("/") else 0o100644) << 16)
                info.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(info, files.get(path, b""))
        with zipfile.ZipFile(temporary) as archive:
            if archive.testzip() is not None:
                raise ValueError("ZIP integrity check failed")
        for member, expected in manifest["files"].items():
            if archived_sha256(temporary, member) != expected:
                raise ValueError(f"ZIP content does not match manifest: {member}")
        os.replace(temporary, output)
    finally:
        temporary.unlink(missing_ok=True)
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workshop-id", help="Your ZondreExtra Workshop item ID for subsequent updates")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/ZondreExtra.zip")
    args = parser.parse_args()
    try:
        manifest = build(ROOT, args.output.resolve(), args.workshop_id)
    except (ValueError, KeyError, OSError) as error:
        parser.exit(1, f"Build failed: {error}\n")
    print(f"Built: {args.output.resolve()}")
    print("Included Mod IDs: " + ";".join(manifest["mods"]))
    print("Workshop ID: " + str(manifest["workshop_id"] or "new item (no id field)"))
    print("Content SHA-256: " + manifest["content_sha256"])
    print("NOTICE: permissions to republish third-party mods/assets are not verified. No upload performed.")


if __name__ == "__main__":
    main()
