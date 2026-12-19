import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/release_asset.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../tool/package.dart' as package;
import '../../tool/src/package/android.dart';
import '../../tool/src/package/context.dart';
import '../../tool/src/package/linux.dart';
import '../../tool/src/package/macos.dart';
import '../../tool/src/package/manifest.dart';
import '../../tool/src/package/provenance.dart';
import '../../tool/src/package/steps.dart';
import '../../tool/src/package/tools.dart';
import '../../tool/src/package/version.dart';
import '../../tool/src/package/windows.dart';

PackageContext _context(
  ReleaseOs os, {
  ReleaseArch arch = ReleaseArch.amd64,
  String output = 'dist',
  String version = '0.9.4-pre.2',
  bool androidDebug = false,
}) {
  return PackageContext(
    root: Directory.current.path,
    os: os,
    arch: arch,
    version: version,
    channel: 'pre',
    commit: '394f5bb82a524db3838aa441a8a348d038666ad7',
    pubspecVersion: '0.9.4+2026111612',
    description: 'A proxy client.',
    outputDirectory: output,
    androidDebug: androidDebug,
  );
}

void main() {
  test('parses -v, --env and several Android ABIs', () {
    final results = package.createPackageArgParser().parse([
      'android',
      '-v',
      '--env',
      'dev',
      '--arch',
      'arm64,universal',
    ]);

    expect(results['verbose'], isTrue);
    expect(results['env'], 'dev');
    expect(results['arch'], ['arm64', 'universal']);
    expect(results.rest, ['android']);
    expect(
      package.createPackageArgParser().parse([
        'android',
        '--android-debug',
      ])['android-debug'],
      isTrue,
    );
  });

  group('flutter build arguments', () {
    test('split the APK per ABI the run asks for', () {
      expect(
        package.flutterBuildArguments(
          _context(ReleaseOs.android),
          androidArches: [ReleaseArch.arm64, ReleaseArch.armv7],
          verbose: false,
        ),
        [
          'build',
          'apk',
          '--dart-define-from-file=env.json',
          '--split-per-abi',
          '--target-platform',
          'android-arm64,android-arm',
          '--build-name',
          '0.9.4',
          '--build-number',
          '2026111612',
        ],
      );
    });

    test('build a desktop bundle, verbose with -v', () {
      expect(
        package.flutterBuildArguments(
          _context(ReleaseOs.windows),
          verbose: true,
        ),
        [
          'build',
          'windows',
          '--dart-define-from-file=env.json',
          '--build-name',
          '0.9.4',
          '--build-number',
          '2026111612',
          '--verbose',
        ],
      );
    });

    test('build and label an unsigned Android debug APK', () {
      final context = _context(ReleaseOs.android, androidDebug: true);

      expect(
        package.flutterBuildArguments(
          context,
          androidArches: [ReleaseArch.arm64],
          verbose: false,
        ),
        [
          'build',
          'apk',
          '--debug',
          '--dart-define-from-file=env.json',
          '--split-per-abi',
          '--target-platform',
          'android-arm64',
          '--build-name',
          '0.9.4',
          '--build-number',
          '2026111612',
        ],
      );
      expect(
        flutterApkName(ReleaseArch.arm64, debug: true),
        'app-arm64-v8a-debug.apk',
      );
      expect(
        flutterApkName(ReleaseArch.universal, debug: true),
        'app-debug.apk',
      );
      final plan = package.planTarget(
        context,
        'apk',
        androidArches: const [
          ReleaseArch.arm64,
          ReleaseArch.armv7,
          ReleaseArch.amd64,
          ReleaseArch.universal,
        ],
      );
      expect(plan.artifacts.map((artifact) => artifact.name), [
        '$releaseFilePrefix-0.9.4-pre.2-android-arm64-debug.apk',
        '$releaseFilePrefix-0.9.4-pre.2-android-armv7-debug.apk',
        '$releaseFilePrefix-0.9.4-pre.2-android-amd64-debug.apk',
        '$releaseFilePrefix-0.9.4-pre.2-android-universal-debug.apk',
      ]);
      expect(
        plan.steps.whereType<Task>().single.describe(),
        contains(
          'app-arm64-v8a-debug.apk, app-armeabi-v7a-debug.apk, '
          'app-x86_64-debug.apk, app-debug.apk',
        ),
      );
    });
  });

  test('hands the build its tag only when it has one', () {
    expect(package.buildDefines(env: 'pre', tag: 'v0.9.4-pre.2+1'), {
      'APP_ENV': 'pre',
      'RELEASE_TAG': 'v0.9.4-pre.2+1',
    });
    expect(package.buildDefines(env: 'pre'), {'APP_ENV': 'pre'});
  });

  test('refuses to package while a native build hook is skipped', () {
    const pubspec = '''
hooks:
  user_defines:
    setup:
      build_assets: false
    rust_api:
      build_assets: true
''';

    expect(package.packagesNotBuildingAssets(pubspec), ['setup']);
    expect(package.packagesNotBuildingAssets('name: x\n'), isEmpty);
  });

  test('packages every format of a platform by default', () {
    expect(package.defaultTargets, {
      ReleaseOs.android: ['apk'],
      ReleaseOs.linux: ['deb', 'appimage', 'rpm'],
      ReleaseOs.macos: ['dmg'],
      ReleaseOs.windows: ['exe', 'zip'],
    });
  });

  test('Linux and Windows build only the host arch outside a dry run', () {
    ReleaseArch arch(
      List<ReleaseArch> requested, {
      ReleaseOs os = ReleaseOs.linux,
      ReleaseArch? host = ReleaseArch.arm64,
      bool dryRun = false,
    }) => package.desktopArch(requested, os: os, host: host, dryRun: dryRun);

    expect(arch(const []), ReleaseArch.arm64);
    expect(
      arch(const [ReleaseArch.amd64], host: null, dryRun: true),
      ReleaseArch.amd64,
    );
    for (final os in [ReleaseOs.linux, ReleaseOs.windows]) {
      expect(
        () => arch(const [ReleaseArch.amd64], os: os),
        throwsA(isA<PackageError>()),
      );
    }
    expect(
      () => arch(const [ReleaseArch.armv7], dryRun: true),
      throwsA(isA<PackageError>()),
    );
  });

  test('a Mac builds the bundle for either arch', () {
    for (final (requested, slice) in [
      (ReleaseArch.amd64, 'x86_64'),
      (ReleaseArch.arm64, 'arm64'),
    ]) {
      final arch = package.desktopArch(
        [requested],
        os: ReleaseOs.macos,
        host: ReleaseArch.arm64,
        dryRun: false,
      );
      final steps = package.planBuild(
        _context(ReleaseOs.macos, arch: arch),
        env: 'pre',
        androidArches: const [],
        verbose: false,
      );

      expect(steps.whereType<Command>().single.environment, {
        'FLUTTER_XCODE_ARCHS': slice,
        'FLUTTER_MACOS_ARM64_ONLY': 'false',
      });
      expect(
        steps.map((step) => step.describe()),
        contains('# check that the app and its Core are $slice'),
      );
    }
  });

  test('refuses a macOS binary that is not exactly the packaged slice', () {
    checkMacosSlice('FlClashCore', 'x86_64\n', 'x86_64');
    for (final archs in ['arm64\n', 'x86_64 arm64\n']) {
      expect(
        () => checkMacosSlice('FlClashCore', archs, 'x86_64'),
        throwsA(isA<PackageError>()),
      );
    }
  });

  test('downloads the appimagetool build matching the host', () {
    expect(appImageToolArch(ReleaseArch.arm64), 'aarch64');
    expect(appImageToolArch(ReleaseArch.amd64), 'x86_64');
  });

  test('passes appimagetool the architecture under its own name', () {
    expect(
      appImageArch(_context(ReleaseOs.linux, arch: ReleaseArch.arm64)),
      'arm_aarch64',
    );
    expect(appImageArch(_context(ReleaseOs.linux)), 'x86_64');
  });

  test('packages only a tag the release workflow publishes', () {
    for (final tag in [
      'v0.9.6',
      'v0.9.6-pre.1',
      'v0.9.6-pre.1+2',
      'v0.9.6-k.1',
      'v0.9.6-k.2',
      'v0.9.6-k.10',
    ]) {
      expect(checkReleaseTag(tag), tag);
    }
    for (final tag in [
      'v0.9.5-rs.1',
      'v0.9.5-rs.1+2',
      '0.9.6',
      'v0.9.6+1',
      'v0.9.6-beta',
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
      expect(() => checkReleaseTag(tag), throwsA(isA<PackageError>()));
    }
  });

  test('resolves K tags at HEAD ahead of an upstream tag', () async {
    final temp = await Directory.systemTemp.createTemp('package_tag');
    addTearDown(() => temp.delete(recursive: true));
    Future<void> git(List<String> arguments) async {
      final result = await Process.run(
        'git',
        arguments,
        workingDirectory: temp.path,
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
    }

    await git(['init', '--quiet', '--initial-branch=main']);
    await git(['config', 'user.email', 'package-test@example.com']);
    await git(['config', 'user.name', 'Package test']);
    await git(['commit', '--allow-empty', '--quiet', '--message', 'init']);
    await git(['tag', 'v0.9.6']);
    await git(['tag', 'v0.9.6-k.1']);
    await git(['tag', 'v0.9.6-k.2']);

    final resolved = await resolveVersion(temp.path);

    expect(resolved.tag, 'v0.9.6-k.2');
    expect(resolved.version, '0.9.6-k.2');

    await git(['tag', '--delete', 'v0.9.6-k.1', 'v0.9.6-k.2']);
    final upstream = await resolveVersion(temp.path);

    expect(upstream.tag, 'v0.9.6');
    expect(upstream.version, '0.9.6');

    final explicit = await resolveVersion(temp.path, tag: 'v0.9.6-k.1');
    expect(explicit.tag, 'v0.9.6-k.1');
    expect(explicit.version, '0.9.6-k.1');
  });

  test('plans every target under its release name', () {
    String names(ReleaseOs os, List<String> targets, {ReleaseArch? arch}) {
      final context = _context(os, arch: arch ?? ReleaseArch.amd64);
      return [
        for (final target in targets)
          ...package
              .planTarget(
                context,
                target,
                androidArches: const [
                  ReleaseArch.arm64,
                  ReleaseArch.armv7,
                  ReleaseArch.amd64,
                  ReleaseArch.universal,
                ],
              )
              .artifacts
              .map((artifact) => artifact.name),
      ].join(' ');
    }

    expect(
      names(ReleaseOs.windows, ['exe', 'zip'], arch: ReleaseArch.arm64),
      '$releaseFilePrefix-0.9.4-pre.2-windows-arm64-setup.exe '
      '$releaseFilePrefix-0.9.4-pre.2-windows-arm64-portable.zip',
    );
    expect(
      names(ReleaseOs.linux, ['deb', 'rpm', 'appimage']),
      '$releaseFilePrefix-0.9.4-pre.2-linux-amd64.deb '
      '$releaseFilePrefix-0.9.4-pre.2-linux-amd64.rpm '
      '$releaseFilePrefix-0.9.4-pre.2-linux-amd64.AppImage',
    );
    expect(
      names(ReleaseOs.macos, ['dmg'], arch: ReleaseArch.arm64),
      '$releaseFilePrefix-0.9.4-pre.2-macos-arm64.dmg',
    );
    expect(
      names(ReleaseOs.android, ['apk']),
      '$releaseFilePrefix-0.9.4-pre.2-android-arm64.apk '
      '$releaseFilePrefix-0.9.4-pre.2-android-armv7.apk '
      '$releaseFilePrefix-0.9.4-pre.2-android-amd64.apk '
      '$releaseFilePrefix-0.9.4-pre.2-android-universal.apk',
    );
    expect(() => names(ReleaseOs.macos, ['deb']), throwsA(isA<PackageError>()));
  });

  group('Inno Setup script', () {
    test('fills placeholders and leaves Inno constants alone', () {
      expect(
        renderInnoScript(
          'AppId={{APP_ID}}\nDefaultDirName={autopf64}\\{{APP_NAME}}\n'
          'Check: {{{param:x}',
          {'APP_ID': 'GUID', 'APP_NAME': 'SampleApp'},
        ),
        'AppId=GUID\nDefaultDirName={autopf64}\\SampleApp\nCheck: {{{param:x}',
      );
    });

    test('refuses a placeholder without a value or a template tag', () {
      expect(
        () => renderInnoScript('{{MISSING}}', const {}),
        throwsA(isA<PackageError>()),
      );
      expect(
        () => renderInnoScript('{% if x %}', const {}),
        throwsA(isA<PackageError>()),
      );
    });

    test('the template has a value for every placeholder', () {
      final context = _context(ReleaseOs.windows, arch: ReleaseArch.arm64);
      final config = context.makeConfig('exe');
      final template = File(
        'windows/packaging/exe/${config['script_template']}',
      ).readAsStringSync();
      final variables = innoVariables(
        context,
        config,
        sourceDir: 'stage',
        outputBaseName: 'out',
      );

      expect(variables['ARCH'], 'arm64');
      expect(variables['APP_VERSION'], '0.9.4+2026111612');
      expect(variables['APP_NAME'], 'FlClashK');
      expect(variables['DISPLAY_NAME'], 'FlClash K');
      expect(variables['EXECUTABLE_NAME'], 'FlClashK.exe');
      expect(variables['INSTALL_DIR_NAME'], '{autopf64}\\FlClashK');
      expect(
        RegExp(r'\{\{([A-Z_]+)\}\}')
            .allMatches(template)
            .map((match) => match[1])
            .where((name) => !variables.containsKey(name)),
        isEmpty,
      );
    });

    test('shows a K candidate version in the Windows installer', () {
      final context = _context(ReleaseOs.windows, version: '0.9.6-k.1');
      final config = context.makeConfig('exe');
      final variables = innoVariables(
        context,
        config,
        sourceDir: 'stage',
        outputBaseName: 'out',
      );

      expect(variables['APP_VERSION'], '0.9.6-k.1');
    });
  });

  test('points absolute RUNPATH entries at the library directory', () {
    expect(
      sanitizeRpath(r'/home/runner/lib:$ORIGIN/x:/usr/lib'),
      r'$ORIGIN:$ORIGIN/x',
    );
    expect(sanitizeRpath(r'$ORIGIN'), r'$ORIGIN');
    expect(sanitizeRpath(' .::\$ORIGIN/x\n'), r'$ORIGIN/x');
  });

  test(
    'the AppImage leaves the C++ runtime and graphics stack to the host',
    () {
      const ldd = '''
	linux-vdso.so.1 (0x0000ffff)
	libkeybinder-3.0.so.0 => /lib/aarch64-linux-gnu/libkeybinder-3.0.so.0 (0x1)
	libstdc++.so.6 => /lib/aarch64-linux-gnu/libstdc++.so.6 (0x2)
	libEGL.so.1 => /lib/aarch64-linux-gnu/libEGL.so.1 (0x3)
	/lib/ld-linux-aarch64.so.1 (0x4)
''';

      expect(bundledLibraries(ldd), {
        '/lib/aarch64-linux-gnu/libkeybinder-3.0.so.0',
      });
    },
  );

  test('the AppImage runs the configured Linux binary and keeps '
      'LD_LIBRARY_PATH', () {
    final context = _context(ReleaseOs.linux);
    final binary = context.linuxBinaryName;
    final appRun = appImageAppRun(binary);

    expect(binary.toLowerCase(), 'flclashk');
    expect(context.linuxApplicationId, 'io.github.kyndexx.flclashk');
    expect(appRun, contains('exec ./$binary "\$@"'));
    expect(
      appRun,
      contains(
        'export LD_LIBRARY_PATH="\$PWD/usr/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"',
      ),
    );
  });

  test('the rpm spec keeps the Core bytes and names the arch', () {
    final context = _context(ReleaseOs.linux, arch: ReleaseArch.arm64);
    final spec = rpmSpec(context, context.makeConfig('rpm'));

    expect(
      spec,
      startsWith(
        '%global debug_package %{nil}\n%global __os_install_post %{nil}\n\n',
      ),
    );
    expect(spec, contains('\nName: flclashk\n'));
    expect(spec, contains('\nRelease: 2026111612%{?dist}\n'));
    expect(spec, contains('\nBuildArch: aarch64'));
    expect(spec, contains('\n%postun\nupdate-mime-database'));
    expect(spec, contains('%attr(0644, root, root) %{_datadir}/pixmaps/'));
  });

  test('the deb postrm removes the launcher link even when it is gone', () {
    final context = _context(ReleaseOs.linux);
    final binary = context.linuxBinaryName;
    final files = debFiles(context, context.makeConfig('deb'));

    expect(
      files['DEBIAN/postinst'],
      contains('\nln -s /opt/$binary/$binary /usr/bin/$binary\n'),
    );
    expect(files['DEBIAN/control'], contains('\nPackage: flclashk\n'));
    final postrm = files['DEBIAN/postrm']!;
    expect(postrm, contains('\nrm -f /usr/bin/$binary\n'));
    expect(postrm, isNot(contains('\nrm /usr/bin/')));
    expect(postrm, endsWith('\nexit 0'));
  });

  test('desktop entries name the GTK application id as their window class', () {
    final context = _context(ReleaseOs.linux);
    final wmClass = 'StartupWMClass=${context.linuxApplicationId}';

    expect(
      rpmDesktopEntry(context, context.makeConfig('rpm')),
      allOf(contains(wmClass), contains('\nName=FlClash K\n')),
    );
    expect(
      appImageDesktopEntry(context, context.makeConfig('appimage')),
      contains(wmClass),
    );
  });

  group('provenance', () {
    test('records source commits, target and build mode', () {
      final context = _context(ReleaseOs.android, androidDebug: true);
      final json = provenanceJson(
        context,
        submodules: {
          'concord': {
            'url': 'https://github.com/kyndexx/concord-k.git',
            'commit': 'a' * 40,
          },
        },
        environment: {
          'GITHUB_REPOSITORY': 'kyndexx/FlClashK',
          'GITHUB_REF': 'refs/heads/k/stable',
          'GITHUB_SHA': 'b' * 40,
        },
      );

      expect(json['product'], productId);
      expect(json['filePrefix'], releaseFilePrefix);
      expect(json['commit'], context.commit);
      expect(json['buildMode'], 'debug');
      expect(json['signing'], 'debug-keystore');
      expect(json['productionSigned'], isFalse);
      expect(json['submodules'], {
        'concord': {
          'url': 'https://github.com/kyndexx/concord-k.git',
          'commit': 'a' * 40,
        },
      });
      expect(json['ci'], {
        'github_repository': 'kyndexx/FlClashK',
        'github_ref': 'refs/heads/k/stable',
        'github_sha': 'b' * 40,
      });
    });

    test('labels desktop production signing honestly', () {
      expect(signingLabel(_context(ReleaseOs.android)), 'not-verified');
      expect(
        signingLabel(_context(ReleaseOs.android, androidDebug: true)),
        'debug-keystore',
      );
      expect(signingLabel(_context(ReleaseOs.macos)), 'ad-hoc');
      expect(signingLabel(_context(ReleaseOs.windows)), 'unsigned');
      expect(signingLabel(_context(ReleaseOs.linux)), 'unsigned');
    });
  });

  group('manifest', () {
    late Directory temp;

    setUp(() => temp = Directory.systemTemp.createTempSync('package_test'));
    tearDown(() => temp.deleteSync(recursive: true));

    Future<ManifestEntry> artifact(
      String directory,
      ReleaseOs os,
      ReleaseArch arch,
      String extension, {
      String version = '0.9.4',
    }) {
      Directory(directory).createSync(recursive: true);
      final context = PackageContext(
        root: Directory.current.path,
        os: os,
        arch: arch,
        version: version,
        channel: 'stable',
        commit: 'c' * 40,
        pubspecVersion: '0.9.4+1',
        description: '',
        outputDirectory: directory,
      );
      final name = context.assetName(arch, extension);
      File(p.join(directory, name)).writeAsStringSync(name);
      return describeArtifact(context, PlannedArtifact(name: name, arch: arch));
    }

    test('records each artifact and writes the checksum file', () async {
      final dir = p.join(temp.path, 'linux');
      final entry = await artifact(
        dir,
        ReleaseOs.linux,
        ReleaseArch.amd64,
        'deb',
      );
      final checksums = writeManifest(dir, [entry]);

      expect(checksums, '$releaseFilePrefix-0.9.4-SHA256SUMS');
      expect(
        File(p.join(dir, checksums)).readAsStringSync(),
        '${sha256.convert(utf8.encode(entry.name))}  ${entry.name}\n',
      );
      final json = jsonDecode(
        File(p.join(dir, manifestName)).readAsStringSync(),
      );
      expect(json['checksums'], checksums);
      expect(json['artifacts'], [
        {
          'name': '$releaseFilePrefix-0.9.4-linux-amd64.deb',
          'sha256': entry.sha256,
          'size': entry.name.length,
          'version': '0.9.4',
          'channel': 'stable',
          'os': 'linux',
          'arch': 'amd64',
          'form': null,
          'commit': 'c' * 40,
        },
      ]);
    });

    test('merges the manifests of several runs into one', () async {
      final linux = p.join(temp.path, 'a');
      final macos = p.join(temp.path, 'b');
      final out = p.join(temp.path, 'dist');
      writeManifest(linux, [
        await artifact(linux, ReleaseOs.linux, ReleaseArch.amd64, 'deb'),
      ]);
      writeManifest(macos, [
        await artifact(macos, ReleaseOs.macos, ReleaseArch.arm64, 'dmg'),
      ]);

      final checksums = await mergeManifests([linux, macos], out);

      expect(readManifest(out).map((entry) => entry.name), [
        '$releaseFilePrefix-0.9.4-linux-amd64.deb',
        '$releaseFilePrefix-0.9.4-macos-arm64.dmg',
      ]);
      expect(
        File(
          p.join(out, checksums),
        ).readAsLinesSync().map((l) => l.split('  ').last),
        [
          '$releaseFilePrefix-0.9.4-linux-amd64.deb',
          '$releaseFilePrefix-0.9.4-macos-arm64.dmg',
        ],
      );
      expect(
        File(
          p.join(out, '$releaseFilePrefix-0.9.4-macos-arm64.dmg'),
        ).existsSync(),
        isTrue,
      );
    });

    test('refuses a file that changed after its run', () async {
      final dir = p.join(temp.path, 'a');
      final entry = await artifact(
        dir,
        ReleaseOs.linux,
        ReleaseArch.amd64,
        'deb',
      );
      writeManifest(dir, [entry]);
      File(p.join(dir, entry.name)).writeAsStringSync('changed');

      expect(
        mergeManifests([dir], p.join(temp.path, 'dist')),
        throwsA(isA<PackageError>()),
      );
    });

    test('keeps one version per manifest', () async {
      final dir = p.join(temp.path, 'a');
      final deb = await artifact(
        dir,
        ReleaseOs.linux,
        ReleaseArch.amd64,
        'deb',
      );
      final rpm = await artifact(
        dir,
        ReleaseOs.linux,
        ReleaseArch.amd64,
        'rpm',
        version: '0.9.5',
      );

      expect(
        () => writeManifest(dir, [deb, rpm]),
        throwsA(isA<PackageError>()),
      );
    });
  });
}
