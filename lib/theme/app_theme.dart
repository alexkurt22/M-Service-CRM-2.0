import 'package:flutter/material.dart';
import 'brand_config.dart';

/// Единые цветовые токены дизайн-системы MService (Light & Dark).
@immutable
class AppColors extends ThemeExtension<AppColors> {
  final Color background;
  final Color surface;
  final Color surfaceSubtle;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color accent;
  final Color accentHover;
  final Color success;
  final Color inProgress;
  final Color warning;
  final Color danger;

  const AppColors({
    required this.background,
    required this.surface,
    required this.surfaceSubtle,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.accent,
    required this.accentHover,
    required this.success,
    required this.inProgress,
    required this.warning,
    required this.danger,
  });

  static const AppColors light = AppColors(
    background: Color(0xFFF5F7FA),
    surface: Color(0xFFFFFFFF),
    surfaceSubtle: Color(0xFFEEF2F6),
    border: Color(0xFFE2E8F0),
    textPrimary: Color(0xFF1E2229),
    textSecondary: Color(0xFF4A5568),
    accent: Color(0xFF0066FF),
    accentHover: Color(0xFF0052CC),
    success: Color(0xFF16A34A),
    inProgress: Color(0xFF0066FF),
    warning: Color(0xFFD97706),
    danger: Color(0xFFDC2626),
  );

  static const AppColors dark = AppColors(
    background: Color(0xFF12151A),
    surface: Color(0xFF1E2229),
    surfaceSubtle: Color(0xFF282D36),
    border: Color(0xFF2F3542),
    textPrimary: Color(0xFFF8FAFC),
    textSecondary: Color(0xFFA8B2C1),
    accent: Color(0xFF3B82F6),
    accentHover: Color(0xFF60A5FA),
    success: Color(0xFF22C55E),
    inProgress: Color(0xFF3B82F6),
    warning: Color(0xFFF59E0B),
    danger: Color(0xFFEF4444),
  );

  /// Контрастный акцентный цвет для мелкого текста/ссылок (на тёмной теме — мягкий #60A5FA).
  Color get accentText =>
      background.computeLuminance() < 0.2 ? accentHover : accent;

  @override
  AppColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceSubtle,
    Color? border,
    Color? textPrimary,
    Color? textSecondary,
    Color? accent,
    Color? accentHover,
    Color? success,
    Color? inProgress,
    Color? warning,
    Color? danger,
  }) {
    return AppColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceSubtle: surfaceSubtle ?? this.surfaceSubtle,
      border: border ?? this.border,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      accent: accent ?? this.accent,
      accentHover: accentHover ?? this.accentHover,
      success: success ?? this.success,
      inProgress: inProgress ?? this.inProgress,
      warning: warning ?? this.warning,
      danger: danger ?? this.danger,
    );
  }

  @override
  AppColors lerp(ThemeExtension<AppColors>? other, double t) {
    if (other is! AppColors) return this;
    return AppColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceSubtle: Color.lerp(surfaceSubtle, other.surfaceSubtle, t)!,
      border: Color.lerp(border, other.border, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentHover: Color.lerp(accentHover, other.accentHover, t)!,
      success: Color.lerp(success, other.success, t)!,
      inProgress: Color.lerp(inProgress, other.inProgress, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
    );
  }
}

extension AppThemeContext on BuildContext {
  AppColors get appColors =>
      Theme.of(this).extension<AppColors>() ??
      (Theme.of(this).brightness == Brightness.dark
          ? AppColors.dark
          : AppColors.light);

  bool get isDarkMode => Theme.of(this).brightness == Brightness.dark;
}

class AppTheme {
  AppTheme._();

  static const double radiusCard = 12.0;
  static const double radiusControl = 10.0;

