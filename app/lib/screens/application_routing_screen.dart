import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../models/russian_service_apps.dart';
import '../models/vpn_routing_settings.dart';
import '../vpn/vpn_runtime.dart';
import '../widgets/settings_subpage_app_bar.dart';
import 'application_catalog.dart';

/// Edits Android VPN exclusions or process rules in the active template.
class ApplicationRoutingScreen extends StatefulWidget {
  const ApplicationRoutingScreen({
    super.key,
    required this.settings,
    required this.exclusions,
    this.loadApplications,
    this.loadIcon,
    this.title = 'Прокси по приложениям',
  });

  final VpnRoutingSettings settings;
  final bool exclusions;
  final String title;
  final Future<List<VpnApplication>> Function()? loadApplications;
  final Future<Uint8List?> Function(String)? loadIcon;

  @override
  State<ApplicationRoutingScreen> createState() =>
      _ApplicationRoutingScreenState();
}

class _ApplicationRoutingScreenState extends State<ApplicationRoutingScreen> {
  late final _selectedApps = {..._savedApps};
  late final _savedApps = _normalizedApps(widget.settings.perAppProxyApps);
  late PerAppProxyMode _perAppMode = widget.settings.perAppProxyMode;
  late final RoutingTemplate _originalTemplate = widget.settings.activeTemplate;
  late final List<VpnRoutingRule> _rules = List.of(_originalTemplate.rules);
  late bool _enabled = widget.settings.enabled;
  bool _changed = false;
  bool _allowExit = false;
  bool _confirmingExit = false;

  final _index = ApplicationCatalog();
  Map<String, VpnApplication> get _catalog => _index.entries;
  final _manual = <String>{};
  late final _icons = ApplicationIcons((id) async => widget.loadIcon?.call(id));
  String _query = '';
  bool _selectedOnly = false;
  bool _loadingCatalog = false;
  bool _catalogFailed = false;
  static const _checkboxInsets = EdgeInsetsDirectional.only(start: 12, end: 16);

  @override
  void initState() {
    super.initState();
    if (widget.exclusions) {
      for (final id in _selectedApps) {
        _catalog[id] = _createCatalogEntry(id);
      }
      _index.rebuild();
      if (_perAppMode != PerAppProxyMode.off) _loadCatalog();
    }
  }

  Future<List<VpnApplication>>? _pending;
  List<VpnApplication>? _installed;
  Set<String>? _installedPackageIds;

  Future<List<VpnApplication>> _applications() {
    final apps = _installed;
    if (apps != null) return Future.value(apps);
    return _pending ??= _fetchApplications();
  }

  Future<List<VpnApplication>> _fetchApplications() async {
    try {
      final apps = await Future.sync(widget.loadApplications!);
      return _installed = apps;
    } finally {
      _pending = null;
    }
  }

  Future<void> _loadCatalog() async {
    if (_loadingCatalog || widget.loadApplications == null) return;
    setState(() {
      _loadingCatalog = true;
      _catalogFailed = false;
    });
    try {
      _installed = null;
      final entries = await _applications();
      if (!mounted) return;
      setState(() {
        _catalog.removeWhere(
            (id, _) => !_selectedApps.contains(id) && !_manual.contains(id));
        _icons.clear();
        _installedPackageIds = entries.map((app) => app.id).toSet();
        for (final app in entries) {
          if (app.id.isNotEmpty) _catalog[app.id] = app;
        }
        _index.rebuild();
      });
    } catch (_) {
      if (mounted) setState(() => _catalogFailed = true);
    } finally {
      if (mounted) setState(() => _loadingCatalog = false);
    }
  }

  @override
  void dispose() {
    _icons.clear();
    super.dispose();
  }

  VpnApplication _createCatalogEntry(String id) =>
      VpnApplication(id: id, name: russianServiceApps[id] ?? id);

  bool _isUninstalledPresetApp(String id) =>
      russianServiceApps.containsKey(id) &&
      _installedPackageIds != null &&
      !_installedPackageIds!.contains(id);

  void _applyRussianServicePreset() {
    setState(() {
      _perAppMode = PerAppProxyMode.bypass;
      _selectedApps.addAll(russianServiceApps.keys);

      for (final id in russianServiceApps.keys) {
        _catalog.putIfAbsent(id, () => _createCatalogEntry(id));
      }

      _index.rebuild();
    });

    if (_installed == null) _loadCatalog();
  }

