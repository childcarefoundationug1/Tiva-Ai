import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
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

  int get selectedDestination {
    if (index == 0) return 0;
    if (index == 1) return 1;
    if (index == 2) return 2;
    if (index == 3) return 3;
    return 4;
  }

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
      body: SafeArea(child: Column(children: [
        _TopBar(title: titles[index]),
        Expanded(child: IndexedStack(index: index, children: pages)),
      ])),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedDestination,
        onDestinationSelected: (value) => openPage(value == 4 ? 7 : value),
        backgroundColor: TivaColors.surface,
        indicatorColor: TivaColors.purple.withOpacity(.25),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_rounded), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.chat_bubble_outline_rounded), label: 'Chat'),
          NavigationDestination(icon: Icon(Icons.mic_none_rounded), label: 'Voice'),
          NavigationDestination(icon: Icon(Icons.sentiment_satisfied_alt_rounded), label: 'Fun'),
          NavigationDestination(icon: Icon(Icons.grid_view_rounded), label: 'More'),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final String title;
  const _TopBar({required this.title});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
    child: Row(children: [
      Container(width: 40, height: 40,
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(13),
          gradient: const LinearGradient(colors: [TivaColors.purple, TivaColors.cyan])),
        child: const Center(child: Text('T', style: TextStyle(fontSize: 25,
          fontWeight: FontWeight.w900, color: Colors.white)))),
      const SizedBox(width: 11),
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('TIVA AI', style: TextStyle(fontWeight: FontWeight.w800,
          letterSpacing: 1.2, fontSize: 16)),
        Text(title.toUpperCase(), style: const TextStyle(fontSize: 9,
          color: TivaColors.muted, letterSpacing: 1.3)),
      ]),
      const Spacer(),
      Container(padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(color: TivaColors.surface,
          borderRadius: BorderRadius.circular(20), border: Border.all(color: Colors.white10)),
        child: const Row(children: [
          Icon(Icons.circle, size: 7, color: TivaColors.cyan),
          SizedBox(width: 6),
          Text('Local app', style: TextStyle(fontSize: 11, color: TivaColors.muted)),
        ])),
    ]),
  );
}
