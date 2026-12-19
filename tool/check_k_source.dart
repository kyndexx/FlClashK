import 'dart:io';

import 'generate_concord_tiers.dart';
import 'src/concord_schema.dart';
import 'src/k_source.dart';

const _usage = '''
Validates the FlClash K source pin before packaging.

usage: dart tool/check_k_source.dart [config|source|generated|protocol|all]
''';

List<String> validateGeneratedTiers(String root) {
  final schemaFile = File(joinPath(root, concordSchemaPath));
  if (!schemaFile.existsSync()) return ['${schemaFile.path} is missing'];
  final output = File(joinPath(root, concordTiersOutput));
  if (!output.existsSync()) return ['${output.path} is missing'];
  try {
    final rendered = renderConcordTiers(ConcordSchema.load(schemaFile.path));
    if (_normalizeLineEndings(output.readAsStringSync()) !=
        _normalizeLineEndings(rendered)) {
      final message =
          '${output.path} is out of date with ${schemaFile.path}; '
          'run `dart run tool/generate_concord_tiers.dart`';
      return [message];
    }
  } on Object catch (error) {
    return ['cannot render ${schemaFile.path}: $error'];
  }
  return const [];
}

String _normalizeLineEndings(String text) {
  return text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
}

List<String> sourceFailures(String root, {required bool checkouts}) {
  return [
    ...validateSubmoduleConfig(root),
    ...validateGitlinks(root),
    if (checkouts) ...[
      ...validateSubmoduleCheckouts(root),
      ...validateConcordFork(root),
    ],
  ];
}

const _modes = ['config', 'source', 'generated', 'protocol', 'all'];

Future<void> main(List<String> arguments) async {
  final mode = arguments.firstOrNull ?? 'all';
  if (arguments.length > 1) {
    stderr.writeln(_usage);
    exitCode = 64;
    return;
  }
  if (mode == '-h' || mode == '--help') {
    stdout.writeln(_usage);
    return;
  }
  if (!_modes.contains(mode)) {
    stderr.writeln(_usage);
    exitCode = 64;
    return;
  }
  final root = Directory.current.path;
  final failures = switch (mode) {
    'config' => sourceFailures(root, checkouts: false),
    'source' => sourceFailures(root, checkouts: true),
    'generated' => validateGeneratedTiers(root),
    'protocol' => validateProtocolSchema(root),
    _ => [
      ...sourceFailures(root, checkouts: true),
      ...validateGeneratedTiers(root),
      ...validateProtocolSchema(root),
    ],
  };
  if (failures.isNotEmpty) {
    for (final failure in failures) {
      stderr.writeln(failure);
    }
    exitCode = 1;
    return;
  }
  stdout.writeln('ok: FlClash K source check ($mode)');
}
