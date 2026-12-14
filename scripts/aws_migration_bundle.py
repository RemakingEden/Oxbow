"""Validate a sealed Compose project backup before staging or importing it."""

import hashlib
import json
import os
from dataclasses import dataclass
from pathlib import Path
import re
import stat


MAX_MANIFEST_BYTES = 64 * 1024 * 1024
MAX_ENTRIES = 250_000
MAX_PATH_LENGTH = 4096
MAX_TREE_DEPTH = 64
UUID = r"[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}"
ORIGINAL = re.compile(r"photos/originals/" + UUID + r"\.jpg\Z")
DERIVED = re.compile(
    r"photos/stabilised/" + UUID + r"/" + UUID
    + r"/(?:sift_similarity|ecc_rigid|sift_perspective)/[1-9][0-9]*/[1-9][0-9]*/"
    + UUID + r"\.png\Z"
)


class BundleError(Exception):
    """The backup is incomplete, unsupported, or unsafe to import."""


@dataclass(frozen=True)
class BundleFile:
    path: str
    length: int
    checksum: str


@dataclass(frozen=True)
class Bundle:
    root: Path
    installation_id: str
    schema_version: int
    counts: dict[str, int]
    files: tuple[BundleFile, ...]
    manifest_checksum: str
    project_config: dict


def _check(condition, message):
    if not condition:
        raise BundleError(message)


def _safe_path(value):
    return (
        isinstance(value, str)
        and 0 < len(value) <= MAX_PATH_LENGTH
        and "\\" not in value
        and "\x00" not in value
        and len(value.split("/")) <= MAX_TREE_DEPTH
        and all(part not in ("", ".", "..") for part in value.split("/"))
    )


def _read_regular(path, maximum=None):
    _check(stat.S_ISREG(path.lstat().st_mode), "Backup metadata is not a regular file")
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        _check(stat.S_ISREG(before.st_mode), "Backup contains a non-regular file")
        if maximum is not None:
            _check(before.st_size <= maximum, "Backup metadata exceeds limits")
        chunks = []
        length = 0
        while True:
            block = os.read(descriptor, 1024 * 1024)
            if not block:
                break
            chunks.append(block)
            length += len(block)
            if maximum is not None:
                _check(length <= maximum, "Backup metadata exceeds limits")
        _check(os.fstat(descriptor).st_size == before.st_size, "Backup changed during verification")
        return b"".join(chunks)
    finally:
        os.close(descriptor)


def _file_facts(root, relative):
    path = root / relative
    _check(stat.S_ISREG(path.lstat().st_mode), "Backup contains a non-regular file")
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        before = os.fstat(descriptor)
        _check(stat.S_ISREG(before.st_mode), "Backup contains a non-regular file")
        digest = hashlib.sha256()
        length = 0
        while True:
            block = os.read(descriptor, 1024 * 1024)
            if not block:
                break
            digest.update(block)
            length += len(block)
        after = os.fstat(descriptor)
        _check(before.st_size == length == after.st_size, "Backup changed during verification")
        return BundleFile(relative, length, digest.hexdigest())
    finally:
        os.close(descriptor)


def _inventory(root):
    directories = []
    files = []

    def visit(directory, relative, depth):
        _check(depth <= MAX_TREE_DEPTH, "Backup tree exceeds limits")
        with os.scandir(directory) as children:
            for entry in children:
                name = entry.name
                child = name if not relative else relative + "/" + name
                if relative == "" and child in ("manifest.json", "COMPLETE"):
                    continue
                _check(_safe_path(child), "Unsafe backup path")
                mode = entry.stat(follow_symlinks=False).st_mode
                if stat.S_ISDIR(mode):
                    directories.append(child)
                    visit(entry.path, child, depth + 1)
                elif stat.S_ISREG(mode):
                    files.append(child)
                else:
                    raise BundleError("Backup contains a symlink or special file")
                _check(len(directories) <= MAX_ENTRIES and len(files) <= MAX_ENTRIES,
                       "Backup inventory exceeds limits")

    visit(root, "", 0)
    return sorted(directories), sorted(files)


