import 'package:fl_clash/common/release_asset.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('releaseAssetName', () {
    String name(
      ReleaseOs os,
      ReleaseArch arch,
      String extension, {
      ReleaseForm? form,
      String version = '0.9.4',
    }) {
      return releaseAssetName(
        version: version,
        os: os,
        arch: arch,
        form: form,
        extension: extension,
      );
    }

    test('names every Windows file by arch and form', () {
      for (final arch in [ReleaseArch.amd64, ReleaseArch.arm64]) {
        expect(
          name(ReleaseOs.windows, arch, 'exe', form: ReleaseForm.setup),
          'FlClashK-0.9.4-windows-${arch.name}-setup.exe',
        );
        expect(
          name(ReleaseOs.windows, arch, 'zip', form: ReleaseForm.portable),
          'FlClashK-0.9.4-windows-${arch.name}-portable.zip',
        );
      }
    });

    test('gives macOS and Linux packages no form', () {
      for (final arch in [ReleaseArch.amd64, ReleaseArch.arm64]) {
        expect(
          name(ReleaseOs.macos, arch, 'dmg'),
          'FlClashK-0.9.4-macos-${arch.name}.dmg',
        );
        for (final extension in ['deb', 'rpm', 'AppImage']) {
          expect(
            name(ReleaseOs.linux, arch, extension),
            'FlClashK-0.9.4-linux-${arch.name}.$extension',
          );
        }
      }
    });

    test('names an APK by its ABI, or universal', () {
      expect(
        [
          for (final arch in ReleaseArch.values)
            name(ReleaseOs.android, arch, 'apk'),
        ],
        [
          'FlClashK-0.9.4-android-amd64.apk',
          'FlClashK-0.9.4-android-arm64.apk',
          'FlClashK-0.9.4-android-armv7.apk',
          'FlClashK-0.9.4-android-universal.apk',
        ],
      );
    });

    test('tells the channels apart by version alone', () {
      String setup(String tag) => name(
        ReleaseOs.windows,
        ReleaseArch.amd64,
        'exe',
        form: ReleaseForm.setup,
        version: releaseVersionOfTag(tag),
      );

      expect(setup('v0.9.5'), 'FlClashK-0.9.5-windows-amd64-setup.exe');
      expect(
        setup('v0.9.5-pre.1'),
        'FlClashK-0.9.5-pre.1-windows-amd64-setup.exe',
      );
      expect(setup('v0.9.6-k.1'), 'FlClashK-0.9.6-k.1-windows-amd64-setup.exe');
      expect(
        releaseChecksumsName(releaseVersionOfTag('v0.9.6-k.1')),
        'FlClashK-0.9.6-k.1-SHA256SUMS',
      );
      expect(namesReleaseFiles('v0.9.6-k.1'), isTrue);
    });

    test('refuses malformed K versions in asset names', () {
      for (final tag in [
        'v0.9.6-k',
        'v0.9.6-k.0',
        'v0.9.6-k.01',
        'v0.9.6-k.x',
        'v0.9.6-k.-1',
        'v0.9.6-k.1.2',
        'v0.9.6-k.1+0',
        'v0.9.6-k.1+2',
        'v0.9.6-K.1',
      ]) {
        expect(namesReleaseFiles(tag), isFalse, reason: tag);
        expect(
          () => updateAssetName(tag, (
            os: ReleaseOs.windows,
            arch: ReleaseArch.amd64,
            form: ReleaseForm.setup,
            extension: 'exe',
          )),
          throwsArgumentError,
          reason: tag,
        );
      }
    });

    test('names a nightly by commit date and short hash', () {
      final date = DateTime.utc(2026, 11, 6, 23, 59);
      const commit = '394f5bb82a524db3838aa441a8a348d038666ad7';
      final nightly = nightlyReleaseVersion('0.9.4', date, commit);

      expect(nightly, '0.9.4-nightly.20261106.394f5bb');
      expect(
        name(ReleaseOs.linux, ReleaseArch.amd64, 'AppImage', version: nightly),
        'FlClashK-0.9.4-nightly.20261106.394f5bb-linux-amd64.AppImage',
      );
    });

    test('refuses a version GitHub would rewrite', () {
      expect(
        () => name(ReleaseOs.macos, ReleaseArch.arm64, 'dmg', version: '1+2'),
        throwsArgumentError,
      );
      expect(
        () =>
            name(ReleaseOs.macos, ReleaseArch.arm64, 'dmg', version: '0.9.4+2'),
        throwsArgumentError,
      );
    });
  });

  test('a tag carrying a path names no release file', () {
    const asset = (
      os: ReleaseOs.macos,
      arch: ReleaseArch.arm64,
      form: null,
      extension: 'dmg',
    );
    for (final tag in ['v1.0.0-a/../../b', 'v1.0.0/..', '../v1.0.0']) {
      expect(namesReleaseFiles(tag), isFalse, reason: tag);
      expect(() => updateAssetName(tag, asset), throwsArgumentError);
    }
  });

  test('a rebuild tag keeps its number without a plus', () {
    expect(releaseVersionOfTag('v0.9.4'), '0.9.4');
    expect(releaseVersionOfTag('v0.9.4-pre.1+2'), '0.9.4-pre.1.2');
  });

  test('the checksum file is named by version', () {
    expect(
      releaseChecksumsName('0.9.4-pre.2'),
      'FlClashK-0.9.4-pre.2-SHA256SUMS',
    );
  });
}
