import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class MoreScreen extends StatelessWidget {
  final ValueChanged<int> onOpen;

  const MoreScreen({
    super.key,
    required this.onOpen,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 28),
      children: [
        const Text(
          'More',
          style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 7),
        const Text(
          'Your TIVA tools and personal space.',
          style: TextStyle(color: TivaColors.muted),
        ),
        const SizedBox(height: 25),
        _MoreTile(
          icon: Icons.chat_bubble_outline_rounded,
          title: 'Chat',
          subtitle: 'Start a conversation with TIVA.',
          onTap: () => onOpen(1),
        ),
        _MoreTile(
          icon: Icons.psychology_alt_rounded,
          title: 'Memory',
          subtitle: 'Review your saved memories.',
          onTap: () => onOpen(4),
        ),
        _MoreTile(
          icon: Icons.developer_mode_rounded,
          title: 'Developer Studio',
          subtitle: 'Inspect and maintain your project.',
          onTap: () => onOpen(8),
        ),
        _MoreTile(
          icon: Icons.settings_outlined,
          title: 'Settings',
          subtitle: 'Personalize your TIVA experience.',
          onTap: () => onOpen(6),
        ),
        const SizedBox(height: 20),
        const Text(
          'Your chat history and memory notes are stored locally by this app.',
          style: TextStyle(
            color: TivaColors.muted,
            fontSize: 11,
            height: 1.5,
          ),
        ),
      ],
    );
  }
}

class _MoreTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _MoreTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: TivaColors.surface,
        borderRadius: BorderRadius.circular(18),
        child: ListTile(
          onTap: onTap,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 5,
          ),
          leading: Icon(icon, color: TivaColors.mint),
          title: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            subtitle,
            style: const TextStyle(
              color: TivaColors.muted,
              fontSize: 11,
            ),
          ),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: TivaColors.muted,
          ),
        ),
      ),
    );
  }
}
