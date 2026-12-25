import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/widgets/platform_emoji.dart';

void main() {
  testWidgets('Kazakhstan renders the painted flag instead of the fallback',
      (tester) async {
    expect(countryCodeFromFlagEmoji('🇰🇿'), 'KZ');
    final leadingFlag = find.byKey(const Key('kz-flag'));
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            PlatformEmoji(
              key: Key('kz-flag'),
              value: '🇰🇿',
              size: 20,
            ),
            PlatformEmojiText(
              value: 'Алматы 🇰🇿',
              style: TextStyle(fontSize: 14),
            ),
          ],
        ),
      ),
    ));
    expect(find.byIcon(Icons.flag_rounded), findsNothing);
    expect(
        find.byWidgetPredicate(
            (widget) => widget is PlatformEmoji && widget.value == '🇰🇿'),
        findsNWidgets(2));
    final drawing = tester.widget<CustomPaint>(
        find.descendant(of: leadingFlag, matching: find.byType(CustomPaint)));
    expect(drawing.size, const Size(30, 20));

    // Paint the same vector at higher resolution: validate the cyan field,
    // golden ornament, sun and eagle instead of merely checking widget type.
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      drawing.painter!.paint(Canvas(recorder), const Size(150, 100));
      final picture = recorder.endRecording();
      final image = await picture.toImage(150, 100);
      try {
        final pixels =
            (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        int rgba(int x, int y) => pixels.getUint32((y * 150 + x) * 4);
        expect(rgba(135, 15), 0x00abc2ff);
        expect(rgba(90, 33), 0xffec2dff);
        expect(rgba(16, 8), 0xffec2dff);
        expect(rgba(90, 65), 0xffec2dff);
      } finally {
        image.dispose();
        picture.dispose();
      }
    });
  });

  testWidgets('unsupported flags keep their existing fallback', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: PlatformEmoji(value: '🇦🇶', size: 20),
    ));
    expect(find.byIcon(Icons.flag_rounded), findsOneWidget);
  });
}
