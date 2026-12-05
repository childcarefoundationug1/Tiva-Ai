import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';
import 'home_screen.dart';
import 'chat_screen.dart';
import 'feature_screen.dart';
import 'memory_screen.dart';
import 'more_screen.dart';
import 'settings_screen.dart';

class ShellScreen extends StatefulWidget {
  const ShellScreen({super.key});
  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> {
  int index = 0;
  static const titles = ['Home', 'Chat', 'Voice', 'Jokes & Fun', 'Memory', 'Projects', 'Settings', 'More'];
  int get selectedDestination => index == 0 ? 0 : index == 1 ? 1 : index == 2 ? 2 : index == 3 ? 3 : 4;
  void openPage(int page) => setState(() => index = page);

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      HomeScreen(onOpen: openPage),
      const ChatScreen(),
      const FeatureScreen(title: 'Voice', subtitle: 'Open Chat and turn on voice conversation to speak with TIVA and hear spoken replies. Voice services depend on Android speech recognition and text-to-speech support.', icon: Icons.graphic_eq_rounded),
      const FeatureScreen(title: 'Jokes & Fun', subtitle: 'Open Chat and select Jokes & Fun mode for AI-generated humour. A working local AI backend is required.', icon: Icons.sentiment_very_satisfied_rounded),
      const MemoryScreen(),
      const FeatureScreen(title: 'Projects', subtitle: 'Your coding and creative project workspace is planned for a later stage.', icon: Icons.folder_open_rounded),
      const SettingsScreen(),
      MoreScreen(onOpen: openPage),
    ];

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: TivaBackdrop(child: SafeArea(child: Column(children: [
        _TopBar(title: titles[index]),
        Expanded(child: IndexedStack(index: index, children: pages)),
      ]))),
      bottomNavigationBar: SafeArea(top: false, child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 5, 12, 9),
        child: GlassPanel(padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 7),
          radius: BorderRadius.circular(25), blur: 22, glow: true,
          child: Row(children: [
            _NavItem(icon: Icons.home_rounded, label: 'Home', selected: selectedDestination == 0, onTap: () => openPage(0)),
            _NavItem(icon: Icons.chat_bubble_outline_rounded, label: 'Chat', selected: selectedDestination == 1, onTap: () => openPage(1)),
            _NavItem(icon: Icons.mic_none_rounded, label: 'Voice', selected: selectedDestination == 2, onTap: () => openPage(2)),
            _NavItem(icon: Icons.sentiment_satisfied_alt_rounded, label: 'Fun', selected: selectedDestination == 3, onTap: () => openPage(3)),
            _NavItem(icon: Icons.grid_view_rounded, label: 'More', selected: selectedDestination == 4, onTap: () => openPage(7)),
          ]),
        ),
      )),
    );
  }
}

class _TopBar extends StatelessWidget {
  final String title;
  const _TopBar({required this.title});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(17, 10, 17, 8),
    child: GlassPanel(padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      radius: BorderRadius.circular(22), blur: 18,
      child: Row(children: [
        Container(width: 40, height: 40, decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [TivaColors.purple, Color(0xFF456DFF), TivaColors.cyan]),
          boxShadow: [BoxShadow(color: TivaColors.purple.withValues(alpha: .38), blurRadius: 15)]),
          child: const Center(child: Icon(Icons.auto_awesome_rounded, color: Colors.white, size: 23))),
        const SizedBox(width: 11),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('TIVA AI', style: TextStyle(fontWeight: FontWeight.w900, letterSpacing: 1.4, fontSize: 16)),
          Text(title.toUpperCase(), style: const TextStyle(fontSize: 9, color: TivaColors.muted, letterSpacing: 1.5)),
        ])),
        Container(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: .07), borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withValues(alpha: .14))),
          child: const Row(children: [Icon(Icons.circle, size: 7, color: TivaColors.cyan), SizedBox(width: 6),
            Text('Local app', style: TextStyle(fontSize: 10, color: TivaColors.muted))])),
      ]),
    ),
  );
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _NavItem({required this.icon, required this.label, required this.selected, required this.onTap});
  @override
  Widget build(BuildContext context) => Expanded(child: InkWell(
    borderRadius: BorderRadius.circular(17), onTap: onTap,
    child: AnimatedContainer(duration: const Duration(milliseconds: 220), curve: Curves.easeOut,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(17),
        gradient: selected ? LinearGradient(colors: [TivaColors.purple.withValues(alpha: .36), TivaColors.cyan.withValues(alpha: .12)]) : null,
        border: selected ? Border.all(color: TivaColors.cyan.withValues(alpha: .25)) : null,
        boxShadow: selected ? [BoxShadow(color: TivaColors.purple.withValues(alpha: .16), blurRadius: 14)] : null),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 21, color: selected ? TivaColors.cyan : TivaColors.muted),
        const SizedBox(height: 4), Text(label, style: TextStyle(fontSize: 9, fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
          color: selected ? TivaColors.text : TivaColors.muted)),
      ]),
    ),
  ));
}
