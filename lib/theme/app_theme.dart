import 'package:material_ui/material_ui.dart';

class AppTheme {
  /// Bundled with the app (pubspec.yaml); the widget tests load the same
  /// files (test/flutter_test_config.dart).
  static const fontFamily = 'Roboto';

  static const _seed = Color(0xFF0B4A30);
  static const _surface = Color(0xFF0D3B2C);
  static const _background = Color(0xFF0F5D3D);
  static const _accent = Color(0xFFF2C94C);

  static ThemeData get darkTheme {
    final colorScheme =
        ColorScheme.fromSeed(
          seedColor: _seed,
          brightness: Brightness.dark,
        ).copyWith(
          surface: _surface,
          secondary: _accent,
          tertiary: const Color(0xFF67D99A),
        );

    return _withElevatedButtons(
      ThemeData(
        useMaterial3: true,
        fontFamily: fontFamily,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: _background,
        appBarTheme: AppBarTheme(
          backgroundColor: colorScheme.surface,
          foregroundColor: colorScheme.onSurface,
          elevation: 0,
          centerTitle: true,
        ),
        cardTheme: CardThemeData(
          color: colorScheme.surface.withValues(alpha: 0.9),
          shadowColor: Colors.black.withValues(alpha: 0.4),
          elevation: 6,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
        ),
        textTheme: _baseTextTheme(Brightness.dark),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            side: BorderSide(color: colorScheme.outline),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: colorScheme.surface,
          contentTextStyle: TextStyle(color: colorScheme.onSurface),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  static ThemeData get lightTheme {
    final colorScheme = ColorScheme.fromSeed(seedColor: _seed)
        .copyWith(secondary: _accent, tertiary: const Color(0xFF3CB371));

    return _withElevatedButtons(
      ThemeData(
        useMaterial3: true,
        fontFamily: fontFamily,
        colorScheme: colorScheme,
        textTheme: _baseTextTheme(Brightness.light),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
    );
  }

  /// A button's textStyle replaces the theme's label style rather than
  /// merging into it, so it is derived from the finished text theme: a bare
  /// TextStyle would lose the font family and size.
  static ThemeData _withElevatedButtons(ThemeData theme) => theme.copyWith(
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );

  static TextTheme _baseTextTheme(Brightness brightness) {
    final isDark = brightness == Brightness.dark;
    return TextTheme(
      headlineMedium: TextStyle(
        fontWeight: FontWeight.w700,
        color: isDark ? Colors.white : Colors.black87,
      ),
      headlineSmall: TextStyle(
        fontWeight: FontWeight.w600,
        color: isDark ? Colors.white : Colors.black87,
      ),
      titleLarge: TextStyle(
        fontWeight: FontWeight.w600,
        color: isDark ? Colors.white : Colors.black87,
      ),
      titleMedium: TextStyle(
        fontWeight: FontWeight.w600,
        color: isDark ? Colors.white : Colors.black87,
      ),
      bodyLarge: TextStyle(color: isDark ? Colors.white70 : Colors.black87),
      bodyMedium: TextStyle(color: isDark ? Colors.white70 : Colors.black87),
      labelLarge: TextStyle(
        fontWeight: FontWeight.w600,
        color: isDark ? Colors.white : Colors.black87,
      ),
    );
  }
}
