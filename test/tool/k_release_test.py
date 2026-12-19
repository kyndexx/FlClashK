#!/usr/bin/env python3
"""Synthetic offline tests for tool/k_release.py."""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import json
import stat
import subprocess
import sys
import tempfile
import unittest
import warnings
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "tool" / "k_release.py"
SPEC = importlib.util.spec_from_file_location("k_release_tool", TOOL)
assert SPEC and SPEC.loader
release = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = release
SPEC.loader.exec_module(release)

TAG = "v0.9.6-k.1"
COMMIT_A = "a" * 40
COMMIT_B = "b" * 40
REMOTE = "https://github.com/kyndexx/FlClashK.git"
WORKFLOW = """name: FlClashK build
on:
  workflow_dispatch:
    inputs:
      tag:
        description: Release tag
        type: string
      arm_desktop:
        description: Also build ARM desktop packages
        type: boolean
        default: false
  push:
    branches:
      - 'k/stable'
permissions:
  contents: read
jobs:
  plan:
    runs-on: ubuntu-latest
    steps:
      - name: Select hosted runners
        run: |
          rows='[
            {"platform":"android","os":"ubuntu-latest"},
            {"platform":"windows","os":"windows-2022","arch":"amd64","flutter-channel":"master"},
            {"platform":"linux","os":"ubuntu-22.04","arch":"amd64"},
            {"platform":"macos","os":"macos-latest","arch":"arm64"},
            {"platform":"macos","os":"macos-latest","arch":"amd64"}
          ]'
          if [[ "$INCLUDE_ARM" == "true" ]]; then
            rows="$(jq -c '. + [{"platform":"windows","os":"windows-11-arm","arch":"arm64","flutter-channel":"master"},{"platform":"linux","os":"ubuntu-24.04-arm","arch":"arm64","flutter-channel":"master"}]' <<< "$rows")"
          fi
  build:
    steps:
      - name: Checkout
        uses: actions/checkout@v4
        with:
          submodules: recursive
      - name: Validate pinned source
        run: dart tool/check_k_source.dart all
      - name: Package
        shell: bash
        env:
          K_PLATFORM: ${{ matrix.platform }}
          K_ARCH: ${{ matrix.platform == 'macos' && matrix.arch || '' }}
          K_CANDIDATE_TAG: ${{ needs.plan.outputs.tag }}
        run: |
          arch_args=()
          if [[ "$K_PLATFORM" == 'macos' ]]; then
            arch_args=(--arch "$K_ARCH")
          fi
          debug_args=()
          if [[ "$K_PLATFORM" == 'android' ]]; then
            debug_args=(--android-debug)
          fi
          tag_args=()
          if [[ -n "$K_CANDIDATE_TAG" ]]; then
            tag_args=(--tag "$K_CANDIDATE_TAG")
          fi
          dart tool/package.dart "$K_PLATFORM" "${arch_args[@]}" "${debug_args[@]}" "${tag_args[@]}" -v
      - name: Upload CI artifacts
        uses: actions/upload-artifact@v4
        with:
          name: FlClashK-${{ matrix.platform }}${{ matrix.arch && format('-{0}', matrix.arch) || '' }}${{ matrix.platform == 'android' && '-debug' || '' }}
          path: ./dist
          if-no-files-found: error
"""


