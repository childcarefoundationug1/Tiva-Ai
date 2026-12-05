import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class MoreScreen extends StatelessWidget {
  final ValueChanged<int> onOpen;
  const MoreScreen({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
    children: [
      const Text('Your TIVA space', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
      const SizedBox(height: 7),
      const Text('Manage your personal space and explore more features.', style: TextStyle(color: TivaColors.muted, height: 1.45)),
      const SizedBox(height: 20),
      _MoreTile(icon: Icons.psychology_alt_rounded, title: 'Memory', subtitle: 'Review and manage notes saved on this device.', color: TivaColors.cyan, onTap: () => onOpen(4)),
      _MoreTile(icon: Icons.folder_open_rounded, title: 'Projects', subtitle: 'Your coding and creative workspace.', color: TivaColors.purple, onTap: () => onOpen(5)),
      _MoreTile(icon: Icons.developer_mode_rounded, title: 'Developer Studio', subtitle: 'Diagnose errors, inspect builds and maintain your project.', color: TivaColors.cyan, onTap: () => onOpen(8)),
      _MoreTile(icon: Icons.settings_rounded, title: 'Settings', subtitle: 'Personalize your TIVA experience.', color: TivaColors.pink, onTap: () => onOpen(6)),
      const SizedBox(height: 12),
      GlassPanel(padding: const EdgeInsets.all(16), radius: BorderRadius.circular(18), child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.shield_outlined, color: TivaColors.cyan), SizedBox(width: 12),
        Expanded(child: Text('Your chat history and memory notes are stored locally by the app. They are not encrypted or synced to an account in this development version.', style: TextStyle(color: TivaColors.muted, fontSize: 12, height: 1.5))),
      ])),
    ],
  );
}

class _MoreTile extends StatelessWidget {
  final IconData icon; final String title; final String subtitle; final Color color; final VoidCallback onTap;
  const _MoreTile({required this.icon, required this.title, required this.subtitle, required this.color, required this.onTap});
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 10), child: InkWell(
    borderRadius: BorderRadius.circular(19), onTap: onTap,
    child: GlassPanel(padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10), radius: BorderRadius.circular(19), child: Row(children: [
      Container(width: 43, height: 43, decoration: BoxDecoration(color: color.withValues(alpha: .15), borderRadius: BorderRadius.circular(14)), child: Icon(icon, color: color)),
      const SizedBox(width: 12), Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800)), const SizedBox(height: 4),
        Text(subtitle, style: const TextStyle(color: TivaColors.muted, fontSize: 10)),
      ])), const Icon(Icons.chevron_right_rounded, color: TivaColors.muted),
    ])),
  ));
}
