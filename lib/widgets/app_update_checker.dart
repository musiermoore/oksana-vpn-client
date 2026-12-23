import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/app_update_service.dart';

/// Place inside MaterialApp.builder with the same navigator key as MaterialApp.
/// Automatic checks do not download or install anything until confirmed.
class AppUpdateChecker extends StatefulWidget {
  const AppUpdateChecker(
      {super.key,
      required this.navigatorKey,
      required this.child,
      this.service});
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;
  final AppUpdateService? service;

  @override
  State<AppUpdateChecker> createState() => _AppUpdateCheckerState();
}

class _AppUpdateCheckerState extends State<AppUpdateChecker>
    with WidgetsBindingObserver {
  Timer? _timer;
  DateTime? _lastCheck;
  bool _checking = false;

  AppUpdateService get _service => widget.service ?? AppUpdateService.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Dev/test installations are not release-distributed; avoid surprise prompts.
    if (!kDebugMode || widget.service != null) _scheduleCheck();
  }

  void _scheduleCheck() {
    if (!_service.configured) return;
    _timer?.cancel();
    _timer = Timer(const Duration(seconds: 4), () => unawaited(_check()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((!kDebugMode || widget.service != null) &&
        state == AppLifecycleState.resumed) {
      _scheduleCheck();
    }
  }

  Future<void> _check() async {
    final now = DateTime.now();
    if (_checking ||
        _dialogOpen ||
        (_lastCheck != null &&
            now.difference(_lastCheck!) < const Duration(hours: 12))) {
      return;
    }
    _lastCheck = now;
    _checking = true;
    try {
      final target = await _service.currentTarget();
      if (target == null) return;
      final release = await _service.check(target: target);
      if (!mounted || release == null || _dialogOpen) return;
      final context = widget.navigatorKey.currentContext;
      if (context == null || !context.mounted) return;
      await showAppUpdateDialog(context,
          service: _service, target: target, release: release);
    } catch (_) {
      // Background checks never interrupt use with network/configuration errors.
    } finally {
      _checking = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

bool _dialogOpen = false;

/// Manual check from the Settings page, or offer a release found at launch.
Future<void> showAppUpdateDialog(
  BuildContext context, {
  AppUpdateService? service,
  AppUpdateTarget? target,
  AppUpdateRelease? release,
}) async {
  if (_dialogOpen) return;
  _dialogOpen = true;
  try {
    await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _AppUpdateDialog(
            service: service ?? AppUpdateService.instance,
            target: target,
            release: release));
  } finally {
    _dialogOpen = false;
  }
}

class AppUpdateSettingsTile extends StatelessWidget {
  const AppUpdateSettingsTile({super.key});
  @override
  Widget build(BuildContext context) => ListTile(
        leading: const Icon(Icons.system_update_alt),
        title: const Text('Обновление приложения'),
        subtitle: const Text('Проверить новую версию'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => showAppUpdateDialog(context),
      );
}

class _AppUpdateDialog extends StatefulWidget {
  const _AppUpdateDialog({required this.service, this.target, this.release});
  final AppUpdateService service;
  final AppUpdateTarget? target;
  final AppUpdateRelease? release;
  @override
  State<_AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<_AppUpdateDialog> {
  AppUpdateTarget? _target;
  AppUpdateRelease? _release;
  String? _error;
  bool _checking = true;
  bool _installing = false;
  double? _progress;

  @override
  void initState() {
    super.initState();
    _target = widget.target;
    _release = widget.release;
    _checking = _release == null;
    if (_checking) unawaited(_check());
  }

  Future<void> _check() async {
    try {
      if (!widget.service.configured) {
        throw const AppUpdateException(
            'Сервер обновлений не настроен для этой сборки.');
      }
      final target = _target ?? await widget.service.currentTarget();
      if (target == null) {
        throw const AppUpdateException(
            'Обновления не поддерживаются на этой платформе.');
      }
      final release = await widget.service.check(target: target);
      if (mounted) {
        setState(() {
          _target = target;
          _release = release;
        });
      }
    } on AppUpdateException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось проверить обновления.');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install() async {
    if (_target == null || _release == null || _installing) return;
    setState(() {
      _installing = true;
      _error = null;
      _progress = null;
    });
    try {
      await widget.service.install(_release!, _target!, onProgress: (progress) {
        if (mounted) setState(() => _progress = progress);
      });
      if (mounted) {
        setState(() => _installing = false);
        Navigator.of(context).pop();
      }
    } on AppUpdateException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось установить обновление.');
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final release = _release;
    final title = _checking
        ? 'Проверка обновлений'
        : release == null
            ? 'Обновление приложения'
            : 'Доступна новая версия ${release.version.name}';
    return PopScope(
        canPop: !_installing,
        child: AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
              child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_checking) const LinearProgressIndicator(),
              if (_checking)
                const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: Text('Проверяем доступность новой версии…')),
              if (!_checking && release == null && _error == null)
                const Text('Установлена последняя версия приложения.'),
              if (release != null) ...[
                Text('Размер: ${(release.size / (1024 * 1024)).ceil()} МБ'),
                if (release.notes.isNotEmpty)
                  Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(release.notes)),
                const SizedBox(height: 12),
                Text(release.target == 'macos'
                    ? 'Перед обновлением отключите VPN. После загрузки откроется образ для установки.'
                    : release.target == 'windows'
                        ? 'Отключите VPN. Установленное приложение закроется, обновится и снова откроется. Для переносной версии откроется обычный установщик.'
                        : 'Перед обновлением отключите VPN. После загрузки подтвердите установку в системном окне.'),
              ],
              if (_installing) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 8),
                Text(_progress == null
                    ? 'Загрузка…'
                    : _progress == 1
                        ? 'Проверка и подготовка установки…'
                        : 'Загружено ${(_progress! * 100).floor()}%'),
              ],
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(_error!,
                        style: TextStyle(
                            color: Theme.of(context).colorScheme.error))),
            ],
          )),
          actions: [
            TextButton(
                onPressed: _installing ? null : () => Navigator.pop(context),
                child: Text(release == null ? 'Закрыть' : 'Позже')),
            if (release != null)
              FilledButton(
                  onPressed: _installing ? null : _install,
                  child: Text(_error == null ? 'Обновить' : 'Повторить')),
          ],
        ));
  }
}
