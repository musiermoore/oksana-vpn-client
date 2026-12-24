import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// Area-average the original artwork into a supersampled image per DPI.
// Premultiplied RGBA keeps the original alpha/gradient, independently of
// renderer minification and the theme's purple wordmark tint.
int _brandCacheWidth(BuildContext context, double width, int sourceWidth) =>
    (width * MediaQuery.devicePixelRatioOf(context) * 2)
        .ceil()
        .clamp(1, sourceWidth);

typedef _BrandPixels = ({
  Uint8List pixels,
  int width,
  int height,
  int targetWidth,
  int targetHeight,
});

// Exact area weights; integer coordinates in units of destination pixels.
// Keep premultiplied alpha throughout instead of averaging transparent RGB.
Uint8List _areaAverage(_BrandPixels data) {
  final out = Uint8List(data.targetWidth * data.targetHeight * 4);
  final sw = data.width;
  final sh = data.height;
  final dw = data.targetWidth;
  final dh = data.targetHeight;
  final area = sw * sh;
  for (var y = 0; y < dh; y++) {
    final top = y * sh;
    final bottom = top + sh;
    for (var x = 0; x < dw; x++) {
      final left = x * sw;
      final right = left + sw;
      var r = 0, g = 0, b = 0, a = 0;
      for (var sy = top ~/ dh; sy * dh < bottom; sy++) {
        final wy = math.min(bottom, (sy + 1) * dh) - math.max(top, sy * dh);
        for (var sx = left ~/ dw; sx * dw < right; sx++) {
          final wx = math.min(right, (sx + 1) * dw) - math.max(left, sx * dw);
          final weight = (wx * wy).toInt();
          final offset = (sy * sw + sx) * 4;
          r += data.pixels[offset] * weight;
          g += data.pixels[offset + 1] * weight;
          b += data.pixels[offset + 2] * weight;
          a += data.pixels[offset + 3] * weight;
        }
      }
      final offset = (y * dw + x) * 4;
      out[offset] = (r + area ~/ 2) ~/ area;
      out[offset + 1] = (g + area ~/ 2) ~/ area;
      out[offset + 2] = (b + area ~/ 2) ~/ area;
      out[offset + 3] = (a + area ~/ 2) ~/ area;
    }
  }
  return out;
}

typedef _BrandKey = ({AssetBundle bundle, String asset, int width});

class _BrandRaster extends ImageProvider<_BrandKey> {
  const _BrandRaster(this.asset, this.width);
  final String asset;
  final int width;

  @override
  Future<_BrandKey> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture((
        bundle: configuration.bundle ?? rootBundle,
        asset: asset,
        width: width,
      ));

  @override
  ImageStreamCompleter loadImage(_BrandKey key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(key, decode));

  Future<ImageInfo> _load(_BrandKey key, ImageDecoderCallback decode) async {
    final codec = await decode(await key.bundle.loadBuffer(key.asset));
    late ui.Image current;
    try {
      current = (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
    if (current.width <= key.width) return ImageInfo(image: current);
    try {
      final width = current.width;
      final height = current.height;
      final targetHeight = math.max(1, (height * key.width / width).round());
      final data = await current.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) throw StateError('Brand image decoding failed');
      final pixels = await compute(_areaAverage, (
        pixels: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        width: width,
        height: height,
        targetWidth: key.width,
        targetHeight: targetHeight,
      ));
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(pixels, key.width, targetHeight,
          ui.PixelFormat.rgba8888, completer.complete);
      return ImageInfo(image: await completer.future);
    } finally {
      current.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _BrandRaster && asset == other.asset && width == other.width;

  @override
  int get hashCode => Object.hash(asset, width);
}

class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Image(
        image: _BrandRaster('assets/brand/oksana-logo.png',
            _brandCacheWidth(context, size, 1024)),
        width: size,
        height: size,
        filterQuality: FilterQuality.low,
        fit: BoxFit.contain,
      );
}

class BrandWordmark extends StatelessWidget {
  const BrandWordmark({super.key, this.width = 130});

  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Image(
      image: _BrandRaster('assets/brand/oksana-vpn-wordmark.png',
          _brandCacheWidth(context, width, 3882)),
      width: width,
      height: width * 550 / 3882,
      filterQuality: FilterQuality.low,
      fit: BoxFit.contain,
      semanticLabel: 'Oksana VPN',
      color: theme.brightness == Brightness.dark
          ? theme.colorScheme.primary
          : null,
      colorBlendMode: BlendMode.srcIn,
    );
  }
}

class BrandHeader extends StatelessWidget {
  const BrandHeader({
    super.key,
    this.description,
  });

  final String? description;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const BrandLogo(size: 32),
        const SizedBox(width: 10),
        Flexible(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const BrandWordmark(width: 150),
              if (description != null) ...[
                const SizedBox(height: 4),
                Text(
                  description!,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
