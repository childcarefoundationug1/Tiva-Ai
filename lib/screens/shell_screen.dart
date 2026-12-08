import 'package:flutter/material.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';
import 'home_screen.dart';
import 'chat_screen.dart';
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

  void startNewChat() {
    openPage(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      chatKey.currentState?.startNewChat();
    });
  }

  void openHomeVoiceInput() {
    openPage(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      chatKey.currentState?.toggleListening();
    });
  }

  void openLiveVoice() {
    openPage(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      chatKey.currentState?.openLiveVoice();
    });
  }

  void showAttachmentInfo() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Attachments'),
        content: const Text(
          'File and image attachments are not available in this build yet.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void showUpgradeInfo() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('TIVA Upgrade'),
        content: const Text(
          'Upgrade plans and subscriptions have not been connected yet.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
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
                icon: Icons.home_outlined,
                label: 'Home',
                onTap: () {
                  Navigator.pop(context);
                  openPage(0);
                },
              ),
              _MenuEntry(
                icon: Icons.chat_outlined,
                label: 'Chat',
                onTap: () {
                  Navigator.pop(context);
                  openPage(1);
                },
              ),
              _MenuEntry(
                icon: Icons.graphic_eq_rounded,
                label: 'Voice',
                onTap: () {
                  Navigator.pop(context);
                  openLiveVoice();
                },
              ),
              _MenuEntry(
                icon: Icons.more_horiz_rounded,
                label: 'More',
                onTap: () {
                  Navigator.pop(context);
                  openPage(7);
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
        onAddAction: showAttachmentInfo,
        onVoiceInput: openHomeVoiceInput,
        onVoiceMode: openLiveVoice,
      ),
      ChatScreen(
        key: chatKey,
        onAddAction: showAttachmentInfo,
      ),
      const SizedBox.shrink(),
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
                onUpgrade: showUpgradeInfo,
                onNewChat: startNewChat,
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

    );
  }
}

class _TopBar extends StatelessWidget {
  final VoidCallback onMenu;
  final VoidCallback onUpgrade;
  final VoidCallback onNewChat;

  const _TopBar({
    required this.onMenu,
    required this.onUpgrade,
    required this.onNewChat,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 58,
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                onPressed: onMenu,
                icon: const Icon(Icons.menu_rounded),
                tooltip: 'Menu',
              ),
            ),
          ),
          Material(
            color: TivaColors.surface,
            borderRadius: BorderRadius.circular(22),
            child: InkWell(
              onTap: onUpgrade,
              borderRadius: BorderRadius.circular(22),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.auto_awesome_rounded,
                        size: 15, color: TivaColors.mint),
                    SizedBox(width: 6),
                    Text('Upgrade',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w800)),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                onPressed: onNewChat,
                icon: const Icon(Icons.edit_outlined),
                tooltip: 'New chat',
              ),
            ),
          ),
        ],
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
