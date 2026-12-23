import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:zxing2/qrcode.dart';

/// Reads a QR code from a locally selected image. No upload or request.
class ProfileQrReader {
  const ProfileQrReader._();

  static const maxImageBytes = 10 * 1024 * 1024;
  static const _maxDimension = 2048;
  static const _maxOriginalPixels = 40 * 1024 * 1024;
  static const _notFound = FormatException('В изображении не найден QR-код.');

  static Future<String> read(Uint8List bytes) async {
    if (bytes.length > maxImageBytes) {
      throw const FormatException(
          'Изображение слишком большое (максимум 10 МБ).');
    }

    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final width = descriptor.width;
      final height = descriptor.height;
      if (width <= 0 || height <= 0 || width * height > _maxOriginalPixels) {
        throw _notFound;
      }
      final scale = math.min(1.0, _maxDimension / math.max(width, height));
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (width * scale).round()),
        targetHeight: math.max(1, (height * scale).round()),
      );
      image = (await codec.getNextFrame()).image;
      final pixelBytes =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (pixelBytes == null) throw _notFound;
      return await compute(_decodePixels, (
        width: image.width,
        height: image.height,
        pixels: pixelBytes.buffer
            .asUint8List(pixelBytes.offsetInBytes, pixelBytes.lengthInBytes),
      ));
    } catch (_) {
      throw _notFound;
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}

String _decodePixels(({int width, int height, Uint8List pixels}) input) {
  final argb = Int32List(input.width * input.height);
  for (var index = 0; index < argb.length; index++) {
    final offset = index * 4;
    final alpha = input.pixels[offset + 3];
    // Composite transparent pixels over white; QR backgrounds may be clear.
    int component(int value) => (value * alpha + 255 * (255 - alpha)) ~/ 255;
    final r = component(input.pixels[offset]);
    final g = component(input.pixels[offset + 1]);
    final b = component(input.pixels[offset + 2]);
    argb[index] = (r << 16) | (g << 8) | b;
  }
  final source = RGBLuminanceSource(input.width, input.height, argb);
  for (final candidate in [source, source.invert()]) {
    try {
      final result =
          QRCodeReader().decode(BinaryBitmap(HybridBinarizer(candidate)));
      if (result.text.trim().isNotEmpty) return result.text;
    } catch (_) {
      // Continue with the alternate polarity.
    }
  }
  throw const FormatException('В изображении не найден QR-код.');
}
