import 'dart:async';

import 'package:flex_color_scheme/flex_color_scheme.dart';
import 'package:flutter/material.dart';

import 'devices_page.dart';
import 'models.dart';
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
      home: ConnectPage(
        store: store,
        initialBaseUrl: initialBaseUrl,
        initialUsername: initialUsername,
        initialPassword: initialPassword,
        apiFactory: apiFactory,
      ),
    );
  }
}

class ConnectPage extends StatefulWidget {
  const ConnectPage({
    super.key,
    required this.store,
    required this.initialBaseUrl,
    required this.initialUsername,
    required this.initialPassword,
    this.apiFactory,
  });

  final AppStore store;
  final String initialBaseUrl;
  final String initialUsername;
  final String initialPassword;
  final RelayApiFactory? apiFactory;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final TextEditingController _baseUrlController;
  late final TextEditingController _usernameController;
  late final TextEditingController _passwordController;
  bool _restoring = true;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _baseUrlController = TextEditingController(text: widget.initialBaseUrl);
    _usernameController = TextEditingController(text: widget.initialUsername);
    _passwordController = TextEditingController(text: widget.initialPassword);
    unawaited(_restoreConnection());
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _restoreConnection() async {
    SavedConnection? saved;
    try {
      saved = await widget.store.loadConnection();
    } catch (_) {
      saved = null;
    }
    if (!mounted) {
      return;
    }
    if (saved == null ||
        (saved.baseUrl.isEmpty &&
            saved.username.isEmpty &&
            saved.password.isEmpty &&
            saved.token.isEmpty)) {
      setState(() => _restoring = false);
      return;
    }
    if (saved.baseUrl.isNotEmpty) {
      _baseUrlController.text = saved.baseUrl;
    }
    if (saved.username.isNotEmpty) {
      _usernameController.text = saved.username;
    }
    _passwordController.text = saved.password;
    if (saved.password.isEmpty && saved.token.isEmpty) {
      setState(() => _restoring = false);
      return;
    }
    await _autoLogin(saved);
  }

  Future<void> _autoLogin(SavedConnection saved) async {
    setState(() {
      _connecting = true;
      _error = null;
    });
    final api =
        widget.apiFactory?.call(saved.baseUrl) ??
        RelayApiClient(baseUrl: saved.baseUrl);
    api.token = saved.token;
    try {
      if (saved.password.isNotEmpty && saved.username.isNotEmpty) {
        await api.login(username: saved.username, password: saved.password);
        try {
          await widget.store.saveConnection(
            SavedConnection(
              baseUrl: saved.baseUrl,
              username: saved.username,
              password: saved.password,
              token: api.token,
            ),
          );
        } catch (_) {
          // Ignore storage failures during auto-login.
        }
      }
      final listing = await api.listDevices();
      if (!mounted) {
        api.close();
        return;
      }
      setState(() {
        _connecting = false;
        _restoring = false;
      });
      await _openShell(api, listing);
    } catch (error) {
      api.close();
      if (!mounted) {
        return;
      }
      if (error is RelayApiException && error.statusCode == 401) {
        try {
          await widget.store.saveConnection(
            SavedConnection(baseUrl: saved.baseUrl, username: saved.username),
          );
        } catch (_) {
          // Ignore storage errors.
        }
        if (!mounted) {
          return;
        }
        _passwordController.clear();
        setState(() {
          _connecting = false;
          _restoring = false;
          _error = saved.password.isNotEmpty
              ? '保存的密码已失效，请重新输入'
              : '登录已过期，请重新输入密码';
        });
      } else {
        setState(() {
          _connecting = false;
          _restoring = false;
          _error = '自动登录失败：${_describeError(error)}';
        });
      }
    }
  }

