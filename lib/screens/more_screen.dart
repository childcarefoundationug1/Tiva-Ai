import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class MoreScreen extends StatelessWidget {
  final ValueChanged<int> onOpen;
  const MoreScreen({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
    children: [
      const Text('Your TIVA space', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
      const SizedBox(height: 7),
      const Text('Manage your personal space and explore more features.',
          style: TextStyle(color: TivaColors.muted, height: 1.45)),
      const SizedBox(height: 20),
      _MoreTile(icon: Icons.psychology_alt_rounded, title: 'Memory',
          subtitle: 'Review and manage notes saved on this device.',
          color: TivaColors.cyan, onTap: () => onOpen(4)),
      _MoreTile(icon: Icons.folder_open_rounded, title: 'Projects',
          subtitle: 'Your coding and creative workspace.',
          color: TivaColors.purple, onTap: () => onOpen(5)),
      _MoreTile(icon: Icons.settings_rounded, title: 'Settings',
          subtitle: 'Personalize your TIVA experience.',
          color: TivaColors.pink, onTap: () => onOpen(6)),
      const SizedBox(height: 18),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: TivaColors.surface,
            borderRadius: BorderRadius.circular(18), border: Border.all(color: Colors.white10)),
        child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.shield_outlined, color: TivaColors.cyan),
          SizedBox(width: 12),
          Expanded(child: Text(
            'Your chat history and memory notes are stored locally by the app. '
            'They are not encrypted or synced to an account in this development version.',
            style: TextStyle(color: TivaColors.muted, fontSize: 12, height: 1.5))),
        ]),
      ),
    ],
  );
}

class _MoreTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;
  const _MoreTile({required this.icon, required this.title, required this.subtitle,
    required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) => Card(
    color: TivaColors.surface,
    margin: const EdgeInsets.only(bottom: 11),
    child: ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      leading: Container(width: 44, height: 44,
        decoration: BoxDecoration(color: color.withOpacity(.13), borderRadius: BorderRadius.circular(14)),
        child: Icon(icon, color: color)),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: Padding(padding: const EdgeInsets.only(top: 4),
        child: Text(subtitle, style: const TextStyle(color: TivaColors.muted, fontSize: 11))),
      trailing: const Icon(Icons.chevron_right_rounded, color: TivaColors.muted),
      onTap: onTap,
    ),
  );
}
