import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/release_asset.dart';

import '../k_source.dart';
import 'context.dart';
import 'manifest.dart';
import 'steps.dart';

const provenanceName = 'provenance.json';
const productId = 'FlClashK';

String signingLabel(PackageContext context) {
  return switch (context.os) {
    ReleaseOs.android =>
      context.androidDebug ? 'debug-keystore' : 'not-verified',
    ReleaseOs.macos => 'ad-hoc',
    ReleaseOs.windows || ReleaseOs.linux => 'unsigned',
  };
}

Map<String, Object?> provenanceJson(
  PackageContext context, {
  Map<String, Object?> submodules = const {},
  Map<String, String> environment = const {},
}) {
  final ci = <String, Object?>{};
  for (final key in const [
    'GITHUB_REPOSITORY',
    'GITHUB_REF',
    'GITHUB_SHA',
    'GITHUB_WORKFLOW',
    'GITHUB_RUN_ID',
    'GITHUB_RUN_ATTEMPT',
  ]) {
    final value = environment[key];
    if (value != null && value.isNotEmpty) {
      ci[key.toLowerCase()] = value;
    }
  }
  return {
    'schemaVersion': 1,
    'product': productId,
    'filePrefix': releaseFilePrefix,
    'version': context.version,
    'channel': context.channel,
    'commit': context.commit,
    'pubspecVersion': context.pubspecVersion,
    'target': {'os': context.os.name, 'arch': context.arch.name},
    'buildMode': context.buildMode,
    'signing': signingLabel(context),
    'productionSigned': false,
    'manifest': manifestName,
    'checksums': releaseChecksumsName(context.version),
    'submodules': submodules,
    if (ci.isNotEmpty) 'ci': ci,
  };
}

void writeProvenance(
  PackageContext context, {
  Map<String, String>? environment,
}) {
  final sources = readSubmoduleSources(context.root);
  final submodules = <String, Object?>{};
  for (final expected in expectedSubmodules.entries) {
    final source = sources[expected.key]!;
    final commit = source.commit;
    if (commit == null || commit.isEmpty) {
      throw PackageError(
        'cannot record ${expected.key} commit: submodule is not checked out',
      );
    }
    submodules[expected.key] = {'url': source.url, 'commit': commit};
  }
  final content = const JsonEncoder.withIndent('  ').convert(
    provenanceJson(
      context,
      submodules: submodules,
      environment: environment ?? Platform.environment,
    ),
  );
  File(context.outputPath(provenanceName)).writeAsStringSync('$content\n');
}
