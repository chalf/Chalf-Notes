import 'package:flutter/material.dart';

/// Semantic design tokens for Chalf Notes (Light & Dark), aligned with
/// the Cobalt Blue (#2563EB) brand identity and WCAG AA (>= 4.5:1) contrast.
class ChalfColors {
  const ChalfColors._();

  // Brand
  static const Color primaryLight = Color(0xFF2563EB);
  static const Color primaryDark = Color(0xFF60A5FA);

  // Light surfaces & text
  static const Color lightCanvas = Color(0xFFF4F6FA);
  static const Color lightSurface = Color(0xFFFFFFFF);
  static const Color lightSurfaceMuted = Color(0xFFEFF3F8);
  static const Color lightBorder = Color(0xFFE2E8F0);
  static const Color lightTextPrimary = Color(0xFF0F172A);
  static const Color lightTextSecondary = Color(0xFF475569);
  static const Color lightTextMuted = Color(0xFF64748B);

  // Dark surfaces & text
  static const Color darkCanvas = Color(0xFF0B1120);
  static const Color darkSurface = Color(0xFF141D2F);
  static const Color darkSurfaceMuted = Color(0xFF1E293B);
  static const Color darkBorder = Color(0xFF263449);
  static const Color darkTextPrimary = Color(0xFFF8FAFC);
  static const Color darkTextSecondary = Color(0xFFCBD5E1);
  static const Color darkTextMuted = Color(0xFF94A3B8);
}

class ChalfTheme {
  const ChalfTheme._();

  static ThemeData light() {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: ChalfColors.primaryLight,
      brightness: Brightness.light,
    );
    final colorScheme = baseScheme.copyWith(
      primary: ChalfColors.primaryLight,
      onPrimary: Colors.white,
      surface: ChalfColors.lightSurface,
      onSurface: ChalfColors.lightTextPrimary,
      onSurfaceVariant: ChalfColors.lightTextSecondary,
      outline: ChalfColors.lightTextMuted,
      outlineVariant: ChalfColors.lightBorder,
      surfaceContainerLowest: ChalfColors.lightSurface,
      surfaceContainerLow: ChalfColors.lightCanvas,
      surfaceContainer: ChalfColors.lightSurfaceMuted,
      surfaceContainerHighest: ChalfColors.lightSurfaceMuted,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: ChalfColors.lightCanvas,
      dividerColor: ChalfColors.lightBorder,
      appBarTheme: const AppBarTheme(
        backgroundColor: ChalfColors.lightCanvas,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ChalfColors.lightTextPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
          color: ChalfColors.lightTextPrimary,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      cardTheme: CardThemeData(
        color: ChalfColors.lightSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: ChalfColors.lightBorder),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: ChalfColors.primaryLight,
        foregroundColor: Colors.white,
        elevation: 2,
        highlightElevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: ChalfColors.lightSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: ChalfColors.lightTextPrimary,
        contentTextStyle: const TextStyle(color: Colors.white),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  static ThemeData dark() {
    final baseScheme = ColorScheme.fromSeed(
      seedColor: ChalfColors.primaryDark,
      brightness: Brightness.dark,
    );
    final colorScheme = baseScheme.copyWith(
      primary: ChalfColors.primaryDark,
      onPrimary: const Color(0xFF0B1120),
      surface: ChalfColors.darkSurface,
      onSurface: ChalfColors.darkTextPrimary,
      onSurfaceVariant: ChalfColors.darkTextSecondary,
      outline: ChalfColors.darkTextMuted,
      outlineVariant: ChalfColors.darkBorder,
      surfaceContainerLowest: ChalfColors.darkCanvas,
      surfaceContainerLow: ChalfColors.darkSurface,
      surfaceContainer: ChalfColors.darkSurfaceMuted,
      surfaceContainerHighest: ChalfColors.darkSurfaceMuted,
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: ChalfColors.darkCanvas,
      dividerColor: ChalfColors.darkBorder,
      appBarTheme: const AppBarTheme(
        backgroundColor: ChalfColors.darkCanvas,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ChalfColors.darkTextPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
          color: ChalfColors.darkTextPrimary,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
      ),
      cardTheme: CardThemeData(
        color: ChalfColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: ChalfColors.darkBorder),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: ChalfColors.primaryDark,
        foregroundColor: const Color(0xFF0B1120),
        elevation: 2,
        highlightElevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: ChalfColors.darkSurface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: ChalfColors.darkSurfaceMuted,
        contentTextStyle: const TextStyle(color: ChalfColors.darkTextPrimary),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
