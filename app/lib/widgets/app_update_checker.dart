import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_update_service.dart';

const _sparkleChannel = MethodChannel('oksanavpn/sparkle');

Future<bool> _checkWithSparkle({bool background = false}) async {
  if (!AppUpdateService.instance.canUseSparkleRoute) return false;
  try {
    return await _sparkleChannel
            .invokeMethod<bool>(background ? 'checkInBackground' : 'check') ==
        true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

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
  bool _openingOffer = false;
  _UpdateOffer? _offer;
  String? _dismissedOfferId;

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
      final nativeCheck =
          widget.service == null && await _checkWithSparkle(background: true);
      final target = await _service.currentTarget();
      if (target == null) return;
      final release = await _service.check(target: target);
      if (!mounted) return;
      // Keep the reminder independently of the initial update dialog.
      // On macOS the catalog only advertises a version, not native trust.
      setState(() =>
          _offer = release == null ? null : _UpdateOffer(target, release));
      if (nativeCheck || release == null || _dialogOpen) return;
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

  void _dismissOffer(_UpdateOffer offer) {
    if (_offer?.id == offer.id) {
      setState(() => _dismissedOfferId = offer.id);
    }
  }

  Future<void> _openOffer(BuildContext context, _UpdateOffer offer) async {
    if (_openingOffer || _dialogOpen) return;
    _openingOffer = true;
    try {
      if (widget.service == null &&
          offer.target.platform == 'macos' &&
          await _checkWithSparkle()) {
        return;
      }
      if (!context.mounted) return;
      await showAppUpdateDialog(context,
          service: _service, target: offer.target, release: offer.release);
    } finally {
      _openingOffer = false;
    }
  }

  @override
  Widget build(BuildContext context) => _UpdateOfferScope(
        offer: _offer?.id == _dismissedOfferId ? null : _offer,
        onDismiss: _dismissOffer,
        onOpen: _openOffer,
        child: widget.child,
      );
}

class _UpdateOffer {
  const _UpdateOffer(this.target, this.release);
  final AppUpdateTarget target;
  final AppUpdateRelease release;
  String get id => '${target.platform}:${target.arch}:${release.version}';
}

class _UpdateOfferScope extends InheritedWidget {
  const _UpdateOfferScope(
      {required this.offer,
      required this.onDismiss,
      required this.onOpen,
      required super.child});
  final _UpdateOffer? offer;
  final void Function(_UpdateOffer) onDismiss;
  final Future<void> Function(BuildContext, _UpdateOffer) onOpen;

  @override
  bool updateShouldNotify(_UpdateOfferScope oldWidget) =>
      oldWidget.offer != offer;
}

/// A session-dismissible reminder; Settings remains available independently.
class AppUpdateBanner extends StatelessWidget {
  const AppUpdateBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<_UpdateOfferScope>();
    final offer = scope?.offer;
    if (scope == null || offer == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Dismissible(
        key: ValueKey('app-update-${offer.id}'),
        direction: DismissDirection.horizontal,
        onDismissed: (_) => scope.onDismiss(offer),
        child: Material(
          key: const ValueKey('app-update-banner'),
          color: colors.primary.withValues(alpha: 0.16),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: colors.primary.withValues(alpha: 0.7)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => unawaited(scope.onOpen(context, offer)),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 0, 9),
                    child: Row(
                      children: [
                        Icon(Icons.system_update_alt_rounded,
                            size: 22, color: colors.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text('Доступно обновление',
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  )),
                              Text(
                                  'Версия ${offer.release.version.name} · Обновить',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w600,
                                  )),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Скрыть уведомление об обновлении',
                onPressed: () => scope.onDismiss(offer),
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            ],
          ),
        ),
      ),
    );
  }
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
        onTap: () async {
          if (await _checkWithSparkle()) return;
          if (context.mounted) await showAppUpdateDialog(context);
        },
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
      }, confirmRetryWithoutVpn: _confirmRetryWithoutVpn);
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

  Future<bool> _confirmRetryWithoutVpn() async {
    if (!mounted) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Повторить без VPN?'),
            content: const Text(
                'Не удалось загрузить обновление через текущее соединение. '
                'Если отключить VPN, трафик приложений может пойти напрямую.'),
            actions: [
              SizedBox(
                width: double.infinity,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('Отключить и повторить')),
                    const SizedBox(height: 8),
                    OutlinedButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('Отмена')),
                  ],
                ),
              ),
            ],
          ),
        ) ==
        true;
  }

  String _updateExplanation(AppUpdateRelease release) {
    const connection = 'VPN можно оставить включённым на время загрузки. '
        'После проверки файла VPN будет отключён перед установкой.';
    if (release.manualOnly && release.target == 'windows') {
      return '$connection\n\nУстановщик будет показан в Проводнике. '
          'Запустите его вручную. Проверка подписи для автоматической установки '
          'недоступна; не обходите предупреждения Windows, если не доверяете источнику.';
    }
    if (release.target == 'macos') {
      return '$connection\n\nПосле загрузки откроется образ. '
          'Закройте приложение через «Выйти» и перенесите новую версию в Applications.'
          ' Образ не нотарифицирован; системные проверки остаются включёнными.';
    }
    if (release.publisherSigned) {
      return '$connection\n\nПодпись обновления Oksana VPN проверена. '
          'Приложение закроется, обновится и снова откроется. '
          'Windows может показать предупреждение SmartScreen.';
    }
    if (release.target == 'windows') {
      return '$connection\n\nУстановленное приложение закроется, обновится и снова откроется. '
          'Для переносной версии откроется обычный установщик.';
    }
    return '$connection Подтвердите установку в системном окне Android.';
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
                Text(_updateExplanation(release)),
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
            SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (release != null) ...[
                    FilledButton(
                      onPressed: _installing ? null : _install,
                      child: Text(_error != null
                          ? 'Повторить'
                          : release.manualOnly
                              ? 'Скачать обновление'
                              : 'Обновить'),
                    ),
                    const SizedBox(height: 8),
                  ],
                  OutlinedButton(
                    onPressed:
                        _installing ? null : () => Navigator.pop(context),
                    child: Text(release == null ? 'Закрыть' : 'Позже'),
                  ),
                ],
              ),
            ),
          ],
        ));
  }
}
