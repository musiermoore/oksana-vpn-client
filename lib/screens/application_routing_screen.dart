import 'dart:io';

import 'package:flutter/material.dart';

import '../models/vpn_routing_settings.dart';
import '../vpn/vpn_runtime.dart';

/// Edits Android VPN exclusions or process rules in the active template.
class ApplicationRoutingScreen extends StatefulWidget {
  const ApplicationRoutingScreen({
    super.key,
    required this.settings,
    required this.exclusions,
    this.loadApplications,
  });

  final VpnRoutingSettings settings;
  final bool exclusions;
  final Future<List<VpnApplication>> Function()? loadApplications;

  @override
  State<ApplicationRoutingScreen> createState() =>
      _ApplicationRoutingScreenState();
}

class _ApplicationRoutingScreenState extends State<ApplicationRoutingScreen> {
  late final List<String> _excludedApps = List.of(widget.settings.excludedApps);
  late final RoutingTemplate _originalTemplate = widget.settings.activeTemplate;
  late final List<VpnRoutingRule> _rules = List.of(_originalTemplate.rules);
  late bool _enabled = widget.settings.enabled;
  bool _changed = false;
  bool _allowExit = false;
  bool _confirmingExit = false;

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
            loadApplications: widget.loadApplications),
      ),
    );
    if (!mounted || rule == null) return;
    final duplicate = widget.exclusions
        ? _excludedApps.contains(rule.value)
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
        _excludedApps.add(rule.value);
      } else if (existing != null) {
        _rules[_rules.indexOf(existing)] = rule;
      } else {
        _rules.insert(0, rule);
        _enabled = true;
      }
    });
  }

  void _save() {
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
      excludedApps: List.unmodifiable(_excludedApps),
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
        actions: [
          TextButton(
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

  @override
  Widget build(BuildContext context) {
    final appRules = _rules.where(_isAppOnly).toList();
    final title =
        widget.exclusions ? 'Исключаем приложения' : 'Роутинг приложения';
    return PopScope<VpnRoutingSettings>(
      canPop: _allowExit || !_changed,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_allowExit) _confirmDiscard();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(title)),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(widget.exclusions
                          ? 'В режиме TUN эти приложения подключаются вне VPN. Исключения имеют приоритет над правилами маршрутизации.'
                          : 'Правила приложений применяются в режиме TUN раньше правил конфигурации. Активный шаблон: ${_originalTemplate.name}.'),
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
                        for (final app in _excludedApps)
                          Card(
                              child: ListTile(
                            title: Text(app),
                            trailing: IconButton(
                              tooltip: 'Удалить приложение',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => setState(() {
                                _excludedApps.remove(app);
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
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => setState(() {
                                _rules.remove(rule);
                                _changed = true;
                              }),
                            ),
                          )),
                      if (widget.exclusions
                          ? _excludedApps.isEmpty
                          : appRules.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 16),
                          child: Text('Список пока пуст.'),
                        ),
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
                        onPressed: _save,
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
        appBar: AppBar(
            title: Text(widget.rule == null
                ? 'Добавить приложение'
                : 'Изменить приложение')),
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
                          value.length > 1024 ||
                          value.contains(RegExp(r'[\r\n\x00-\x1f]'))) {
                        return 'Укажите имя одного приложения.';
                      }
                      if (Platform.isAndroid &&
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
  late final Future<List<VpnApplication>> _apps = widget.loadApplications();
  String _query = '';

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Установленные приложения')),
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
                child: FutureBuilder<List<VpnApplication>>(
              future: _apps,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return const Center(
                      child: Text('Не удалось загрузить список приложений.'));
                }
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final apps = snapshot.data!
                    .where((app) =>
                        app.name.toLowerCase().contains(_query) ||
                        app.id.toLowerCase().contains(_query))
                    .toList();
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
