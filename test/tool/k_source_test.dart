import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/check_k_source.dart' show validateGeneratedTiers;
import '../../tool/generate_concord_tiers.dart'
    show concordTiersOutput, renderConcordTiers;
import '../../tool/src/concord_schema.dart'
    show ConcordSchema, concordSchemaPath;
import '../../tool/src/k_source.dart';

const _validGitmodules = '''
[submodule "plugins/prism_ui"]
\tpath = plugins/prism_ui
\turl = https://github.com/chen08209/prism_ui.git
\tbranch = main
[submodule "concord"]
\tpath = concord
\turl = https://github.com/kyndexx/concord-k.git
\tbranch = k/stable
''';

ProcessResult _git(Directory directory, List<String> arguments) {
  return Process.runSync(
    'git',
    ['-C', directory.path, ...arguments],
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

String _commit(Directory directory) {
  directory.createSync(recursive: true);
  _git(directory, ['init', '--quiet']);
  _git(directory, ['config', 'user.name', 'Source test']);
  _git(directory, ['config', 'user.email', 'source-test@example.com']);
  File(p.join(directory.path, 'file.txt')).writeAsStringSync('source\n');
  _git(directory, ['add', 'file.txt']);
  _git(directory, ['commit', '--quiet', '--message', 'init']);
  return (_git(directory, ['rev-parse', 'HEAD']).stdout as String).trim();
}

void _write(Directory root, String relative, String content) {
  File(p.join(root.path, relative))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

Directory _fixture() {
  final root = Directory.systemTemp.createTempSync('k_source_test_');
  addTearDown(() => root.deleteSync(recursive: true));
  _write(root, '.gitmodules', _validGitmodules);
  final commits = <String, String>{};
  for (final entry in expectedSubmodules.entries) {
    final directory = Directory(p.join(root.path, entry.value.path));
    commits[entry.value.path] = _commit(directory);
    _git(directory, ['remote', 'add', 'origin', entry.value.url]);
  }
  _git(root, ['init', '--quiet']);
  for (final entry in expectedSubmodules.values) {
    final result = _git(root, [
      'update-index',
      '--add',
      '--cacheinfo',
      '160000,${commits[entry.path]},${entry.path}',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  _write(
    root,
    'concord/schema/config-schema.json',
    '{"proxy-types":{"t1":["leigod"]}}',
  );
  _write(
    root,
    'concord/schema/api.json',
    r'{"version":1,"limits":{"maxMessage":1},'
        r'"methods":[{"name":"core.hello"}],"$defs":{"X":{}}}',
  );
  for (final relative in const [
    'concord/crates/config/src/proxy/parse/leigod.rs',
    'concord/crates/proxy/src/leigod/mod.rs',
  ]) {
    _write(root, relative, '// test\n');
  }
  return root;
}

void main() {
  test('parses submodule paths, URLs and branches', () {
    final modules = parseGitmodules(_validGitmodules);

    expect(modules.keys, unorderedEquals(['concord', 'plugins/prism_ui']));
    expect(modules['concord']!.url, concordSubmoduleUrl);
    expect(modules['concord']!.path, concordSubmodulePath);
    expect(modules['concord']!.branch, 'k/stable');
    expect(modules['plugins/prism_ui']!.url, prismUiSubmoduleUrl);
  });

  test('rejects an upstream or SSH Core URL', () {
    final root = Directory.systemTemp.createTempSync('k_source_config_');
    addTearDown(() => root.deleteSync(recursive: true));
    for (final url in [
      'https://github.com/concord-net/concord.git',
      'git@github.com:kyndexx/concord-k.git',
    ]) {
      _write(
        root,
        '.gitmodules',
        _validGitmodules.replaceFirst(concordSubmoduleUrl, url),
      );
      expect(
        validateSubmoduleConfig(root.path),
        contains(
          'submodule "concord" url is "$url", '
          'expected "$concordSubmoduleUrl"',
        ),
      );
    }
  });

  test('accepts the pinned submodules and rejects a substituted checkout', () {
    final root = _fixture();

    expect(validateSubmoduleConfig(root.path), isEmpty);
    expect(validateGitlinks(root.path), isEmpty);
    expect(validateSubmoduleCheckouts(root.path), isEmpty);

    _git(Directory(p.join(root.path, 'concord')), [
      'remote',
      'set-url',
      'origin',
      'https://github.com/concord-net/concord.git',
    ]);
    expect(
      validateSubmoduleCheckouts(root.path).single,
      contains('origin is "https://github.com/concord-net/concord.git"'),
    );
  });

  test('rejects a checkout whose HEAD moved off the gitlink', () {
    final root = _fixture();
    final concord = Directory(p.join(root.path, 'concord'));
    File(p.join(concord.path, 'file.txt')).writeAsStringSync('changed\n');
    _git(concord, ['add', 'file.txt']);
    _git(concord, ['commit', '--quiet', '--message', 'move']);
    final moved = (_git(concord, ['rev-parse', 'HEAD']).stdout as String)
        .trim();

    expect(
      validateSubmoduleCheckouts(root.path).single,
      contains('HEAD $moved does not match gitlink'),
    );
  });

  test('requires the Leigod fork marker in the Core schema and sources', () {
    final root = _fixture();

    expect(validateConcordFork(root.path), isEmpty);
    File(
      p.join(root.path, 'concord/crates/config/src/proxy/parse/leigod.rs'),
    ).deleteSync();
    expect(
      validateConcordFork(root.path),
      contains('concord/crates/config/src/proxy/parse/leigod.rs is missing'),
    );
    _write(
      root,
      'concord/schema/config-schema.json',
      '{"proxy-types":{"t1":["http"]}}',
    );
    expect(
      validateConcordFork(root.path),
      contains('concord config schema lacks the leigod proxy type'),
    );
  });

  test('checks the protocol schema shape', () {
    final root = _fixture();

    expect(validateProtocolSchema(root.path), isEmpty);
    _write(
      root,
      'concord/schema/api.json',
      r'{"limits":{"maxMessage":1},"methods":[{"name":"a"},{"name":"a"}],'
          r'"$defs":{}}',
    );
    final failures = validateProtocolSchema(root.path);
    expect(failures, contains(contains('repeats method a')));
    expect(failures, contains(contains('has no \$defs')));
  });

  test('normalizes credential-bearing remotes and rejects SSH', () {
    expect(
      normalizeRemoteUrl(
        'https://x-access-token:secret@github.com/kyndexx/concord-k.git\n',
      ),
      concordSubmoduleUrl,
    );
    expect(
      normalizeRemoteUrl('git@github.com:kyndexx/concord-k.git'),
      'git@github.com:kyndexx/concord-k.git',
    );
  });

  test('generated table accepts CRLF and rejects content drift', () {
    final root = Directory.systemTemp.createTempSync('k_source_generated_');
    addTearDown(() => root.deleteSync(recursive: true));
    const schema = '{"proxy-types":{"t1":["leigod"]}}';
    _write(root, concordSchemaPath, schema);
    final rendered = renderConcordTiers(ConcordSchema.parse(schema));

    _write(root, concordTiersOutput, rendered.replaceAll('\n', '\r\n'));
    expect(validateGeneratedTiers(root.path), isEmpty);

    _write(root, concordTiersOutput, '$rendered// drift\n');
    expect(
      validateGeneratedTiers(root.path),
      contains(contains('is out of date')),
    );
  });
}
