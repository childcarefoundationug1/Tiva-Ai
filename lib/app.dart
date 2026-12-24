import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import 'screens/auth_screen.dart';
import 'screens/shell_screen.dart';
import 'widgets/offline_connection_overlay.dart';
import 'theme/tiva_theme.dart';

class TivaApp extends StatelessWidget {
  const TivaApp({super.key, this.authStateChanges});

  final Stream<User?>? authStateChanges;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TIVA AI',
      debugShowCheckedModeBanner: false,
      theme: TivaTheme.dark(),
      builder: (context, child) => OfflineConnectionOverlay(
        child: child ?? const SizedBox.shrink(),
      ),
      home: StreamBuilder<User?>(
        stream: authStateChanges ?? FirebaseAuth.instance.authStateChanges(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Scaffold(
              backgroundColor: TivaColors.background,
              body: Center(
                child: CircularProgressIndicator(color: TivaColors.mint),
              ),
            );
          }

          if (snapshot.hasError) {
            return const Scaffold(
              backgroundColor: TivaColors.background,
              body: Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Unable to check your account. Please restart TIVA AI.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: TivaColors.text),
                  ),
                ),
              ),
            );
          }

          if (snapshot.data == null) {
            return const AuthScreen();
          }

          return const ShellScreen();
        },
      ),
    );
  }
}
