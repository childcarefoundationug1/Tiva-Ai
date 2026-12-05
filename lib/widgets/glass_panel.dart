import 'dart:ui';
import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

/// Reusable translucent glass surface with a soft specular highlight.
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
    this.tint = const Color(0xFF202B5B),
    this.blur = 18,
    this.glow = false,
  });

  @override
  Widget build(BuildContext context) => ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: Container(
            padding: padding,
            decoration: BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: .17),
                  tint.withValues(alpha: .34),
                  const Color(0xFF101B43).withValues(alpha: .42),
                  Colors.white.withValues(alpha: .055),
                ],
                stops: const [0, .28, .72, 1],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: .23), width: 1.1),
              boxShadow: [
                BoxShadow(
                  color: (glow ? TivaColors.cyan : TivaColors.purple).withValues(alpha: .13),
                  blurRadius: glow ? 30 : 18,
                  spreadRadius: glow ? 1 : 0,
                ),
                const BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 9)),
              ],
            ),
            child: Stack(children: [
              Positioned(
                top: 0, left: 8, right: 8,
                child: Container(height: 1,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [
                      Colors.transparent,
                      Colors.white.withValues(alpha: .48),
                      Colors.white.withValues(alpha: .12),
                      Colors.transparent,
                    ]),
                  ),
                ),
              ),
              child,
            ]),
          ),
        ),
      );
}

class GlassIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  const GlassIconButton({super.key, required this.icon, required this.onTap, this.tooltip});

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tooltip ?? '',
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: GlassPanel(
              padding: const EdgeInsets.all(10),
              radius: const BorderRadius.all(Radius.circular(30)),
              blur: 14,
              child: Icon(icon, size: 19, color: TivaColors.text),
            ),
          ),
        ),
      );
}

class TivaBackdrop extends StatelessWidget {
  final Widget child;
  const TivaBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(-.9, -.9), radius: 1.25,
              colors: [Color(0xFF35206E), Color(0xFF111A43), TivaColors.background],
              stops: [0, .43, 1],
            ),
          ),
        ),
        Positioned(top: 120, right: -90, child: _GlowOrb(color: TivaColors.cyan.withValues(alpha: .15), size: 230)),
        Positioned(bottom: 90, left: -110, child: _GlowOrb(color: TivaColors.purple.withValues(alpha: .20), size: 260)),
        child,
      ]);
}

class _GlowOrb extends StatelessWidget {
  final Color color;
  final double size;
  const _GlowOrb({required this.color, required this.size});
  @override
  Widget build(BuildContext context) => IgnorePointer(child: ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: 55, sigmaY: 55),
        child: Container(width: size, height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color)),
      ));
}