  Future<void> _connect() async {
    if (_connecting) {
      return;
    }
    String baseUrl;
    try {
      baseUrl = RelayApiClient.normalizeBaseUrl(_baseUrlController.text);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
      return;
    }
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty) {
      setState(() => _error = '请输入用户名');
      return;
    }
    if (password.isEmpty) {
      setState(() => _error = '请输入密码');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _connecting = true;
      _error = null;
    });
    final api =
        widget.apiFactory?.call(baseUrl) ?? RelayApiClient(baseUrl: baseUrl);
    try {
      await api.login(username: username, password: password);
      try {
        await widget.store.saveConnection(
          SavedConnection(
            baseUrl: baseUrl,
            username: username,
            password: password,
            token: api.token,
          ),
        );
      } catch (_) {
        // Ignore storage errors so login still proceeds.
      }
      final listing = await api.listDevices();
      if (!mounted) {
        api.close();
        return;
      }
      setState(() {
        _connecting = false;
        _restoring = false;
      });
      await _openShell(api, listing);
    } catch (error) {
      api.close();
      if (!mounted) {
        return;
      }
      setState(() {
        _connecting = false;
        _restoring = false;
        _error = _describeError(error);
      });
    }
  }

  Future<void> _openShell(RelayApiClient api, DeviceListing listing) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            HomeShellPage(api: api, store: widget.store, initialListing: listing),
      ),
    );
    api.close();
    if (mounted) {
      setState(() {
        _passwordController.clear();
        _restoring = false;
      });
    }
  }

  String _describeError(Object error) {
    if (error is RelayApiException) {
      return '${error.message}（${error.code}）';
    }
    if (error is FormatException) {
      return error.message;
    }
    return '连接失败：$error';
  }

  @override
  Widget build(BuildContext context) {
    if (_restoring) {
      return const Scaffold(
        backgroundColor: HaDarkTheme.background,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.hub_rounded, size: 52, color: HaDarkTheme.accent),
              SizedBox(height: 16),
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2.6,
                  color: HaDarkTheme.accent,
                ),
              ),
              SizedBox(height: 12),
              Text(
                '正在自动登录…',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: HaDarkTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: HaDarkTheme.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: HaDarkTheme.accentSoft,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: HaDarkTheme.accent.withValues(alpha: 0.45),
                          ),
                        ),
                        child: const Icon(
                          Icons.hub_rounded,
                          color: HaDarkTheme.accent,
                          size: 26,
                        ),
                      ),
                      const SizedBox(width: 14),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'HA Relay',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: HaDarkTheme.textPrimary,
                              ),
                            ),
                            Text(
                              '连接中继服务器，管理独立 HAOS 面板',
                              style: TextStyle(
                                fontSize: 12.5,
                                color: HaDarkTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: HaDarkTheme.surface,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: HaDarkTheme.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          key: const Key('base-url-field'),
                          controller: _baseUrlController,
                          enabled: !_connecting,
                          keyboardType: TextInputType.text,
                          obscureText: false,
                          autocorrect: true,
                          enableSuggestions: true,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: '服务器地址',
                            hintText: '192.168.1.10:8080',
                            helperText: '直接填 IP:端口 或域名，默认 http',
                            prefixIcon: Icon(Icons.dns_outlined),
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          key: const Key('username-field'),
                          controller: _usernameController,
                          enabled: !_connecting,
                          keyboardType: TextInputType.text,
                          obscureText: false,
                          autocorrect: true,
                          enableSuggestions: true,
                          textInputAction: TextInputAction.next,
                          decoration: const InputDecoration(
                            labelText: '用户名',
                            hintText: 'admin',
                            prefixIcon: Icon(Icons.person_outline),
                          ),
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          key: const Key('password-field'),
                          controller: _passwordController,
                          enabled: !_connecting,
                          keyboardType: TextInputType.text,
                          obscureText: false,
                          autocorrect: true,
                          enableSuggestions: true,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _connect(),
                          decoration: const InputDecoration(
                            labelText: '登录口令',
                            hintText: '服务器登录密码',
                            prefixIcon: Icon(Icons.key_outlined),
                          ),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: HaDarkTheme.dangerSoft,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: HaDarkTheme.danger.withValues(
                                  alpha: 0.4,
                                ),
                              ),
                            ),
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: Color(0xFFFFB4B2),
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 18),
                        FilledButton(
                          key: const Key('connect-button'),
                          onPressed: _connecting ? null : _connect,
                          child: _connecting
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Color(0xFF08141B),
                                  ),
                                )
                              : const Text('连接并进入面板'),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          '地址、账号、密码与会话会保存在本机 SQLite 数据库并自动登录；退出登录会清除密码与会话。如输入法仍弹安全键盘，可在系统输入法设置关闭安全输入。',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: HaDarkTheme.textSecondary,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}