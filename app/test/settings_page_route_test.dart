import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oksana_vpn_desktop/screens/settings_page_route.dart';

void main() {
  const lightFlag = bool.fromEnvironment('OKSANA_LIGHT_ANDROID_PAGES');
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.iOS,
  ]) {
    testWidgets('lightweight transition only affects Android $platform',
        (tester) async {
      late BuildContext routeContext;
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        home: Builder(builder: (context) {
          routeContext = context;
          return const Scaffold();
        }),
      ));
      final route = settingsPageRoute<String>(routeContext,
          builder: (_) => const Scaffold());
      if (platform == TargetPlatform.android && lightFlag) {
        expect(route.transitionDuration, const Duration(milliseconds: 220));
        expect(route.delegatedTransition, isNull);
      } else {
        expect(route.runtimeType, MaterialPageRoute<String>);
      }
      route.dispose();
    });
  }
  for (final reduce in [true, false]) {
    testWidgets('Android editor back, dark theme and reduced motion $reduce',
        (tester) async {
      final result = ValueNotifier<String?>('pending');
      addTearDown(result.dispose);
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark().copyWith(platform: TargetPlatform.android),
        builder: (_, child) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduce),
          child: child!,
        ),
        home: Builder(
            builder: (context) => Scaffold(
                  body: TextButton(
                    child: const Text('Open'),
                    onPressed: () async {
                      final route = settingsPageRoute<String>(context,
                          builder: (_) => Scaffold(
                                appBar: AppBar(),
                                body: const TextField(autofocus: true),
                              ));
                      if (reduce) {
                        expect(route.delegatedTransition, isNull);
                        expect(route.transitionDuration, Duration.zero);
                      }
                      result.value = await Navigator.of(context).push(route);
                    },
                  ),
                )),
      ));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
      expect(result.value, isNull);
    });
  }
}
