import 'package:flutter/material.dart';

import '../services/kill_switch_service.dart';
import '../widgets/settings_action_card.dart';
import '../widgets/settings_subpage_app_bar.dart';

class KillSwitchSettingsScreen extends StatefulWidget {
  const KillSwitchSettingsScreen({
    super.key,
    this.service = const KillSwitchService(),
  });

  final KillSwitchService service;

  @override
  State<KillSwitchSettingsScreen> createState() =>
      _KillSwitchSettingsScreenState();
}

class _KillSwitchSettingsScreenState extends State<KillSwitchSettingsScreen>
    with WidgetsBindingObserver {
  KillSwitchStatus? _status;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final revision = ++_revision;
    final status = await widget.service.status();
    if (mounted && revision == _revision) setState(() => _status = status);
  }

  Future<void> _openSettings() async {
    final opened = await widget.service.openSystemSettings();
    if (mounted && !opened) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Откройте настройки Android → Сеть и интернет → VPN.'),
      ));
    }
  }

  String get _statusLabel {
    if (_status == null) return 'Проверяем настройки Android…';
    if (_status!.lockdownEnabled == true) {
      return 'Системная блокировка включена';
    }
    if (_status!.lockdownEnabled == false) {
      return 'Системная блокировка выключена';
    }
    return 'Состояние не удалось подтвердить';
  }

  String get _statusDetail {
    final status = _status;
    if (status == null) return 'Настройка управляется операционной системой.';
    if (status.awaitingProfile) {
      return 'Подключите VPN в приложении. Если блокировка включена, интернет может быть недоступен.';
    }
    if (status.statusSupported == false) {
      return 'В Android 8–9 прочитать эту настройку программно нельзя. Проверьте её в системных настройках.';
    }
    if (status.lockdownEnabled == true) {
      return 'Android ограничивает соединения вне VPN. Системные исключения могут действовать.';
    }
    if (status.alwaysOn == true) {
      return 'Постоянный VPN включён. Для блокировки соединений вне VPN нужна дополнительная системная настройка.';
    }
    if (status.lockdownEnabled == false) {
      return 'Включите постоянный VPN и блокировку соединений без VPN в настройках Android.';
    }
    return 'Проверьте системные настройки: вне работающей службы VPN состояние может быть недоступно.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: const SettingsSubpageAppBar(title: 'Kill Switch'),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
              children: widget.service.isSupported
                  ? [
                      const Text(
                          'Kill Switch блокирует соединения вне VPN при обрыве туннеля. Для этого используется системная защита Android.'),
                      const SizedBox(height: 12),
                      SettingsActionCard(
                        enabled: false,
                        child: ListTile(
                          leading: Icon(
                            _status?.lockdownEnabled == true
                                ? Icons.shield_outlined
                                : Icons.security_outlined,
                            color: colors.primary,
                          ),
                          title: Text(_statusLabel),
                          subtitle: Text(_statusDetail),
                          trailing: IconButton(
                            tooltip: 'Проверить состояние',
                            icon: const Icon(Icons.refresh),
                            onPressed: _refresh,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text('Как включить',
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      const Text(
                          '1. Подключитесь в режиме TUN, чтобы разрешить VPN.\n2. Откройте системные настройки VPN, выберите Oksana VPN.\n3. Включите «Постоянный VPN» и «Блокировать соединения без VPN».'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: _openSettings,
                        icon: const Icon(Icons.settings_outlined),
                        label: const Text('Настройки VPN Android'),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Важно: при отключении VPN, перезагрузке или остановке приложения Android может заблокировать интернет. Откройте Oksana VPN и подключитесь заново. Если соединение восстановить не удаётся, отключите блокировку в этих же системных настройках. Приложение не изменяет настройку само. Правила прямой маршрутизации в работающем VPN по-прежнему действуют.',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    ]
                  : const [
                      Text('На этой платформе Kill Switch пока недоступен.'),
                      SizedBox(height: 12),
                      Text(
                          'Без системной блокировки соединение может перейти на обычный интернет после обрыва VPN. Автопереподключение не заменяет Kill Switch.'),
                    ],
            ),
          ),
        ),
      ),
    );
  }
}
