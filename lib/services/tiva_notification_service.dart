import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

class TivaNotificationService with WidgetsBindingObserver {
  TivaNotificationService._();

  static final TivaNotificationService instance =
      TivaNotificationService._();

  static const String preferenceKey = 'tiva_notifications_enabled_v1';
  static const String channelId = 'tiva_ai_replies';

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  bool _initialized = false;
  bool _isForeground = true;

  Future<void> initialize() async {
    if (_initialized) return;

    const settings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    );

    await _plugin.initialize(settings);

    final android = _androidPlugin;
    await android?.createNotificationChannel(
      const AndroidNotificationChannel(
        channelId,
        'AI replies',
        description: 'Notifications when TIVA finishes an AI response.',
        importance: Importance.high,
      ),
    );

    WidgetsBinding.instance.addObserver(this);
    _isForeground =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

    // A null lifecycle state during startup is treated as foreground.
    if (WidgetsBinding.instance.lifecycleState == null) {
      _isForeground = true;
    }

    _initialized = true;
  }

  AndroidFlutterLocalNotificationsPlugin? get _androidPlugin =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _isForeground = state == AppLifecycleState.resumed;
  }

  Future<bool> isPermissionGranted() async {
    if (!_initialized) return false;

    try {
      return await _androidPlugin?.areNotificationsEnabled() ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> isEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool(preferenceKey) ?? false)) return false;

    return isPermissionGranted();
  }

  Future<bool> enableNotifications() async {
    if (!_initialized) {
      await initialize();
    }

    final android = _androidPlugin;
    if (android == null) return false;

    try {
      await android.requestNotificationsPermission();

      final granted =
          await android.areNotificationsEnabled() ?? false;

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(preferenceKey, granted);

      return granted;
    } catch (_) {
      return false;
    }
  }

  Future<void> disableNotifications() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(preferenceKey, false);
  }

  Future<void> notifyAiResponse(String reply) async {
    if (!_initialized || _isForeground || reply.trim().isEmpty) return;

    if (!await isEnabled()) return;

    final cleanReply = reply.trim().replaceAll(RegExp(r'\s+'), ' ');
    final preview = cleanReply.length > 120
        ? '${cleanReply.substring(0, 117)}...'
        : cleanReply;

    final notificationId =
        DateTime.now().millisecondsSinceEpoch.remainder(2147483647);

    await _plugin.show(
      notificationId,
      'TIVA AI replied',
      preview,
      const NotificationDetails(
        android: AndroidNotificationDetails(
          channelId,
          'AI replies',
          channelDescription:
              'Notifications when TIVA finishes an AI response.',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
        ),
      ),
    );
  }
}
