import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/profile_import_parser.dart';
import '../services/profile_qr_reader.dart';

/// Fills the existing add-subscription field. Import remains a separate,
/// explicit action, so selecting a file or reading clipboard never connects.
class ProfileImportInputActions extends StatefulWidget {
  const ProfileImportInputActions({
    super.key,
    required this.controller,
    required this.enabled,
  });

  final TextEditingController controller;
  final bool enabled;

  @override
  State<ProfileImportInputActions> createState() =>
      _ProfileImportInputActionsState();
}

class _ProfileImportInputActionsState extends State<ProfileImportInputActions> {
  bool _busy = false;

  Future<void> _perform(Future<String?> Function() getInput) async {
    if (!widget.enabled || _busy) return;
    setState(() => _busy = true);
    try {
      final result = await getInput();
      if (!mounted || !widget.enabled || result == null) return;
      if (result.trim().isEmpty) {
        throw const FormatException('В выбранном источнике нет текста.');
      }
      if (result.length > ProfileImportParser.maxInputBytes ||
          utf8.encode(result).length > ProfileImportParser.maxInputBytes) {
        throw const FormatException(
            'Содержимое слишком большое (максимум 2 МБ).');
      }
      widget.controller.text = result.trim();
    } on FormatException catch (error) {
      if (mounted) _show(error.message.toString());
    } catch (_) {
      if (mounted) _show('Не удалось прочитать выбранный источник.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<String?> _paste() async {
    final clipboard = await Clipboard.getData(Clipboard.kTextPlain);
    if (clipboard?.text == null) {
      throw const FormatException('В буфере обмена нет текста.');
    }
    return clipboard!.text;
  }

  Future<String?> _readFile() async {
    final file = await openFile();
    if (file == null) return null;
    if (await file.length() > ProfileImportParser.maxInputBytes) {
      throw const FormatException('Файл слишком большой (максимум 2 МБ).');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > ProfileImportParser.maxInputBytes) {
      throw const FormatException('Файл слишком большой (максимум 2 МБ).');
    }
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const FormatException('Выберите текстовый файл или Xray JSON.');
    }
  }

  Future<String?> _readQr() async {
    final file = await openFile(acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Изображение QR-кода',
        extensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp', 'gif'],
        mimeTypes: ['image/*'],
        uniformTypeIdentifiers: ['public.image'],
      ),
    ]);
    if (file == null) return null;
    if (await file.length() > ProfileQrReader.maxImageBytes) {
      throw const FormatException(
          'Изображение слишком большое (максимум 10 МБ).');
    }
    return ProfileQrReader.read(await file.readAsBytes());
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled && !_busy;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        TextButton.icon(
          onPressed: enabled ? () => _perform(_paste) : null,
          icon: const Icon(Icons.content_paste_rounded, size: 18),
          label: const Text('Вставить'),
        ),
        TextButton.icon(
          onPressed: enabled ? () => _perform(_readFile) : null,
          icon: const Icon(Icons.folder_open_rounded, size: 18),
          label: const Text('Из файла'),
        ),
        TextButton.icon(
          onPressed: enabled ? () => _perform(_readQr) : null,
          icon: const Icon(Icons.qr_code_rounded, size: 18),
          label: const Text('QR-код'),
        ),
      ],
    );
  }
}
