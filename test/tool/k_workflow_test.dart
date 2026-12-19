import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void _git(String directory, List<String> arguments) {
  final result = Process.runSync('git', ['-C', directory, ...arguments]);
  if (result.exitCode != 0) {
    throw StateError('git ${arguments.join(' ')} failed: ${result.stderr}');
  }
}

void main() {
  final text = File('.github/workflows/k-build.yml').readAsStringSync();
  final workflow = loadYaml(text) as YamlMap;
  final jobs = workflow['jobs'] as YamlMap;
  final validateSteps = ((jobs['validate'] as YamlMap)['steps'] as YamlList)
      .cast<YamlMap>();
  final validateScript =
      validateSteps.singleWhere(
            (step) => ((step['run'] as String?) ?? '').contains('flutter test'),
          )['run']
          as String;
  final plan = jobs['plan'] as YamlMap;
  final planSteps = (plan['steps'] as YamlList).cast<YamlMap>();
  final trailerStep = planSteps.singleWhere((step) => step['id'] == 'trailer');
  final trailerScript = trailerStep['run'] as String;
  final matrixStep = planSteps.singleWhere((step) => step['id'] == 'matrix');
  final matrixScript = matrixStep['run'] as String;
  final build = jobs['build'] as YamlMap;
  final buildSteps = (build['steps'] as YamlList).cast<YamlMap>();
  final packageStep = buildSteps.singleWhere(
    (step) => step['name'] == 'Package',
  );
  final packageScript = packageStep['run'] as String;
  final uploadStep = buildSteps.singleWhere(
    (step) => ((step['uses'] as String?) ?? '').startsWith(
      'actions/upload-artifact@',
    ),
  );

  test('runs only on k/stable pushes and workflow dispatch', () {
    final triggers = (workflow['on'] ?? workflow[true]) as YamlMap;
    final push = triggers['push'] as YamlMap;

    expect((push['branches'] as YamlList).cast<String>(), ['k/stable']);
    expect(push.containsKey('tags'), isFalse);
    expect(triggers.containsKey('workflow_dispatch'), isTrue);
    expect(
      ((triggers['workflow_dispatch'] as YamlMap)['inputs'] as YamlMap).keys,
      contains('arm_desktop'),
    );
  });

  test('runs the Android unsigned release contract in validation', () {
    expect(
      validateScript,
      contains('test/tool/android_unsigned_release_test.dart'),
    );
  });

  test('is read-only and never publishes or uses repository secrets', () {
    expect((workflow['permissions'] as YamlMap).cast<String, String>(), {
      'contents': 'read',
    });
    expect(jobs.keys, containsAll(['validate', 'plan', 'build']));
    for (final job in jobs.values.cast<YamlMap>()) {
      expect(job.containsKey('permissions'), isFalse);
    }
    final lower = text.toLowerCase();
    for (final forbidden in const [
      'secrets.',
      'contents: write',
      'softprops/action-gh-release',
      'tool/publish.dart',
      'telegram',
      'fdroid',
      'homebrew',
      'concord-net',
      'chen08209',
      'safe_mode',
      'signtool',
      'keystore',
    ]) {
      expect(lower, isNot(contains(forbidden)), reason: forbidden);
    }
  });

  test('keeps hosted runners standard and adds desktop arm for stable', () {
    for (final runner in const [
      'ubuntu-latest',
      'windows-2022',
      'ubuntu-22.04',
      'macos-latest',
      'windows-11-arm',
      'ubuntu-24.04-arm',
    ]) {
      expect(matrixScript, contains('"$runner"'));
    }
    for (final platform in const ['android', 'windows', 'linux', 'macos']) {
      expect(matrixScript, contains('"platform":"$platform"'));
    }
    expect(matrixScript, contains('INCLUDE_ARM'));
    final includeArm = (matrixStep['env'] as YamlMap)['INCLUDE_ARM'] as String;
    expect(includeArm, contains('inputs.arm_desktop == true'));
    expect(includeArm, contains("steps.trailer.outputs.env == 'stable'"));
    expect(text, contains('fromJSON(needs.plan.outputs.rows)'));
    expect(packageScript, contains('--android-debug'));
    expect(text, contains('dart tool/check_k_source.dart'));
  });

  test('resolves only standalone trailing K release trailers', () {
    final outputs = plan['outputs'] as YamlMap;
    expect(outputs['tag'], r'${{ steps.trailer.outputs.tag }}');
    expect(outputs['env'], r'${{ steps.trailer.outputs.env }}');
    expect(trailerStep['shell'], 'bash');
    expect(trailerScript, isNot(contains(r'${{')));
    expect(trailerScript, contains('refs/heads/k/stable'));
    expect(trailerScript, contains('git log -1 --format=%B HEAD'));
    expect(
      trailerScript,
      contains(r'^K-Stable:\ (v[0-9]+\.[0-9]+\.[0-9]+-k\.[1-9][0-9]*)$'),
    );
    expect(
      trailerScript,
      contains(r'^K-Candidate:\ (v[0-9]+\.[0-9]+\.[0-9]+-k\.[1-9][0-9]*)$'),
    );
    expect(trailerScript, contains("grep -q '^K-Candidate:'"));
    expect(trailerScript, contains("grep -q '^K-Stable:'"));
  });

  test('passes stable env and tag while preserving candidate and nightly', () {
    final environment = packageStep['env'] as YamlMap;

    expect(packageStep['shell'], 'bash');
    expect(environment['K_PLATFORM'], r'${{ matrix.platform }}');
    expect(
      environment['K_ARCH'],
      r"${{ matrix.platform == 'macos' && matrix.arch || '' }}",
    );
    expect(environment['K_ENV'], r'${{ needs.plan.outputs.env }}');
    expect(environment['K_RELEASE_TAG'], r'${{ needs.plan.outputs.tag }}');
    expect(packageScript, isNot(contains(r'${{')));
    expect(packageScript, contains(r'''if [[ "$K_ENV" == 'stable' ]]; then'''));
    expect(packageScript, contains('env_args=(--env stable)'));
    expect(
      packageScript,
      contains(r'''if [[ "$K_PLATFORM" == 'macos' ]]; then'''),
    );
    expect(packageScript, contains(r'arch_args=(--arch "$K_ARCH")'));
    expect(
      packageScript,
      contains(
        r'''if [[ "$K_PLATFORM" == 'android' && "$K_ENV" != 'stable' ]]; then''',
      ),
    );
    expect(packageScript, contains('debug_args=(--android-debug)'));
    expect(
      packageScript,
      contains(
        r'''if [[ "$K_PLATFORM" == 'android' && "$K_ENV" == 'stable' ]]; then''',
      ),
    );
    expect(packageScript, contains('export FLCLASHK_UNSIGNED_RELEASE=1'));
    expect(packageScript, contains(r'if [[ -n "$K_RELEASE_TAG" ]]; then'));
    expect(packageScript, contains(r'tag_args=(--tag "$K_RELEASE_TAG")'));
    expect(
      packageScript,
      contains(
        r'dart tool/package.dart "$K_PLATFORM" '
        r'"${arch_args[@]}" "${env_args[@]}" "${debug_args[@]}" '
        r'"${tag_args[@]}" -v',
      ),
    );
    expect(text, isNot(contains('--env pre')));
  });

  test('names only non-stable Android artifacts as debug', () {
    final uploadName = (uploadStep['with'] as YamlMap)['name'] as String;

    expect(uploadName, contains('FlClashK-'));
    expect(uploadName, contains("matrix.platform == 'android'"));
    expect(uploadName, contains("needs.plan.outputs.env != 'stable'"));
    expect(uploadName, contains("'-debug'"));
  });

  group('package invocation', () {
    late Directory temp;
    late File args;
    late File unsignedFile;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('k_package_test');
      args = File(p.join(temp.path, 'args.txt'));
      unsignedFile = File(p.join(temp.path, 'unsigned.txt'));
      File(p.join(temp.path, 'run.sh')).writeAsStringSync(
        'unset FLCLASHK_UNSIGNED_RELEASE\n'
        'dart() {\n'
        '  printf \'%s\\n\' "\$@" > "\$ARGS_FILE"\n'
        '  printf \'%s\' "\${FLCLASHK_UNSIGNED_RELEASE:-}" > "\$UNSIGNED_FILE"\n'
        '}\n'
        '$packageScript\n',
      );
    });

    tearDown(() => temp.deleteSync(recursive: true));

    ({List<String> args, String unsigned}) invoke({
      required String platform,
      String arch = '',
      String tag = '',
      String env = '',
    }) {
      final result = Process.runSync(
        'bash',
        ['run.sh'],
        workingDirectory: temp.path,
        environment: {
          ...Platform.environment,
          'ARGS_FILE': 'args.txt',
          'UNSIGNED_FILE': 'unsigned.txt',
          'K_PLATFORM': platform,
          'K_ARCH': arch,
          'K_ENV': env,
          'K_RELEASE_TAG': tag,
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return (
        args: args.readAsLinesSync(),
        unsigned: unsignedFile.readAsStringSync(),
      );
    }

    test('keeps every candidate and nightly flag', () {
      final android = invoke(platform: 'android');
      expect(android.args, [
        'tool/package.dart',
        'android',
        '--android-debug',
        '-v',
      ]);
      expect(android.unsigned, isEmpty);

      final androidCandidate = invoke(platform: 'android', tag: 'v0.9.6-k.1');
      expect(androidCandidate.args, [
        'tool/package.dart',
        'android',
        '--android-debug',
        '--tag',
        'v0.9.6-k.1',
        '-v',
      ]);
      expect(androidCandidate.unsigned, isEmpty);

      final windowsCandidate = invoke(
        platform: 'windows',
        arch: 'amd64',
        tag: 'v0.9.6-k.1',
      );
      expect(windowsCandidate.args, [
        'tool/package.dart',
        'windows',
        '--tag',
        'v0.9.6-k.1',
        '-v',
      ]);
      expect(windowsCandidate.unsigned, isEmpty);

      expect(invoke(platform: 'windows', arch: 'arm64').args, [
        'tool/package.dart',
        'windows',
        '-v',
      ]);
      expect(invoke(platform: 'linux').args, [
        'tool/package.dart',
        'linux',
        '-v',
      ]);
      expect(
        invoke(platform: 'macos', arch: 'amd64', tag: 'v0.10.0-k.12').args,
        [
          'tool/package.dart',
          'macos',
          '--arch',
          'amd64',
          '--tag',
          'v0.10.0-k.12',
          '-v',
        ],
      );
      expect(invoke(platform: 'macos', arch: 'arm64').args, [
        'tool/package.dart',
        'macos',
        '--arch',
        'arm64',
        '-v',
      ]);
    });

    test('builds stable packages with --env stable and --tag only', () {
      final android = invoke(
        platform: 'android',
        env: 'stable',
        tag: 'v0.9.6-k.2',
      );
      expect(android.args, [
        'tool/package.dart',
        'android',
        '--env',
        'stable',
        '--tag',
        'v0.9.6-k.2',
        '-v',
      ]);
      expect(android.args, isNot(contains('--android-debug')));
      expect(android.unsigned, '1');

      for (final (platform, arch, expected) in [
        (
          'windows',
          'amd64',
          [
            'tool/package.dart',
            'windows',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
        (
          'windows',
          'arm64',
          [
            'tool/package.dart',
            'windows',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
        (
          'linux',
          'amd64',
          [
            'tool/package.dart',
            'linux',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
        (
          'linux',
          'arm64',
          [
            'tool/package.dart',
            'linux',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
        (
          'macos',
          'amd64',
          [
            'tool/package.dart',
            'macos',
            '--arch',
            'amd64',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
        (
          'macos',
          'arm64',
          [
            'tool/package.dart',
            'macos',
            '--arch',
            'arm64',
            '--env',
            'stable',
            '--tag',
            'v0.9.6-k.2',
            '-v',
          ],
        ),
      ]) {
        final result = invoke(
          platform: platform,
          arch: arch,
          env: 'stable',
          tag: 'v0.9.6-k.2',
        );
        expect(result.args, expected, reason: '$platform $arch');
        expect(result.args, isNot(contains('--android-debug')));
        expect(result.unsigned, isEmpty, reason: '$platform $arch');
      }
    });
  });

  group('trailer validation step', () {
    late Directory temp;
    late File output;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('k_workflow_test');
      _git(temp.path, ['init', '-q']);
      _git(temp.path, ['config', 'user.name', 'Workflow Test']);
      _git(temp.path, ['config', 'user.email', 'workflow@example.com']);
      _git(temp.path, ['config', 'commit.gpgsign', 'false']);
      output = File(p.join(temp.path, 'github_output'));
    });

    tearDown(() => temp.deleteSync(recursive: true));

    ({int exitCode, String tag, String env}) run(
      String message, {
      String ref = 'refs/heads/k/stable',
    }) {
      final messageFile = File(p.join(temp.path, 'message.txt'))
        ..writeAsStringSync(message);
      _git(temp.path, [
        'commit',
        '--allow-empty',
        '--no-verify',
        '-q',
        '-F',
        messageFile.path,
      ]);
      if (output.existsSync()) output.deleteSync();
      final result = Process.runSync(
        'bash',
        ['-c', trailerScript],
        workingDirectory: temp.path,
        environment: {
          ...Platform.environment,
          'GITHUB_REF': ref,
          'GITHUB_OUTPUT': 'github_output',
        },
      );
      var tag = '';
      var env = '';
      if (output.existsSync()) {
        for (final line in output.readAsLinesSync()) {
          if (line.startsWith('tag=')) tag = line.substring(4);
          if (line.startsWith('env=')) env = line.substring(4);
        }
      }
      return (exitCode: result.exitCode, tag: tag, env: env);
    }

    test('keeps candidate and nightly pushes out of stable', () {
      for (final (message, expectedTag) in [
        ('feat: candidate\n\nK-Candidate: v0.9.6-k.1\n', 'v0.9.6-k.1'),
        ('feat: later upstream\n\nK-Candidate: v0.10.0-k.12', 'v0.10.0-k.12'),
        ('feat: nightly\n', ''),
        ('feat: mention only\n\nK-Candidate: v0.9.6-k.1\n\nmore body\n', ''),
        (
          'feat: stable mention only\n\nK-Stable: v0.9.6-k.2\n\nmore body\n',
          '',
        ),
      ]) {
        final result = run(message);
        expect(result.exitCode, 0, reason: message);
        expect(result.tag, expectedTag, reason: message);
        expect(result.env, isEmpty, reason: message);
      }

      for (final message in const [
        'feat: candidate outside k/stable\n\nK-Candidate: v0.9.6-k.1\n',
        'feat: stable outside k/stable\n\nK-Stable: v0.9.6-k.2\n',
      ]) {
        final outside = run(message, ref: 'refs/heads/main');
        expect(outside.exitCode, 0, reason: message);
        expect(outside.tag, isEmpty, reason: message);
        expect(outside.env, isEmpty, reason: message);
      }
    });

    test(
      'accepts standalone trailing stable trailers with generic K numbers',
      () {
        for (final (message, expectedTag) in [
          ('feat: stable\n\nK-Stable: v0.9.6-k.2\n', 'v0.9.6-k.2'),
          ('feat: later stable\n\nK-Stable: v0.10.0-k.12', 'v0.10.0-k.12'),
        ]) {
          final result = run(message);
          expect(result.exitCode, 0, reason: message);
          expect(result.tag, expectedTag, reason: message);
          expect(result.env, 'stable', reason: message);
        }
      },
    );

    test('rejects malformed or unsupported candidate and stable trailers', () {
      for (final prefix in const ['K-Candidate', 'K-Stable']) {
        for (final trailer in [
          '$prefix: v0.9.6-pre.5',
          '$prefix: v0.9.6-k.0',
          '$prefix: v0.9.6-k.01',
          '$prefix: v0.9.6-k',
          '$prefix: v0.9.6-k.1 extra',
          '$prefix: v0.9.6-k.1+2',
          '$prefix: v0.9.6',
          '$prefix:v0.9.6-k.1',
          '$prefix: v0.9.6-k.1; echo ignored',
        ]) {
          final result = run('feat: invalid\n\n$trailer\n');
          expect(result.exitCode, isNot(0), reason: trailer);
          expect(result.tag, isEmpty, reason: trailer);
          expect(result.env, isEmpty, reason: trailer);
        }
      }
    });

    test('rejects mixed K-Candidate and K-Stable trailers', () {
      for (final message in const [
        'feat: mixed\n\nK-Candidate: v0.9.6-k.1\nK-Stable: v0.9.6-k.2\n',
        'feat: mixed\n\nK-Stable: v0.9.6-k.2\nK-Candidate: v0.9.6-k.1\n',
        'feat: mixed\n\nK-Candidate: v0.9.6-k.1\n\nK-Stable: v0.9.6-k.2\n',
        'feat: mixed mention\n\nK-Stable: v0.9.6-k.2\n\nK-Candidate: v0.9.6-k.1\n\nmore body\n',
      ]) {
        final result = run(message);
        expect(result.exitCode, isNot(0), reason: message);
        expect(result.tag, isEmpty, reason: message);
        expect(result.env, isEmpty, reason: message);
      }
    });

    test('never executes commit message content', () {
      for (final prefix in const ['K-Candidate', 'K-Stable']) {
        final result = run('feat: bad\n\n$prefix: \$(touch marker)\n');
        expect(result.exitCode, isNot(0), reason: prefix);
        expect(
          File(p.join(temp.path, 'marker')).existsSync(),
          isFalse,
          reason: prefix,
        );
      }
    });
  });

  test('disables upstream release triggers and guards upload on the fork', () {
    final buildText = File('.github/workflows/build.yaml').readAsStringSync();
    final build = loadYaml(buildText) as YamlMap;
    final triggers = (build['on'] ?? build[true]) as YamlMap;
    final push = triggers['push'] as YamlMap;
    final buildJobs = build['jobs'] as YamlMap;
    final release = (buildJobs['version'] as YamlMap)['if'] as String;

    expect(push.containsKey('tags'), isFalse);
    expect((push['branches'] as YamlList).cast<String>(), ['**', '!k/**']);
    expect(triggers.containsKey('workflow_dispatch'), isTrue);
    expect(release, contains("github.repository == 'concord-net/FlClash'"));
    expect(release, contains("github.event_name == 'push'"));
    expect(release, contains("startsWith(github.ref, 'refs/tags/v')"));
    expect((buildJobs['build'] as YamlMap)['if'], release);
    expect((buildJobs['upload'] as YamlMap)['if'], release);
  });
}
