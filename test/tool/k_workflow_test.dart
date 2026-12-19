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
  final plan = jobs['plan'] as YamlMap;
  final planSteps = (plan['steps'] as YamlList).cast<YamlMap>();
  final candidateStep = planSteps.singleWhere(
    (step) => step['id'] == 'candidate',
  );
  final candidateScript = candidateStep['run'] as String;
  final build = jobs['build'] as YamlMap;
  final packageStep = (build['steps'] as YamlList).cast<YamlMap>().singleWhere(
    (step) => step['name'] == 'Package',
  );
  final packageScript = packageStep['run'] as String;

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

  test('keeps hosted runners standard and makes desktop arm opt-in', () {
    final step = planSteps.singleWhere((step) => step['id'] == 'matrix');
    final script = step['run'] as String;

    for (final runner in const [
      'ubuntu-latest',
      'windows-2022',
      'ubuntu-22.04',
      'macos-latest',
      'windows-11-arm',
      'ubuntu-24.04-arm',
    ]) {
      expect(script, contains('"$runner"'));
    }
    for (final platform in const ['android', 'windows', 'linux', 'macos']) {
      expect(script, contains('"platform":"$platform"'));
    }
    expect(script, contains('INCLUDE_ARM'));
    expect(text, contains('fromJSON(needs.plan.outputs.rows)'));
    expect(text, contains('--android-debug'));
    expect(text, contains('dart tool/check_k_source.dart'));
  });

  test('resolves only a standalone trailing vX.Y.Z-k.N candidate trailer', () {
    final outputs = plan['outputs'] as YamlMap;
    expect(outputs['tag'], r'${{ steps.candidate.outputs.tag }}');
    expect(candidateStep['shell'], 'bash');
    expect(candidateScript, isNot(contains(r'${{')));
    expect(candidateScript, contains('refs/heads/k/stable'));
    expect(candidateScript, contains('git log -1 --format=%B HEAD'));
    expect(
      candidateScript,
      contains(r'^K-Candidate:\ (v[0-9]+\.[0-9]+\.[0-9]+-k\.[1-9][0-9]*)$'),
    );
  });

  test('passes a validated candidate to package.dart as --tag only', () {
    final environment = packageStep['env'] as YamlMap;
    final script = packageScript;

    expect(packageStep['shell'], 'bash');
    expect(environment['K_PLATFORM'], r'${{ matrix.platform }}');
    expect(
      environment['K_ARCH'],
      r"${{ matrix.platform == 'macos' && matrix.arch || '' }}",
    );
    expect(environment['K_CANDIDATE_TAG'], r'${{ needs.plan.outputs.tag }}');
    expect(script, isNot(contains(r'${{')));
    expect(script, contains(r'if [[ -n "$K_CANDIDATE_TAG" ]]; then'));
    expect(script, contains(r'tag_args=(--tag "$K_CANDIDATE_TAG")'));
    expect(script, contains(r'''if [[ "$K_PLATFORM" == 'macos' ]]; then'''));
    expect(script, contains(r'arch_args=(--arch "$K_ARCH")'));
    expect(script, contains(r'''if [[ "$K_PLATFORM" == 'android' ]]; then'''));
    expect(script, contains('debug_args=(--android-debug)'));
    expect(
      script,
      contains(
        r'dart tool/package.dart "$K_PLATFORM" '
        r'"${arch_args[@]}" "${debug_args[@]}" "${tag_args[@]}" -v',
      ),
    );
  });

  group('package invocation', () {
    late Directory temp;
    late File args;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('k_package_test');
      args = File(p.join(temp.path, 'args.txt'));
      File(p.join(temp.path, 'run.sh')).writeAsStringSync(
        'dart() {\n'
        '  printf \'%s\\n\' "\$@" > "\$ARGS_FILE"\n'
        '}\n'
        '$packageScript\n',
      );
    });

    tearDown(() => temp.deleteSync(recursive: true));

    List<String> invoke({
      required String platform,
      String arch = '',
      String tag = '',
    }) {
      final result = Process.runSync(
        'bash',
        ['run.sh'],
        workingDirectory: temp.path,
        environment: {
          ...Platform.environment,
          'ARGS_FILE': 'args.txt',
          'K_PLATFORM': platform,
          'K_ARCH': arch,
          'K_CANDIDATE_TAG': tag,
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      return args.readAsLinesSync();
    }

    test('keeps every platform flag and adds --tag only for a candidate', () {
      expect(invoke(platform: 'android'), [
        'tool/package.dart',
        'android',
        '--android-debug',
        '-v',
      ]);
      expect(invoke(platform: 'windows', arch: 'amd64', tag: 'v0.9.6-k.1'), [
        'tool/package.dart',
        'windows',
        '--tag',
        'v0.9.6-k.1',
        '-v',
      ]);
      expect(invoke(platform: 'windows', arch: 'arm64'), [
        'tool/package.dart',
        'windows',
        '-v',
      ]);
      expect(invoke(platform: 'linux'), ['tool/package.dart', 'linux', '-v']);
      expect(invoke(platform: 'macos', arch: 'amd64', tag: 'v0.10.0-k.12'), [
        'tool/package.dart',
        'macos',
        '--arch',
        'amd64',
        '--tag',
        'v0.10.0-k.12',
        '-v',
      ]);
      expect(invoke(platform: 'macos', arch: 'arm64'), [
        'tool/package.dart',
        'macos',
        '--arch',
        'arm64',
        '-v',
      ]);
    });
  });

  group('candidate validation step', () {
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

    ({int exitCode, String tag}) run(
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
        ['-c', candidateScript],
        workingDirectory: temp.path,
        environment: {
          ...Platform.environment,
          'GITHUB_REF': ref,
          'GITHUB_OUTPUT': 'github_output',
        },
      );
      var tag = '';
      if (output.existsSync()) {
        for (final line in output.readAsLinesSync()) {
          if (line.startsWith('tag=')) tag = line.substring(4);
        }
      }
      return (exitCode: result.exitCode, tag: tag);
    }

    test(
      'accepts last-line k.N trailers and keeps ordinary pushes nightly',
      () {
        for (final (message, expected) in [
          ('feat: candidate\n\nK-Candidate: v0.9.6-k.1\n', 'v0.9.6-k.1'),
          ('feat: later upstream\n\nK-Candidate: v0.10.0-k.12', 'v0.10.0-k.12'),
          ('feat: nightly\n', ''),
          ('feat: mention only\n\nK-Candidate: v0.9.6-k.1\n\nmore body\n', ''),
        ]) {
          final result = run(message);
          expect(result.exitCode, 0, reason: message);
          expect(result.tag, expected, reason: message);
        }

        final outside = run(
          'feat: candidate outside k/stable\n\nK-Candidate: v0.9.6-k.1\n',
          ref: 'refs/heads/main',
        );
        expect(outside.exitCode, 0);
        expect(outside.tag, isEmpty);
      },
    );

    test('rejects malformed or unsupported candidate trailers', () {
      for (final trailer in const [
        'K-Candidate: v0.9.6-pre.5',
        'K-Candidate: v0.9.6-k.0',
        'K-Candidate: v0.9.6-k.01',
        'K-Candidate: v0.9.6-k',
        'K-Candidate: v0.9.6-k.1 extra',
        'K-Candidate: v0.9.6-k.1+2',
        'K-Candidate: v0.9.6',
        'K-Candidate:v0.9.6-k.1',
        'K-Candidate: v0.9.6-k.1; echo ignored',
      ]) {
        final result = run('feat: invalid\n\n$trailer\n');
        expect(result.exitCode, isNot(0), reason: trailer);
        expect(result.tag, isEmpty, reason: trailer);
      }
    });

    test('never executes commit message content', () {
      final result = run('feat: bad\n\nK-Candidate: \$(touch marker)\n');

      expect(result.exitCode, isNot(0));
      expect(File(p.join(temp.path, 'marker')).existsSync(), isFalse);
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
