import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

String _read(String path) => File(path).readAsStringSync();

YamlMap _yaml(String path) => loadYaml(_read(path)) as YamlMap;

void main() {
  test('separates the app identifier, display name and platform id', () {
    expect(appName, 'FlClashK');
    expect(appDisplayName, 'FlClash K');
    expect(applicationId, 'io.github.kyndexx.flclashk');
    expect(packageName, 'com.follow.clash');
    expect(appHelperService, 'FlClashHelperService');
    expect(helperServiceName, 'FlClashKHelperService');
    expect(helperUnitName, 'flclashk-helper.service');
    expect(helperSocketPath, '/run/flclashk/helper.sock');
    expect(windowsPipeName, startsWith(r'\\.\pipe\FlClashKCore_'));
    expect(helperPort, 47891);
  });

  test('macOS names, identifies and labels the bundle separately', () {
    final appInfo = _read('macos/Runner/Configs/AppInfo.xcconfig');
    expect(appInfo, contains('PRODUCT_NAME = $appName\n'));
    expect(appInfo, contains('PRODUCT_BUNDLE_IDENTIFIER = $applicationId\n'));

    final project = _read('macos/Runner.xcodeproj/project.pbxproj');
    expect(
      'INFOPLIST_KEY_CFBundleDisplayName = "$appDisplayName";'
          .allMatches(project)
          .length,
      3,
    );
    expect(
      project,
      contains('PRODUCT_BUNDLE_IDENTIFIER = $applicationId.debug;'),
    );
    expect(project, contains('path = $appName.app;'));

    final buildConfig = _yaml('build_config.yaml');
    expect(buildConfig['core_bundle_id'], '$applicationId.core');
    expect(buildConfig['product_name'], appDisplayName);

    final dmg = _yaml('macos/packaging/dmg/make_config.yaml');
    expect(dmg['title'], appDisplayName);
    expect(
      (dmg['contents'] as YamlList).map((item) => item['path']),
      contains('$appName.app'),
    );

    final plist = _read('macos/Runner/Info.plist');
    expect(plist, contains('<string>flclashk</string>'));
    for (final oldScheme in ['clash', 'clashmeta', 'flclash']) {
      expect(plist, isNot(contains('<string>$oldScheme</string>')));
    }
  });

  test('Windows names the installer, executable, resources and data path', () {
    const company = 'io.github.kyndexx';
    const binary = appName;
    expect(
      _read('windows/CMakeLists.txt'),
      contains('set(BINARY_NAME "$binary")'),
    );
    final runner = _read('windows/runner/Runner.rc');
    expect(runner, contains('"CompanyName", "$company"'));
    expect(runner, contains('"FileDescription", "$appDisplayName"'));
    expect(runner, contains('"ProductName", "$appName"'));
    expect(runner, contains('"OriginalFilename", "$binary.exe"'));
    expect(runner, contains('"InternalName", "$appName"'));
    expect(runner, isNot(contains('"CompanyName", "com.follow"')));
    expect(runner, isNot(contains('"ProductName", "clash"')));
    expect(
      _read('windows/runner/main.cpp'),
      contains('window.Create(L"$appDisplayName"'),
    );

    final installer = _yaml('windows/packaging/exe/make_config.yaml');
    expect(installer['app_name'], appName);
    expect(installer['display_name'], appDisplayName);
    expect(installer['executable_name'], '$binary.exe');
    expect(installer['app_id'], '3A305973-0A4D-43D0-AD2C-E89BE6AE4075');
    expect(installer['app_id'], isNot('728B3532-C74B-4870-9068-BE70FE12A3E6'));
    expect(installer['publisher_url'], 'https://github.com/kyndexx/FlClashK');
    expect(installer['install_dir_name'], isNull);
    expect(
      _read('windows/packaging/exe/inno_setup.iss'),
      contains('{userappdata}\\io.github.kyndexx\\$appName'),
    );
    expect(
      _read('windows/packaging/exe/inno_setup.iss'),
      contains('{localappdata}\\io.github.kyndexx\\$appName'),
    );
  });

  group('Windows installer path guards (static)', () {
    final iss = _read('windows/packaging/exe/inno_setup.iss');

    test('refuses the official installation folder and every parent', () {
      expect(iss, contains("FileExists(AddBackslash(Dir) + 'FlClash.exe')"));
      expect(iss, contains('Parent := ExtractFileDir(Dir);'));
      expect(iss, contains('Dir := Parent;'));
      expect(iss, contains('while True'));
      expect(
        iss,
        contains(
          "Result := 'The selected folder is inside the official FlClash "
          "installation. Choose a separate folder for FlClash K.';",
        ),
      );
      expect(
        iss,
        isNot(contains("FileExists(AddBackslash(Dir) + '$appName.exe')")),
      );
    });

    test('never targets official data, settings, processes or schemes', () {
      expect(iss, isNot(contains('{userappdata}\\com.follow\\clash')));
      expect(iss, isNot(contains('{localappdata}\\com.follow\\clash')));
      expect(iss, isNot(contains('com.follow\\clash')));
      expect(iss, isNot(contains('Get-Process -Name FlClash,')));
      expect(
        iss,
        contains('Get-Process -Name $appName,FlClashCore,$appHelperService'),
      );
      expect(
        iss,
        contains(r'[String]::Equals([IO.Path]::GetDirectoryName($_.Path),'),
      );
      expect('and PointsIntoApp(Value) then'.allMatches(iss).length, 4);
      expect(iss, isNot(contains('--clear-stale-proxy')));
      expect(iss, isNot(contains('ClearStaleProxy')));
      expect(iss, contains("Result := ['flclashk'];"));
      expect(iss, isNot(contains("'clash', 'clashmeta', 'flclash'")));
      expect(iss, isNot(contains('x-scheme-handler/clash')));
      expect(
        iss,
        contains(r"ExpandConstant('{app}\\FlClashHelperService.exe')"),
      );
      expect(iss, isNot(contains('FlClashKHelperService.exe')));
    });
  });

  test('Linux installs under the app identifier and separate package ids', () {
    expect(appName.toLowerCase(), 'flclashk');
    final cmake = _read('linux/CMakeLists.txt');
    expect(cmake, contains('set(BINARY_NAME "$appName")'));
    expect(cmake, contains('set(APPLICATION_ID "$applicationId")'));

    final runner = _read('linux/runner/my_application.cc');
    expect('"$appDisplayName"'.allMatches(runner).length, 2);
    expect(runner, isNot(contains('"$appName"')));

    for (final format in ['deb', 'rpm', 'appimage']) {
      final config = _yaml('linux/packaging/$format/make_config.yaml');
      expect(config['display_name'], appDisplayName, reason: format);
      expect(config['generic_name'], appDisplayName, reason: format);
      expect((config['supported_mime_type'] as YamlList).cast<String>(), [
        'x-scheme-handler/${appName.toLowerCase()}',
      ], reason: format);
    }
    expect(
      _yaml('linux/packaging/deb/make_config.yaml')['package_name'],
      appName.toLowerCase(),
    );
    expect(
      _yaml('linux/packaging/rpm/make_config.yaml')['package_name'],
      appName.toLowerCase(),
    );
  });

  test('Android separates applicationId from the Kotlin namespace', () {
    final strings = _read('android/common/src/main/res/values/strings.xml');
    expect(
      strings,
      contains('<string name="app_name">$appDisplayName</string>'),
    );
    expect(
      strings,
      contains(
        '<string name="service_channel_name">$appDisplayName Service</string>',
      ),
    );
    final debugManifest = _read('android/app/src/debug/AndroidManifest.xml');
    expect(
      'android:label="$appDisplayName Debug"'.allMatches(debugManifest).length,
      2,
    );
    final gradle = _read('android/app/build.gradle.kts');
    expect(gradle, contains('namespace = "$packageName"'));
    expect(gradle, contains('applicationId = "$applicationId"'));
    expect(gradle, isNot(contains('applicationId = "$packageName"')));
    final manifest = _read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('<data android:scheme="flclashk" />'));
    for (final oldScheme in ['clash', 'clashmeta', 'flclash']) {
      expect(manifest, isNot(contains('<data android:scheme="$oldScheme" />')));
    }
    expect(manifest, contains(r'android:name="${applicationId}.action.START"'));
    final serviceManifest = _read(
      'android/service/src/main/AndroidManifest.xml',
    );
    expect(
      serviceManifest,
      contains(r'android:authorities="${applicationId}.files"'),
    );
    expect(serviceManifest, isNot(contains('com.follow.clash.files')));
  });
}
