import 'package:flutter/material.dart';

class TivaColors {
  static const background = Color(0xFF090B18);
  static const surface = Color(0xFF14172A);
  static const surface2 = Color(0xFF1B1F37);
  static const purple = Color(0xFF8957FF);
  static const cyan = Color(0xFF42D9F5);
  static const pink = Color(0xFFFF70C8);
  static const text = Color(0xFFF5F4FF);
  static const muted = Color(0xFFA6A8C2);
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
      appBarTheme: const AppBarTheme(
        backgroundColor: TivaColors.background,
        foregroundColor: TivaColors.text,
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: TivaColors.surface2,
        hintStyle: const TextStyle(color: TivaColors.muted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}
