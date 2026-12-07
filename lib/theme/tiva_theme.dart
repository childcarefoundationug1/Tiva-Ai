import 'package:flutter/material.dart';

class TivaColors {
  static const background = Color(0xFF000000);
  static const surface = Color(0xFF101010);
  static const surface2 = Color(0xFF181818);

  static const mint = Color(0xFF8FFFD0);
  static const cyan = mint;
  static const purple = mint;
  static const pink = mint;

  static const text = Color(0xFFF5F5F5);
  static const muted = Color(0xFF929292);
}

class TivaTheme {
  static ThemeData dark() {
    final scheme = ColorScheme.fromSeed(
      seedColor: TivaColors.mint,
      brightness: Brightness.dark,
      surface: TivaColors.surface,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: TivaColors.background,
      fontFamily: 'Roboto',
      splashColor: TivaColors.mint.withValues(alpha: .08),
      highlightColor: Colors.white.withValues(alpha: .025),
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
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(24),
          borderSide: const BorderSide(color: TivaColors.mint, width: 1),
        ),
      ),
    );
  }
}
