import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/services/windows_update_handoff.dart';

void main() {
  test('only verified registration marks an update as an in-place upgrade', () {
    expect(isWindowsInPlaceUpgrade({'installedInPlace': true}), isTrue);
    expect(isWindowsInPlaceUpgrade({'installedInPlace': false}), isFalse);
    expect(isWindowsInPlaceUpgrade({'installedInPlace': 'true'}), isFalse);
    expect(isWindowsInPlaceUpgrade(null), isFalse);
    expect(isWindowsInPlaceUpgrade({}), isFalse);
  });

  test('upgrade is progress-visible and never forces close or system restart',
      () {
    expect(
        windowsUpgradeInstallerArguments,
        containsAll([
          '/SILENT',
          '/NORESTART',
          '/RESTARTEXITCODE=3010',
          '/NOCLOSEAPPLICATIONS',
          '/NOFORCECLOSEAPPLICATIONS',
          '/NORESTARTAPPLICATIONS'
        ]));
    expect(windowsUpgradeInstallerArguments, isNot(contains('/VERYSILENT')));
    expect(
        windowsUpgradeInstallerArguments, isNot(contains('/SUPPRESSMSGBOXES')));
    expect(windowsUpgradeInstallerArguments,
        isNot(contains('/FORCECLOSEAPPLICATIONS')));
    expect(windowsUpgradeInstallerArguments, isNot(contains('/NOCANCEL')));
  });
}