def _git(repo: Path, args: list[str]) -> str:
    result = subprocess.run(
        ["git", "-C", str(repo), *args],
        check=True,
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    return result.stdout


def _make_repo(
    root: Path,
    *,
    workflow: str = WORKFLOW,
    origin: str = REMOTE,
) -> tuple[Path, str, dict[str, str]]:
    repo = root / "repo"
    repo.mkdir(parents=True)
    workflow_path = repo / ".github" / "workflows" / "k-build.yml"
    workflow_path.parent.mkdir(parents=True)
    workflow_path.write_text(workflow, encoding="utf-8", newline="\n")
    _git(repo, ["init", "-q"])
    _git(repo, ["config", "user.name", "Synthetic Test"])
    _git(repo, ["config", "user.email", "synthetic@example.invalid"])
    _git(repo, ["add", ".github/workflows/k-build.yml"])
    _git(
        repo,
        ["update-index", "--add", "--cacheinfo", f"160000,{COMMIT_A},concord"],
    )
    _git(
        repo,
        [
            "update-index",
            "--add",
            "--cacheinfo",
            f"160000,{COMMIT_B},plugins/prism_ui",
        ],
    )
    _git(repo, ["commit", "-q", "-m", "synthetic fixture"])
    _git(repo, ["remote", "add", "origin", origin])
    commit = _git(repo, ["rev-parse", "HEAD"]).strip()
    return repo, commit, {"concord": COMMIT_A, "plugins/prism_ui": COMMIT_B}


def _dump(value: object) -> str:
    return json.dumps(value, indent=2, ensure_ascii=False) + "\n"


def _base_entries(
    platform: str,
    tag: str,
    commit: str,
    gitlinks: dict[str, str],
    *,
    channel: str = "pre",
    build_mode: str = "release",
    signing: str | None = None,
) -> tuple[dict[str, bytes], dict[str, object], dict[str, object]]:
    version = tag[1:]
    os_name, target_arch = release.PLATFORMS[platform]
    expected = release.expected_assets(platform, version)
    checksum_name = f"FlClashK-{version}-SHA256SUMS"
    files: dict[str, bytes] = {}
    artifacts = []
    for name in sorted(expected):
        arch, form = expected[name]
        data = f"synthetic artifact {name}\n".encode()
        files[name] = data
        artifacts.append(
            {
                "name": name,
                "sha256": hashlib.sha256(data).hexdigest(),
                "size": len(data),
                "version": version,
                "channel": channel,
                "os": os_name,
                "arch": arch,
                "form": form,
                "commit": commit,
            }
        )
    checksums = "".join(
        f"{entry['sha256']}  {entry['name']}\n" for entry in artifacts
    )
    expected_signing = signing or {
        "windows": "unsigned",
        "linux": "unsigned",
        "macos": "ad-hoc",
        "android": "not-verified",
    }[os_name]
    major, minor, patch = version.split("-")[0].split(".")
    manifest: dict[str, object] = {
        "checksums": checksum_name,
        "artifacts": artifacts,
    }
    provenance: dict[str, object] = {
        "schemaVersion": 1,
        "product": "FlClashK",
        "filePrefix": "FlClashK",
        "version": version,
        "channel": channel,
        "commit": commit,
        "pubspecVersion": f"{major}.{minor}.{patch}+2026110401",
        "target": {"os": os_name, "arch": target_arch},
        "buildMode": build_mode,
        "signing": expected_signing,
        "productionSigned": False,
        "manifest": "manifest.json",
        "checksums": checksum_name,
        "submodules": {
            name: {"url": url, "commit": gitlinks[name]}
            for name, url in release.SUBMODULES.items()
        },
        "ci": {
            "github_repository": "kyndexx/FlClashK",
            "github_ref": "refs/heads/k/stable",
            "github_sha": commit,
            "github_workflow": "FlClashK build",
            "github_run_id": "123456",
            "github_run_attempt": "1",
        },
    }
    entries: dict[str, bytes] = {
        "manifest.json": _dump(manifest).encode(),
        "provenance.json": _dump(provenance).encode(),
        checksum_name: checksums.encode(),
        **files,
    }
    return entries, manifest, provenance


def _write_zip(path: Path, entries: dict[str, bytes]) -> None:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in entries.items():
            archive.writestr(name, data)


def _case(
    root: Path,
    platform: str = "windows-amd64",
    tag: str = TAG,
    *,
    workflow: str = WORKFLOW,
    origin: str = REMOTE,
    repo_data: tuple[Path, str, dict[str, str]] | None = None,
    **entry_options: object,
) -> dict[str, object]:
    if repo_data is None:
        repo, commit, gitlinks = _make_repo(
            root, workflow=workflow, origin=origin
        )
    else:
        repo, commit, gitlinks = repo_data
    entries, manifest, provenance = _base_entries(
        platform, tag, commit, gitlinks, **entry_options
    )
    zip_path = root / "artifact.zip"
    zip_path.parent.mkdir(parents=True, exist_ok=True)
    _write_zip(zip_path, entries)
    return {
        "root": root,
        "repo": repo,
        "commit": commit,
        "gitlinks": gitlinks,
        "entries": entries,
        "manifest": manifest,
        "provenance": provenance,
        "zip": zip_path,
        "platform": platform,
        "tag": tag,
    }


def _rewrite(case: dict[str, object], entries: dict[str, bytes]) -> None:
    case["entries"] = entries
    _write_zip(Path(case["zip"]), entries)


def _run(args: list[str]) -> tuple[int, str, str]:
    stdout = io.StringIO()
    stderr = io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        code = release.main(args)
    return code, stdout.getvalue(), stderr.getvalue()


def _verify_args(case: dict[str, object], *extra: str) -> list[str]:
    return [
        "verify",
        "--zip",
        str(case["zip"]),
        "--commit",
        str(case["commit"]),
        "--tag",
        str(case["tag"]),
        "--platform",
        str(case["platform"]),
        "--repo",
        str(case["repo"]),
        *extra,
    ]


def _prepare_args(case: dict[str, object], out: Path, *extra: str) -> list[str]:
    return [
        "prepare",
        "--zip",
        str(case["zip"]),
        "--commit",
        str(case["commit"]),
        "--tag",
        str(case["tag"]),
        "--platform",
        str(case["platform"]),
        "--repo",
        str(case["repo"]),
        "--out",
        str(out),
        *extra,
    ]


class KReleaseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls._base_temp = tempfile.TemporaryDirectory(prefix="k_release_base_")
        cls._base_root = Path(cls._base_temp.name)
        repo, commit, gitlinks = _make_repo(cls._base_root)
        cls._base_repo = (repo, commit, gitlinks)

    @classmethod
    def tearDownClass(cls) -> None:
        cls._base_temp.cleanup()

    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory(prefix="k_release_test_")
        self.temp = Path(self._temp.name)
        self.addCleanup(self._temp.cleanup)

    def case(self, root: Path, **kwargs: object) -> dict[str, object]:
        return _case(root, repo_data=self._base_repo, **kwargs)

    def test_tag_format_accepts_only_positive_k_sequence(self) -> None:
        for tag, version, sequence in [
            ("v0.9.6-k.1", "0.9.6-k.1", 1),
            ("v1.22.333-k.456", "1.22.333-k.456", 456),
        ]:
            parsed = release.parse_target_tag(tag)
            self.assertEqual(parsed.version, version)
            self.assertEqual(parsed.sequence, sequence)
        for bad in [
            "v0.9.6-pre.5",
            "v0.9.6",
            "v0.9.6-k",
            "v0.9.6-k.0",
            "v0.9.6-k.01",
            "v0.9.6-k.-1",
            "0.9.6-k.1",
            "v0.9.6-k.1+1",
        ]:
            with self.subTest(bad=bad), self.assertRaises(release.ReleaseError):
                release.parse_target_tag(bad)

    def test_tag_sequence_is_independent_monotonic_numeric(self) -> None:
        self.assertEqual(release.check_tag_sequence(TAG, []).sequence, 1)
        self.assertEqual(
            release.check_tag_sequence("v0.9.6-k.2", ["v0.9.6-k.1"]).sequence,
            2,
        )
        self.assertEqual(
            release.check_tag_sequence(
                "v0.9.7-k.2", ["v0.9.6-k.1"]
            ).sequence,
            2,
        )
        self.assertEqual(
            release.check_tag_sequence(
                "v1.0.0-k.4",
                ["v0.9.6-k.1", "v0.9.6-k.2", "v0.9.7-k.3"],
            ).sequence,
            4,
        )
        self.assertEqual(
            release.check_tag_sequence(
                "v1.0.0-k.10", ["v0.9.6-k.9"]
            ).sequence,
            10,
        )
        self.assertEqual(
            release.check_tag_sequence(
                "v0.9.6-k.1",
                ["v0.9.6-pre.4", "v0.9.6", "v0.9.5-rs.2"],
            ).sequence,
            1,
        )
        failures = [
            ("v0.9.6-k.2", []),
            ("v0.9.6-k.1", ["v0.9.6-k.1"]),
            ("v0.9.7-k.1", ["v0.9.6-k.1"]),
            ("v0.9.7-k.1", ["v0.9.6-k.2"]),
            ("v0.9.7-k.3", ["v0.9.6-k.1"]),
            ("v0.9.7-k.9", ["v0.9.6-k.10"]),
            ("v0.9.7-k.2", ["v0.9.6-k.1", "v0.9.7-k.1"]),
            ("v0.9.6-k.2", ["v0.9.6-k.0"]),
        ]
        for target, existing in failures:
            with self.subTest(target=target, existing=existing):
                with self.assertRaises(release.ReleaseError):
                    release.check_tag_sequence(target, existing)

    def test_cli_checks_git_tags_and_explicit_history_file(self) -> None:
        case = _case(self.temp, tag="v0.9.7-k.3")
        _git(Path(case["repo"]), ["tag", "v0.9.6-k.1"])
        _git(Path(case["repo"]), ["tag", "v0.9.6-k.2"])
        code, stdout, stderr = _run(_verify_args(case))
        self.assertEqual(code, 0, stderr)
        self.assertIn("verified v0.9.7-k.3", stdout)

        entries, _, _ = _base_entries(
            "windows-amd64",
            "v0.9.7-k.2",
            str(case["commit"]),
            case["gitlinks"],
        )
        stale = dict(case, tag="v0.9.7-k.2")
        _write_zip(Path(stale["zip"]), entries)
        code, _, stderr = _run(_verify_args(stale))
        self.assertEqual(code, 1)
        self.assertIn("lowered or reused", stderr)

        history = self.temp / "tags.txt"
        history.write_text(
            "v0.9.6-k.1\nv0.9.6-k.2\nv0.9.7-k.3\n", encoding="utf-8"
        )
        fresh_case = self.case(self.temp / "fresh", tag="v1.0.0-k.4")
        code, stdout, stderr = _run(
            _verify_args(fresh_case, "--existing-tags-file", str(history))
        )
        self.assertEqual(code, 0, stderr)
        self.assertIn("verified v1.0.0-k.4", stdout)

    def test_verify_all_four_platform_assets(self) -> None:
        repo, commit, gitlinks = self._base_repo
        platforms = [
            "windows-amd64",
            "windows-arm64",
            "macos-amd64",
            "macos-arm64",
            "linux-amd64",
            "linux-arm64",
            "android",
        ]
        for platform in platforms:
            with self.subTest(platform=platform):
                entries, _, _ = _base_entries(
                    platform, TAG, commit, gitlinks
                )
                zip_path = self.temp / f"{platform}.zip"
                _write_zip(zip_path, entries)
                args = [
                    "verify",
                    "--zip",
                    str(zip_path),
                    "--commit",
                    commit,
                    "--tag",
                    TAG,
                    "--platform",
                    platform,
                    "--repo",
                    str(repo),
                ]
                code, stdout, stderr = _run(args)
                self.assertEqual(code, 0, stderr)
                for name in release.expected_assets(platform, "0.9.6-k.1"):
                    self.assertIn(name, stdout)

    def test_prepare_windows_amd64_outputs_only_release_triple(self) -> None:
        case = self.case(self.temp)
        out = self.temp / "out"
        code, stdout, stderr = _run(
            _prepare_args(case, out, "--allow-unsigned-prerelease")
        )
        self.assertEqual(code, 0, stderr)
        self.assertIn("prepared v0.9.6-k.1 windows-amd64", stdout)
        setup = "FlClashK-0.9.6-k.1-windows-amd64-setup.exe"
        checksums = "FlClashK-0.9.6-k.1-SHA256SUMS"
        self.assertEqual(
            sorted(path.name for path in out.iterdir()),
            sorted([setup, checksums, "provenance.json"]),
        )
        data = case["entries"][setup]
        self.assertEqual((out / setup).read_bytes(), data)
        digest = hashlib.sha256(data).hexdigest()
        self.assertEqual(
            (out / checksums).read_text(encoding="utf-8"),
            f"{digest}  {setup}\n",
        )
        provenance_text = (out / "provenance.json").read_text(encoding="utf-8")
        provenance = json.loads(provenance_text)
        self.assertEqual(provenance["tag"], TAG)
        self.assertEqual(provenance["version"], "0.9.6-k.1")
        self.assertEqual(provenance["signing"], "unsigned")
        self.assertIs(provenance["productionSigned"], False)
        self.assertEqual(
            provenance["artifacts"],
            [
                {
                    "name": setup,
                    "sha256": digest,
                    "size": len(data),
                    "form": "setup",
                }
            ],
        )
        self.assertEqual(
            provenance["source"],
            {
                "repository": "kyndexx/FlClashK",
                "ref": "refs/heads/k/stable",
                "commit": case["commit"],
                "workflow": "FlClashK build",
            },
        )
        self.assertNotIn("github_run_id", provenance_text)
        self.assertNotIn("github_run_attempt", provenance_text)
        self.assertNotIn(str(self.temp), provenance_text)
        self.assertNotIn("portable", provenance_text)
        self.assertNotIn("manifest.json", " ".join(p.name for p in out.iterdir()))

    def test_prepare_requires_explicit_unsigned_prerelease_opt_in(self) -> None:
        case = self.case(self.temp)
        out = self.temp / "out"
        code, _, stderr = _run(_prepare_args(case, out))
        self.assertEqual(code, 1)
        self.assertIn("--allow-unsigned-prerelease", stderr)
        self.assertFalse(out.exists())

    def test_prepare_limits_platform_and_requires_empty_output(self) -> None:
        for platform in ("macos-amd64", "linux-amd64", "android"):
            with self.subTest(platform=platform):
                case = self.case(self.temp / platform, platform=platform)
                out = self.temp / f"out-{platform}"
                code, _, stderr = _run(
                    _prepare_args(case, out, "--allow-unsigned-prerelease")
                )
                self.assertEqual(code, 1)
                self.assertIn("only windows-amd64", stderr)
                self.assertFalse(out.exists())

        case = self.case(self.temp / "windows")
        out = self.temp / "occupied"
        out.mkdir()
        sentinel = out / "keep.txt"
        sentinel.write_text("keep", encoding="utf-8")
        code, _, stderr = _run(
            _prepare_args(case, out, "--allow-unsigned-prerelease")
        )
        self.assertEqual(code, 1)
        self.assertIn("must be empty", stderr)
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "keep")
        self.assertEqual(sorted(p.name for p in out.iterdir()), ["keep.txt"])

    def test_rejects_debug_packages_and_signing_claims(self) -> None:
        case = self.case(self.temp, platform="android")
        entries = dict(case["entries"])
        debug_name = "FlClashK-0.9.6-k.1-android-arm64-debug.apk"
        entries[debug_name] = b"debug"
        _rewrite(case, entries)
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("debug packages are forbidden", stderr)

        case = self.case(self.temp / "debug-mode")
        entries = dict(case["entries"])
        provenance = json.loads(entries["provenance.json"])
        provenance["buildMode"] = "debug"
        entries["provenance.json"] = _dump(provenance).encode()
        _rewrite(case, entries)
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("debug builds are forbidden", stderr)

        for key, value, message in [
            ("productionSigned", True, "productionSigned must be false"),
            ("signing", "signed", "signing must be 'unsigned'"),
        ]:
            with self.subTest(key=key):
                subdir = self.temp / f"claim-{key}"
                case = self.case(subdir)
                entries = dict(case["entries"])
                provenance = json.loads(entries["provenance.json"])
                provenance[key] = value
                entries["provenance.json"] = _dump(provenance).encode()
                _rewrite(case, entries)
                out = subdir / "out"
                code, _, stderr = _run(
                    _prepare_args(case, out, "--allow-unsigned-prerelease")
                )
                self.assertEqual(code, 1)
                self.assertIn(message, stderr)
                self.assertFalse(out.exists())

    def test_rejects_workflow_drift_and_missing_explicit_tag(self) -> None:
        self.assertEqual(release.workflow_failures(WORKFLOW), [])
        mutations = [
            (
                "no tag",
                WORKFLOW.replace(
                    'tag_args=(--tag "$K_CANDIDATE_TAG")', "tag_args=()"
                ),
                "explicit non-empty --tag",
            ),
            (
                "tag trigger",
                WORKFLOW.replace(
                    "  push:\n    branches:",
                    "  push:\n    tags:\n      - 'v*'\n    branches:",
                ),
                "must not trigger",
            ),
            (
                "write permission",
                WORKFLOW.replace("contents: read", "contents: write"),
                "permissions",
            ),
            (
                "secret",
                WORKFLOW.replace(
                    "run: dart tool/check_k_source.dart all",
                    "run: dart tool/check_k_source.dart all\n        env: ${{ secrets.TOKEN }}",
                ),
                "forbidden token",
            ),
            (
                "broad upload",
                WORKFLOW.replace("path: ./dist", "path: ."),
                "upload only ./dist",
            ),
            (
                "unconditional debug",
                WORKFLOW.replace(
                    "          if [[ \"$K_PLATFORM\" == 'android' ]]; then\n"
                    "            debug_args=(--android-debug)\n"
                    "          fi\n",
                    "          debug_args=(--android-debug)\n",
                ),
                "--android-debug must be conditional",
            ),
            (
                "unconditional arch",
                WORKFLOW.replace(
                    "          if [[ \"$K_PLATFORM\" == 'macos' ]]; then\n"
                    "            arch_args=(--arch \"$K_ARCH\")\n"
                    "          fi\n",
                    "            arch_args=(--arch \"$K_ARCH\")\n",
                ),
                "--arch must be conditional",
            ),
            (
                "missing source check",
                WORKFLOW.replace("dart tool/check_k_source.dart all", "true"),
                "check_k_source.dart all",
            ),
            (
                "wrong matrix",
                WORKFLOW.replace(
                    '{"platform":"windows","os":"windows-2022","arch":"amd64","flutter-channel":"master"},',
                    "",
                ),
                "build matrix",
            ),
        ]
        for label, text, expected in mutations:
            with self.subTest(label=label):
                failures = release.workflow_failures(text)
                self.assertTrue(
                    any(expected in failure for failure in failures),
                    failures,
                )

        case = _case(
            self.temp / "workflow-case",
            workflow=WORKFLOW.replace(
                'tag_args=(--tag "$K_CANDIDATE_TAG")', "tag_args=()"
            ),
        )
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("k-build.yml failed release checks", stderr)
        self.assertIn("explicit non-empty --tag", stderr)

    def test_rejects_wrong_repository_ref_and_extra_ci_fields(self) -> None:
        case = _case(
            self.temp / "wrong-origin",
            origin="https://github.com/concord-net/FlClash.git",
        )
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("repo origin must be", stderr)

        for label, mutate, expected in [
            (
                "repository",
                lambda ci: ci.update(github_repository="other/FlClashK"),
                "repository must be kyndexx/FlClashK",
            ),
            (
                "ref",
                lambda ci: ci.update(github_ref="refs/heads/main"),
                "ref must be refs/heads/k/stable",
            ),
            (
                "sha",
                lambda ci: ci.update(github_sha=COMMIT_B),
                "CI commit does not match",
            ),
            (
                "workflow",
                lambda ci: ci.update(github_workflow="other"),
                "workflow name mismatch",
            ),
            (
                "extra",
                lambda ci: ci.update(github_actor="someone"),
                "unexpected or missing keys",
            ),
        ]:
            with self.subTest(label=label):
                subdir = self.temp / f"ci-{label}"
                case = self.case(subdir)
                entries = dict(case["entries"])
                provenance = json.loads(entries["provenance.json"])
                mutate(provenance["ci"])
                entries["provenance.json"] = _dump(provenance).encode()
                _rewrite(case, entries)
                code, _, stderr = _run(_verify_args(case))
                self.assertEqual(code, 1)
                self.assertIn(expected, stderr)

    def test_rejects_kernel_gitlink_and_submodule_url_mismatch(self) -> None:
        for label, mutate, expected in [
            (
                "gitlink",
                lambda prov: prov["submodules"]["concord"].update(
                    commit=COMMIT_B
                ),
                "commit does not match the gitlink",
            ),
            (
                "url",
                lambda prov: prov["submodules"]["concord"].update(
                    url="https://github.com/concord-net/concord.git"
                ),
                "url is not the approved fork",
            ),
            (
                "missing",
                lambda prov: prov["submodules"].pop("plugins/prism_ui"),
                "must list concord and plugins/prism_ui",
            ),
        ]:
            with self.subTest(label=label):
                subdir = self.temp / f"link-{label}"
                case = self.case(subdir)
                entries = dict(case["entries"])
                provenance = json.loads(entries["provenance.json"])
                mutate(provenance)
                entries["provenance.json"] = _dump(provenance).encode()
                _rewrite(case, entries)
                code, _, stderr = _run(_verify_args(case))
                self.assertEqual(code, 1)
                self.assertIn(expected, stderr)

    def test_rejects_zip_traversal_extras_and_unverified_bytes(self) -> None:
        case = self.case(self.temp / "extra")
        entries = dict(case["entries"])
        entries["notes.txt"] = b"unauthorized"
        _rewrite(case, entries)
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("unauthorized or missing assets", stderr)

        for label, bad_name, expected in [
            ("parent", "../evil", "unsafe or unauthorized"),
            ("nested", "folder/file", "unsafe or unauthorized"),
            ("absolute", "/evil", "unsafe or unauthorized"),
        ]:
            with self.subTest(label=label):
                subdir = self.temp / f"zip-{label}"
                case = self.case(subdir)
                with zipfile.ZipFile(case["zip"], "a") as archive:
                    archive.writestr(bad_name, b"bad")
                code, _, stderr = _run(_verify_args(case))
                self.assertEqual(code, 1)
                self.assertIn(expected, stderr)

        case = self.case(self.temp / "duplicate")
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", UserWarning)
            with zipfile.ZipFile(case["zip"], "a") as archive:
                archive.writestr("manifest.json", b"{}")
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("repeats entry", stderr)

        case = self.case(self.temp / "symlink")
        with zipfile.ZipFile(case["zip"], "a") as archive:
            info = zipfile.ZipInfo("link")
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, b"target")
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("symlink", stderr)

        case = self.case(self.temp / "tampered")
        entries = dict(case["entries"])
        setup = "FlClashK-0.9.6-k.1-windows-amd64-setup.exe"
        entries[setup] = b"tampered bytes"
        _rewrite(case, entries)
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("size does not match manifest", stderr)

        case = self.case(self.temp / "missing")
        entries = dict(case["entries"])
        del entries[setup]
        _rewrite(case, entries)
        code, _, stderr = _run(_verify_args(case))
        self.assertEqual(code, 1)
        self.assertIn("unauthorized or missing assets", stderr)

    def test_rejects_manifest_checksum_and_provenance_tampering(self) -> None:
        checksums = "FlClashK-0.9.6-k.1-SHA256SUMS"
        setup = "FlClashK-0.9.6-k.1-windows-amd64-setup.exe"
        mutations = [
            (
                "version",
                "manifest.json",
                lambda value: value["artifacts"][0].update(
                    version="0.9.6-pre.5"
                ),
                "version does not match",
            ),
            (
                "filename",
                "manifest.json",
                lambda value: next(
                    entry
                    for entry in value["artifacts"]
                    if entry["name"] == setup
                ).update(name="FlClashK-0.9.6-k.1-windows-amd64-other.exe"),
                "unauthorized or missing asset",
            ),
            (
                "form",
                "manifest.json",
                lambda value: next(
                    entry
                    for entry in value["artifacts"]
                    if entry["name"] == setup
                ).update(form="portable"),
                "arch or form does not match",
            ),
            (
                "checksum tamper",
                checksums,
                lambda text: text.replace(
                    hashlib.sha256(
                        f"synthetic artifact {setup}\n".encode()
                    ).hexdigest(),
                    "0" * 64,
                    1,
                ),
                "digest disagrees",
            ),
            (
                "checksum extra",
                checksums,
                lambda text: text + f"{'0' * 64}  extra.exe\n",
                "every and only authorized assets",
            ),
            (
                "provenance key",
                "provenance.json",
                lambda value: value.update(home="C:/private"),
                "unexpected or missing keys",
            ),
            (
                "pubspec",
                "provenance.json",
                lambda value: value.update(pubspecVersion="0.9.7+1"),
                "pubspecVersion does not match",
            ),
            (
                "target",
                "provenance.json",
                lambda value: value["target"].update(arch="arm64"),
                "target does not match",
            ),
            (
                "manifest ref",
                "provenance.json",
                lambda value: value.update(manifest="other.json"),
                "must reference manifest.json",
            ),
        ]
        for label, filename, mutate, expected in mutations:
            with self.subTest(label=label):
                subdir = self.temp / f"tamper-{label.replace(' ', '-')}"
                case = self.case(subdir)
                entries = dict(case["entries"])
                if filename.endswith(".json"):
                    value = json.loads(entries[filename])
                    mutate(value)
                    entries[filename] = _dump(value).encode()
                else:
                    entries[filename] = mutate(
                        entries[filename].decode()
                    ).encode()
                _rewrite(case, entries)
                code, _, stderr = _run(_verify_args(case))
                self.assertEqual(code, 1)
                self.assertIn(expected, stderr)

    def test_reports_missing_required_metadata(self) -> None:
        for missing in ("manifest.json", "provenance.json", "FlClashK-0.9.6-k.1-SHA256SUMS"):
            with self.subTest(missing=missing):
                case = self.case(self.temp / missing.replace(".", "-"))
                entries = dict(case["entries"])
                del entries[missing]
                _rewrite(case, entries)
                code, _, stderr = _run(_verify_args(case))
                self.assertEqual(code, 1)
                self.assertIn("missing", stderr)


if __name__ == "__main__":
    unittest.main()
