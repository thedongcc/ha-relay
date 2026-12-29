import 'dart:async';

import 'package:flex_color_scheme/flex_color_scheme.dart';
import 'package:flutter/material.dart';

import 'devices_page.dart';
import 'models.dart';
import 'relay_api.dart';
import 'store.dart';

typedef RelayApiFactory = RelayApiClient Function(String baseUrl);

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
      theme: _buildTheme(),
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

ThemeData _buildTheme() {
  final base = FlexThemeData.light(
    scheme: FlexScheme.shadBlue,
    useMaterial3: true,
    surfaceMode: FlexSurfaceMode.levelSurfacesLowScaffold,
    blendLevel: 7,
    visualDensity: FlexColorScheme.comfortablePlatformDensity,
  );
  final scheme = base.colorScheme;
  return base.copyWith(
    scaffoldBackgroundColor: const Color(0xFFF4F6FB),
    textTheme: base.textTheme.apply(
      bodyColor: const Color(0xFF0F172A),
      displayColor: const Color(0xFF0F172A),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      prefixIconColor: const Color(0xFF64748B),
      hintStyle: const TextStyle(color: Color(0xFF94A3B8)),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: scheme.primary, width: 1.8),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: Colors.white,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: Color(0xFFE8EDF5)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 50),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        textStyle: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        side: const BorderSide(color: Color(0xFFCBD5E1)),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
        ),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      titleTextStyle: const TextStyle(
        fontSize: 19,
        fontWeight: FontWeight.w800,
        color: Color(0xFF0F172A),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xFF0F172A),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
  );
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
          // Storage failure must not block auto login.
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
      await _openDevices(api, listing);
    } catch (error) {
      api.close();
      if (!mounted) {
        return;
      }
      if (error is RelayApiException && error.statusCode == 401) {
        final cleared = SavedConnection(
          baseUrl: saved.baseUrl,
          username: saved.username,
        );
        try {
          await widget.store.saveConnection(cleared);
        } catch (_) {
          // Ignore storage errors; the login form still works.
        }
        if (!mounted) {
          return;
        }
        _passwordController.clear();
        setState(() {
          _connecting = false;
          _restoring = false;
          _error = saved.password.isNotEmpty
              ? '保存的密码已失效，请重新输入密码'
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
        // A storage failure must not block logging in.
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
      await _openDevices(api, listing);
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

  Future<void> _openDevices(RelayApiClient api, DeviceListing listing) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DevicesPage(
          api: api,
          store: widget.store,
          initialListing: listing,
        ),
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
      return const _RestoringView();
    }
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFE8F0FF), Color(0xFFF8FAFF), Color(0xFFEEF2FF)],
          ),
        ),
        child: SafeArea(
          child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: constraints.maxHeight - 56,
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: Container(
                            width: 76,
                            height: 76,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [Color(0xFF3B82F6), Color(0xFF6366F1)],
                              ),
                              borderRadius: BorderRadius.circular(26),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x453B82F6),
                                  blurRadius: 28,
                                  offset: Offset(0, 12),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.hub_rounded,
                              color: Colors.white,
                              size: 40,
                            ),
                          ),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          'HA Relay',
                          textAlign: TextAlign.center,
                          style: textTheme.headlineLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8,
                            color: const Color(0xFF10233F),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '通过自建中继，远程控制家里的 Home Assistant',
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: const Color(0xFF64748B),
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 28),
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(26),
                            border: Border.all(color: const Color(0xFFE6EDF7)),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x120F172A),
                                blurRadius: 32,
                                offset: Offset(0, 14),
                              ),
                            ],
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(22),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  '连接到中继服务器',
                                  style: textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 18),
                                TextField(
                                  key: const Key('base-url-field'),
                                  controller: _baseUrlController,
                                  enabled: !_connecting,
                                  // 普通明文文本输入类型；不禁用联想/纠错，避免输入法误判为密码框切到安全键盘。
                                  keyboardType: TextInputType.text,
                                  obscureText: false,
                                  autocorrect: true,
                                  enableSuggestions: true,
                                  textInputAction: TextInputAction.next,
                                  decoration: const InputDecoration(
                                    labelText: '服务器地址',
                                    hintText: '192.168.1.10:8080',
                                    helperText: '直接填 IP:端口 或域名，默认使用 http',
                                    prefixIcon: Icon(Icons.link_rounded),
                                  ),
                                ),
                                const SizedBox(height: 8),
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
                                    prefixIcon: Icon(Icons.person_outline_rounded),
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
                                    prefixIcon: Icon(Icons.lock_outline_rounded),
                                  ),
                                ),
                                if (_error != null) ...[
                                  const SizedBox(height: 14),
                                  Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: colors.errorContainer,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Icon(
                                          Icons.error_outline_rounded,
                                          size: 20,
                                          color: colors.onErrorContainer,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _error!,
                                            style: textTheme.bodySmall
                                                ?.copyWith(
                                                  color:
                                                      colors.onErrorContainer,
                                                  height: 1.45,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 20),
                                FilledButton(
                                  key: const Key('connect-button'),
                                  onPressed: _connecting ? null : _connect,
                                  child: _connecting
                                      ? const SizedBox(
                                          width: 22,
                                          height: 22,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2.4,
                                            color: Colors.white,
                                          ),
                                        )
                                      : const Text('连接并加载设备'),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '登录信息（地址、用户名、密码、会话）只保存在本机 App 私有数据库，下次打开自动登录，无需重复输入；退出登录会清除密码和会话。',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: const Color(0xFF7C8BA1),
                                    height: 1.45,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: const Color(0xFFE0EAFF)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.tips_and_updates_outlined,
                                    size: 18,
                                    color: Color(0xFF2563EB),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '连接提示',
                                    style: textTheme.labelLarge?.copyWith(
                                      color: const Color(0xFF1E40AF),
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              const _HintLine(
                                '服务器地址直接填 192.168.1.10:8080 这样的 IP:端口 或域名即可，默认使用 http',
                              ),
                              const _HintLine(
                                '没有 SSL 证书也能直接连接，不需要强制 https',
                              ),
                              const _HintLine(
                                '初始账号为 admin；如果输入法仍显示安全键盘，请在手机输入法设置里关闭“安全键盘/密码安全输入”',
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'HA Relay App 1.6.0 · 自定义分类、开关与状态显示，手动同步并缓存在本地',
                          textAlign: TextAlign.center,
                          style: textTheme.bodySmall?.copyWith(
                            color: const Color(0xFF8A99AD),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        ),
      ),
    );
  }
}

class _RestoringView extends StatelessWidget {
  const _RestoringView();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFE8F0FF), Color(0xFFF8FAFF), Color(0xFFEEF2FF)],
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: const [
              Icon(Icons.hub_rounded, size: 56, color: Color(0xFF2563EB)),
              SizedBox(height: 18),
              SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.6),
              ),
              SizedBox(height: 14),
              Text(
                '正在自动登录…',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF475569),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HintLine extends StatelessWidget {
  const _HintLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Icon(Icons.circle, size: 5, color: Color(0xFF60A5FA)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: const Color(0xFF38527A),
                height: 1.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
