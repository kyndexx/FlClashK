#!/usr/bin/env python3
"""Offline release preparation for FlClash K CI artifacts."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import stat
import subprocess
import sys
import zipfile
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

REPO = "kyndexx/FlClashK"
REMOTE = "https://github.com/kyndexx/FlClashK.git"
REF = "refs/heads/k/stable"
WORKFLOW_NAME = "FlClashK build"
WORKFLOW_PATH = ".github/workflows/k-build.yml"
PRODUCT = "FlClashK"
SUBMODULES = {
    "concord": "https://github.com/kyndexx/concord-k.git",
    "plugins/prism_ui": "https://github.com/chen08209/prism_ui.git",
}
TAG_RE = re.compile(
    r"^v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)-k\.([1-9]\d*)$"
)
K_LIKE_RE = re.compile(r"^v\d+\.\d+\.\d+-k(?:[.+-].*)?$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
PLATFORMS = {
    "windows-amd64": ("windows", "amd64"),
    "windows-arm64": ("windows", "arm64"),
    "macos-amd64": ("macos", "amd64"),
    "macos-arm64": ("macos", "arm64"),
    "linux-amd64": ("linux", "amd64"),
    "linux-arm64": ("linux", "arm64"),
    "android": ("android", "universal"),
}
ANDROID_RELEASE_ARCHES = ("arm64", "armv7", "amd64")
METADATA_LIMIT = 1024 * 1024
TAGS_FILE_LIMIT = 64 * 1024
MAX_ZIP_ENTRIES = 32
CHUNK = 1024 * 1024

FORBIDDEN_WORKFLOW = (
    "secrets.",
    "contents: write",
    "write-all",
    "softprops/action-gh-release",
    "tool/publish.dart",
    "gh release",
    "api.github.com",
    "telegram",
    "fdroid",
    "homebrew",
    "concord-net",
    "chen08209",
)


class ReleaseError(Exception):
    pass


@dataclass(frozen=True)
class TagInfo:
    tag: str
    version: str
    upstream: tuple[int, int, int]
    sequence: int


@dataclass(frozen=True)
class AssetRecord:
    name: str
    sha256: str
    size: int
    arch: str
    form: str | None
    version: str
    channel: str
    commit: str


@dataclass
class Candidate:
    tag: TagInfo
    platform: str
    os: str
    target_arch: str
    commit: str
    channel: str
    signing: str
    checksum_name: str
    records: dict[str, AssetRecord]
    provenance: dict[str, Any]
    gitlinks: dict[str, str]


def _fail(message: str) -> None:
    raise ReleaseError(message)


def parse_target_tag(tag: str) -> TagInfo:
    match = TAG_RE.fullmatch(tag)
    if match is None:
        _fail(
            "tag must match vX.Y.Z-k.N with a positive integer N "
            "(for example v0.9.6-k.1)"
        )
    major, minor, patch, sequence = (int(part) for part in match.groups())
    return TagInfo(
        tag=tag,
        version=tag[1:],
        upstream=(major, minor, patch),
        sequence=sequence,
    )


def check_tag_sequence(target: str, existing_tags: list[str]) -> TagInfo:
    info = parse_target_tag(target)
    parsed: list[TagInfo] = []
    seen: set[str] = set()
    for raw in existing_tags:
        tag = raw.strip()
        if not tag:
            continue
        if tag in seen:
            _fail(f"existing tag list repeats {tag}")
        seen.add(tag)
        if not K_LIKE_RE.fullmatch(tag):
            continue
        parsed.append(parse_target_tag(tag))
    if target in seen:
        _fail(f"target K tag {target} already exists")
    by_sequence: dict[int, str] = {}
    for tag in parsed:
        previous = by_sequence.get(tag.sequence)
        if previous is not None:
            _fail(
                f"existing K tags {previous} and {tag.tag} reuse k.{tag.sequence}"
            )
        by_sequence[tag.sequence] = tag.tag
    latest = max(by_sequence) if by_sequence else 0
    expected = latest + 1
    if info.sequence < expected:
        _fail(
            f"K.N must not be lowered or reused: latest existing K.N is "
            f"k.{latest}, target is k.{info.sequence}; next is k.{expected}"
        )
    if info.sequence > expected:
        _fail(
            f"K.N must advance by one: latest existing K.N is k.{latest}, "
            f"expected k.{expected}, target is k.{info.sequence}"
        )
    return info


def _load_existing_tags(repo: Path, tags_file: str | None) -> list[str]:
    if tags_file is None:
        return _git(repo, ["tag", "--list"], "cannot list local git tags").splitlines()
    path = Path(tags_file)
    try:
        data = path.read_bytes()
    except OSError as error:
        _fail(f"cannot read existing tags file: {error.strerror or 'I/O error'}")
    if len(data) > TAGS_FILE_LIMIT:
        _fail("existing tags file is too large")
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        _fail("existing tags file is not UTF-8")
    tags: list[str] = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if any(char.isspace() for char in line):
            _fail("existing tags file must contain one tag per line")
        tags.append(line)
    return tags


def _git(repo: Path, args: list[str], problem: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="strict",
            timeout=30,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired, UnicodeDecodeError):
        _fail(problem)
    if result.returncode != 0:
        _fail(problem)
    return result.stdout


def _normalize_remote_url(url: str) -> str | None:
    value = url.strip()
    if value.startswith("git@") or value.startswith("ssh://"):
        return None
    try:
        parsed = urlsplit(value)
        port = parsed.port
    except ValueError:
        return None
    if parsed.scheme != "https" or (parsed.hostname or "").lower() != "github.com":
        return None
    if port not in (None, 443):
        return None
    path = parsed.path.rstrip("/")
    if path.endswith(".git"):
        path = path[:-4]
    return f"https://github.com{path}"


def _validate_repository(repo: Path, commit: str) -> tuple[str, dict[str, str]]:
    _git(repo, ["rev-parse", "--show-toplevel"], "repo is not a readable git checkout")
    origin = _normalize_remote_url(
        _git(repo, ["remote", "get-url", "origin"], "repo has no origin remote")
    )
    if origin != "https://github.com/kyndexx/FlClashK":
        _fail("repo origin must be https://github.com/kyndexx/FlClashK.git")
    resolved = _git(
        repo,
        ["rev-parse", "--verify", f"{commit}^{{commit}}"],
        "source commit is not present in the repo",
    ).strip()
    if resolved != commit:
        _fail("source commit did not resolve to the requested commit")
    workflow = _git(
        repo,
        ["show", f"{commit}:{WORKFLOW_PATH}"],
        "k-build.yml is missing at the source commit",
    )
    failures = workflow_failures(workflow)
    if failures:
        _fail("k-build.yml failed release checks:\n- " + "\n- ".join(failures))
    tree = _git(
        repo,
        ["ls-tree", commit, "--", "concord", "plugins/prism_ui"],
        "cannot read gitlinks at the source commit",
    )
    gitlinks: dict[str, str] = {}
    for line in tree.splitlines():
        match = re.fullmatch(r"160000 commit ([0-9a-f]{40})\t(.+)", line)
        if match is None or match.group(2) in gitlinks:
            _fail("source commit has malformed or duplicate submodule gitlinks")
        gitlinks[match.group(2)] = match.group(1)
    if set(gitlinks) != set(SUBMODULES):
        _fail("source commit must pin concord and plugins/prism_ui gitlinks")
    return workflow, gitlinks


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _step_blocks(lines: list[str]) -> list[list[str]]:
    starts = [
        index for index, line in enumerate(lines) if re.match(r"^\s*-\s+", line)
    ]
    blocks: list[list[str]] = []
    for start in starts:
        indent = _indent(lines[start])
        end = len(lines)
        for index in range(start + 1, len(lines)):
            line = lines[index]
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            line_indent = _indent(line)
            if line_indent < indent or (
                line_indent == indent and re.match(r"^\s*-\s+", line)
            ):
                end = index
                break
        blocks.append(lines[start:end])
    return blocks


def _trigger_names(lines: list[str]) -> list[str] | None:
    for index, line in enumerate(lines):
        if line.rstrip() != "on:":
            continue
        names: list[str] = []
        for child in lines[index + 1 :]:
            if not child.strip() or child.lstrip().startswith("#"):
                continue
            if _indent(child) == 0:
                break
            if _indent(child) == 2:
                match = re.match(r"^  ([A-Za-z_][\w-]*):", child)
                if match:
                    names.append(match.group(1))
        return names
    return None


def _trigger_block(lines: list[str], name: str) -> list[str]:
    for index, line in enumerate(lines):
        if line.rstrip() == "on:":
            end = len(lines)
            for stop in range(index + 1, len(lines)):
                if lines[stop].strip() and _indent(lines[stop]) == 0:
                    end = stop
                    break
            block = lines[index + 1 : end]
            for child_index, child in enumerate(block):
                if child.strip() == f"{name}:" and _indent(child) == 2:
                    result: list[str] = []
                    for item in block[child_index + 1 :]:
                        if not item.strip() or item.lstrip().startswith("#"):
                            continue
                        if _indent(item) <= 2:
                            break
                        result.append(item)
                    return result
    return []


def workflow_failures(text: str) -> list[str]:
    failures: list[str] = []
    lines = text.splitlines()
    lower = text.lower()
    for token in FORBIDDEN_WORKFLOW:
        if token in lower:
            failures.append(f"workflow contains forbidden token {token!r}")

    permissions = [
        index for index, line in enumerate(lines) if line.startswith("permissions:")
    ]
    if len(permissions) != 1:
        failures.append("workflow must have one top-level permissions block")
    else:
        block = lines[permissions[0] + 1 :]
        values: list[str] = []
        for line in block:
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if _indent(line) == 0:
                break
            values.append(line.strip())
        if values != ["contents: read"]:
            failures.append("workflow permissions must be only contents: read")
    if any(re.match(r"^\s+permissions:", line) for line in lines):
        failures.append("jobs may not override top-level permissions")

    triggers = _trigger_names(lines)
    if triggers is None or set(triggers) != {"push", "workflow_dispatch"}:
        failures.append("workflow triggers must be only push and workflow_dispatch")
    push = _trigger_block(lines, "push")
    push_text = "\n".join(push)
    if re.search(r"^\s*tags\s*:", push_text, re.MULTILINE):
        failures.append("workflow must not trigger on v* tag pushes")
    branches = [
        match.group(1).strip().strip("'\"")
        for line in push
        if (match := re.match(r"^\s*-\s*(.+?)\s*$", line))
    ]
    if branches != ["k/stable"]:
        failures.append("push triggers must target only k/stable")

    matrix_match = re.search(r"rows='(\[.*?\])'", text, re.DOTALL)
    expected_rows = {
        ("android", None, "ubuntu-latest"),
        ("windows", "amd64", "windows-2022"),
        ("linux", "amd64", "ubuntu-22.04"),
        ("macos", "arm64", "macos-latest"),
        ("macos", "amd64", "macos-latest"),
    }
    if matrix_match is None:
        failures.append("plan job lacks the expected rows JSON")
    else:
        try:
            rows = json.loads(matrix_match.group(1))
        except json.JSONDecodeError:
            rows = None
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            failures.append("plan job rows JSON is invalid")
        else:
            actual = {
                (row.get("platform"), row.get("arch"), row.get("os")) for row in rows
            }
            if actual != expected_rows:
                failures.append("build matrix does not match the approved hosts")
    if (
        "INCLUDE_ARM" not in text
        or "windows-11-arm" not in text
        or "ubuntu-24.04-arm" not in text
    ):
        failures.append("optional ARM desktop rows must stay behind INCLUDE_ARM")

    blocks = _step_blocks(lines)
    package_blocks = [
        block for block in blocks if "dart tool/package.dart" in "\n".join(block)
    ]
    if len(package_blocks) != 1:
        failures.append("workflow must have one dart tool/package.dart step")
    else:
        package_lines = [
            line.strip()
            for line in package_blocks[0]
            if not line.lstrip().startswith("#")
        ]
        package_text = " ".join(package_lines)
        for token in (
            "matrix.platform",
            "matrix.arch",
            "--arch",
            "macos",
            "--android-debug",
        ):
            if token not in package_text:
                failures.append(f"package step lacks {token!r}")
        if not re.search(r"(?:^|\s)-v(?:\s|$)", package_text):
            failures.append("package step lacks '-v'")
        if "--targets" in package_text:
            failures.append("package step must not select a subset with --targets")
        tag_matches = list(re.finditer(r"--tag(?:\s+|=)(\S+)", package_text))
        tag_values = [match.group(1).strip("'\"") for match in tag_matches]
        if not tag_values or any(
            not value or value.startswith("-") for value in tag_values
        ):
            failures.append(
                "package step must pass an explicit non-empty --tag value"
            )
        def guarded(index: int, line: str, platform: str) -> bool:
            if re.search(
                rf"matrix\.platform\s*==\s*['\"]{platform}['\"]", line
            ):
                return True
            context = " ".join(package_lines[max(0, index - 4) : index])
            return (
                re.search(
                    rf"if\s+\[\[.*?==\s*['\"]?{platform}['\"]?", context
                )
                is not None
            )

        for index, line in enumerate(package_lines):
            if "--android-debug" in line and not guarded(index, line, "android"):
                failures.append(
                    "--android-debug must be conditional on android only"
                )
        for index, line in enumerate(package_lines):
            if "--arch" in line and not guarded(index, line, "macos"):
                failures.append("--arch must be conditional on macos only")

    upload_blocks = [
        block
        for block in blocks
        if "actions/upload-artifact@v4" in "\n".join(block)
    ]
    if len(upload_blocks) != 1:
        failures.append("workflow must have one upload-artifact@v4 step")
    else:
        upload_text = "\n".join(upload_blocks[0])
        if not re.search(r"^\s*path:\s*\./dist\s*$", upload_text, re.MULTILINE):
            failures.append("upload-artifact must upload only ./dist")
        if not re.search(
            r"^\s*if-no-files-found:\s*error\s*$", upload_text, re.MULTILINE
        ):
            failures.append("upload-artifact must fail when no files are found")
        name_match = re.search(r"^\s*name:\s*(.+)$", upload_text, re.MULTILINE)
        name_expr = name_match.group(1) if name_match else ""
        for token in (
            "FlClashK-",
            "matrix.platform",
            "matrix.arch",
            "format('-{0}'",
            "matrix.platform == 'android'",
            "'-debug'",
        ):
            if token not in name_expr:
                failures.append(
                    f"upload artifact name lacks expected {token!r} format"
                )
    if "submodules: recursive" not in text:
        failures.append("build checkout must enable recursive submodules")
    if "dart tool/check_k_source.dart all" not in text:
        failures.append("build must run dart tool/check_k_source.dart all")
    return failures


def _asset_name(version: str, os_name: str, arch: str, extension: str, form: str | None = None) -> str:
    parts = [PRODUCT, version, os_name, arch]
    if form:
        parts.append(form)
    return "-".join(parts) + f".{extension}"


def expected_assets(platform: str, version: str) -> dict[str, tuple[str, str | None]]:
    os_name, arch = PLATFORMS[platform]
    assets: dict[str, tuple[str, str | None]] = {}
    if os_name == "windows":
        assets[_asset_name(version, os_name, arch, "exe", "setup")] = (
            arch,
            "setup",
        )
        assets[_asset_name(version, os_name, arch, "zip", "portable")] = (
            arch,
            "portable",
        )
    elif os_name == "macos":
        assets[_asset_name(version, os_name, arch, "dmg")] = (arch, None)
    elif os_name == "linux":
        for extension in ("AppImage", "deb", "rpm"):
            assets[_asset_name(version, os_name, arch, extension)] = (arch, None)
    else:
        for abi in ANDROID_RELEASE_ARCHES:
            assets[_asset_name(version, os_name, abi, "apk")] = (abi, None)
    return assets


def _expected_signing(os_name: str) -> str:
    return {
        "windows": "unsigned",
        "linux": "unsigned",
        "macos": "ad-hoc",
        "android": "not-verified",
    }[os_name]


def _reject_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key {key!r}")
        result[key] = value
    return result


def _reject_constant(value: str) -> None:
    raise ValueError(f"invalid JSON constant {value}")


def _load_json(data: bytes, label: str) -> Any:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        _fail(f"{label} is not UTF-8")
    try:
        return json.loads(
            text,
            object_pairs_hook=_reject_duplicates,
            parse_constant=_reject_constant,
        )
    except (json.JSONDecodeError, ValueError):
        _fail(f"{label} is not valid JSON")


def _read_meta(zf: zipfile.ZipFile, info: zipfile.ZipInfo, label: str) -> bytes:
    if info.file_size > METADATA_LIMIT:
        _fail(f"{label} is unexpectedly large")
    try:
        data = zf.read(info)
    except (zipfile.BadZipFile, RuntimeError, OSError):
        _fail(f"cannot read {label} from artifact")
    if len(data) != info.file_size:
        _fail(f"{label} size does not match its ZIP entry")
    return data


def _check_zip_name(name: str) -> None:
    if len(name) > 255 or not NAME_RE.fullmatch(name):
        _fail(f"artifact contains unsafe or unauthorized entry name {name!r}")
    if ".." in name:
        _fail(f"artifact contains unsafe entry name {name!r}")


def _hash_member(zf: zipfile.ZipFile, info: zipfile.ZipInfo, expected: int) -> tuple[str, int]:
    digest = hashlib.sha256()
    total = 0
    try:
        with zf.open(info, "r") as stream:
            while True:
                chunk = stream.read(CHUNK)
                if not chunk:
                    break
                total += len(chunk)
                if total > expected:
                    _fail(f"artifact entry {info.filename} is larger than declared")
                digest.update(chunk)
    except (zipfile.BadZipFile, RuntimeError, OSError):
        _fail(f"cannot read artifact entry {info.filename}")
    return digest.hexdigest(), total


def _parse_checksums(data: bytes, checksum_name: str, records: dict[str, AssetRecord], expected_names: list[str]) -> None:
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        _fail(f"{checksum_name} is not UTF-8")
    lines = text.splitlines()
    if not lines or len(lines) != len(expected_names):
        _fail(f"{checksum_name} must list every and only authorized assets")
    seen: list[str] = []
    for line in lines:
        match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9][A-Za-z0-9._-]*)", line)
        if match is None:
            _fail(f"{checksum_name} has a malformed line")
        digest, name = match.groups()
        if name in seen or name not in records:
            _fail(f"{checksum_name} repeats or adds unauthorized asset {name}")
        if digest != records[name].sha256:
            _fail(f"{checksum_name} digest disagrees for {name}")
        seen.append(name)
    if seen != expected_names:
        _fail(f"{checksum_name} is not sorted or omits an asset")


def _inspect_artifact(
    zip_path: Path,
    commit: str,
    tag: TagInfo,
    platform: str,
    gitlinks: dict[str, str],
) -> Candidate:
    os_name, target_arch = PLATFORMS[platform]
    version = tag.version
    expected = expected_assets(platform, version)
    expected_names = sorted(expected)
    checksum_name = f"{PRODUCT}-{version}-SHA256SUMS"
    try:
        archive = zipfile.ZipFile(zip_path, "r")
    except (zipfile.BadZipFile, OSError):
        _fail("artifact is not a readable ZIP")
    with archive:
        infos = archive.infolist()
        if not infos or len(infos) > MAX_ZIP_ENTRIES:
            _fail("artifact has an unexpected number of entries")
        by_name: dict[str, zipfile.ZipInfo] = {}
        folded: set[str] = set()
        for info in infos:
            name = info.filename
            _check_zip_name(name)
            if "debug" in name.lower():
                _fail(f"debug packages are forbidden: {name}")
            if name in by_name or name.lower() in folded:
                _fail(f"artifact repeats entry {name}")
            if info.is_dir() or name.endswith("/"):
                _fail(f"artifact contains directory entry {name}")
            if info.flag_bits & 0x1:
                _fail(f"artifact entry {name} is encrypted")
            if info.compress_type not in (zipfile.ZIP_STORED, zipfile.ZIP_DEFLATED):
                _fail(f"artifact entry {name} uses an unsupported compression")
            mode = (info.external_attr >> 16) & 0xFFFF
            file_type = stat.S_IFMT(mode)
            if file_type:
                if stat.S_ISLNK(mode):
                    _fail(f"artifact entry {name} is a symlink")
                if file_type != stat.S_IFREG:
                    _fail(f"artifact entry {name} is not a regular file")
            by_name[name] = info
            folded.add(name.lower())

        required_meta = {"manifest.json", "provenance.json", checksum_name}
        missing = required_meta - set(by_name)
        if missing:
            _fail(f"artifact is missing {', '.join(sorted(missing))}")
        manifest = _load_json(
            _read_meta(archive, by_name["manifest.json"], "manifest.json"),
            "manifest.json",
        )
        if not isinstance(manifest, dict) or set(manifest) != {
            "checksums",
            "artifacts",
        }:
            _fail("manifest.json has an unexpected shape")
        if manifest["checksums"] != checksum_name:
            _fail("manifest.json names the wrong checksums file")
        raw_entries = manifest["artifacts"]
        if not isinstance(raw_entries, list):
            _fail("manifest.json artifacts must be a list")
        records: dict[str, AssetRecord] = {}
        entry_keys = {
            "name",
            "sha256",
            "size",
            "version",
            "channel",
            "os",
            "arch",
            "form",
            "commit",
        }
        entry_names: list[str] = []
        for entry in raw_entries:
            if not isinstance(entry, dict) or set(entry) != entry_keys:
                _fail("manifest.json artifact has unexpected keys")
            name = entry["name"]
            if not isinstance(name, str) or name not in expected:
                _fail("manifest.json contains an unauthorized or missing asset")
            if name in records:
                _fail(f"manifest.json repeats asset {name}")
            if (
                not isinstance(entry["sha256"], str)
                or not SHA256_RE.fullmatch(entry["sha256"])
            ):
                _fail(f"manifest.json has an invalid sha256 for {name}")
            if (
                not isinstance(entry["size"], int)
                or isinstance(entry["size"], bool)
                or entry["size"] <= 0
            ):
                _fail(f"manifest.json has an invalid size for {name}")
            if entry["version"] != version:
                _fail(f"manifest.json version does not match {tag.tag}")
            if entry["commit"] != commit:
                _fail(f"manifest.json commit does not match source commit for {name}")
            if entry["os"] != os_name:
                _fail(f"manifest.json platform does not match {platform}")
            channel = entry["channel"]
            if not isinstance(channel, str) or channel not in {"pre", "stable"}:
                _fail("manifest.json has an unsupported channel")
            arch, form = expected[name]
            if entry["arch"] != arch or entry["form"] != form:
                _fail(f"manifest.json arch or form does not match {name}")
            records[name] = AssetRecord(
                name=name,
                sha256=entry["sha256"],
                size=entry["size"],
                arch=arch,
                form=form,
                version=version,
                channel=channel,
                commit=commit,
            )
            entry_names.append(name)
        if entry_names != expected_names:
            _fail("manifest.json must list every authorized asset in sorted order")
        if set(by_name) != required_meta | set(expected_names):
            _fail("artifact contains unauthorized or missing assets")

        provenance = _load_json(
            _read_meta(archive, by_name["provenance.json"], "provenance.json"),
            "provenance.json",
        )
        expected_prov_keys = {
            "schemaVersion",
            "product",
            "filePrefix",
            "version",
            "channel",
            "commit",
            "pubspecVersion",
            "target",
            "buildMode",
            "signing",
            "productionSigned",
            "manifest",
            "checksums",
            "submodules",
            "ci",
        }
        if not isinstance(provenance, dict) or set(provenance) != expected_prov_keys:
            _fail("provenance.json has unexpected or missing keys")
        if (
            type(provenance["schemaVersion"]) is not int
            or provenance["schemaVersion"] != 1
        ):
            _fail("provenance.json schemaVersion must be 1")
        if provenance["product"] != PRODUCT or provenance["filePrefix"] != PRODUCT:
            _fail("provenance.json product or filePrefix mismatch")
        if provenance["version"] != version:
            _fail(f"provenance.json version does not match {tag.tag}")
        if provenance["commit"] != commit:
            _fail("provenance.json commit does not match source commit")
        channel = provenance["channel"]
        if not isinstance(channel, str) or channel not in {"pre", "stable"}:
            _fail("provenance.json has an unsupported channel")
        if any(record.channel != channel for record in records.values()):
            _fail("manifest and provenance channels disagree")
        major, minor, patch = tag.upstream
        pubspec = provenance["pubspecVersion"]
        if (
            not isinstance(pubspec, str)
            or not re.fullmatch(rf"{major}\.{minor}\.{patch}\+\d+", pubspec)
        ):
            _fail("provenance.json pubspecVersion does not match the tag version")
        target = provenance["target"]
        if not isinstance(target, dict) or set(target) != {"os", "arch"}:
            _fail("provenance.json target has an unexpected shape")
        if target["os"] != os_name or target["arch"] != target_arch:
            _fail(f"provenance.json target does not match {platform}")
        if provenance["buildMode"] != "release":
            _fail("debug builds are forbidden in release preparation")
        signing = _expected_signing(os_name)
        if provenance["signing"] != signing:
            _fail(
                f"provenance.json signing must be {signing!r}; other signing "
                "claims are not verifiable offline"
            )
        if provenance["productionSigned"] is not False:
            _fail("provenance.json productionSigned must be false; signed claims are not verified")
        if provenance["manifest"] != "manifest.json":
            _fail("provenance.json must reference manifest.json")
        if provenance["checksums"] != checksum_name:
            _fail("provenance.json names the wrong checksums file")
        submodules = provenance["submodules"]
        if not isinstance(submodules, dict) or set(submodules) != set(SUBMODULES):
            _fail("provenance.json submodules must list concord and plugins/prism_ui")
        for name, expected_url in SUBMODULES.items():
            item = submodules[name]
            if not isinstance(item, dict) or set(item) != {"url", "commit"}:
                _fail(f"provenance.json submodule {name} has an unexpected shape")
            if item["url"] != expected_url:
                _fail(f"provenance.json submodule {name} url is not the approved fork")
            if item["commit"] != gitlinks[name]:
                _fail(f"provenance.json {name} commit does not match the gitlink")
        ci = provenance["ci"]
        ci_allowed = {
            "github_repository",
            "github_ref",
            "github_sha",
            "github_workflow",
            "github_run_id",
            "github_run_attempt",
        }
        ci_required = {
            "github_repository",
            "github_ref",
            "github_sha",
            "github_workflow",
        }
        if (
            not isinstance(ci, dict)
            or not ci_required.issubset(ci)
            or not set(ci).issubset(ci_allowed)
        ):
            _fail("provenance.json ci metadata has unexpected or missing keys")
        if ci["github_repository"] != REPO:
            _fail(f"provenance.json repository must be {REPO}")
        if ci["github_ref"] != REF:
            _fail(f"provenance.json ref must be {REF}")
        if ci["github_sha"] != commit:
            _fail("provenance.json CI commit does not match source commit")
        if ci["github_workflow"] != WORKFLOW_NAME:
            _fail("provenance.json workflow name mismatch")
        for key in ("github_run_id", "github_run_attempt"):
            if key in ci and (
                not isinstance(ci[key], str) or not ci[key].isdigit()
            ):
                _fail(f"provenance.json {key} is invalid")
        for name in expected_names:
            if "debug" in name.lower():
                _fail(f"debug package is forbidden: {name}")

        _parse_checksums(
            _read_meta(archive, by_name[checksum_name], checksum_name),
            checksum_name,
            records,
            expected_names,
        )
        for name in expected_names:
            record = records[name]
            info = by_name[name]
            if info.file_size != record.size:
                _fail(f"artifact entry {name} size does not match manifest")
            digest, count = _hash_member(archive, info, record.size)
            if count != record.size or digest != record.sha256:
                _fail(f"artifact entry {name} digest does not match manifest")
            if record.name != name or name not in archive.namelist():
                _fail(f"artifact entry {name} is missing")

    return Candidate(
        tag=tag,
        platform=platform,
        os=os_name,
        target_arch=target_arch,
        commit=commit,
        channel=channel,
        signing=signing,
        checksum_name=checksum_name,
        records=records,
        provenance=provenance,
        gitlinks=gitlinks,
    )


def _sanitized_provenance(candidate: Candidate, record: AssetRecord) -> dict[str, Any]:
    ci = candidate.provenance["ci"]
    return {
        "schemaVersion": 1,
        "product": PRODUCT,
        "filePrefix": PRODUCT,
        "tag": candidate.tag.tag,
        "version": candidate.tag.version,
        "channel": candidate.channel,
        "commit": candidate.commit,
        "pubspecVersion": candidate.provenance["pubspecVersion"],
        "target": {
            "os": candidate.os,
            "arch": candidate.target_arch,
        },
        "buildMode": "release",
        "signing": candidate.signing,
        "productionSigned": False,
        "artifacts": [
            {
                "name": record.name,
                "sha256": record.sha256,
                "size": record.size,
                "form": record.form,
            }
        ],
        "checksums": candidate.checksum_name,
        "submodules": {
            name: {
                "url": SUBMODULES[name],
                "commit": candidate.gitlinks[name],
            }
            for name in SUBMODULES
        },
        "source": {
            "repository": ci["github_repository"],
            "ref": ci["github_ref"],
            "commit": ci["github_sha"],
            "workflow": ci["github_workflow"],
        },
    }


def _write_prepared(
    zip_path: Path,
    out_dir: Path,
    candidate: Candidate,
) -> None:
    setups = [
        record for record in candidate.records.values() if record.form == "setup"
    ]
    if len(setups) != 1:
        _fail("expected exactly one setup installer to release")
    record = setups[0]
    provenance = _sanitized_provenance(candidate, record)
    created_dirs: list[Path] = []
    if out_dir.exists():
        if not out_dir.is_dir():
            _fail("output path exists and is not a directory")
        if any(out_dir.iterdir()):
            _fail("output directory must be empty")
    else:
        missing: list[Path] = []
        probe = out_dir
        while not probe.exists():
            missing.append(probe)
            if probe.parent == probe:
                break
            probe = probe.parent
        try:
            for directory in reversed(missing):
                directory.mkdir()
                created_dirs.append(directory)
        except OSError:
            _fail("cannot create output directory")

    finals = [
        out_dir / record.name,
        out_dir / candidate.checksum_name,
        out_dir / "provenance.json",
    ]
    temps = [path.with_name(path.name + ".tmp") for path in finals]
    try:
        for temp in temps:
            if temp.exists():
                _fail("output directory contains a conflicting temporary file")
        digest = hashlib.sha256()
        total = 0
        try:
            with zipfile.ZipFile(zip_path, "r") as archive:
                info = archive.getinfo(record.name)
                with archive.open(info, "r") as source, temps[0].open("wb") as target:
                    while True:
                        chunk = source.read(CHUNK)
                        if not chunk:
                            break
                        total += len(chunk)
                        if total > record.size:
                            _fail("installer grew while copying")
                        digest.update(chunk)
                        target.write(chunk)
        except (zipfile.BadZipFile, KeyError, RuntimeError, OSError):
            _fail("cannot copy verified installer from artifact")
        if total != record.size or digest.hexdigest() != record.sha256:
            _fail("installer changed while copying from artifact")
        temps[1].write_text(
            f"{record.sha256}  {record.name}\n", encoding="utf-8", newline="\n"
        )
        temps[2].write_text(
            json.dumps(provenance, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
            newline="\n",
        )
        for temp, final in zip(temps, finals):
            temp.replace(final)
    except Exception as error:
        for path in [*temps, *finals]:
            try:
                if path.exists():
                    path.unlink()
            except OSError:
                pass
        for directory in reversed(created_dirs):
            try:
                directory.rmdir()
            except OSError:
                pass
        if isinstance(error, ReleaseError):
            raise
        _fail("cannot write prepared release files")
    if sorted(path.name for path in out_dir.iterdir()) != sorted(
        path.name for path in finals
    ):
        _fail("output directory does not contain only the prepared files")


def _print_verified(candidate: Candidate) -> None:
    print(
        f"verified {candidate.tag.tag} {candidate.platform} {candidate.commit} "
        f"channel={candidate.channel} signing={candidate.signing}"
    )
    for name in sorted(candidate.records):
        record = candidate.records[name]
        print(f"{record.sha256}  {record.name}")


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="k_release.py",
        description=(
            "Offline verification and Windows release staging for FlClash K "
            "CI artifacts. It never uploads, publishes, tags, commits or pushes."
        ),
    )
    subparsers = parser.add_subparsers(dest="command", required=True)
    for command in ("verify", "prepare"):
        sub = subparsers.add_parser(command)
        sub.add_argument("--zip", required=True, help="explicit CI artifact ZIP")
        sub.add_argument("--commit", required=True, help="full source commit SHA")
        sub.add_argument(
            "--tag",
            "--version",
            dest="tag",
            required=True,
            help="release tag in vX.Y.Z-k.N form, e.g. v0.9.6-k.1",
        )
        sub.add_argument(
            "--platform",
            required=True,
            choices=sorted(PLATFORMS),
            help="artifact platform",
        )
        sub.add_argument(
            "--repo",
            default=str(Path(__file__).resolve().parents[1]),
            help="FlClashK git checkout containing the source commit",
        )
        sub.add_argument(
            "--existing-tags-file",
            help=(
                "complete existing tag list snapshot, one tag per line; "
                "defaults to local git tag --list"
            ),
        )
        if command == "prepare":
            sub.add_argument(
                "--out", required=True, help="new or empty output directory"
            )
            sub.add_argument(
                "--allow-unsigned-prerelease",
                action="store_true",
                help="explicit opt-in for an unsigned Windows pre-release",
            )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        tag = parse_target_tag(args.tag)
        commit = args.commit.strip().lower()
        if not COMMIT_RE.fullmatch(commit):
            _fail("commit must be a full 40-character hexadecimal SHA")
        if args.command == "prepare":
            if args.platform != "windows-amd64":
                _fail("prepare currently supports only windows-amd64; use verify for other platforms")
            if not args.allow_unsigned_prerelease:
                _fail(
                    "refusing to prepare an unsigned Windows desktop pre-release "
                    "without explicit --allow-unsigned-prerelease"
                )
        repo = Path(args.repo)
        existing = _load_existing_tags(repo, args.existing_tags_file)
        check_tag_sequence(args.tag, existing)
        _, gitlinks = _validate_repository(repo, commit)
        candidate = _inspect_artifact(
            Path(args.zip), commit, tag, args.platform, gitlinks
        )
        if args.command == "verify":
            _print_verified(candidate)
            return 0
        out_dir = Path(args.out)
        _write_prepared(Path(args.zip), out_dir, candidate)
        files = ", ".join(sorted(path.name for path in out_dir.iterdir()))
        print(
            f"prepared {candidate.tag.tag} {candidate.platform} "
            f"{candidate.commit} signing={candidate.signing} files={files}"
        )
        return 0
    except ReleaseError as error:
        print(f"k_release: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
