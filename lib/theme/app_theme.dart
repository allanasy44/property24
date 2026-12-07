import 'package:flutter/material.dart';

class AppTheme {
  AppTheme._();

  static const Color _lightBg = Color(0xfff4f7ff);
  static const Color _lightBgCard = Color(0xffffffff);
  static const Color _lightBgSurface = Color(0xffe8ebf2);
  static const Color _lightBorder = Color(0xffd9e0ee);
  static const Color _lightBorderMid = Color(0xffb8c9ed);
  static const Color _lightTextPrimary = Color(0xff0b1020);
  static const Color _lightTextSecondary = Color(0xff5b6478);
  static const Color _lightTextMuted = Color(0xff7b8498);
  static const Color _darkBg = Color(0xff0a1226);
  static const Color _darkBgCard = Color(0xff121c38);
  static const Color _darkBgSurface = Color(0xff1a2547);
  static const Color _darkBorder = Color(0xff26355f);
  static const Color _darkBorderMid = Color(0xff3a4e7b);
  static const Color _darkTextPrimary = Color(0xffeef3ff);
  static const Color _darkTextSecondary = Color(0xff9aa6c4);
  static const Color _darkTextMuted = Color(0xff8290b2);
  static const Color _darkSecondary = Color(0xff7fa4ff);
  static bool _darkMode = false;

  static void setDarkMode(bool value) => _darkMode = value;

