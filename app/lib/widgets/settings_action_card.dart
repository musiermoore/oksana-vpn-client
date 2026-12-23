import 'package:flutter/material.dart';

/// A rounded settings action whose hover treatment follows the card outline.
class SettingsActionCard extends StatefulWidget {
  const SettingsActionCard({
    super.key,
    required this.child,
    this.enabled = true,
    this.selected = false,
  });

  final Widget child;
  final bool enabled;
  final bool selected;

  @override
  State<SettingsActionCard> createState() => _SettingsActionCardState();
}

class _SettingsActionCardState extends State<SettingsActionCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final active = widget.enabled && _hovered;
    const radius = BorderRadius.all(Radius.circular(18));
    return MouseRegion(
      cursor:
          widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOut,
        margin: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: widget.selected
              ? colors.primary.withValues(alpha: 0.08)
              : theme.cardTheme.color ?? colors.surface,
          borderRadius: radius,
          border: Border.all(
            color: active
                ? colors.primary.withValues(alpha: 0.65)
                : widget.selected
                    ? colors.primary
                    : colors.outline,
            width: widget.selected ? 2 : 1,
          ),
          boxShadow: active
              ? [
                  BoxShadow(
                    color: colors.primary.withValues(alpha: 0.14),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  )
                ]
              : const [],
        ),
        child: ClipRRect(
          borderRadius: radius,
          child: Material(
            type: MaterialType.transparency,
            child: Theme(
              data: theme.copyWith(
                  hoverColor: colors.primary.withValues(alpha: 0.05)),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
