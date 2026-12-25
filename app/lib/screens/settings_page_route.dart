import 'package:flutter/material.dart';

/// Limit the optional slide to Settings and its application editor. Other
/// platforms and Android's default transitions retain the Material behavior.
MaterialPageRoute<T> settingsPageRoute<T>(BuildContext context,
    {required WidgetBuilder builder}) {
  const lightweight = bool.fromEnvironment('OKSANA_LIGHT_ANDROID_PAGES');
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  if (Theme.of(context).platform == TargetPlatform.android &&
      (lightweight || reduceMotion)) {
    return _LightSettingsRoute<T>(builder: builder, reduceMotion: reduceMotion);
  }
  return MaterialPageRoute<T>(builder: builder);
}

class _LightSettingsRoute<T> extends MaterialPageRoute<T> {
  _LightSettingsRoute({required super.builder, required this.reduceMotion});

  final bool reduceMotion;

  @override
  Duration get transitionDuration =>
      reduceMotion ? Duration.zero : const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => transitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition => null;

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    if (popGestureInProgress) {
      return super
          .buildTransitions(context, animation, secondaryAnimation, child);
    }
    return SlideTransition(
      position: Tween(begin: const Offset(0.08, 0), end: Offset.zero)
          .animate(animation),
      child: child,
    );
  }
}
