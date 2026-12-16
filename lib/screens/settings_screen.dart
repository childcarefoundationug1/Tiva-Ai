import 'package:flutter/material.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:app_settings/app_settings.dart';
import '../services/tiva_notification_service.dart';
import '../services/local_store.dart';
import '../theme/tiva_theme.dart';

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
  String _settingsSearch = '';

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

  bool _matches(String query, String terms) {
    return query.isEmpty || terms.toLowerCase().contains(query);
  }

  Widget _sectionHeading(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 10, top: 22),
      child: Text(
        title.toUpperCase(),
        style: const TextStyle(
          color: TivaColors.muted,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        ),
      ),
    );
  }

  Widget _settingsPanel({required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF171A18),
        borderRadius: BorderRadius.circular(17),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.055),
        ),
      ),
      child: Column(children: children),
    );
  }

  Widget _divider() {
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: 58,
      endIndent: 14,
      color: Colors.white.withValues(alpha: 0.07),
    );
  }

  Widget _settingIcon(IconData icon, {Color? color}) {
    return SizedBox(
      width: 28,
      child: Icon(
        icon,
        size: 21,
        color: color ?? const Color(0xFFB8BDB9),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Center(
        child: CircularProgressIndicator(
          color: Color(0xFF75FF3D),
          strokeWidth: 2,
        ),
      );
    }

    final query = _settingsSearch.trim().toLowerCase();
    final show = _matches;

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 32),
      children: [
        const Text(
          'Settings',
          style: TextStyle(
            color: TivaColors.text,
            fontSize: 27,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: 5),
        const Text(
          'Manage your TIVA experience.',
          style: TextStyle(
            color: TivaColors.muted,
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 22),

        // Settings search
        TextField(
          onChanged: (value) => setState(() => _settingsSearch = value),
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            hintText: 'Search settings',
            prefixIcon: const Icon(
              Icons.search_rounded,
              color: TivaColors.muted,
              size: 21,
            ),
            suffixIcon: _settingsSearch.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () => setState(() => _settingsSearch = ''),
                    icon: const Icon(Icons.close_rounded, size: 19),
                  ),
            filled: true,
            fillColor: const Color(0xFF171A18),
            contentPadding: const EdgeInsets.symmetric(vertical: 14),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(15),
              borderSide: BorderSide(
                color: Colors.white.withValues(alpha: 0.06),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(15),
              borderSide: BorderSide(
                color: Colors.white.withValues(alpha: 0.06),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(15),
              borderSide: const BorderSide(
                color: Color(0xFF75FF3D),
                width: 0.8,
              ),
            ),
          ),
        ),

        if (show(query, 'appearance accent colour color tiva green'))
          ...[
            _sectionHeading('Appearance'),
            _settingsPanel(
              children: [
                ListTile(
                  minVerticalPadding: 13,
                  leading: _settingIcon(Icons.palette_outlined),
                  title: const Text(
                    'Accent colour',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'TIVA Green',
                        style: TextStyle(
                          color: TivaColors.muted,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        width: 15,
                        height: 15,
                        decoration: const BoxDecoration(
                          color: Color(0xFF75FF3D),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],

        if (show(query, 'account security login email sign out logout'))
          ...[
            _sectionHeading('Account'),
            StreamBuilder<User?>(
              stream: FirebaseAuth.instance.authStateChanges(),
              builder: (context, snapshot) {
                final user =
                    snapshot.data ?? FirebaseAuth.instance.currentUser;

                return _settingsPanel(
                  children: [
                    ListTile(
                      minVerticalPadding: 13,
                      leading: _settingIcon(Icons.account_circle_outlined),
                      title: Text(
                        user?.email ?? 'TIVA account',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        user == null ? 'Not signed in' : 'Account active',
                        style: const TextStyle(
                          color: TivaColors.muted,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    if (user != null) ...[
                      _divider(),
                      ListTile(
                        minVerticalPadding: 12,
                        leading: _settingIcon(
                          Icons.logout_rounded,
                          color: const Color(0xFFD58A8A),
                        ),
                        title: const Text(
                          'Sign out',
                          style: TextStyle(fontSize: 14),
                        ),
                        onTap: _signOut,
                      ),
                    ],
                  ],
                );
              },
            ),
          ],

        if (show(query, 'personalization display name profile'))
          ...[
            _sectionHeading('Personalization'),
            _settingsPanel(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 15, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Row(
                        children: [
                          Icon(
                            Icons.person_outline_rounded,
                            size: 20,
                            color: Color(0xFFB8BDB9),
                          ),
                          SizedBox(width: 12),
                          Text(
                            'Display name',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 13),
                      TextField(
                        controller: nameController,
                        decoration: const InputDecoration(
                          hintText: 'What should TIVA call you?',
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                      ),
                      const SizedBox(height: 9),
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              'Stored locally on this device.',
                              style: TextStyle(
                                color: TivaColors.muted,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          TextButton.icon(
                            onPressed: _saveName,
                            icon: const Icon(Icons.save_outlined, size: 16),
                            label: const Text('Save'),
                            style: TextButton.styleFrom(
                              foregroundColor: const Color(0xFFB7D99F),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],

        if (show(query, 'general app experience haptics vibration'))
          ...[
            _sectionHeading('General'),
            _settingsPanel(
              children: [
                SwitchListTile(
                  secondary: _settingIcon(Icons.vibration_rounded),
                  title: const Text(
                    'Haptic feedback',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Preference saved on this device.',
                    style: TextStyle(
                      color: TivaColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  value: haptics,
                  onChanged: _setHaptics,
                  activeThumbColor: const Color(0xFF75FF3D),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 15),
                ),
              ],
            ),
          ],

        if (show(query, 'voice replies speech audio'))
          ...[
            _sectionHeading('Voice'),
            _settingsPanel(
              children: [
                SwitchListTile(
                  secondary: _settingIcon(Icons.record_voice_over_outlined),
                  title: const Text(
                    'Voice replies preference',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Saved preference. Voice mode has its own in-chat switch.',
                    style: TextStyle(
                      color: TivaColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  value: voiceReplies,
                  onChanged: _setVoice,
                  activeThumbColor: const Color(0xFF75FF3D),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 15),
                ),
              ],
            ),
          ],

        if (show(query, 'notifications android permission alerts'))
          ...[
            _sectionHeading('Notifications'),
            _settingsPanel(
              children: [
                SwitchListTile(
                  secondary: _settingIcon(Icons.notifications_none_rounded),
                  title: const Text(
                    'Notifications',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: Text(
                    notificationPermissionGranted
                        ? 'Get notified when TIVA finishes an AI reply.'
                        : 'Allow TIVA to notify you when an AI reply is ready.',
                    style: const TextStyle(
                      color: TivaColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  value: notificationsEnabled,
                  onChanged: notificationBusy ? null : _setNotifications,
                  activeThumbColor: const Color(0xFF75FF3D),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 15),
                ),
                if (!notificationPermissionGranted) ...[
                  _divider(),
                  ListTile(
                    minVerticalPadding: 12,
                    leading: _settingIcon(Icons.settings_outlined),
                    title: const Text(
                      'Android notification settings',
                      style: TextStyle(fontSize: 13),
                    ),
                    trailing: const Icon(
                      Icons.chevron_right_rounded,
                      color: TivaColors.muted,
                    ),
                    onTap: _openNotificationSettings,
                  ),
                ],
              ],
            ),
          ],

        if (show(query, 'data privacy storage clear chat memory delete'))
          ...[
            _sectionHeading('Data & privacy'),
            _settingsPanel(
              children: [
                ListTile(
                  minVerticalPadding: 13,
                  leading: _settingIcon(
                    Icons.delete_sweep_outlined,
                    color: const Color(0xFFD58A8A),
                  ),
                  title: const Text(
                    'Clear chat and memory data',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Delete locally saved conversations and notes.',
                    style: TextStyle(
                      color: TivaColors.muted,
                      fontSize: 11,
                    ),
                  ),
                  trailing: const Icon(
                    Icons.chevron_right_rounded,
                    color: TivaColors.muted,
                  ),
                  onTap: _clearLocalData,
                ),
              ],
            ),
          ],

        if (show(query, 'about tiva ai development build version'))
          ...[
            _sectionHeading('About'),
            _settingsPanel(
              children: [
                ListTile(
                  leading: _settingIcon(Icons.info_outline_rounded),
                  title: const Text(
                    'TIVA AI',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Development build',
                    style: TextStyle(
                      color: TivaColors.muted,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ],

        if (query.isNotEmpty &&
            ![
              'appearance accent colour color tiva green',
              'account security login email sign out logout',
              'personalization display name profile',
              'general app experience haptics vibration',
              'voice replies speech audio',
              'notifications android permission alerts',
              'data privacy storage clear chat memory delete',
              'about tiva ai development build version',
            ].any((terms) => terms.contains(query) || query.split(' ').any(terms.contains)))
          const Padding(
            padding: EdgeInsets.only(top: 30),
            child: Center(
              child: Text(
                'No matching settings found.',
                style: TextStyle(color: TivaColors.muted, fontSize: 13),
              ),
            ),
          ),

        const SizedBox(height: 28),
        const Center(
          child: Text(
            'TIVA AI',
            style: TextStyle(
              color: TivaColors.muted,
              fontSize: 11,
              letterSpacing: 1.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