  static Color get bg => _darkMode ? _darkBg : _lightBg;
  static Color get bgCard => _darkMode ? _darkBgCard : _lightBgCard;
  static Color get bgSurface => _darkMode ? _darkBgSurface : _lightBgSurface;
  static Color get border => _darkMode ? _darkBorder : _lightBorder;
  static Color get borderMid => _darkMode ? _darkBorderMid : _lightBorderMid;
  static const Color accent = Color(0xff2f6bff);
  static const Color accentTeal = Color(0xff0e8f5b);
  static const Color accentGold = Color(0xffffb13b);
  static const LinearGradient accentGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xff4f86ff), Color(0xff2f6bff)],
  );
  static Color get textPrimary =>
      _darkMode ? _darkTextPrimary : _lightTextPrimary;
  static Color get textSecondary =>
      _darkMode ? _darkTextSecondary : _lightTextSecondary;
  static Color get textMuted => _darkMode ? _darkTextMuted : _lightTextMuted;
  static const Color trustHigh = Color(0xff1e4fd8);

  static ThemeData get darkTheme {
    const background = _darkBg;
    const card = _darkBgCard;
    const surface = _darkBgSurface;
    const darkText = _darkTextPrimary;
    const mutedText = _darkTextSecondary;
    const darkBorder = _darkBorder;
    final base = ThemeData.dark(useMaterial3: true);
    final textTheme = base.textTheme.apply(
      fontFamily: 'Inter',
      bodyColor: darkText,
      displayColor: darkText,
    );

    return base.copyWith(
      colorScheme: const ColorScheme.dark(
        primary: accent,
        onPrimary: Colors.white,
        primaryContainer: Color(0xff1c2b57),
        onPrimaryContainer: Color(0xffdce6ff),
        secondary: _darkSecondary,
        onSecondary: Colors.white,
        tertiary: accentGold,
        surface: card,
        onSurface: darkText,
        surfaceContainerHighest: surface,
        onSurfaceVariant: mutedText,
        outline: Color(0xff3a4e7b),
        outlineVariant: darkBorder,
      ),
      scaffoldBackgroundColor: background,
      canvasColor: background,
      bottomAppBarTheme: const BottomAppBarThemeData(
        color: card,
        surfaceTintColor: Colors.transparent,
      ),
      drawerTheme: const DrawerThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surface,
        contentTextStyle: const TextStyle(color: darkText),
        actionTextColor: _darkSecondary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: mutedText,
        textColor: darkText,
        tileColor: card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      textTheme: textTheme.copyWith(
        headlineSmall: textTheme.headlineSmall?.copyWith(
          fontFamily: 'Bricolage Grotesque',
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
        titleLarge: textTheme.titleLarge?.copyWith(
          fontFamily: 'Bricolage Grotesque',
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
        titleMedium: textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
        ),
        bodyMedium: textTheme.bodyMedium?.copyWith(
          color: mutedText,
          letterSpacing: 0,
        ),
        labelLarge: textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: background,
        foregroundColor: darkText,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: darkBorder),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: card,
        labelStyle: TextStyle(color: mutedText),
        hintStyle: TextStyle(color: mutedText),
        border: OutlineInputBorder(
          borderSide: BorderSide(color: darkBorder),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: darkBorder),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: accent),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      chipTheme: const ChipThemeData(
        backgroundColor: surface,
        selectedColor: Color(0x332f6bff),
        side: BorderSide(color: darkBorder),
        labelStyle: TextStyle(color: darkText),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(99)),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: darkBorder,
        thickness: 1,
        space: 1,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: card,
        modalBackgroundColor: card,
        surfaceTintColor: Colors.transparent,
        modalElevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: darkText,
          fontSize: 20,
          fontWeight: FontWeight.w700,
        ),
        contentTextStyle: TextStyle(color: mutedText),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      popupMenuTheme: const PopupMenuThemeData(
        color: card,
        surfaceTintColor: Colors.transparent,
        textStyle: TextStyle(color: darkText),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(10)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: const Color(0xffdce6ff),
          side: const BorderSide(color: Color(0xff3a4e7b)),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
    );
  }

  static ThemeData get lightTheme {
    final base = ThemeData.light(useMaterial3: true);
    final textTheme = base.textTheme.apply(
      fontFamily: 'Inter',
      bodyColor: _lightTextPrimary,
      displayColor: _lightTextPrimary,
    );

    return base.copyWith(
      colorScheme: const ColorScheme.light(
        primary: accent,
        onPrimary: Colors.white,
        primaryContainer: Color(0xffdce6ff),
        onPrimaryContainer: _lightTextPrimary,
        secondary: accentTeal,
        onSecondary: Colors.white,
        tertiary: accentGold,
        surface: _lightBgCard,
        onSurface: _lightTextPrimary,
        surfaceContainerHighest: _lightBgSurface,
        onSurfaceVariant: _lightTextMuted,
        outline: _lightBorderMid,
        outlineVariant: _lightBorder,
      ),
      scaffoldBackgroundColor: _lightBg,
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xff12285c),
        contentTextStyle: const TextStyle(color: Colors.white),
        actionTextColor: const Color(0xffdce6ff),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      textTheme: textTheme.copyWith(
        headlineSmall: textTheme.headlineSmall?.copyWith(
          fontFamily: 'Bricolage Grotesque',
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
        titleLarge: textTheme.titleLarge?.copyWith(
          fontFamily: 'Bricolage Grotesque',
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
        titleMedium: textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
        ),
        bodyMedium: textTheme.bodyMedium?.copyWith(
          color: _lightTextSecondary,
          letterSpacing: 0,
        ),
        labelLarge: textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: _lightBg,
        foregroundColor: _lightTextPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: _lightBgCard,
        elevation: 1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: _lightBorder),
        ),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: _lightBgCard,
        border: OutlineInputBorder(
          borderSide: BorderSide(color: _lightBorder),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        enabledBorder: OutlineInputBorder(
          borderSide: BorderSide(color: _lightBorder),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: BorderSide(color: accent),
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
      chipTheme: const ChipThemeData(
        backgroundColor: _lightBgSurface,
        selectedColor: Color(0x332f6bff),
        side: BorderSide(color: _lightBorder),
        labelStyle: TextStyle(color: _lightTextPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(99)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: accent,
          side: const BorderSide(color: _lightBorderMid),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
      ),
      dividerTheme: const DividerThemeData(
        color: _lightBorder,
        thickness: 1,
        space: 1,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: _lightBgCard,
        modalBackgroundColor: _lightBgCard,
        surfaceTintColor: Colors.transparent,
        modalElevation: 12,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
      ),
      dialogTheme: const DialogThemeData(
        backgroundColor: _lightBgCard,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: _lightTextPrimary,
          fontSize: 20,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: TextStyle(color: _lightTextSecondary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(20)),
        ),
      ),
      popupMenuTheme: const PopupMenuThemeData(
        color: _lightBgCard,
        surfaceTintColor: Colors.transparent,
        textStyle: TextStyle(color: _lightTextPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
      ),
    );
  }
}
