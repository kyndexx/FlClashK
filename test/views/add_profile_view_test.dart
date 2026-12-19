import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/database/database.dart' as db;
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/profiles/add.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:yaml/yaml.dart';

import '../helpers/app_paths.dart';
import '../helpers/core_mocks.dart';
import '../helpers/database.dart';
import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';
import 'package:prism_ui/prism_ui.dart';

class _RecordingProfilesAction extends ProfilesAction {
  final batches = <List<String>>[];
  final singles = <String>[];
  final ageSecretKeys = <String>[];

  @override
  Future<void> addProfileFromLink(
    String link, {
    String? label,
    String ageSecretKey = '',
  }) async {
    singles.add(link);
    ageSecretKeys.add(ageSecretKey);
  }

  @override
  Future<void> addProfilesFromLinks(List<String> links) async =>
      batches.add(links);
}

final class _PickedFile extends PlatformFile {
  _PickedFile(this._name, this._bytes);

  final String _name;
  final Uint8List _bytes;

  @override
  String get name => _name;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PickOneFile extends FilePickerPlatform {
  _PickOneFile(this.file);

  final PlatformFile? file;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => file;
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 100 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(ready(), isTrue);
}

Future<List<Profile>> _waitForPersistedProfiles(
  WidgetTester tester,
  db.Database testDatabase,
) async {
  for (var i = 0; i < 100; i++) {
    final rows = (await tester.runAsync(
      () => testDatabase.profilesDao.query().get(),
    ))!;
    if (rows.isNotEmpty) return rows;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  return (await tester.runAsync(() => testDatabase.profilesDao.query().get()))!;
}

void _expectLeigodProxy(Object? node) {
  expect(node, isA<YamlMap>());
  final proxy = node! as YamlMap;
  expect(proxy.keys.toSet(), {
    'name',
    'type',
    'server',
    'port',
    'username',
    'password',
    'udp',
    'leigod-tag',
  });
  expect(proxy['name'], 'lg-main');
  expect(proxy['type'], 'leigod');
  expect(proxy['server'], 'a.example.test');
  expect(proxy['port'], 443);
  expect(proxy['username'], 'user');
  expect(proxy['password'], '0123456789abcdef');
  expect(proxy['udp'], isTrue);
  expect(proxy['leigod-tag'], 'tag-one');
}

void _expectLeigodYaml(String source, {required bool routed}) {
  final config = loadYaml(source) as YamlMap;
  final proxies = config['proxies'] as YamlList;
  expect(proxies, hasLength(1));
  _expectLeigodProxy(proxies.single);
  if (!routed) {
    expect(config.keys.toSet(), {'proxies'});
    return;
  }
  expect(config.keys.toSet(), {'proxies', 'proxy-groups', 'rules'});
  final groups = config['proxy-groups'] as YamlList;
  expect(groups, hasLength(1));
  final group = groups.single as YamlMap;
  expect(group.keys.toSet(), {'name', 'type', 'proxies'});
  expect(group['name'], 'Proxy');
  expect(group['type'], 'select');
  expect(group['proxies'], ['lg-main', 'DIRECT']);
  expect(config['rules'], ['MATCH,Proxy']);
}

const _leigodProxy =
    '{name: lg-main, type: leigod, server: a.example.test, port: 443, '
    'username: user, password: 0123456789abcdef, udp: true, '
    'leigod-tag: tag-one}';

const _leigodOnly = 'proxies:\n  - $_leigodProxy\n';

const _leigodRouted =
    'proxies:\n'
    '  - $_leigodProxy\n'
    'proxy-groups:\n'
    '  - {name: Proxy, type: select, proxies: [lg-main, DIRECT]}\n'
    'rules:\n'
    '  - MATCH,Proxy\n';

Finder _field(String title) => find.descendant(
  of: find.widgetWithText(FormRow, title),
  matching: find.byType(TextFormField),
);

ProviderContainer _containerFor(
  WidgetTester tester, {
  ProfilesAction? profilesAction,
  List<Profile> profiles = const [],
}) {
  const size = Size(1400, 1000);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final container = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles(profiles)),
      if (profilesAction != null)
        profilesActionProvider.overrideWith(() => profilesAction),
    ],
  );
  addTearDown(container.dispose);
  globalState.container = container;
  container.read(viewSizeProvider.notifier).update((_) => size);
  return container;
}

