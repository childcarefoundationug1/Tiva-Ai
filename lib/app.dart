import 'package:flutter/material.dart';
import 'screens/shell_screen.dart';
import 'theme/tiva_theme.dart';

class TivaApp extends StatelessWidget {
  const TivaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'TIVA AI',
      debugShowCheckedModeBanner: false,
      theme: TivaTheme.dark(),
      home: const ShellScreen(),
    );
  }
}
