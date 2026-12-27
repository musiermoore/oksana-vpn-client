import 'package:flutter/material.dart';

/// Shared visual treatment for settings detail screens.
class SettingsSubpageAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const SettingsSubpageAppBar({super.key, required this.title});
  final String title;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppBar(
      backgroundColor: theme.scaffoldBackgroundColor,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      title: Text(title,
          style: theme.textTheme.titleMedium
              ?.copyWith(fontSize: 18, fontWeight: FontWeight.w700)),
    );
  }
}

/// Routing screens use the page background and a single subtle divider.
class RoutingSubpageAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const RoutingSubpageAppBar({
    super.key,
    required this.title,
    this.actions,
  });

  final String title;
  final List<Widget>? actions;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight + 1);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AppBar(
      backgroundColor: theme.scaffoldBackgroundColor,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      bottom: PreferredSize(
        preferredSize: const Size.fromHeight(1),
        child: Divider(height: 1, thickness: 1, color: theme.dividerColor),
      ),
      centerTitle: false,
      leadingWidth: 48,
      titleSpacing: 0,
      title: Text(
        title,
        style: theme.textTheme.titleMedium
            ?.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
      ),
      actions: actions,
    );
  }
}