  Widget _appIcon(String id) => SizedBox.square(
        dimension: 32,
        child: FutureBuilder<Uint8List?>(
          future: _isUninstalledPresetApp(id) ? null : _icons.get(id),
          builder: (_, snapshot) {
            final icon = snapshot.data;
            if (icon == null || icon.isEmpty) {
              return const Icon(Icons.apps_rounded);
            }
            return Image.memory(icon,
                fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => const Icon(Icons.apps_rounded));
          },
        ),
      );

  Widget _perAppCatalog(BuildContext context) {
    final theme = Theme.of(context);
    final apps = _perAppMode == PerAppProxyMode.off
        ? const <VpnApplication>[]
        : _index
            .visible(_query, _selectedOnly, _selectedApps.contains)
            .where((app) =>
                _selectedOnly ||
                _query.isNotEmpty ||
                !_isUninstalledPresetApp(app.id))
            .toList(growable: false);
    return CustomScrollView(slivers: [
      SliverToBoxAdapter(child: _buildPerAppMode(context)),
      if (_perAppMode == PerAppProxyMode.bypass ||
          (_perAppMode == PerAppProxyMode.off && _selectedApps.isEmpty))
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: OutlinedButton.icon(
              key: const ValueKey('android-russian-service-preset'),
              onPressed: _applyRussianServicePreset,
              icon: const Icon(Icons.playlist_add_rounded),
              label: const Text('Шаблон: российские сервисы и банки'),
            ),
          ),
        ),
      if (_perAppMode != PerAppProxyMode.off) ...[
        SliverToBoxAdapter(
          child: Column(children: [
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                  child: TextField(
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: 'Поиск по имени или пакету',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              )),
              IconButton(
                tooltip: 'Обновить список приложений',
                onPressed: _loadingCatalog || widget.loadApplications == null
                    ? null
                    : _loadCatalog,
                icon: const Icon(Icons.refresh_rounded),
              ),
              IconButton(
                tooltip: 'Добавить приложение',
                onPressed: () => _add(),
                icon: const Icon(Icons.add_rounded),
              ),
            ]),
            Row(children: [
              Expanded(child: Text('Выбрано: ${_selectedApps.length}')),
              Expanded(
                  flex: 2,
                  child: CheckboxListTile(
                    key: const ValueKey('android-selected-apps-filter'),
                    title: const Text('Только выбранные',
                        textAlign: TextAlign.end),
                    value: _selectedOnly,
                    controlAffinity: ListTileControlAffinity.trailing,
                    contentPadding: _checkboxInsets,
                    tileColor: Colors.transparent,
                    dense: true,
                    onChanged: (value) =>
                        setState(() => _selectedOnly = value == true),
                  )),
            ]),
            if (_selectedApps.any(_isUninstalledPresetApp))
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Неустановленные приложения сохранены. '
                  'Их можно изменить через «Только выбранные» или поиск.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (_loadingCatalog) const LinearProgressIndicator(),
            if (_catalogFailed)
              const Text(
                  'Не удалось получить список. Добавь имя пакета вручную.'),
          ]),
        ),
        if (apps.isEmpty && !_loadingCatalog)
          const SliverToBoxAdapter(
              child: Padding(
            padding: EdgeInsets.all(16),
            child: Text('Приложения не найдены.'),
          ))
        else
          SliverList(
              delegate: SliverChildBuilderDelegate((_, index) {
            final app = apps[index];
            final selected = _selectedApps.contains(app.id);
            return CheckboxListTile(
              key: ValueKey('android-app-${app.id}'),
              contentPadding: _checkboxInsets,
              tileColor: selected
                  ? theme.colorScheme.secondaryContainer
                  : Colors.transparent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              controlAffinity: ListTileControlAffinity.trailing,
              secondary: _appIcon(app.id),
              title: Text(app.name),
              subtitle: _isUninstalledPresetApp(app.id)
                  ? Text('${app.id} · не установлено')
                  : app.id == app.name
                      ? null
                      : Text(app.id),
              value: selected,
              onChanged: (value) => setState(() {
                _index.selectionChanged();
                if (value == true) {
                  _selectedApps.add(app.id);
                } else {
                  _selectedApps.remove(app.id);
                }
              }),
            );
          }, childCount: apps.length)),
      ],
    ]);
  }

  Set<String> _normalizedApps(Iterable<String> apps) =>
      apps.map((app) => app.trim()).where((app) => app.isNotEmpty).toSet();

  bool get _hasUnsavedChanges => widget.exclusions
      ? _perAppMode != widget.settings.perAppProxyMode ||
          !setEquals(_selectedApps, _savedApps)
      : _changed;

  bool _isAppOnly(VpnRoutingRule rule) =>
      rule.hasProcessTarget &&
      rule.domains.isEmpty &&
      rule.ips.isEmpty &&
      rule.ports.isEmpty &&
      rule.networks.isEmpty &&
      rule.protocols.isEmpty;

  Future<void> _add([VpnRoutingRule? existing]) async {
    final rule = await Navigator.of(context).push<VpnRoutingRule>(
      MaterialPageRoute(
        builder: (_) => _ApplicationRuleScreen(
            exclusions: widget.exclusions,
            rule: existing,
            loadApplications:
                widget.loadApplications == null ? null : _applications),
      ),
    );
    if (!mounted || rule == null) return;
    final duplicate = widget.exclusions
        ? _selectedApps.contains(rule.value)
        : _rules.any((item) =>
            !identical(item, existing) &&
            _isAppOnly(item) &&
            (item.processes.isEmpty ? [item.value] : item.processes)
                .contains(rule.value));
    if (duplicate) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Это приложение уже добавлено.')),
      );
      return;
    }
    setState(() {
      _changed = true;
      if (widget.exclusions) {
        _selectedApps.add(rule.value);
        _manual.add(rule.value);
        _catalog.putIfAbsent(
            rule.value, () => VpnApplication(id: rule.value, name: rule.value));
        _index.rebuild();
      } else if (existing != null) {
        _rules[_rules.indexOf(existing)] = rule;
      } else {
        _rules.insert(0, rule);
        _enabled = true;
      }
    });
  }

  void _save() {
    if (widget.exclusions && !_hasUnsavedChanges) {
      _finish(widget.settings);
      return;
    }
    if (widget.exclusions) {
      final original = widget.settings;
      _finish(VpnRoutingSettings(
        enabled: original.enabled,
        templates: original.templates,
        activeTemplateId: original.activeTemplateId,
        perAppProxyMode: _perAppMode,
        perAppProxyApps: List.unmodifiable(_selectedApps),
        windowsAppProxy: original.windowsAppProxy,
      ));
      return;
    }
    final template = _originalTemplate.copyWith(rules: _rules);
    final templates = widget.settings.templates.isEmpty
        ? [template]
        : widget.settings.templates
            .map((item) => item.id == template.id ? template : item)
            .toList();
    final result = VpnRoutingSettings(
      enabled: _enabled,
      templates: templates,
      activeTemplateId: template.id,
      perAppProxyMode: _perAppMode,
      perAppProxyApps: List.unmodifiable(_selectedApps),
      windowsAppProxy: widget.settings.windowsAppProxy,
    );
    _finish(result);
  }

  void _finish([VpnRoutingSettings? result]) {
    setState(() => _allowExit = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  Future<void> _confirmDiscard() async {
    if (_confirmingExit) return;
    _confirmingExit = true;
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
    _confirmingExit = false;
    if (discard == true && mounted) _finish();
  }

  Widget _buildPerAppMode(BuildContext context) {
    final theme = Theme.of(context);
    final description = switch (_perAppMode) {
      PerAppProxyMode.off =>
        'Прокси применяется ко всем приложениям без исключений.',
      PerAppProxyMode.on =>
        'Только выбранные приложения используют VPN, остальные подключаются напрямую.',
      PerAppProxyMode.bypass =>
        'Выбранные приложения подключаются напрямую, остальные используют VPN.',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Expanded(
              child: Semantics(
                  hint: description,
                  child: SegmentedButton<PerAppProxyMode>(
                    style: AppTheme.selectionControlStyle(theme.colorScheme),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                          value: PerAppProxyMode.off, label: Text('ВЫКЛ')),
                      ButtonSegment(
                          value: PerAppProxyMode.on, label: Text('ВКЛ')),
                      ButtonSegment(
                          value: PerAppProxyMode.bypass, label: Text('Обход')),
                    ],
                    selected: {_perAppMode},
                    onSelectionChanged: (value) {
                      setState(() {
                        _perAppMode = value.single;
                        _changed = true;
                      });
                      if (_perAppMode != PerAppProxyMode.off &&
                          _installed == null) {
                        _loadCatalog();
                      }
                    },
                  ))),
          IconButton(
            tooltip: 'Как работает режим',
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(
                title: const Text('Как работает режим'),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(description),
                    const SizedBox(height: 8),
                    const Text(
                        'Режим действует в TUN. Правила конфигурации сохраняются. Android Kill Switch может блокировать прямые соединения.'),
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('OK'),
                  ),
                ],
              ),
            ),
            icon: const Icon(Icons.info_outline_rounded),
          ),
        ]),
        if (_perAppMode == PerAppProxyMode.on && _selectedApps.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Выберите хотя бы одно приложение.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final appRules = widget.exclusions
        ? const <VpnRoutingRule>[]
        : _rules.where(_isAppOnly).toList();
    return PopScope<VpnRoutingSettings>(
      canPop: _allowExit || !_hasUnsavedChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_allowExit && _hasUnsavedChanges) _confirmDiscard();
      },
      child: Scaffold(
        appBar: RoutingSubpageAppBar(title: widget.title),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(children: [
                Expanded(
                  child: widget.exclusions
                      ? Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                          child: _perAppCatalog(context),
                        )
                      : ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            if (widget.exclusions)
                              _buildPerAppMode(context)
                            else
                              Text(
                                  'Правила приложений применяются в режиме TUN раньше правил конфигурации. Активный шаблон: ${_originalTemplate.name}.'),
                            if (!widget.exclusions) ...[
                              const SizedBox(height: 8),
                              SwitchListTile.adaptive(
                                contentPadding: EdgeInsets.zero,
                                title: const Text('Маршрутизация включена'),
                                subtitle: const Text(
                                    'Управляет всеми правилами активного шаблона.'),
                                value: _enabled,
                                onChanged: (value) => setState(() {
                                  _enabled = value;
                                  _changed = true;
                                }),
                              ),
                            ],
                            const SizedBox(height: 12),
                            if (widget.exclusions)
                              for (final app
                                  in _perAppMode == PerAppProxyMode.off
                                      ? const <String>[]
                                      : _selectedApps)
                                Card(
                                    child: ListTile(
                                  title: Text(app),
                                  trailing: IconButton(
                                    tooltip: 'Удалить приложение',
                                    icon: const Icon(
                                        Icons.delete_outline_rounded),
                                    onPressed: () => setState(() {
                                      _selectedApps.remove(app);
                                      _changed = true;
                                    }),
                                  ),
                                ))
                            else
                              for (final rule in appRules)
                                Card(
                                    child: ListTile(
                                  title: Text(rule.label ?? rule.displayValue),
                                  subtitle: Text(_actionLabel(rule.action)),
                                  onTap: rule.processes.isEmpty
                                      ? () => _add(rule)
                                      : null,
                                  trailing: IconButton(
                                    tooltip: 'Удалить правило',
                                    icon: const Icon(
                                        Icons.delete_outline_rounded),
                                    onPressed: () => setState(() {
                                      _rules.remove(rule);
                                      _changed = true;
                                    }),
                                  ),
                                )),
                            if (widget.exclusions
                                ? _perAppMode != PerAppProxyMode.off &&
                                    _selectedApps.isEmpty
                                : appRules.isEmpty)
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 16),
                                child: Text('Список пока пуст.'),
                              ),
                            if (!widget.exclusions ||
                                _perAppMode != PerAppProxyMode.off)
                              OutlinedButton.icon(
                                onPressed: () => _add(),
                                icon: const Icon(Icons.add_rounded),
                                label: const Text('Добавить приложение'),
                              ),
                            if (!widget.exclusions && Platform.isAndroid) ...[
                              const SizedBox(height: 12),
                              Text(
                                  'Смешанные правила приложений и сайтов требуют Android 11 или новее.',
                                  style: Theme.of(context).textTheme.bodySmall),
                            ],
                          ],
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: widget.exclusions &&
                                _perAppMode == PerAppProxyMode.on &&
                                _selectedApps.isEmpty
                            ? null
                            : _save,
                        child: const Text('Сохранить'),
                      )),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

