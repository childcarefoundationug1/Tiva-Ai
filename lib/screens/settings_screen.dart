import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:app_settings/app_settings.dart';
import '../services/tiva_notification_service.dart';
import '../services/local_store.dart';
import '../theme/tiva_theme.dart';
import '../widgets/glass_panel.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with WidgetsBindingObserver {
  static const _nameKey = 'tiva_display_name_v1';
  static const _hapticsKey = 'tiva_haptics_v1';
  static const _voiceKey = 'tiva_voice_replies_v1';
  final nameController = TextEditingController();
  bool haptics = true;
  bool voiceReplies = false;
  bool notificationsEnabled = false;
  bool notificationPermissionGranted = false;
  bool notificationBusy = false;
  bool loading = true;
  final store = LocalStore();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    nameController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final permission = await TivaNotificationService.instance.isPermissionGranted();
    final enabled = await TivaNotificationService.instance.isEnabled();
    if (!mounted) return;
    setState(() {
      nameController.text = prefs.getString(_nameKey) ?? '';
      haptics = prefs.getBool(_hapticsKey) ?? true;
      voiceReplies = prefs.getBool(_voiceKey) ?? false;
      notificationPermissionGranted = permission;
      notificationsEnabled = enabled;
      loading = false;
    });
  }

  Future<void> _saveName() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_nameKey, nameController.text.trim());
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Display name saved on this device.')));
  }

  Future<void> _setHaptics(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_hapticsKey, value);
    if (mounted) setState(() => haptics = value);
  }

  Future<void> _setVoice(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_voiceKey, value);
    if (mounted) setState(() => voiceReplies = value);
  }

  Future<void> _setNotifications(bool value) async {
    if (notificationBusy) return;

    if (!value) {
      await TivaNotificationService.instance.disableNotifications();
      if (!mounted) return;
      setState(() => notificationsEnabled = false);
      return;
    }

    setState(() => notificationBusy = true);

    bool granted = false;
    try {
      granted =
          await TivaNotificationService.instance.enableNotifications();
    } catch (_) {
      granted = false;
    }

    if (!mounted) return;

    setState(() {
      notificationBusy = false;
      notificationPermissionGranted = granted;
      notificationsEnabled = granted;
    });

    if (!granted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Notifications are blocked. You can enable them in Android settings.',
          ),
        ),
      );
    }
  }

  Future<void> _refreshNotificationPermission() async {
    final permission =
        await TivaNotificationService.instance.isPermissionGranted();
    final enabled = await TivaNotificationService.instance.isEnabled();

    if (!mounted) return;

    setState(() {
      notificationPermissionGranted = permission;
      notificationsEnabled = enabled;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshNotificationPermission();
    }
  }

  Future<void> _openNotificationSettings() async {
    try {
      await AppSettings.openAppSettings(
        type: AppSettingsType.notification,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unable to open Android notification settings.'),
        ),
      );
    }
  }

  Future<void> _clearLocalData() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: TivaColors.surface,
        title: const Text('Clear local TIVA data?'),
        content: const Text('This deletes the saved chat history and memory notes on this device. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('Delete local data')),
        ],
      ),
    );
    if (confirmed != true) return;
    await store.clearConversations();
    await store.clearMemories();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Local chat history and memory notes cleared.')));
  }

  Future<void> _signOut() async {
    try {
      await FirebaseAuth.instance.signOut();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Unable to sign out. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 12, 18, 28),
      children: [
        const Text('Settings', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
        const SizedBox(height: 6),
        const Text('Personalize how TIVA works on this device.',
            style: TextStyle(color: TivaColors.muted)),
        const SizedBox(height: 22),
        const Text('ACCOUNT', style: TextStyle(
            color: TivaColors.cyan,
            letterSpacing: 1.4,
            fontSize: 10,
            fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        StreamBuilder<User?>(
          stream: FirebaseAuth.instance.authStateChanges(),
          builder: (context, snapshot) {
            final user = snapshot.data ?? FirebaseAuth.instance.currentUser;

            return GlassPanel(
              padding: EdgeInsets.zero,
              child: Column(
                children: [
                  ListTile(
                    leading: const Icon(
                      Icons.account_circle_outlined,
                      color: TivaColors.mint,
                    ),
                    title: Text(user?.email ?? 'TIVA account'),
                    subtitle: Text(
                      user == null ? 'Not signed in' : 'Account active',
                      style: const TextStyle(color: TivaColors.muted),
                    ),
                  ),
                  if (user != null)
                    ListTile(
                      leading: const Icon(
                        Icons.logout_rounded,
                        color: Colors.redAccent,
                      ),
                      title: const Text('Sign out'),
                      onTap: _signOut,
                    ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 22),
        const Text('PERSONALIZATION', style: TextStyle(color: TivaColors.cyan,
            letterSpacing: 1.4, fontSize: 10, fontWeight: FontWeight.w800)),
        const SizedBox(height: 10),
        TextField(controller: nameController,
          decoration: InputDecoration(labelText: 'Your display name',
            hintText: 'What should TIVA call you?',
            suffixIcon: IconButton(icon: const Icon(Icons.save_outlined), onPressed: _saveName))),
        const SizedBox(height: 8),
        const Text('This name is stored locally. It is not yet automatically added to AI prompts.',
            style: TextStyle(color: TivaColors.muted, fontSize: 11)),
        const SizedBox(height: 22),
        const Text('APP EXPERIENCE', style: TextStyle(color: TivaColors.cyan,
            letterSpacing: 1.4, fontSize: 10, fontWeight: FontWeight.w800)),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Haptic feedback'),
          subtitle: const Text('Preference saved; haptic actions will be wired into controls later.',
              style: TextStyle(color: TivaColors.muted, fontSize: 11)),
          value: haptics, onChanged: _setHaptics,
          activeThumbColor: TivaColors.cyan),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Voice replies preference'),
          subtitle: const Text('Saved preference. Chat voice mode still has its own in-chat switch.',
              style: TextStyle(color: TivaColors.muted, fontSize: 11)),
          value: voiceReplies, onChanged: _setVoice,
          activeThumbColor: TivaColors.cyan),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Notifications'),
          subtitle: Text(
            notificationPermissionGranted
                ? 'Receive a notification when TIVA finishes an AI reply in the background.'
                : 'Allow TIVA to notify you when an AI reply is ready.',
            style: const TextStyle(
              color: TivaColors.muted,
              fontSize: 11,
            ),
          ),
          value: notificationsEnabled,
          onChanged: notificationBusy ? null : _setNotifications,
          activeThumbColor: TivaColors.cyan,
        ),
        if (!notificationPermissionGranted)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(
              Icons.notifications_off_outlined,
              color: TivaColors.muted,
            ),
            title: const Text('Open notification settings'),
            subtitle: const Text(
              'Check whether Android allows TIVA notifications.',
              style: TextStyle(
                color: TivaColors.muted,
                fontSize: 11,
              ),
            ),
            trailing: const Icon(Icons.open_in_new, size: 18),
            onTap: _openNotificationSettings,
          ),

        const SizedBox(height: 20),
        const Text('DATA & PRIVACY', style: TextStyle(color: TivaColors.cyan,
            letterSpacing: 1.4, fontSize: 10, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        GlassPanel(padding: EdgeInsets.zero, radius: BorderRadius.circular(18), child: ListTile(
          leading: const Icon(Icons.delete_sweep_outlined, color: Colors.redAccent),
          title: const Text('Clear chat and memory data'),
          subtitle: const Text('Delete locally saved conversations and notes.',
              style: TextStyle(color: TivaColors.muted, fontSize: 11)),
          onTap: _clearLocalData,
        )),
        const SizedBox(height: 16),
        const Text('TIVA AI · Development build',
            textAlign: TextAlign.center,
            style: TextStyle(color: TivaColors.muted, fontSize: 11)),
      ],
    );
  }
}
