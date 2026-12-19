import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  final text = File('.github/workflows/k-build.yml').readAsStringSync();
  final workflow = loadYaml(text) as YamlMap;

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
    final jobs = workflow['jobs'] as YamlMap;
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
    ]) {
      expect(lower, isNot(contains(forbidden)), reason: forbidden);
    }
  });

  test('keeps hosted runners standard and makes desktop arm opt-in', () {
    final plan = workflow['jobs']['plan'] as YamlMap;
    final step = (plan['steps'] as YamlList).cast<YamlMap>().single;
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
    expect(script, contains('INCLUDE_ARM'));
    expect(text, contains('fromJSON(needs.plan.outputs.rows)'));
    expect(text, contains('--android-debug'));
    expect(text, contains('dart tool/check_k_source.dart'));
  });
}