String _actionLabel(RoutingAction action) => switch (action) {
      RoutingAction.proxy => 'Через VPN',
      RoutingAction.direct => 'Напрямую',
      RoutingAction.block => 'Блокировать',
    };

class _ApplicationRuleScreen extends StatefulWidget {
  const _ApplicationRuleScreen(
      {required this.exclusions, this.rule, this.loadApplications});
  final bool exclusions;
  final VpnRoutingRule? rule;
  final Future<List<VpnApplication>> Function()? loadApplications;

  @override
  State<_ApplicationRuleScreen> createState() => _ApplicationRuleScreenState();
}

class _ApplicationRuleScreenState extends State<_ApplicationRuleScreen> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.rule?.value);
  late RoutingAction _action = widget.rule?.action ?? RoutingAction.proxy;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.of(context).pop(VpnRoutingRule(
      type: RoutingTargetType.process,
      value: _name.text.trim(),
      action: _action,
      label: widget.rule?.label,
    ));
  }

  Future<void> _selectApplication() async {
    final selected = await Navigator.of(context).push<VpnApplication>(
      MaterialPageRoute(
          builder: (_) =>
              _ApplicationPicker(loadApplications: widget.loadApplications!)),
    );
    if (selected != null && mounted) _name.text = selected.id;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: RoutingSubpageAppBar(
          title: widget.rule == null
              ? 'Добавить приложение'
              : 'Изменить приложение',
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Form(
                key: _form,
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  if (!widget.exclusions) ...[
                    Text('Что делать',
                        style: Theme.of(context).textTheme.titleSmall),
                    const SizedBox(height: 8),
                    for (final action in RoutingAction.values)
                      ListTile(
                        title: Text(_actionLabel(action)),
                        leading: Icon(_action == action
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_off_rounded),
                        selected: _action == action,
                        onTap: () => setState(() => _action = action),
                      ),
                    const SizedBox(height: 16),
                  ],
                  TextFormField(
                    controller: _name,
                    autofocus: true,
                    decoration: InputDecoration(
                      labelText:
                          Platform.isAndroid ? 'Имя пакета' : 'Имя процесса',
                      hintText:
                          Platform.isAndroid ? 'com.android.chrome' : 'chrome',
                      helperText: Platform.isAndroid
                          ? 'Укажите имя пакета установленного приложения.'
                          : 'Укажите точное имя процесса Windows.',
                      helperMaxLines: 3,
                    ),
                    validator: (raw) {
                      final value = raw?.trim() ?? '';
                      if (value.isEmpty ||
                          value.length > (widget.exclusions ? 255 : 1024) ||
                          value.contains(RegExp(r'[\r\n\x00-\x1f]'))) {
                        return 'Укажите имя одного приложения.';
                      }
                      if ((widget.exclusions || Platform.isAndroid) &&
                          value != 'android' &&
                          !RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$')
                              .hasMatch(value)) {
                        return 'Укажите корректное имя пакета, например com.android.chrome.';
                      }
                      return null;
                    },
                    onFieldSubmitted: (_) => _submit(),
                  ),
                  if (widget.loadApplications != null) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: _selectApplication,
                      icon: const Icon(Icons.apps_rounded),
                      label: const Text('Выбрать установленное приложение'),
                    ),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                      onPressed: _submit,
                      child:
                          Text(widget.rule == null ? 'Добавить' : 'Применить')),
                ]),
              ),
            ),
          ),
        ),
      );
}

