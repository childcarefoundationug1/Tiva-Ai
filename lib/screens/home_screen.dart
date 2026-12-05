import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';

class HomeScreen extends StatelessWidget {
  final ValueChanged<int> onOpen;
  const HomeScreen({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
      children: [
        const Text('GOOD TO SEE YOU ✨', style: TextStyle(color: TivaColors.cyan, letterSpacing: 2, fontSize: 10, fontWeight: FontWeight.w700)),
        const SizedBox(height: 10),
        const Text("Hey, I'm Tiva.", style: TextStyle(fontSize: 32, height: 1.1, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        const Text('Your AI companion for conversations, ideas and everyday creativity.', style: TextStyle(color: TivaColors.muted, height: 1.5, fontSize: 14)),
        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(28),
            gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF38236E), Color(0xFF172B4B), Color(0xFF11182C)]),
            border: Border.all(color: TivaColors.cyan.withOpacity(.25)),
            boxShadow: [BoxShadow(color: TivaColors.purple.withOpacity(.18), blurRadius: 28, spreadRadius: 1)],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(width: 62, height: 62, decoration: BoxDecoration(shape: BoxShape.circle, color: Colors.white.withOpacity(.09), border: Border.all(color: TivaColors.cyan.withOpacity(.5))), child: const Icon(Icons.auto_awesome_rounded, color: TivaColors.cyan, size: 32)),
              const SizedBox(width: 14),
              const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('TIVA', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 2)),
                Text('Curious. Helpful. Yours.', style: TextStyle(color: Color(0xFFD5D2F5), fontSize: 12)),
              ])),
            ]),
            const SizedBox(height: 20),
            const Text('What shall we explore today?', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
            const SizedBox(height: 7),
            const Text('Start a conversation and bring your ideas to life.', style: TextStyle(color: Color(0xFFC1C2D8), fontSize: 12, height: 1.5)),
            const SizedBox(height: 18),
            SizedBox(width: double.infinity, child: FilledButton.icon(
              onPressed: () => onOpen(1),
              icon: const Icon(Icons.chat_rounded),
              label: const Text('Chat with Tiva'),
              style: FilledButton.styleFrom(backgroundColor: TivaColors.purple, foregroundColor: Colors.white, padding: const EdgeInsets.symmetric(vertical: 14)),
            )),
          ]),
        ),
        const SizedBox(height: 26),
        const Text('EXPLORE TIVA', style: TextStyle(fontSize: 11, letterSpacing: 1.8, fontWeight: FontWeight.w800, color: TivaColors.muted)),
        const SizedBox(height: 13),
        GridView.count(
          crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
          crossAxisSpacing: 12, mainAxisSpacing: 12, childAspectRatio: 1.35,
          children: [
            _Tile(icon: Icons.chat_bubble_rounded, title: 'Smart Chat', subtitle: 'Talk naturally', color: TivaColors.purple, onTap: () => onOpen(1)),
            _Tile(icon: Icons.graphic_eq_rounded, title: 'Voice', subtitle: 'Speak with Tiva', color: TivaColors.cyan, onTap: () => onOpen(2)),
            _Tile(icon: Icons.mood_rounded, title: 'Jokes & Fun', subtitle: 'A little laughter', color: TivaColors.pink, onTap: () => onOpen(3)),
            _Tile(icon: Icons.psychology_alt_rounded, title: 'Memory', subtitle: 'Personal space', color: const Color(0xFFB69BFF), onTap: () => onOpen(4)),
            _Tile(icon: Icons.code_rounded, title: 'Projects', subtitle: 'Build and create', color: TivaColors.cyan, onTap: () => onOpen(5)),
            _Tile(icon: Icons.settings_rounded, title: 'Settings', subtitle: 'Make it yours', color: TivaColors.pink, onTap: () => onOpen(6)),
          ],
        ),
        const SizedBox(height: 18),
        const Text('TIVA is being built in stages. Chat and voice features require a configured AI backend and supported Android speech services.', style: TextStyle(color: TivaColors.muted, fontSize: 11, height: 1.5)),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  final IconData icon; final String title; final String subtitle; final Color color; final VoidCallback onTap;
  const _Tile({required this.icon, required this.title, required this.subtitle, required this.color, required this.onTap});
  @override
  Widget build(BuildContext context) => Material(
    color: TivaColors.surface,
    borderRadius: BorderRadius.circular(20),
    child: InkWell(
      borderRadius: BorderRadius.circular(20), onTap: onTap,
      child: Padding(padding: const EdgeInsets.all(15), child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(icon, color: color, size: 25), const SizedBox(height: 10),
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 3), Text(subtitle, style: const TextStyle(color: TivaColors.muted, fontSize: 10)),
      ])),
    ),
  );
}
