import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';
import 'home_screen.dart';
import 'chat_screen.dart';
import 'voice_screen.dart';
import 'memory_screen.dart';
import 'more_screen.dart';
import 'settings_screen.dart';
import 'developer_screen.dart';

class ShellScreen extends StatefulWidget {
  const ShellScreen({super.key});

  @override
  State<ShellScreen> createState() => _ShellScreenState();
}

class _ShellScreenState extends State<ShellScreen> {
  int index = 0;

  final chatKey = GlobalKey<ChatScreenState>();
  final homeController = TextEditingController();

  static const titles = [
    'Home',
    'Chat',
    'Voice',
    '',
    'Memory',
    '',
    'Settings',
    'More',
    'Developer Studio',
  ];

  int get selectedDestination {
    if (index == 2) return 1;
    if (index == 7) return 2;
    return 0;
  }

  void openPage(int page) {
    setState(() => index = page);
  }

  void sendHomePrompt(String text) {
    if (text.trim().isEmpty) return;

    homeController.clear();
    openPage(1);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      chatKey.currentState?.submitPrompt(text);
    });
  }

  void showMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: TivaColors.surface,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'TIVA MENU',
                style: TextStyle(
                  color: TivaColors.mint,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: 14),
              _MenuEntry(
                icon: Icons.chat_outlined,
                label: 'Chat',
                onTap: () {
                  Navigator.pop(context);
                  openPage(1);
                },
              ),
              _MenuEntry(
                icon: Icons.psychology_alt_outlined,
                label: 'Memory',
                onTap: () {
                  Navigator.pop(context);
                  openPage(4);
                },
              ),
              _MenuEntry(
                icon: Icons.developer_mode_outlined,
                label: 'Developer Studio',
                onTap: () {
                  Navigator.pop(context);
                  openPage(8);
                },
              ),
              _MenuEntry(
                icon: Icons.settings_outlined,
                label: 'Settings',
                onTap: () {
                  Navigator.pop(context);
                  openPage(6);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    homeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      HomeScreen(
        controller: homeController,
        onSendPrompt: sendHomePrompt,
      ),
      ChatScreen(key: chatKey),
      const VoiceScreen(),
      const SizedBox.shrink(),
      const MemoryScreen(),
      const SizedBox.shrink(),
      const SettingsScreen(),
      MoreScreen(onOpen: openPage),
      const DeveloperScreen(),
    ];

    return Scaffold(
      backgroundColor: TivaColors.background,
      body: TivaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              _TopBar(
                onMenu: showMenu,
                onProfile: () => openPage(6),
              ),
              Expanded(
                child: IndexedStack(
                  index: index,
                  children: pages,
                ),
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(
            color: TivaColors.background,
            border: Border(
              top: BorderSide(color: Color(0xFF202020)),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
          child: Row(
            children: [
              _NavItem(
                icon: Icons.home_rounded,
                label: 'Home',
                selected: selectedDestination == 0,
                onTap: () => openPage(0),
              ),
              _NavItem(
                icon: Icons.graphic_eq_rounded,
                label: 'Voice',
                selected: selectedDestination == 1,
                onTap: () => openPage(2),
              ),
              _NavItem(
                icon: Icons.grid_view_rounded,
                label: 'More',
                selected: selectedDestination == 2,
                onTap: () => openPage(7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final VoidCallback onMenu;
  final VoidCallback onProfile;

  const _TopBar({
    required this.onMenu,
    required this.onProfile,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 58,
      child: Row(
        children: [
          IconButton(
            onPressed: onMenu,
            icon: const Icon(Icons.menu_rounded),
            tooltip: 'Menu',
          ),
          const Spacer(),
          const Text(
            'TIVA',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w900,
              letterSpacing: 3,
            ),
          ),
          const Spacer(),
          IconButton(
            onPressed: onProfile,
            icon: const Icon(Icons.account_circle_outlined),
            tooltip: 'Profile and settings',
          ),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 22,
                color: selected ? TivaColors.mint : TivaColors.muted,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                  color: selected ? TivaColors.mint : TivaColors.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MenuEntry extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MenuEntry({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      onTap: onTap,
      leading: Icon(icon, color: TivaColors.mint),
      title: Text(label),
      trailing: const Icon(
        Icons.chevron_right_rounded,
        color: TivaColors.muted,
      ),
    );
  }
}
