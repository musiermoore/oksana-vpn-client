import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/widgets/brand_header.dart';

void main() {
  for (final theme in [AppTheme.light, AppTheme.dark]) {
    for (final dpr in [1.0, 1.25, 1.5, 2.0]) {
      testWidgets(
          'brand dimensions and high-quality DPI sampling ${theme.brightness} $dpr',
          (tester) async {
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = Size(400 * dpr, 200 * dpr);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.runAsync(() async {
          await tester.pumpWidget(MaterialApp(
            theme: theme,
            home: const Scaffold(body: Center(child: BrandHeader())),
          ));
        });
        final logoFinder = find.descendant(
            of: find.byType(BrandLogo), matching: find.byType(Image));
        final wordFinder = find.descendant(
            of: find.byType(BrandWordmark), matching: find.byType(Image));
        final logo = tester.widget<Image>(logoFinder);
        final word = tester.widget<Image>(wordFinder);
        expect(logo.filterQuality, FilterQuality.low);
        expect(word.filterQuality, FilterQuality.low);
        expect(
            word.color,
            theme.brightness == Brightness.dark
                ? theme.colorScheme.primary
                : null);
        expect(word.colorBlendMode, BlendMode.srcIn);
        final context = tester.element(wordFinder);
        await tester.runAsync(() async {
          await Future.wait([
            precacheImage(logo.image, context),
            precacheImage(word.image, context),
          ]);
        });
        await tester.pumpAndSettle();
        expect(tester.getSize(logoFinder), const Size(32, 32));
        expect(tester.getSize(wordFinder).width, 150);
        expect(tester.getCenter(logoFinder).dy,
            closeTo(tester.getCenter(wordFinder).dy, 0.1));
        final raw = tester.widgetList<RawImage>(find.byType(RawImage)).toList();
        expect(raw.length, 2);
        expect(raw.every((image) => image.image != null), isTrue);
        expect(raw[0].image!.width, (32 * dpr * 2).ceil());
        expect(raw[1].image!.width, (150 * dpr * 2).ceil());
        // The small cached raster must retain transparent, opaque and
        // fractional alpha pixels, rather than a hard aliased silhouette.
        await tester.runAsync(() async {
          for (final widget in raw) {
            final data = (await widget.image!
                .toByteData(format: ui.ImageByteFormat.rawRgba))!;
            var transparent = false, opaque = false, fractional = false;
            for (var i = 3; i < data.lengthInBytes; i += 4) {
              final a = data.getUint8(i);
              transparent |= a == 0;
              opaque |= a == 255;
              fractional |= a > 0 && a < 255;
            }
            expect(transparent && opaque && fractional, isTrue);
          }
        });
        expect(tester.takeException(), isNull);
      });
    }
  }
}
