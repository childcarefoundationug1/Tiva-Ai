import 'package:flutter/material.dart';

import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class FeatureScreen extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData icon;
  const FeatureScreen({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: GlassPanel(
        padding: const EdgeInsets.all(24),
        radius: BorderRadius.circular(26),
        glow: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 82,
              height: 82,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(26),
                color: TivaColors.purple.withValues(alpha: .16),
                border: Border.all(
                  color: TivaColors.purple.withValues(alpha: .35),
                ),
              ),
              child: Icon(icon, size: 38, color: TivaColors.cyan),
            ),
            const SizedBox(height: 20),
            Text(
              title,
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: TivaColors.muted, height: 1.6),
            ),
            const SizedBox(height: 18),
            const Chip(
              avatar: Icon(Icons.construction_rounded, size: 16),
              label: Text('Planned development stage'),
            ),
          ],
        ),
      ),
    ),
  );
}
