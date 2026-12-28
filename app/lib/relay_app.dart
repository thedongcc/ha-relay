import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'devices_page.dart';
import 'models.dart';
import 'relay_api.dart';

typedef RelayApiFactory = RelayApiClient Function(String baseUrl, String token);

class RelayApp extends StatelessWidget {
  const RelayApp({
    super.key,
    this.initialBaseUrl = 'http://10.0.2.2:8080',
    this.initialToken = '',
    this.apiFactory,
  });

  final String initialBaseUrl;
  final String initialToken;
  final RelayApiFactory? apiFactory;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF2563EB),
      brightness: Brightness.light,
    );
    return MaterialApp(
      title: 'HA Relay',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFFF4F7FB),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 16,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFD6DEE8)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFFD6DEE8)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: Color(0xFF2563EB), width: 1.8),
          ),
        ),
        cardTheme: CardThemeData(
          elevation: 0,
          color: Colors.white,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFFE3E9F1)),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            textStyle: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      home: ConnectPage(
        initialBaseUrl: initialBaseUrl,
        initialToken: initialToken,
        apiFactory: apiFactory,
      ),
    );
  }
}

class ConnectPage extends StatefulWidget {
  const ConnectPage({
    super.key,
    required this.initialBaseUrl,
    required this.initialToken,
    this.apiFactory,
  });

  final String initialBaseUrl;
  final String initialToken;
  final RelayApiFactory? apiFactory;

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  late final TextEditingController _baseUrlController;
  late final TextEditingController _tokenController;
  bool _connecting = false;
  bool _obscureToken = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _baseUrlController = TextEditingController(text: widget.initialBaseUrl);
    _tokenController = TextEditingController(text: widget.initialToken);
  }

  @override
  void dispose() {
    _baseUrlController.dispose();
    _tokenController.dispose();
    super.dispose();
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
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() => _error = '请输入用户令牌');
      return;
    }
    final uri = Uri.parse(baseUrl);
    final host = uri.host.toLowerCase();
    final isLoopback =
        host == 'localhost' ||
        host == '127.0.0.1' ||
        host == '::1' ||
        host == '10.0.2.2';
    if (uri.scheme == 'http' && kReleaseMode && !isLoopback) {
      setState(() => _error = '正式版本请使用 https:// 地址；调试构建可通过 http 连接局域网测试服务器');
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _connecting = true;
      _error = null;
    });
    final api =
        widget.apiFactory?.call(baseUrl, token) ??
        RelayApiClient(baseUrl: baseUrl, token: token);
    try {
      final listing = await api.listDevices();
      if (!mounted) {
        api.close();
        return;
      }
      setState(() => _connecting = false);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DevicesPage(api: api, initialListing: listing),
        ),
      );
      api.close();
    } catch (error) {
      api.close();
      if (!mounted) {
        return;
      }
      setState(() {
        _connecting = false;
        _error = _describeError(error);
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
    final textTheme = Theme.of(context).textTheme;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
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
                              color: colors.primary,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: const [
                                BoxShadow(
                                  color: Color(0x332563EB),
                                  blurRadius: 24,
                                  offset: Offset(0, 10),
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
                          '通过自建中继，安全地远程控制家里的 Home Assistant',
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: const Color(0xFF64748B),
                            height: 1.5,
                          ),
                        ),
                        const SizedBox(height: 28),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(20),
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
                                  keyboardType: TextInputType.url,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  textInputAction: TextInputAction.next,
                                  decoration: const InputDecoration(
                                    labelText: '服务器地址',
                                    hintText: 'https://relay.example.com',
                                    prefixIcon: Icon(Icons.link_rounded),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                TextField(
                                  key: const Key('token-field'),
                                  controller: _tokenController,
                                  enabled: !_connecting,
                                  obscureText: _obscureToken,
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  textInputAction: TextInputAction.done,
                                  onSubmitted: (_) => _connect(),
                                  decoration: InputDecoration(
                                    labelText: '用户令牌',
                                    hintText: '登录中继服务器使用的用户 token',
                                    prefixIcon: const Icon(Icons.key_rounded),
                                    suffixIcon: IconButton(
                                      tooltip: _obscureToken ? '显示令牌' : '隐藏令牌',
                                      onPressed: _connecting
                                          ? null
                                          : () => setState(
                                              () => _obscureToken =
                                                  !_obscureToken,
                                            ),
                                      icon: Icon(
                                        _obscureToken
                                            ? Icons.visibility_off_outlined
                                            : Icons.visibility_outlined,
                                      ),
                                    ),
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
                                  '令牌仅保存在本次运行的内存中，不会写入 Android 的 Home Assistant 长期令牌。',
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
                            color: const Color(0xFFEAF2FF),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0xFFD6E4FF)),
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
                                'Android 模拟器访问电脑上的 Demo：http://10.0.2.2:8080',
                              ),
                              const _HintLine(
                                '真机 USB 调试：先执行 adb reverse tcp:8080 tcp:8080，再填 http://127.0.0.1:8080',
                              ),
                              const _HintLine(
                                '正式服务器请使用 https://；调试构建可用 http 连接局域网测试服务器',
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          'HA Relay Demo · 仅支持开灯、关灯、开关通断与读取状态',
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
