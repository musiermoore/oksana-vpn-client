import 'package:flutter/material.dart';

import '../services/app_startup.dart';
import 'settings_action_card.dart';

class StartupTile extends StatefulWidget {
  const StartupTile({super.key, required this.service});
  final AppStartup service;

  @override
  State<StartupTile> createState() => _StartupTileState();
}

class _StartupTileState extends State<StartupTile> with WidgetsBindingObserver {
  StartupStatus? _status;
  bool _busy = false;
  bool _failed = false;
  bool _readAgain = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  Future<void> _sync([bool? desired]) async {
    if (_busy) {
      if (desired == null) _readAgain = true;
      return;
    }
    setState(() => _busy = true);
    var failed = false;
    if (desired != null) {
      try {
        await widget.service.setEnabled(desired);
      } catch (_) {
        failed = true;
      }
    }
    StartupStatus? actual;
    do {
      _readAgain = false;
      try {
        actual = await widget.service.read();
      } catch (_) {
        actual = null;
      }
    } while (mounted && _readAgain);
    if (!mounted) return;
    setState(() {
      _status = actual;
      _busy = false;
      _failed = failed ||
          (desired != null &&
              actual != (desired ? StartupStatus.on : StartupStatus.off));
    });
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _status == StartupStatus.on;
    final canEdit = !_busy &&
        (_status == StartupStatus.off ||
            enabled ||
            _status == StartupStatus.moved);
    final mac = widget.service.isMacOS;
    final message = switch (_status) {
      StartupStatus.unavailable => mac
          ? 'Автозапуск доступен на macOS 13 и новее для установленного приложения.'
          : 'Автозапуск недоступен.',
      StartupStatus.blocked when mac =>
        'Разрешите автозапуск в системных настройках macOS: Основные → Объекты входа.',
      StartupStatus.blocked =>
        'Автозапуск отключён в Windows. Проверьте раздел «Приложения → Автозагрузка».',
      StartupStatus.conflict => 'Имя автозапуска занято другой программой.',
      StartupStatus.moved =>
        'Зарегистрирован другой путь. Включите, чтобы использовать эту копию.',
      null when !_busy =>
        'Не удалось проверить автозапуск. Нажмите для повтора.',
      _ when _failed => mac
          ? 'Не удалось изменить автозапуск. Проверьте системные настройки macOS.'
          : 'Не удалось изменить автозапуск. Проверьте разрешения Windows.',
      _ => mac
          ? 'Запускать Oksana VPN при входе в macOS'
          : 'Запускать Oksana VPN при входе в Windows',
    };
    return SettingsActionCard(
      enabled: canEdit || (!_busy && _status == null),
      child: ListTile(
        leading: Icon(Icons.power_settings_new_rounded,
            color: Theme.of(context).colorScheme.primary),
        title: const Text('Автозапуск'),
        subtitle: Text(message),
        trailing: _status == null
            ? const Icon(Icons.more_horiz)
            : Switch(value: enabled, onChanged: canEdit ? _sync : null),
        onTap: canEdit
            ? () => _sync(!enabled)
            : !_busy && _status == null
                ? () => _sync()
                : null,
      ),
    );
  }
}
