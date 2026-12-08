import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'app.dart';
import 'services/tiva_notification_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  try {
    await TivaNotificationService.instance.initialize();
  } catch (_) {
    // Notification initialization must never prevent TIVA from starting.
  }

  runApp(const TivaApp());
}
