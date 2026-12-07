import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class GlassPanel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final BorderRadiusGeometry radius;
  final Color tint;
  final double blur;
  final bool glow;

  const GlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = const BorderRadius.all(Radius.circular(22)),
    this.tint = TivaColors.surface,
    this.blur = 18,
    this.glow = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: TivaColors.surface,
        borderRadius: radius,
        border: Border.all(
          color: Colors.white.withValues(alpha: .07),
        ),
      ),
      child: child,
    );
  }
}

class GlassIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;

  const GlassIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onTap,
      icon: Icon(icon, color: TivaColors.text),
    );
  }
}

class TivaBackdrop extends StatelessWidget {
  final Widget child;

  const TivaBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: TivaColors.background,
      child: child,
    );
  }
}
