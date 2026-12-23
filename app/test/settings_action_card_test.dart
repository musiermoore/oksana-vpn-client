import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/app_theme.dart';
import 'package:oksana_vpn_desktop/widgets/settings_action_card.dart';

void main() {
  for (final (name, theme) in [
    ('light', AppTheme.light),
    ('dark', AppTheme.dark)
  ]) {
    testWidgets(
        'settings action keeps rounded hover border and shadow in $name theme',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Scaffold(
            body: Center(
                child: SizedBox(
          width: 300,
          child: SettingsActionCard(
              child: ListTile(
            title: const Text('Настройка'),
            onTap: () {},
          )),
        ))),
      ));
      final card = find.byType(SettingsActionCard);
      final container =
          find.descendant(of: card, matching: find.byType(AnimatedContainer));
      BoxDecoration decoration() =>
          tester.widget<AnimatedContainer>(container).decoration!
              as BoxDecoration;
      final initialBorder = (decoration().border! as Border).top.color;
      expect(decoration().boxShadow, isEmpty);
      expect(decoration().borderRadius, BorderRadius.circular(18));
      expect(find.descendant(of: card, matching: find.byType(ClipRRect)),
          findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(card));
      await tester.pumpAndSettle();
      expect((decoration().border! as Border).top.color, isNot(initialBorder));
      expect(decoration().boxShadow, isNotEmpty);

      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect((decoration().border! as Border).top.color, initialBorder);
      expect(decoration().boxShadow, isEmpty);
      await mouse.removePointer();
    });
  }
}
