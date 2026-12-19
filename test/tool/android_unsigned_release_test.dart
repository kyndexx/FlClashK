import 'dart:io';

import 'package:fl_clash/common/release_asset.dart';
import 'package:test/test.dart';

import '../../tool/package.dart' as package;
import '../../tool/src/package/android.dart';
import '../../tool/src/package/context.dart';
import '../../tool/src/package/provenance.dart';
import '../../tool/src/package/steps.dart';

PackageContext _context() {
  return PackageContext(
    root: Directory.current.path,
    os: ReleaseOs.android,
    arch: ReleaseArch.universal,
    version: '0.9.6-k.2',
    channel: 'stable',
    commit: 'a' * 40,
    pubspecVersion: '0.9.6+2026110401',
    description: 'A proxy client.',
    outputDirectory: 'dist',
  );
}

void main() {
  test('unsigned Android release is opt-in and keeps the release id', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();

    expect(
      gradle,
      contains(
        'val unsignedRelease = '
        'System.getenv("FLCLASHK_UNSIGNED_RELEASE") == "1"',
      ),
    );
    expect(gradle, contains('applicationId = "io.github.kyndexx.flclashk"'));
    final release = gradle.substring(
      gradle.indexOf('release {'),
      gradle.indexOf('proguardFiles('),
    );
    expect(
      release,
      matches(
        RegExp(
          r'if \(!unsignedRelease\) \{\s*'
          r'if \(hasReleaseSigning\) \{\s*'
          r'signingConfig = signingConfigs\.getByName\("release"\)\s*'
          r'\} else \{\s*'
          r'signingConfig = signingConfigs\.getByName\("debug"\)\s*'
          r'applicationIdSuffix = "\.dev"\s*'
          r'\}\s*\}',
        ),
      ),
    );
  });

  test('plans three unsigned release APKs with honest provenance', () {
    final context = _context();
    final plan = package.planTarget(
      context,
      'apk',
      androidArches: const [
        ReleaseArch.arm64,
        ReleaseArch.armv7,
        ReleaseArch.amd64,
      ],
    );

    expect(plan.artifacts.map((artifact) => artifact.name), [
      'FlClashK-0.9.6-k.2-android-arm64.apk',
      'FlClashK-0.9.6-k.2-android-armv7.apk',
      'FlClashK-0.9.6-k.2-android-amd64.apk',
    ]);
    expect(
      plan.steps.whereType<Task>().single.describe(),
      contains(
        'app-arm64-v8a-release.apk, app-armeabi-v7a-release.apk, '
        'app-x86_64-release.apk',
      ),
    );
    expect(flutterApkName(ReleaseArch.arm64), 'app-arm64-v8a-release.apk');
    expect(flutterApkName(ReleaseArch.armv7), 'app-armeabi-v7a-release.apk');
    expect(flutterApkName(ReleaseArch.amd64), 'app-x86_64-release.apk');
    final provenance = provenanceJson(context);
    expect(provenance['buildMode'], 'release');
    expect(provenance['signing'], 'not-verified');
    expect(provenance['productionSigned'], isFalse);
  });
}
