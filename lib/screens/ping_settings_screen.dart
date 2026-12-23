import 'package:flutter/material.dart';

import '../models/profile_ping_target.dart';
import '../widgets/settings_subpage_app_bar.dart';

class PingSettingsScreen extends StatefulWidget {
  const PingSettingsScreen({super.key, required this.target});
  final String target;

  @override
  State<PingSettingsScreen> createState() => _PingSettingsScreenState();
}

class _PingSettingsScreenState extends State<PingSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  late final _controller = TextEditingController(text: widget.target);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, normalizeHttpPingTarget(_controller.text)!);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: const SettingsSubpageAppBar(title: 'Ping'),
      body: SafeArea(
          top: false,
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: Form(
                  key: _formKey,
                  child: Column(children: [
                    Expanded(
                        child: ListView(
                            padding: const EdgeInsets.fromLTRB(16, 20, 16, 12),
                            children: [
                          Text('Адрес проверки HTTP',
                              style: theme.textTheme.titleMedium
                                  ?.copyWith(fontWeight: FontWeight.w700)),
                          const SizedBox(height: 8),
                          TextFormField(
                              controller: _controller,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              textInputAction: TextInputAction.done,
                              decoration: const InputDecoration(
                                  labelText: 'HTTP(S)-адрес',
                                  hintText: defaultHttpPingTarget),
                              validator: (value) => normalizeHttpPingTarget(
                                          value ?? '') ==
                                      null
                                  ? 'Укажите корректный HTTP(S)-адрес без логина и пароля.'
                                  : null,
                              onFieldSubmitted: (_) => _save()),
                          Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton(
                                  onPressed: () => setState(() =>
                                      _controller.text = defaultHttpPingTarget),
                                  child: const Text('По умолчанию'))),
                          const SizedBox(height: 8),
                          Text(
                              'HTTP проверяет доступность этого адреса через выбранный VPN-профиль. TCP и ICMP проверяют адрес самого VPN-сервера.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant)),
                        ])),
                    Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                        child: SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                                onPressed: _save,
                                child: const Text('Сохранить')))),
                  ])),
            ),
          )),
    );
  }
}