Future<void> _openMenu(WidgetTester tester, ProviderContainer container) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: TestApp(
        child: HostScaffold(
          body: Center(
            child: AddProfileMenu(
              builder: (open) =>
                  FilledButton(onPressed: open, child: const Text('add')),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('add'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('offers the QR code, file, link, and custom entries', (
    tester,
  ) async {
    final container = _containerFor(tester);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    expect(find.text(l10n.qrcode), findsOne);
    expect(find.text(l10n.file), findsOne);
    expect(find.text(l10n.link), findsOne);
    expect(find.text(l10n.customProfile), findsOne);
    expect(tester.takeException(), null);
  });

  testWidgets('a batch link import skips existing profiles and adds the rest', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(
      tester,
      profilesAction: action,
      profiles: [Profile.normal(url: 'https://example.com/old')],
    );

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l10n.batchImport));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      'https://example.com/a\nhttps://example.com/old\nhttps://example.com/b',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.batches, [
      ['https://example.com/a', 'https://example.com/b'],
    ]);
    expect(tester.takeException(), null);
  });

  for (final link in [
    'https://example.com/a',
    'trojan://pass@example.com:443#HK',
  ]) {
    testWidgets(
      'one remaining batch link stays a batch for ${link.split(':').first}',
      (tester) async {
        final action = _RecordingProfilesAction();
        await _openMenu(tester, _containerFor(tester, profilesAction: action));
        final l10n = currentAppLocalizations;
        await tester.tap(find.text(l10n.link));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(l10n.batchImport));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '$link\n$link');
        await tester.pump();
        await tester.tap(find.text(l10n.submit));
        await tester.pumpAndSettle();
        expect(action.singles, isEmpty);
        expect(action.batches, [
          [link],
        ]);
      },
    );
  }

  testWidgets('the link import takes a proxy share link', (tester) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(
      _field(l10n.link),
      'trojan://pass@example.com:443#HK',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.singles, ['trojan://pass@example.com:443#HK']);
    expect(tester.takeException(), null);
  });

  testWidgets('the link import passes the age secret key along', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(_field(l10n.link), 'https://example.com/sub');
    await tester.enterText(_field(l10n.ageSecretKey), ' AGE-SECRET-KEY-1A ');
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(action.singles, ['https://example.com/sub']);
    expect(action.ageSecretKeys, ['AGE-SECRET-KEY-1A']);
    expect(tester.takeException(), null);
  });

  testWidgets('the link import rejects what is neither kind of link', (
    tester,
  ) async {
    final action = _RecordingProfilesAction();
    final container = _containerFor(tester, profilesAction: action);

    await _openMenu(tester, container);

    final l10n = currentAppLocalizations;
    await tester.tap(find.text(l10n.link));
    await tester.pumpAndSettle();
    await tester.enterText(
      _field(l10n.link),
      'wireguard://key@example.com:51820',
    );
    await tester.pump();
    await tester.tap(find.text(l10n.submit));
    await tester.pumpAndSettle();

    expect(find.text(l10n.invalidLinkTip), findsOne);
    expect(action.singles, isEmpty);
    expect(tester.takeException(), null);
  });

  group('file import of a normal profile', () {
    late Directory home;
    late db.Database testDatabase;
    late CoreMocks mocks;
    late List<({String path, String content})> validated;

    setUp(() async {
      home = Directory.systemTemp.createTempSync('flclash-file-import-');
      addTearDown(() => home.deleteSync(recursive: true));
      await useAppPaths(home);
      testDatabase = useTestDatabase();
      mocks = coreMocks();
      validated = [];
      when(() => mocks.api.validateConfig(any())).thenAnswer((
        invocation,
      ) async {
        final path = invocation.positionalArguments.single as String;
        validated.add((path: path, content: File(path).readAsStringSync()));
        return const [];
      });
    });

    Future<ProviderContainer> pumpMenu(
      WidgetTester tester, {
      required String fileName,
      required String content,
    }) async {
      final previous = FilePickerPlatform.instance;
      addTearDown(() => FilePickerPlatform.instance = previous);
      FilePickerPlatform.instance = _PickOneFile(
        _PickedFile(fileName, Uint8List.fromList(utf8.encode(content))),
      );
      const size = Size(1400, 1000);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [coreHandlerProvider.overrideWithValue(mocks.controller)],
      );
      addTearDown(container.dispose);
      globalState.container = container;
      container.read(viewSizeProvider.notifier).update((_) => size);
      container.listen(profilesProvider, (_, _) {});
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TestApp(
            child: HostScaffold(
              body: Center(
                child: AddProfileMenu(
                  builder: (open) =>
                      FilledButton(onPressed: open, child: const Text('add')),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('add'));
      await tester.pumpAndSettle();
      return container;
    }

    for (final (name, content) in [
      ('leigod-only proxies', _leigodOnly),
      ('leigod proxies with a select group and MATCH rule', _leigodRouted),
    ]) {
      testWidgets('imports $name from the add menu file entry', (tester) async {
        final container = await pumpMenu(
          tester,
          fileName: 'leigod.yaml',
          content: content,
        );
        final l10n = currentAppLocalizations;

        await tester.tap(find.text(l10n.file));
        await tester.pump();
        await _waitFor(
          tester,
          () => container.read(profilesProvider).isNotEmpty,
        );

        expect(validated, hasLength(1));
        expect(validated.single.content, content);
        expect(File(validated.single.path).existsSync(), isFalse);
        verifyNever(() => mocks.api.convertSubscription(any()));

        final profile = container.read(profilesProvider).single;
        expect(profile.type, ProfileType.file);
        expect(profile.label, 'leigod.yaml');
        expect(profile.url, isEmpty);
        expect(profile.lastUpdateDate, isNotNull);
        final profilePath = (await tester.runAsync(
          () async => (await profile.file).path,
        ))!;
        final saved = (await tester.runAsync(
          () => File(profilePath).readAsString(),
        ))!;
        expect(saved, content);
        _expectLeigodYaml(saved, routed: content == _leigodRouted);

        final persisted = await _waitForPersistedProfiles(tester, testDatabase);
        expect(persisted, hasLength(1));
        expect(
          persisted.single.copyWith(lastUpdateDate: null),
          profile.copyWith(lastUpdateDate: null),
        );

        final reloaded = ProviderContainer(
          overrides: [coreHandlerProvider.overrideWithValue(mocks.controller)],
        );
        addTearDown(reloaded.dispose);
        reloaded.listen(profilesProvider, (_, _) {});
        await _waitFor(
          tester,
          () => reloaded.read(profilesProvider).isNotEmpty,
        );
        final reloadedProfile = reloaded.read(profilesProvider).single;
        expect(
          reloadedProfile.copyWith(lastUpdateDate: null),
          profile.copyWith(lastUpdateDate: null),
        );
        final reloadedContent = (await tester.runAsync(
          () async => (await reloadedProfile.file).readAsString(),
        ))!;
        expect(reloadedContent, content);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('refuses a core-rejected file without keeping a profile', (
      tester,
    ) async {
      const issue = 'leigod: bad credentials';
      when(() => mocks.api.validateConfig(any())).thenAnswer((
        invocation,
      ) async {
        final path = invocation.positionalArguments.single as String;
        validated.add((path: path, content: File(path).readAsStringSync()));
        return const [IssueInfo(message: issue)];
      });
      when(
        () => mocks.api.convertSubscription(any()),
      ).thenAnswer((_) async => const <Map<String, dynamic>>[]);
      final container = await pumpMenu(
        tester,
        fileName: 'bad.yaml',
        content: _leigodOnly,
      );
      final l10n = currentAppLocalizations;

      await tester.tap(find.text(l10n.file));
      await tester.pump();
      await _waitFor(tester, () => find.text(issue).evaluate().isNotEmpty);

      expect(validated, hasLength(1));
      expect(validated.single.content, _leigodOnly);
      verify(() => mocks.api.validateConfig(any())).called(1);
      verify(() => mocks.api.convertSubscription(any())).called(1);
      expect(container.read(profilesProvider), isEmpty);
      final persisted = (await tester.runAsync(
        () => testDatabase.profilesDao.query().get(),
      ))!;
      expect(persisted, isEmpty);
      final profilesPath = (await tester.runAsync(() => appPath.profilesPath))!;
      final directory = Directory(profilesPath);
      expect(
        directory.existsSync()
            ? directory.listSync()
            : const <FileSystemEntity>[],
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
