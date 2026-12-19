import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:fl_clash/common/release_asset.dart';
import 'package:path/path.dart' as p;

import 'manifest.dart';
import 'steps.dart';

const siteScript = 'site/assets/app.js';
const releaseNotesTemplate = '.github/release_template.md';
const homebrewCaskTemplate = '.github/homebrew_cask_template.rb';

const _desktopArches = ['amd64', 'arm64'];
const _upstreamReleasePrefix = 'FlClash';
const _upstreamSiteNaming = r'`FlClash-${release.version}-${id}`';

List<String> siteAssetNames(String script, String version) {
  if (!script.contains(_upstreamSiteNaming)) {
    throw const PackageError(
      '$siteScript no longer builds names as $_upstreamSiteNaming; '
      'teach tool/src/package/release_contract.dart its new form',
    );
  }
  final ids = [
    for (final match in RegExp(
      r"\bid: (?:'([^']+)'|`([^`]+)`)",
    ).allMatches(script))
      match[1] ?? match[2]!,
    for (final match in RegExp(
      r"assetName\(release, '([^']+)'\)",
    ).allMatches(script))
      match[1]!,
  ];
  return [
    for (final id in ids)
      for (final expanded in _expandArch(id, r'${goArch(arch)}'))
        '$_upstreamReleasePrefix-$version-$expanded',
  ];
}

List<String> releaseNotesAssetNames(String template, String version) {
  return [
    for (final match in RegExp(
      r'releases/download/TAG/([^"]+)"',
    ).allMatches(template))
      _placeholderFree(
        match[1]!.replaceAll('VERSION', version),
        releaseNotesTemplate,
      ),
  ];
}

List<String> homebrewAssetNames(String cask, String version) {
  final url = RegExp(
    r'url "[^"]*/releases/download/v#\{version\}/([^"]+)"',
  ).firstMatch(cask);
  final arches = RegExp(
    r'arch arm: "([^"]+)", intel: "([^"]+)"',
  ).firstMatch(cask);
  if (url == null || arches == null) {
    throw const PackageError(
      '$homebrewCaskTemplate has no release url or arch line',
    );
  }
  final name = url[1]!.replaceAll('#{version}', version);
  return [
    for (final arch in [arches[1]!, arches[2]!])
      _placeholderFree(name.replaceAll('#{arch}', arch), homebrewCaskTemplate),
  ];
}

List<String> updaterAssetNames(String version) {
  final assets = {
    for (final abi in Abi.values) ?selfUpdateAssetFor(abi, replaceable: true),
  };
  return [
    for (final asset in assets)
      releaseAssetName(
        version: version,
        os: asset.os,
        arch: asset.arch,
        form: asset.form,
        extension: asset.extension,
      ),
  ];
}

/// Every lookup the FlClash K updater makes in [directory] would fail, as one
/// line each; empty when the release serves them all.
List<String> releaseContractFailures(String directory) {
  final entries = readManifest(directory);
  final versions = {for (final entry in entries) entry.version};
  if (versions.length != 1) {
    throw PackageError('$directory holds versions $versions, not one');
  }
  final version = versions.single;
  final present = {
    for (final file in Directory(directory).listSync().whereType<File>())
      p.basename(file.path),
  };
  final assets = updaterAssetNames(version);
  final checksums = releaseChecksumsName(version);
  final failures = <String>[];
  for (final name in [...assets, checksums]) {
    if (!present.contains(name)) {
      failures.add('in-app updater looks for $name, which is missing');
    }
  }
  if (!present.contains(checksums)) return failures;
  final sums = File(p.join(directory, checksums)).readAsStringSync();
  final digests = {for (final entry in entries) entry.name: entry.sha256};
  for (final name in assets) {
    if (!present.contains(name)) continue;
    final digest = digests[name];
    if (digest == null) {
      failures.add('in-app updater finds no sha256 for $name in the manifest');
    } else if (releaseChecksum(sums, name) != digest) {
      failures.add(
        'in-app updater finds no matching sha256 for $name in $checksums',
      );
    }
  }
  return failures;
}

Iterable<String> _expandArch(String id, String placeholder) {
  if (!id.contains(placeholder)) return [_placeholderFree(id, siteScript)];
  return [
    for (final arch in _desktopArches)
      _placeholderFree(id.replaceAll(placeholder, arch), siteScript),
  ];
}

String _placeholderFree(String name, String source) {
  if (RegExp(r'\$\{|#\{|TAG|LINE').hasMatch(name)) {
    throw PackageError('$source names $name, with a placeholder left in it');
  }
  return name;
}