class _ApplicationPicker extends StatefulWidget {
  const _ApplicationPicker({required this.loadApplications});
  final Future<List<VpnApplication>> Function() loadApplications;

  @override
  State<_ApplicationPicker> createState() => _ApplicationPickerState();
}

class _ApplicationPickerState extends State<_ApplicationPicker> {
  final _picker = ApplicationCatalog();
  late final Future<void> _apps = _load();

  Future<void> _load() async {
    final entries = await widget.loadApplications();
    if (!mounted) return;
    for (final app in entries) {
      _picker.entries[app.id] = app;
    }
    _picker.rebuild();
  }

  String _query = '';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: const RoutingSubpageAppBar(title: 'Установленные приложения'),
        body: Center(
            child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                decoration: const InputDecoration(
                    labelText: 'Поиск', prefixIcon: Icon(Icons.search)),
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
              ),
            ),
            Expanded(
                child: FutureBuilder<void>(
              future: _apps,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Center(
                      child: Text('Не удалось загрузить список приложений.'));
                }
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                final apps = _picker.visible(_query, false, (_) => false);
                if (apps.isEmpty) {
                  return const Center(child: Text('Приложения не найдены.'));
                }
                return ListView.builder(
                  itemCount: apps.length,
                  itemBuilder: (context, index) => ListTile(
                    title: Text(apps[index].name),
                    subtitle: Text(apps[index].id),
                    onTap: () => Navigator.of(context).pop(apps[index]),
                  ),
                );
              },
            )),
          ]),
        )),
      );
}
