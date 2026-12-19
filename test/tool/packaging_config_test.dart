import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  group('Linux packaging teardown', () {
    for (final format in ['deb', 'rpm']) {
      test('$format removes the Helper unit only on a real uninstall', () {
        final config =
            loadYaml(
                  File(
                    'linux/packaging/$format/make_config.yaml',
                  ).readAsStringSync(),
                )
                as YamlMap;
        final scripts = (config['postuninstall_scripts'] as YamlList)
            .cast<String>();

        expect(helperUnitName, 'flclashk-helper.service');
        expect(helperUnitPath, '/etc/systemd/system/$helperUnitName');
        expect(scripts.first, contains('exit 0'));
        expect(scripts, contains('rm -f $helperUnitPath'));
        expect(
          scripts,
          contains(contains('systemctl disable --now $helperUnitName')),
        );
        expect(
          scripts.any((script) => script.contains('systemctl daemon-reload')),
          isTrue,
        );
        expect(
          scripts.any((script) => script.contains('flclash-helper.service')),
          isFalse,
        );
        expect(
          scripts.any((script) => script.contains('/run/flclash/')),
          isFalse,
        );
      });
    }
  });

  test('rpm keeps the Core bytes the Helper was built against', () {
    final config =
        loadYaml(
              File('linux/packaging/rpm/make_config.yaml').readAsStringSync(),
            )
            as YamlMap;
    final macros = (config['spec_macros'] as YamlList).cast<String>();

    expect(macros, contains('%global debug_package %{nil}'));
    expect(macros, contains('%global __os_install_post %{nil}'));
  });
}
