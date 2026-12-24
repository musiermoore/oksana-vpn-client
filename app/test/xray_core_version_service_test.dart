import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/xray_core_version_service.dart';

class _RecordingCoreVersionService extends XrayCoreVersionService {
  File? queried;

  @override
  Future<String?> readExecutableVersion(File executable) async {
    queried = executable;
    return '26.11.9';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parse authentic CLI header and discard incidental text', () {
    expect(
      XrayCoreVersionService.parseCliOutput(
          'Xray 26.10.31 (Xray, Penetrates Everything.) abc (go1.27 windows/amd64)\n'),
      '26.10.31',
    );
    expect(
        XrayCoreVersionService.parseCliOutput('Xray 26.11.9-beta.1 (Custom)'),
        '26.11.9-beta.1');
    expect(XrayCoreVersionService.parseCliOutput('go 1.27.1'), isNull);
    expect(XrayCoreVersionService.parseCliOutput('Xray https://secret.example'),
        isNull);
    expect(
        XrayCoreVersionService.parseCliOutput('error\nXray 26.11.9'), isNull);
    expect(XrayCoreVersionService.sanitize('26.11.9\nprivate'), isNull);
    expect(XrayCoreVersionService.sanitize('unknown'), isNull);
  });

  test('Android calls the read-only version method and sanitizes data',
      () async {
    const channel = MethodChannel('oksanavpn/android_vpn');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var response = '26.11.9';
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      expect(call.arguments, isNull);
      return response;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const service = XrayCoreVersionService(androidChannel: channel);
    expect(await service.readAndroidVersion(), '26.11.9');
    response = 'not a version /private';
    expect(await service.readAndroidVersion(), isNull);
    expect(methods, ['xrayVersion', 'xrayVersion']);
  });

  test('macOS TUN metadata requires an installed regular core file', () async {
    final dir = await Directory.systemTemp.createTemp('oksana-core-metadata-');
    addTearDown(() => dir.delete(recursive: true));
    final service = _RecordingCoreVersionService();
    final absent = File.fromUri(dir.uri.resolve('xray'));
    expect(await service.readMacosTunVersion(absent), isNull);
    expect(await service.readMacosTunVersion(File(dir.path)), isNull);
    expect(service.queried, isNull);

    // Stub metadata reader; the synthetic file must not be executed.
    await absent.writeAsString('not an executable');
    expect(await service.readMacosTunVersion(absent), '26.11.9');
    expect(service.queried!.path, absent.path);
  });

  test('missing binary or native handler yields unknown, not a guessed version',
      () async {
    const service = XrayCoreVersionService(
      androidChannel: MethodChannel('test/missing-xray-version'),
    );
    expect(await service.readAndroidVersion(), isNull);
    expect(
        await service.readExecutableVersion(File(
            '${Directory.systemTemp.path}/not-a-real-oksana-xray-872390.exe')),
        isNull);
  });
}
