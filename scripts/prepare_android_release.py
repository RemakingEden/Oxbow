#!/usr/bin/env python3
"""Choose the next Android release version and update pubspec.yaml."""

from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Callable


VERSION_LINE = re.compile(r"^version: (\d+)\.(\d+)\.(\d+)\+(\d+)$", re.MULTILINE)
LEGACY_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)\+(\d+)$")
PUBLIC_TAG = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")


@dataclass(frozen=True, order=True)
class AndroidVersion:
    major: int
    minor: int
    patch: int
    build: int

    def __str__(self) -> str:
        return f"{self.major}.{self.minor}.{self.patch}+{self.build}"

    @property
    def visible(self) -> tuple[int, int, int]:
        return self.major, self.minor, self.patch


def parse_pubspec_version(contents: str) -> AndroidVersion:
    match = VERSION_LINE.search(contents)
    if match is None:
        raise ValueError("app/pubspec.yaml must contain version: MAJOR.MINOR.PATCH+BUILD")
    return AndroidVersion(*(int(part) for part in match.groups()))


def read_tag_pubspec(tag_name: str) -> str:
    result = subprocess.run(
        ["git", "show", f"{tag_name}:app/pubspec.yaml"],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout


def parse_release_tags(
    tag_names: list[str],
    read_pubspec: Callable[[str], str] = read_tag_pubspec,
) -> list[AndroidVersion]:
    versions = []
    for tag_name in tag_names:
        legacy_match = LEGACY_TAG.fullmatch(tag_name)
        if legacy_match is not None:
            versions.append(AndroidVersion(*(int(part) for part in legacy_match.groups())))
            continue

        public_match = PUBLIC_TAG.fullmatch(tag_name)
        if public_match is None:
            continue
        version = parse_pubspec_version(read_pubspec(tag_name))
        visible = tuple(int(part) for part in public_match.groups())
        if version.visible != visible:
            raise ValueError(f"Release tag {tag_name} does not match its pubspec version")
        versions.append(version)
    return versions


def next_version(
    current: AndroidVersion,
    released_versions: list[AndroidVersion],
    tags_on_head: set[str],
) -> AndroidVersion:
    latest = max(released_versions, default=None)
    if latest is None:
        return current

    public_tag = f"v{current.major}.{current.minor}.{current.patch}"
    if (f"v{current}" in tags_on_head or public_tag in tags_on_head) and current >= latest:
        return current

    next_build = max(current.build, latest.build + 1)
    if current.visible > latest.visible:
        return AndroidVersion(*current.visible, next_build)
    return AndroidVersion(latest.major, latest.minor, latest.patch + 1, next_build)


def git_tag_names(*args: str) -> list[str]:
    result = subprocess.run(
        ["git", "tag", *args], check=True, capture_output=True, text=True
    )
    return result.stdout.splitlines()


def main() -> None:
    pubspec_path = Path("app/pubspec.yaml")
    contents = pubspec_path.read_text()
    current = parse_pubspec_version(contents)
    version = next_version(
        current,
        parse_release_tags(git_tag_names("--list", "v*")),
        set(git_tag_names("--points-at", "HEAD")),
    )
    if version != current:
        pubspec_path.write_text(VERSION_LINE.sub(f"version: {version}", contents, count=1))
    print(version)


if __name__ == "__main__":
    main()
