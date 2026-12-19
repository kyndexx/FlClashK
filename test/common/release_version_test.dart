import 'package:fl_clash/common/app_update.dart';
import 'package:fl_clash/common/release_version.dart';
import 'package:flutter_test/flutter_test.dart';

ReleaseVersion _v(String tag) => ReleaseVersion.tryParse(tag)!;

void main() {
  group('ReleaseVersion', () {
    test('orders prereleases numerically and below their release', () {
      final ordered = [
        'v1.1.9',
        'v1.2.0-pre.1',
        'v1.2.0-pre.2',
        'v1.2.0-pre.10',
        'v1.2.0',
        'v1.2.1-pre.1',
        'v1.10.0',
      ];
      final shuffled = [...ordered.reversed]..shuffle();
      expect((shuffled..sort((a, b) => _v(a).compareTo(_v(b)))), ordered);
    });

    test('ranks a rebuild above its prerelease and below the next one', () {
      expect(_v('v1.2.0-pre.2+1'), greaterThan(_v('v1.2.0-pre.2')));
      expect(_v('v1.2.0-pre.2+2'), greaterThan(_v('v1.2.0-pre.2+1')));
      expect(_v('v1.2.0-pre.2+9'), lessThan(_v('v1.2.0-pre.3')));
      expect(_v('v1.2.0-pre.2+9'), lessThan(_v('v1.2.0')));
      expect(_v('v1.2.0-pre.2+1').comparePrecedence(_v('v1.2.0-pre.2')), 0);
    });

    test('orders rs prereleases the same way', () {
      expect(_v('v1.2.0-rs.2'), lessThan(_v('v1.2.0-rs.10')));
      expect(_v('v1.2.0-rs.2+1'), greaterThan(_v('v1.2.0-rs.2')));
      expect(_v('v1.2.0-rs.10'), lessThan(_v('v1.2.1-rs.1')));
    });

    test('follows semver for identifiers of mixed kinds', () {
      expect(_v('v1.0.0-alpha'), lessThan(_v('v1.0.0-alpha.1')));
      expect(_v('v1.0.0-1'), lessThan(_v('v1.0.0-alpha')));
      expect(_v('v1.0.0-alpha.beta'), lessThan(_v('v1.0.0-beta')));
    });

    test('ranks an identifier of more than digits as alphanumeric', () {
      expect(_v('v1.0.0-pre.20'), lessThan(_v('v1.0.0-pre.0x10')));
      expect(_v('v1.0.0-pre.1'), lessThan(_v('v1.0.0-pre.-1')));
      expect(
        _v('v1.0.0-pre.9223372036854775807'),
        lessThan(_v('v1.0.0-pre.99999999999999999999')),
      );
    });

    test('orders K builds numerically', () {
      final ordered = [
        'v0.9.6-k.1',
        'v0.9.6-k.2',
        'v0.9.6-k.9',
        'v0.9.6-k.10',
        'v0.9.6',
      ];
      final shuffled = [...ordered.reversed];
      expect((shuffled..sort((a, b) => _v(a).compareTo(_v(b)))), ordered);
    });

    test('publishes only upstream forms and numbered K builds', () {
      expect(_v('v1.2.0').isPublished, isTrue);
      expect(_v('v1.2.0-pre.1').isPublished, isTrue);
      expect(_v('v1.2.0-pre.1+2').isPublished, isTrue);
      for (final tag in ['v0.9.6-k.1', 'v0.9.6-k.2', 'v0.9.6-k.10']) {
        expect(_v(tag).isPublished, isTrue, reason: tag);
        expect(_v(tag).isK, isTrue, reason: tag);
      }
      for (final tag in [
        'v1.2.0+1',
        'v1.2.0-rs.1',
        'v1.2.0-rs.1+2',
        'v1.2.0-pre',
        'v1.2.0-pre.x',
        'v1.2.0-pre.1.2',
        'v1.2.0-beta.1',
        'v1.2.0-nightly.20261106.394f5bb',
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
        expect(
          ReleaseVersion.tryParse(tag)?.isPublished ?? false,
          isFalse,
          reason: tag,
        );
      }
      expect(
        ReleaseVersion.tryParse('v0.9.6-k.1+0')?.toString(),
        'v0.9.6-k.1+0',
      );
      expect(_v('v1.2.0-pre.1').isPrerelease, isTrue);
      expect(_v('v1.2.0').isPrerelease, isFalse);
      expect(_v('v0.9.6-k.1').isPrerelease, isTrue);
    });

    test('accepts a version without the v and rejects what is no tag', () {
      expect(_v('1.2.3').compareTo(_v('v1.2.3')), 0);
      expect(ReleaseVersion.tryParse('latest'), isNull);
      expect(ReleaseVersion.tryParse('v1.2'), isNull);
      expect(ReleaseVersion.tryParse('v1.2.3+build.1'), isNull);
      expect(ReleaseVersion.tryParse(''), isNull);
    });

    test('prints back the tag it was read from', () {
      for (final tag in [
        'v1.2.3',
        'v1.2.3-pre.4',
        'v1.2.3-rs.1+2',
        'v0.9.6-k.1',
      ]) {
        expect(_v(tag).toString(), tag);
      }
    });
  });

  group('releaseIsNewer', () {
    test('compares K builds by K number across upstream bases', () {
      expect(releaseIsNewer(_v('v0.9.7-k.3'), _v('v0.9.6-k.2')), isTrue);
      expect(releaseIsNewer(_v('v0.9.6-k.10'), _v('v0.9.6-k.9')), isTrue);
      expect(releaseIsNewer(_v('v0.9.6-k.12'), _v('v0.9.7-k.11')), isTrue);
    });

    test('refuses a higher base whose K number did not advance', () {
      for (final candidate in ['v0.9.7-k.2', 'v0.9.7-k.1', 'v1.0.0-k.1']) {
        expect(
          releaseIsNewer(_v(candidate), _v('v0.9.6-k.2')),
          isFalse,
          reason: candidate,
        );
      }
    });

    test('refuses every upstream release once K is installed', () {
      for (final candidate in [
        'v0.9.6',
        'v0.9.6-pre.5',
        'v0.9.6-nightly.20261106.394f5bb',
        'v0.9.7',
        'v0.9.7-pre.1',
        'v1.0.0',
      ]) {
        expect(
          releaseIsNewer(_v(candidate), _v('v0.9.6-k.2')),
          isFalse,
          reason: candidate,
        );
      }
    });

    test('keeps upstream comparisons unchanged', () {
      expect(releaseIsNewer(_v('v1.2.0'), _v('v1.2.0-pre.1')), isTrue);
      expect(releaseIsNewer(_v('v1.2.0-pre.1+1'), _v('v1.2.0-pre.1')), isTrue);
      expect(releaseIsNewer(_v('v1.2.0-pre.1'), _v('v1.2.0-pre.1+1')), isFalse);
    });
  });

  group('releaseTagsNewestFirst', () {
    const tags = [
      'v1.2.0',
      'v1.2.1-rs.3',
      'v1.2.1-pre.2',
      'v1.2.1-pre.10',
      'nightly',
      'v1.2.1-pre.2+4',
    ];

    test('orders by version, not by listing', () {
      expect(releaseTagsNewestFirst(tags), [
        'v1.2.1-pre.10',
        'v1.2.1-pre.2+4',
        'v1.2.1-pre.2',
        'v1.2.0',
      ]);
    });

    test('skips the -rs.N tags of the Concord preview', () {
      expect(releaseTagsNewestFirst(['v0.9.5-rs.3', 'v0.9.6-pre.1']), [
        'v0.9.6-pre.1',
      ]);
      expect(releaseTagsNewestFirst(['v0.9.5-rs.1', 'v0.9.4']), ['v0.9.4']);
      expect(releaseTagsNewestFirst(['v1.2.0-rs.1']), isEmpty);
    });

    test('keeps K builds ahead of upstream and nightly tags', () {
      expect(
        releaseTagsNewestFirst([
          'v0.9.6',
          'v0.9.6-pre.5',
          'v0.9.6-k.1',
          'v0.9.6-nightly.20261106.394f5bb',
          'v0.9.7-k.11',
          'v0.9.6-k.10',
        ]),
        ['v0.9.7-k.11', 'v0.9.6-k.10', 'v0.9.6-k.1', 'v0.9.6', 'v0.9.6-pre.5'],
      );
      expect(releaseTagsNewestFirst(['v1.0.0', 'v0.9.6-k.2', 'v0.9.6-k.10']), [
        'v0.9.6-k.10',
        'v0.9.6-k.2',
        'v1.0.0',
      ]);
    });
  });

  group('installedReleaseVersion', () {
    test('prefers the tag the build was made from', () {
      expect(
        installedReleaseVersion('1.2.0', builtTag: 'v1.2.0-pre.3+1').toString(),
        'v1.2.0-pre.3+1',
      );
    });

    test('falls back to the version name of an untagged build', () {
      expect(
        installedReleaseVersion('1.2.0', builtTag: '').toString(),
        'v1.2.0',
      );
    });

    test('a prerelease install is offered its release and a rebuild', () {
      final installed = installedReleaseVersion(
        '1.2.0',
        builtTag: 'v1.2.0-pre.3',
      );
      expect(_v('v1.2.0'), greaterThan(installed));
      expect(_v('v1.2.0-pre.3+1'), greaterThan(installed));
      expect(_v('v1.2.0-pre.2'), lessThan(installed));
    });
  });

  group('installedVersionLabel', () {
    test('names a prerelease by the tag it was built from', () {
      expect(
        installedVersionLabel('1.2.0', builtTag: 'v1.2.0-pre.3+1'),
        'v1.2.0-pre.3+1',
      );
    });

    test('names an untagged build by its version name', () {
      expect(installedVersionLabel('1.2.0', builtTag: ''), 'v1.2.0');
    });
  });

  test('the update card names a prerelease by its tag, as About does', () {
    expect(
      installedVersionName('0.9.4', builtTag: 'v0.9.4-pre.2+1'),
      '0.9.4-pre.2+1',
    );
    expect(installedVersionName('0.9.4', builtTag: ''), '0.9.4');
  });

  test('About and the update card show a K build by its tag', () {
    expect(
      installedVersionLabel('0.9.6', builtTag: 'v0.9.6-k.1'),
      'v0.9.6-k.1',
    );
    expect(installedVersionName('0.9.6', builtTag: 'v0.9.6-k.1'), '0.9.6-k.1');
    expect(
      installedReleaseVersion('0.9.6', builtTag: 'v0.9.6-k.1').toString(),
      'v0.9.6-k.1',
    );
  });
}
