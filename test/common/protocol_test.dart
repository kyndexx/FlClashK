import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/protocol.dart';
import 'package:fl_clash/common/release_asset.dart';
import 'package:test/test.dart';

void main() {
  test('keeps file, display, scheme and Helper identifiers apart', () {
    expect(appName, 'FlClashK');
    expect(appDisplayName, 'FlClash K');
    expect(applicationId, 'io.github.kyndexx.flclashk');
    expect(protocolSchemes, ['flclashk']);
    expect(importProtocolSchemes, [
      'clash',
      'clashmeta',
      'flclash',
      'flclashk',
    ]);
    expect(repository, 'kyndexx/FlClashK');
    expect(releaseFilePrefix, 'FlClashK');
    expect(coreFileName, 'FlClashCore');
    expect(appHelperService, 'FlClashHelperService');
    expect(helperServiceName, 'FlClashKHelperService');
    expect(helperPort, 47891);
  });

  group('LinuxProtocolRegistrationPlan', () {
    const plan = LinuxProtocolRegistrationPlan(
      schemes: protocolSchemes,
      executable: '/home/me/Apps/FlClash.AppImage',
      applicationsDir: '/home/me/.local/share/applications',
    );

    test('writes a hidden desktop entry claiming every scheme', () {
      expect(protocolSchemes, ['flclashk']);
      expect(
        plan.desktopPath,
        '/home/me/.local/share/applications/$linuxUrlHandlerDesktopId',
      );
      expect(
        plan.desktopEntry,
        '[Desktop Entry]\n'
        'Type=Application\n'
        'Name=$appDisplayName\n'
        'NoDisplay=true\n'
        'Exec="/home/me/Apps/FlClash.AppImage" %u\n'
        'MimeType=x-scheme-handler/flclashk;\n',
      );
    });

    test('makes the entry the default handler for every scheme', () {
      expect(plan.xdgMimeArguments, [
        'default',
        linuxUrlHandlerDesktopId,
        'x-scheme-handler/flclashk',
      ]);
    });

    test('escapes reserved characters in the executable path', () {
      const plan = LinuxProtocolRegistrationPlan(
        schemes: ['flclashk'],
        executable: r'/opt/my "apps"/$HOME/100%/Fl`Clash\bin',
        applicationsDir: '/tmp',
      );

      expect(plan.exec, r'"/opt/my \"apps\"/\$HOME/100%%/Fl\`Clash\\bin" %u');
    });
  });
}