def validate_bundle(root):
    """Return the facts of one complete, quiescent format-2 backup."""
    root = Path(root)
    try:
        _check(stat.S_ISDIR(root.lstat().st_mode), "Backup root is not a directory")
        raw = _read_regular(root / "manifest.json", MAX_MANIFEST_BYTES)
        seal = _read_regular(root / "COMPLETE", 65)
        manifest_checksum = hashlib.sha256(raw).hexdigest()
        _check(seal == (manifest_checksum + "\n").encode(), "Backup seal does not match")
        manifest = json.loads(raw)
        _check(isinstance(manifest, dict), "Invalid backup manifest")
        _check(manifest.get("formatVersion") == 2 and manifest.get("postgresMajor") == 16,
               "Unsupported backup format")
        versions = manifest.get("schemaVersions")
        _check(versions in (list(range(1, 8)), list(range(1, 10)), list(range(1, 12))),
               "Unsupported backup schema")
        installation_id = manifest.get("installationId")
        _check(isinstance(installation_id, str) and re.fullmatch(UUID, installation_id),
               "Invalid installation identity")
        counts = manifest.get("counts")
        _check(isinstance(counts, dict) and all(type(counts.get(key)) is int and counts[key] >= 0
                                               for key in ("baselines", "observations", "pending")),
               "Invalid backup counts")
        _check(counts["pending"] == 0, "Pending observations must be resolved before import")
        _check(isinstance(manifest.get("projectDigest"), str)
               and re.fullmatch(r"[a-f0-9]{64}", manifest["projectDigest"]),
               "Invalid backup project digest")
        _check(isinstance(manifest.get("createdAt"), str) and manifest["createdAt"],
               "Invalid backup creation time")
        project_config = manifest.get("projectConfig")
        _check(isinstance(project_config, dict) and isinstance(project_config.get("name"), str)
               and isinstance(project_config.get("allowVisitorSpotCreation"), bool)
               and isinstance(project_config.get("map"), dict)
               and isinstance(project_config["map"].get("tileUrl"), str)
               and isinstance(project_config["map"].get("attribution"), str)
               and isinstance(project_config.get("stabilisation"), dict)
               and isinstance(project_config["stabilisation"].get("enabled"), bool)
               and isinstance(project_config["stabilisation"].get("methods"), list)
               and isinstance(project_config["stabilisation"].get("defaultMethod"), str),
               "Invalid backup project configuration")
        expected_directories = manifest.get("directories")
        expected_files = manifest.get("files")
        _check(isinstance(expected_directories, list) and isinstance(expected_files, list)
               and len(expected_directories) <= MAX_ENTRIES and len(expected_files) <= MAX_ENTRIES,
               "Invalid backup inventory")
        _check(all(_safe_path(item) and (item.startswith("photos/") or item == "photos")
                   for item in expected_directories), "Unsafe backup directory")
        _check(len(set(expected_directories)) == len(expected_directories), "Duplicate backup directory")
        entries = []
        for item in expected_files:
            _check(isinstance(item, dict) and _safe_path(item.get("path"))
                   and type(item.get("length")) is int and item["length"] >= 0
                   and isinstance(item.get("checksum"), str)
                   and re.fullmatch(r"[a-f0-9]{64}", item["checksum"]),
                   "Invalid backup file entry")
            file = BundleFile(item["path"], item["length"], item["checksum"])
            _check(file.path == "database.dump" or ORIGINAL.fullmatch(file.path)
                   or DERIVED.fullmatch(file.path), "Unsupported backup photo path")
            entries.append(file)
        _check(len({item.path for item in entries}) == len(entries)
               and any(item.path == "database.dump" for item in entries),
               "Duplicate or missing backup file")
        directories, files = _inventory(root)
        _check(directories == sorted(expected_directories)
               and files == sorted(item.path for item in entries),
               "Backup inventory does not match manifest")
        for item in entries:
            _check(_file_facts(root, item.path) == item,
                   "Backup payload checksum or length differs")
        return Bundle(root, installation_id, versions[-1], counts,
                      tuple(entries), manifest_checksum, project_config)
    except (OSError, ValueError, TypeError, RecursionError) as error:
        raise BundleError("Backup is missing, unreadable, or invalid") from error
