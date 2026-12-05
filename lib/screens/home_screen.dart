import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class HomeScreen extends StatelessWidget {
  final ValueChanged<int> onOpen;
  const HomeScreen({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(18, 14, 18, 25),
    children: [
      const Text('SMART  •  FRIENDLY  •  ALWAYS HERE', style: TextStyle(color: TivaColors.cyan, letterSpacing: 1.7, fontSize: 9, fontWeight: FontWeight.w800)),
      const SizedBox(height: 11),
      const Text("Hey, I'm Tiva.", style: TextStyle(fontSize: 31, height: 1.08, fontWeight: FontWeight.w900)),
      const SizedBox(height: 7),
      const Text('Your AI companion for conversations, ideas and everyday creativity.', style: TextStyle(color: TivaColors.muted, height: 1.5, fontSize: 13)),
      const SizedBox(height: 21),
      GlassPanel(padding: const EdgeInsets.all(21), radius: BorderRadius.circular(29), blur: 23, glow: true,
        tint: const Color(0xFF49328E),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 58, height: 58, decoration: BoxDecoration(shape: BoxShape.circle,
              gradient: const LinearGradient(colors: [TivaColors.purple, Color(0xFF276DCE), TivaColors.cyan]),
              boxShadow: [BoxShadow(color: TivaColors.cyan.withValues(alpha: .28), blurRadius: 18)],
              border: Border.all(color: Colors.white.withValues(alpha: .45))),
              child: const Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 29)),
            const SizedBox(width: 13),
            const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('TIVA', style: TextStyle(fontSize: 23, fontWeight: FontWeight.w900, letterSpacing: 2.2)),
              Text('Curious. Helpful. Yours.', style: TextStyle(color: Color(0xFFD5E9FF), fontSize: 11)),
            ])),
            const Icon(Icons.blur_on_rounded, color: Colors.white54, size: 28),
          ]),
          const SizedBox(height: 22),
          const Text('What shall we do today?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
          const SizedBox(height: 7),
          const Text('Pick up where you left off or start a brand-new conversation.', style: TextStyle(color: Color(0xFFD0D7F4), fontSize: 12, height: 1.5)),
          const SizedBox(height: 17),
          SizedBox(width: double.infinity, child: FilledButton.icon(
            onPressed: () => onOpen(1), icon: const Icon(Icons.chat_rounded), label: const Text('Chat with Tiva'),
            style: FilledButton.styleFrom(backgroundColor: TivaColors.purple, foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(17))),
          )),
        ]),
      ),
      const SizedBox(height: 24),
      const Text('EXPLORE TIVA', style: TextStyle(fontSize: 10, letterSpacing: 1.8, fontWeight: FontWeight.w900, color: TivaColors.muted)),
      const SizedBox(height: 12),
      GridView.count(crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        crossAxisSpacing: 11, mainAxisSpacing: 11, childAspectRatio: 1.38,
        children: [
          _Tile(icon: Icons.chat_bubble_rounded, title: 'Smart Chat', subtitle: 'Talk naturally', color: TivaColors.purple, onTap: () => onOpen(1)),
          _Tile(icon: Icons.graphic_eq_rounded, title: 'Voice', subtitle: 'Speak with Tiva', color: TivaColors.cyan, onTap: () => onOpen(2)),
          _Tile(icon: Icons.mood_rounded, title: 'Jokes & Fun', subtitle: 'A little laughter', color: TivaColors.pink, onTap: () => onOpen(3)),
          _Tile(icon: Icons.psychology_alt_rounded, title: 'Memory', subtitle: 'Your personal space', color: const Color(0xFFB69BFF), onTap: () => onOpen(4)),
          _Tile(icon: Icons.code_rounded, title: 'Projects', subtitle: 'Build and create', color: TivaColors.cyan, onTap: () => onOpen(5)),
          _Tile(icon: Icons.settings_rounded, title: 'Settings', subtitle: 'Make it yours', color: TivaColors.pink, onTap: () => onOpen(6)),
        ]),
      const SizedBox(height: 16),
      const Text('Your conversations stay on this device. Connect a supported AI backend to use live responses.', style: TextStyle(color: TivaColors.muted, fontSize: 10, height: 1.5)),
    ],
  );
}

class _Tile extends StatelessWidget {
  final IconData icon; final String title; final String subtitle; final Color color; final VoidCallback onTap;
  const _Tile({required this.icon, required this.title, required this.subtitle, required this.color, required this.onTap});
  @override
  Widget build(BuildContext context) => InkWell(borderRadius: BorderRadius.circular(21), onTap: onTap,
    child: GlassPanel(padding: const EdgeInsets.all(14), radius: BorderRadius.circular(21), blur: 16,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, color: color, size: 24), const SizedBox(height: 9),
        Text(title, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
        const SizedBox(height: 3), Text(subtitle, style: const TextStyle(color: TivaColors.muted, fontSize: 9)),
      ])),
  );
}
