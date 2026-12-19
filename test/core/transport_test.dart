import 'package:fl_clash/common/constant.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Windows Core pipe uses a 128-bit random suffix', () {
    const prefix = r'\\.\pipe\FlClashKCore_';
    expect(windowsPipeName, startsWith(prefix));
    expect(
      windowsPipeName.substring(prefix.length),
      matches(RegExp(r'^[0-9a-f]{32}$')),
    );
  });

  test('the private Core socket directory is FlClashK', () {
    expect(unixSocketPath, contains('/FlClashK/'));
    expect(unixSocketPath, endsWith('.sock'));
  });
}
