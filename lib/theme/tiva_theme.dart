import 'package:flutter/material.dart';

class TivaColors {
  static const background = Color(0xFF080B20);
  static const surface = Color(0xFF171D3B);
  static const surface2 = Color(0xFF202A52);
  static const purple = Color(0xFF9657FF);
  static const cyan = Color(0xFF48E3FF);
  static const pink = Color(0xFFFF70D0);
  static const text = Color(0xFFF7F7FF);
  static const muted = Color(0xFFB7BEDF);
}

class TivaTheme {
  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: TivaColors.purple,
      brightness: Brightness.dark,
      surface: TivaColors.surface,
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: TivaColors.background,
      fontFamily: 'Roboto',
      splashColor: TivaColors.cyan.withValues(alpha: .10),
      highlightColor: Colors.white.withValues(alpha: .035),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: TivaColors.text,
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white.withValues(alpha: .075),
        hintStyle: const TextStyle(color: TivaColors.muted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(22),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: .16)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(22),
          borderSide: BorderSide(color: Colors.white.withValues(alpha: .16)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(22),
          borderSide: const BorderSide(color: TivaColors.cyan, width: 1.2),
        ),
      ),
    );
  }
}
