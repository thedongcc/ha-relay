import 'package:flex_color_scheme/flex_color_scheme.dart';
import 'package:flutter/material.dart';

import 'devices_page.dart';
import 'relay_api.dart';
import 'store.dart';

typedef RelayApiFactory = RelayApiClient Function(String baseUrl);

/// Home Assistant default dark palette tokens.
abstract final class HaDarkTheme {
  static const background = Color(0xFF111111);
  static const surface = Color(0xFF1C1C1C);
  static const surfaceElevated = Color(0xFF242424);
  static const border = Color(0xFF323232);
  static const accent = Color(0xFF03A9F4);
  static const accentSoft = Color(0xFF123244);
  static const online = Color(0xFF4CAF50);
  static const onlineSoft = Color(0xFF15301C);
  static const offline = Color(0xFF757D87);
  static const warning = Color(0xFFFFA726);
  static const warningSoft = Color(0xFF3A2910);
  static const danger = Color(0xFFEF5350);
  static const dangerSoft = Color(0xFF3B1819);
  static const textPrimary = Color(0xFFE1E1E1);
  static const textSecondary = Color(0xFF9E9E9E);
}

ThemeData buildHaDarkTheme() {
  final base = FlexThemeData.dark(
    scheme: FlexScheme.cyanM3,
    useMaterial3: true,
    darkIsTrueBlack: true,
    surfaceMode: FlexSurfaceMode.highScaffoldLevelSurface,
    blendLevel: 6,
  );
  return base.copyWith(
    scaffoldBackgroundColor: HaDarkTheme.background,
    colorScheme: base.colorScheme.copyWith(
      primary: HaDarkTheme.accent,
      onPrimary: const Color(0xFF08141B),
      secondary: HaDarkTheme.online,
      surface: HaDarkTheme.surface,
      onSurface: HaDarkTheme.textPrimary,
      outline: HaDarkTheme.border,
      error: HaDarkTheme.danger,
      errorContainer: HaDarkTheme.dangerSoft,
      onErrorContainer: const Color(0xFFFFB4B2),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: HaDarkTheme.background,
      foregroundColor: HaDarkTheme.textPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: HaDarkTheme.surface,
      indicatorColor: HaDarkTheme.accentSoft,
      surfaceTintColor: Colors.transparent,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final active = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          color: active ? HaDarkTheme.accent : HaDarkTheme.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final active = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 23,
          color: active ? HaDarkTheme.accent : HaDarkTheme.textSecondary,
        );
      }),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: HaDarkTheme.surfaceElevated,
      contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      prefixIconColor: HaDarkTheme.textSecondary,
      hintStyle: const TextStyle(color: HaDarkTheme.offline),
      labelStyle: const TextStyle(color: HaDarkTheme.textSecondary),
      helperStyle: const TextStyle(color: HaDarkTheme.textSecondary),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: HaDarkTheme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: HaDarkTheme.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: HaDarkTheme.accent, width: 1.6),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 48),
        backgroundColor: HaDarkTheme.accent,
        foregroundColor: const Color(0xFF08141B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 42),
        foregroundColor: HaDarkTheme.textPrimary,
        side: const BorderSide(color: HaDarkTheme.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: HaDarkTheme.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: HaDarkTheme.border),
      ),
      titleTextStyle: const TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.w700,
        color: HaDarkTheme.textPrimary,
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: HaDarkTheme.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: HaDarkTheme.surfaceElevated,
      contentTextStyle: const TextStyle(color: HaDarkTheme.textPrimary),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: HaDarkTheme.border),
      ),
    ),
  );
}


class RelayApp extends StatelessWidget {
  const RelayApp({
    super.key,
    required this.store,
    this.initialBaseUrl = 'http://10.0.2.2:8080',
    this.initialUsername = 'admin',
    this.initialPassword = '',
    this.apiFactory,
  });

  final AppStore store;
  final String initialBaseUrl;
  final String initialUsername;
  final String initialPassword;
  final RelayApiFactory? apiFactory;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HA Relay',
      debugShowCheckedModeBanner: false,
      theme: buildHaDarkTheme(),
      darkTheme: buildHaDarkTheme(),
      themeMode: ThemeMode.dark,
      home: HomeShellPage(
        store: store,
        apiFactory: apiFactory ?? (baseUrl) => RelayApiClient(baseUrl: baseUrl),
        initialBaseUrl: initialBaseUrl,
        initialUsername: initialUsername,
        initialPassword: initialPassword,
      ),
    );
  }
}
