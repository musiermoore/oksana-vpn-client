import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_selector/file_selector.dart';

import '../models/vpn_routing_settings.dart';
import '../vpn/vpn_runtime.dart';

/// Global Windows TUN process selection. App choices are paths, not separate
/// rules. The catalog is only accessed while this screen is open.
class WindowsApplicationProxyScreen extends StatefulWidget {
  const WindowsApplicationProxyScreen({
    super.key,
    required this.settings,
    this.loadApplications,
    this.loadIcon,
    this.pickPaths,
  });

  final VpnRoutingSettings settings;
  final Future<List<VpnApplication>> Function()? loadApplications;
  final Future<Uint8List?> Function(String)? loadIcon;
  final Future<List<String>> Function()? pickPaths;

  @override
  State<WindowsApplicationProxyScreen> createState() =>
      _WindowsApplicationProxyScreenState();
}

class _WindowsApplicationProxyScreenState
    extends State<WindowsApplicationProxyScreen> {
  late PerAppProxyMode _mode =
      widget.settings.windowsAppProxy?.mode ?? PerAppProxyMode.off;
  late final _selected = <String, String>{
    for (final path in WindowsAppProxySettings.normalizedPaths(
        widget.settings.windowsAppProxy?.paths ?? const []))
      path.toLowerCase(): path,
  };
  final _catalog = <String, VpnApplication>{};
  final _icons = <String, Future<Uint8List?>>{};
  final _search = TextEditingController();
  bool _loading = false;
  bool _failed = false;
  bool _selectedOnly = false;
  bool _allowPop = false;
  bool _confirming = false;

  static const _checkboxInsets = EdgeInsetsDirectional.only(start: 16, end: 24);

  PerAppProxyMode get _savedMode =>
      widget.settings.windowsAppProxy?.mode ?? PerAppProxyMode.off;

  List<String> get _savedPaths => WindowsAppProxySettings.normalizedPaths(
      widget.settings.windowsAppProxy?.paths ?? const []);

  List<String> get _currentPaths =>
      WindowsAppProxySettings.normalizedPaths(_selected.values);

  bool get _hasUnsavedChanges =>
      _mode != _savedMode ||
      !setEquals(_savedPaths.toSet(), _currentPaths.toSet());

  static const _modes = [
    (PerAppProxyMode.bypass, 'Всё через ВПН, кроме выбранного'),
    (PerAppProxyMode.on, 'Ничего через ВПН, кроме выбранного'),
    (PerAppProxyMode.off, 'Всё через ВПН'),
  ];

  @override
  void initState() {
    super.initState();
    for (final path in _selected.values) {
      _remember(path);
    }
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _remember(String raw, {String? name}) {
    final path = WindowsAppProxySettings.normalizePath(raw);
    if (path == null) return;
    final key = path.toLowerCase();
    _catalog[key] =
        VpnApplication(id: path, name: name ?? path.split('/').last);
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final entries = await (widget.loadApplications?.call() ??
          Future.value(const <VpnApplication>[]));
      if (!mounted) return;
      setState(() {
        // Keep selected/missing executables and manually chosen files. Show
        // catalog casing without altering the previously selected paths.
        for (final entry in entries) {
          _remember(entry.id, name: entry.name);
        }
        _icons.clear();
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pick() async {
    try {
      final paths = await (widget.pickPaths?.call() ??
          openFiles(acceptedTypeGroups: const [
            XTypeGroup(label: 'Исполняемые файлы', extensions: ['exe']),
          ]).then((files) => files.map((file) => file.path).toList()));
      if (!mounted) return;
      setState(() {
        for (final path in WindowsAppProxySettings.normalizedPaths(paths)) {
          _remember(path);
          if (_selected.length < 1024) {
            _selected[path.toLowerCase()] = path;
          }
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось выбрать EXE-файлы.')),
        );
      }
    }
  }

  Future<Uint8List?> _icon(String path) async {
    try {
      return await widget.loadIcon?.call(path);
    } catch (_) {
      return null;
    }
  }

  Widget _appIcon(VpnApplication app) {
    final future = _icons.putIfAbsent(app.id, () => _icon(app.id));
    return SizedBox.square(
      dimension: 32,
      child: FutureBuilder<Uint8List?>(
        future: future,
        builder: (_, snapshot) {
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            return const Icon(Icons.apps_rounded, size: 28);
          }
          return Image.memory(bytes,
              fit: BoxFit.contain,
              errorBuilder: (_, __, ___) => const Icon(Icons.apps_rounded));
        },
      ),
    );
  }

  void _finish([VpnRoutingSettings? result]) {
    setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  Future<void> _confirmDiscard() async {
    if (_confirming) return;
    _confirming = true;
    final discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Не сохранены изменения'),
        content: const Text('Выйти без сохранения изменений?'),
        actionsOverflowButtonSpacing: 8,
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Остаться')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Выйти')),
        ],
      ),
    );
    _confirming = false;
    if (discard == true && mounted) _finish();
  }

  void _save() {
    final selected = _currentPaths;
    if (_mode == PerAppProxyMode.on && selected.isEmpty) return;
    final original = widget.settings;
    if (!_hasUnsavedChanges && original.windowsAppProxy != null) {
      _finish(original);
      return;
    }
    _finish(VpnRoutingSettings(
      enabled: original.enabled,
      templates: original.templates.isEmpty
          ? [original.activeTemplate]
          : original.templates,
      activeTemplateId: original.activeTemplate.id,
      perAppProxyMode: original.perAppProxyMode,
      perAppProxyApps: original.perAppProxyApps,
      windowsAppProxy: WindowsAppProxySettings(mode: _mode, paths: selected),
    ));
  }

  static String _modeDescription(PerAppProxyMode mode) => switch (mode) {
        PerAppProxyMode.bypass =>
          'Выбранные приложения подключаются напрямую, остальные через VPN.',
        PerAppProxyMode.on =>
          'Выбранные через VPN, остальные и неопознанные процессы напрямую.',
        PerAppProxyMode.off =>
          'Все приложения подключаются через VPN. Выбранный список сохраняется, но не применяется.',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final query = _search.text.trim().toLowerCase();
    final entries = _catalog.values
        .where((app) =>
            (!_selectedOnly || _selected.containsKey(app.id.toLowerCase())) &&
            (app.name.toLowerCase().contains(query) ||
                app.id.toLowerCase().contains(query)))
        .toList()
      ..sort((a, b) {
        final names = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return names == 0 ? a.id.compareTo(b.id) : names;
      });
    final count = _selected.length;
    return PopScope<VpnRoutingSettings>(
      canPop: _allowPop || !_hasUnsavedChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_allowPop && _hasUnsavedChanges) _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('Прокси по приложениям')),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Column(
                  children: [
                    Expanded(
                        child: CustomScrollView(slivers: [
                      SliverToBoxAdapter(
                          child: Column(children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final (mode, label) in _modes)
                              Expanded(
                                  child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 3),
                                child: Semantics(
                                  selected: mode == _mode,
                                  button: true,
                                  hint: _modeDescription(mode),
                                  child: Material(
                                    color: mode == _mode
                                        ? colors.primaryContainer
                                        : colors.surface,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                      side: BorderSide(
                                          color: mode == _mode
                                              ? colors.primary
                                              : colors.outlineVariant),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: InkWell(
                                      onTap: () => setState(() {
                                        _mode = mode;
                                      }),
                                      child: SizedBox(
                                        height:
                                            MediaQuery.sizeOf(context).width >
                                                    650
                                                ? 60
                                                : 82,
                                        child: Center(
                                            child: Padding(
                                          padding: const EdgeInsets.all(6),
                                          child: Text(label,
                                              textAlign: TextAlign.center,
                                              style: theme.textTheme.labelLarge
                                                  ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                                color: mode == _mode
                                                    ? colors.onPrimaryContainer
                                                    : colors.onSurface,
                                              )),
                                        )),
                                      ),
                                    ),
                                  ),
                                ),
                              )),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (widget.settings.windowsAppProxy == null)
                          Align(
                              alignment: Alignment.centerLeft,
                              child: Text(
                                  'До сохранения действуют прежние правила.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant))),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                              child: TextField(
                            controller: _search,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              prefixIcon: Icon(Icons.search_rounded),
                              hintText: 'Поиск по имени или пути',
                              isDense: true,
                            ),
                          )),
                          IconButton(
                            tooltip: 'Обновить список приложений',
                            onPressed: _loading ? null : _load,
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                          IconButton(
                            tooltip: 'Выбрать EXE-файлы',
                            onPressed: _pick,
                            icon: const Icon(Icons.folder_open_rounded),
                          ),
                        ]),
                        const SizedBox(height: 4),
                        Row(children: [
                          Expanded(child: Text('Выбрано: $count')),
                          Expanded(
                            child: CheckboxListTile(
                              key: const ValueKey('selected-apps-filter'),
                              title: const Text('Только выбранные',
                                  textAlign: TextAlign.end),
                              value: _selectedOnly,
                              controlAffinity: ListTileControlAffinity.trailing,
                              contentPadding: _checkboxInsets,
                              tileColor: Colors.transparent,
                              dense: true,
                              onChanged: (value) =>
                                  setState(() => _selectedOnly = value == true),
                            ),
                          ),
                        ]),
                        if (_loading) const LinearProgressIndicator(),
                        if (_failed)
                          const Text(
                              'Не удалось обновить список. Можно выбрать EXE-файлы.'),
                      ])),
                      if (entries.isEmpty)
                        SliverToBoxAdapter(
                            child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(_loading
                              ? 'Загрузка приложений…'
                              : 'Приложения не найдены. Запусти нужную программу или выбери EXE-файлы.'),
                        ))
                      else
                        SliverList(
                            delegate: SliverChildBuilderDelegate((_, index) {
                          final app = entries[index];
                          final key = app.id.toLowerCase();
                          final checked = _selected.containsKey(key);
                          return Card(
                            key: ValueKey(key),
                            color: checked ? colors.secondaryContainer : null,
                            margin: const EdgeInsets.symmetric(vertical: 3),
                            child: CheckboxListTile(
                              controlAffinity: ListTileControlAffinity.trailing,
                              contentPadding: _checkboxInsets,
                              value: checked,
                              selected: checked,
                              secondary: _appIcon(app),
                              title: Text(app.name,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Tooltip(
                                message: app.id,
                                child: Text(app.id,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall),
                              ),
                              onChanged: (value) => setState(() {
                                if (value == true) {
                                  if (_selected.length >= 1024) return;
                                  _selected[key] = app.id;
                                } else {
                                  _selected.remove(key);
                                }
                              }),
                            ),
                          );
                        }, childCount: entries.length)),
                    ])),
                    if (_mode == PerAppProxyMode.on && _selected.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('Выбери хотя бы одно приложение.',
                            style: TextStyle(color: colors.error)),
                      ),
                    const SizedBox(height: 8),
                    SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed:
                              _mode == PerAppProxyMode.on && _selected.isEmpty
                                  ? null
                                  : _save,
                          child: const Text('Сохранить'),
                        )),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