  static TextStyle displayStyle({
    double fontSize = 20,
    FontWeight fontWeight = FontWeight.w700,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return TextStyle(
      fontFamily: BrandConfig.fontDisplay,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
    );
  }

  static ThemeData get lightTheme => _buildTheme(AppColors.light, Brightness.light);
  static ThemeData get darkTheme => _buildTheme(AppColors.dark, Brightness.dark);

  static ThemeData _buildTheme(AppColors c, Brightness brightness) {
    final bool isDark = brightness == Brightness.dark;
    final colorScheme = ColorScheme(
      brightness: brightness,
      primary: c.accent,
      onPrimary: Colors.white,
      secondary: c.accentHover,
      onSecondary: Colors.white,
      error: c.danger,
      onError: Colors.white,
      surface: c.surface,
      onSurface: c.textPrimary,
      surfaceContainerHighest: c.surfaceSubtle,
      outline: c.border,
    );

    final baseTextTheme = ThemeData(brightness: brightness).textTheme.apply(
          fontFamily: BrandConfig.fontBody,
          bodyColor: c.textPrimary,
          displayColor: c.textPrimary,
        );

    final textTheme = baseTextTheme.copyWith(
      displaySmall: displayStyle(fontSize: 28, color: c.textPrimary),
      headlineMedium: displayStyle(fontSize: 22, color: c.textPrimary),
      headlineSmall: displayStyle(fontSize: 19, color: c.textPrimary),
      titleLarge: displayStyle(
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: c.textPrimary,
      ),
      titleMedium: TextStyle(
        fontFamily: BrandConfig.fontBody,
        fontSize: 15,
        fontWeight: FontWeight.w600,
        color: c.textPrimary,
      ),
      bodyLarge: TextStyle(
        fontFamily: BrandConfig.fontBody,
        fontSize: 15,
        fontWeight: FontWeight.w400,
        color: c.textPrimary,
      ),
      bodyMedium: TextStyle(
        fontFamily: BrandConfig.fontBody,
        fontSize: 14,
        fontWeight: FontWeight.w400,
        color: c.textPrimary,
      ),
      bodySmall: TextStyle(
        fontFamily: BrandConfig.fontBody,
        fontSize: 12,
        fontWeight: FontWeight.w400,
        color: c.textSecondary,
      ),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      fontFamily: BrandConfig.fontBody,
      textTheme: textTheme,
      scaffoldBackgroundColor: c.background,
      cardColor: c.surface,
      dividerColor: c.border,
      extensions: [c],
      appBarTheme: AppBarTheme(
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: displayStyle(
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: c.textPrimary,
        ),
        iconTheme: IconThemeData(color: c.textPrimary),
        shape: Border(bottom: BorderSide(color: c.border, width: 1)),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
          side: BorderSide(color: c.border, width: 1),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: c.border,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceSubtle,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        labelStyle: TextStyle(
          color: c.textSecondary,
          fontFamily: BrandConfig.fontBody,
          fontWeight: FontWeight.w500,
        ),
        floatingLabelStyle: TextStyle(
          color: c.accentText,
          fontFamily: BrandConfig.fontBody,
          fontWeight: FontWeight.w600,
        ),
        hintStyle: TextStyle(
          color: c.textSecondary.withOpacity(0.75),
          fontFamily: BrandConfig.fontBody,
        ),
        prefixIconColor: c.textSecondary,
        suffixIconColor: c.textSecondary,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: c.border, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: c.accent, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: c.danger, width: 1.2),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusControl),
          borderSide: BorderSide(color: c.danger, width: 1.5),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: c.accent,
          foregroundColor: Colors.white,
          disabledBackgroundColor: c.border,
          disabledForegroundColor: c.textSecondary,
          elevation: 0,
          shadowColor: Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusControl),
          ),
          textStyle: const TextStyle(
            fontFamily: BrandConfig.fontBody,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.accentText,
          side: BorderSide(color: c.border, width: 1),
          backgroundColor: c.surface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusControl),
          ),
          textStyle: const TextStyle(
            fontFamily: BrandConfig.fontBody,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: c.accentText,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusControl),
          ),
          textStyle: const TextStyle(
            fontFamily: BrandConfig.fontBody,
            fontSize: 14,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.white;
          return isDark ? c.textSecondary : Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return c.accent;
          return isDark ? c.surfaceSubtle : c.border;
        }),
        trackOutlineColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return Colors.transparent;
          return c.border;
        }),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return c.accent;
          return Colors.transparent;
        }),
        checkColor: WidgetStateProperty.all(Colors.white),
        side: BorderSide(color: c.border, width: 1.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        constraints: const BoxConstraints(maxWidth: 640),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        constraints: const BoxConstraints(maxWidth: 540),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.border, width: 1),
        ),
        titleTextStyle: displayStyle(
          fontSize: 18,
          fontWeight: FontWeight.w700,
          color: c.textPrimary,
        ),
        contentTextStyle: TextStyle(
          fontFamily: BrandConfig.fontBody,
          fontSize: 14,
          color: c.textSecondary,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFF282D36) : const Color(0xFF1E2229),
        contentTextStyle: const TextStyle(
          fontFamily: BrandConfig.fontBody,
          color: Colors.white,
          fontSize: 14,
          fontWeight: FontWeight.w500,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusControl),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: c.accent,
        foregroundColor: Colors.white,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: c.surfaceSubtle,
        selectedColor: c.accent.withOpacity(isDark ? 0.25 : 0.14),
        side: BorderSide(color: c.border, width: 1),
        labelStyle: TextStyle(
          fontFamily: BrandConfig.fontBody,
          fontSize: 13,
          color: c.textPrimary,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }
}
