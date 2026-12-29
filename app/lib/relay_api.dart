import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'models.dart';

/// Generates a fresh 32-character hex idempotency key for one user intent.
String generateRequestId() {
  final random = Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < 16; i++) {
    buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}

/// REST client for the relay server. No Home Assistant token ever enters the app.
class RelayApiClient {
  /// Slightly longer than the relay's default 15-second device timeout.
  /// This lets the server's structured `device_timeout` response arrive
  /// before the HTTP client gives up with a generic `client_timeout`.
  static const Duration defaultTimeout = Duration(seconds: 30);

  RelayApiClient({
    required String baseUrl,
    String token = '',
    http.Client? client,
    Duration timeout = defaultTimeout,
  }) : baseUrl = normalizeBaseUrl(baseUrl),
       token = token.trim(),
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _timeout = timeout;

  final String baseUrl;

  /// Session token obtained from [login]. Empty until the user logs in.
  String token;
  final http.Client _client;
  final bool _ownsClient;
  final Duration _timeout;

  /// Accepts a bare server address (`192.168.1.10:8080`, `relay.example.com`)
  /// or a full `http(s)://` URL. A bare address defaults to plain `http://`.
  static String normalizeBaseUrl(String input) {
    var value = input.trim();
    if (value.isEmpty) {
      throw const FormatException('服务器地址不能为空');
    }
    if (!value.contains('://')) {
      value = 'http://$value';
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw const FormatException(
        '服务器地址格式不正确，例如 192.168.1.10:8080 或 http://example.com',
      );
    }
    if (uri.hasQuery || uri.hasFragment) {
      throw const FormatException('服务器地址不能带查询参数或片段');
    }
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    const bridgePath = '/ws/bridge';
    if (value.endsWith(bridgePath)) {
      value = value.substring(0, value.length - bridgePath.length);
    }
    return value;
  }

  Uri _uri(String path) => Uri.parse('$baseUrl$path');

  Map<String, String> get _headers => {
    if (token.isNotEmpty) 'Authorization': 'Bearer $token',
    'Accept': 'application/json',
    'Content-Type': 'application/json',
  };

  /// Logs in with the server account and stores the returned session token.
  Future<RelayUser> login({
    required String username,
    required String password,
  }) async {
    final response = await _send(
      () => _client.post(
        _uri('/api/v1/login'),
        headers: const {
          'Accept': 'application/json',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'username': username.trim(), 'password': password}),
      ),
    );
    final root = _tryDecodeObject(response.body);
    if (response.statusCode != 200 || root == null || root['ok'] != true) {
      throw _exceptionFrom(response, root);
    }
    final sessionToken = root['token'];
    final rawUser = root['user'];
    if (sessionToken is! String ||
        sessionToken.isEmpty ||
        rawUser is! Map<String, dynamic>) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确',
        statusCode: response.statusCode,
      );
    }
    try {
      final user = RelayUser.fromJson(rawUser);
      token = sessionToken;
      return user;
    } on FormatException catch (error) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确：${error.message}',
        statusCode: response.statusCode,
      );
    }
  }

  Future<DeviceListing> listDevices() async {
    final response = await _send(
      () => _client.get(_uri('/api/v1/devices'), headers: _headers),
    );
    final root = _tryDecodeObject(response.body);
    if (response.statusCode != 200 || root == null || root['ok'] != true) {
      throw _exceptionFrom(response, root);
    }
    try {
      return DeviceListing.fromJson(root);
    } on FormatException catch (error) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确：${error.message}',
        statusCode: response.statusCode,
      );
    }
  }

  /// Reads every entity and its current state from one Home Assistant device.
  Future<List<EntityState>> listEntities(String deviceId) async {
    final id = generateRequestId();
    final response = await _send(
      () => _client.post(
        _uri('/api/v1/devices/${Uri.encodeComponent(deviceId)}/commands'),
        headers: _headers,
        body: jsonEncode({'request_id': id, 'action': 'states.list'}),
      ),
    );
    final root = _tryDecodeObject(response.body);
    if (response.statusCode != 200 || root == null || root['ok'] != true) {
      throw _exceptionFrom(response, root, requestId: id);
    }
    final data = root['data'];
    if (root['request_id'] != id || data is! Map<String, dynamic>) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确',
        statusCode: response.statusCode,
        requestId: id,
      );
    }
    final rawEntities = data['entities'];
    if (rawEntities is! List) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确：缺少实体列表',
        statusCode: response.statusCode,
        requestId: id,
      );
    }
    try {
      return rawEntities.map((item) {
        if (item is! Map<String, dynamic>) {
          throw const FormatException('invalid entity entry');
        }
        return EntityState.fromJson(item);
      }).toList(growable: false);
    } on FormatException catch (error) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确：${error.message}',
        statusCode: response.statusCode,
        requestId: id,
      );
    }
  }

  Future<EntityState> execute({
    required String deviceId,
    required String action,
    required String entityId,
    String? requestId,
    int? brightness,
    num? value,
    String? option,
  }) async {
    final id = requestId ?? generateRequestId();
    final response = await _send(
      () => _client.post(
        _uri('/api/v1/devices/${Uri.encodeComponent(deviceId)}/commands'),
        headers: _headers,
        body: jsonEncode({
          'request_id': id,
          'action': action,
          'entity_id': entityId,
          'brightness': ?brightness,
          'value': ?value,
          'option': ?option,
        }),
      ),
    );
    final root = _tryDecodeObject(response.body);
    if (response.statusCode != 200 || root == null || root['ok'] != true) {
      throw _exceptionFrom(response, root, requestId: id);
    }
    final data = root['data'];
    if (root['request_id'] != id || data is! Map<String, dynamic>) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确',
        statusCode: response.statusCode,
        requestId: id,
      );
    }
    try {
      return EntityState.fromJson(data);
    } on FormatException catch (error) {
      throw RelayApiException(
        code: 'invalid_response',
        message: '服务器响应格式不正确：${error.message}',
        statusCode: response.statusCode,
        requestId: id,
      );
    }
  }

  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }

  Future<http.Response> _send(Future<http.Response> Function() request) async {
    try {
      return await request().timeout(_timeout);
    } on TimeoutException {
      final waited = _timeout.inSeconds > 0
          ? '${_timeout.inSeconds} 秒'
          : '${_timeout.inMilliseconds} 毫秒';
      throw RelayApiException(
        code: 'client_timeout',
        message:
            '请求超时（$waited），中继服务器或网络没有及时响应。'
            '请确认地址 $baseUrl 可在手机浏览器打开，并检查服务器与网络后重试',
      );
    } on SocketException {
      throw RelayApiException(
        code: 'network_error',
        message: '无法连接中继服务器，请检查地址、端口和网络',
      );
    } on HandshakeException {
      throw RelayApiException(
        code: 'tls_error',
        message: 'HTTPS/WSS 证书校验失败，请检查服务器证书',
      );
    } on http.ClientException {
      throw RelayApiException(
        code: 'network_error',
        message: '无法连接中继服务器，请检查地址、端口和网络',
      );
    }
  }

  static Map<String, dynamic>? _tryDecodeObject(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  static Duration? _parseRetryAfter(String? header) {
    final seconds = header == null ? null : int.tryParse(header.trim());
    if (seconds == null || seconds < 0) {
      return null;
    }
    return Duration(seconds: seconds);
  }

  static RelayApiException _exceptionFrom(
    http.Response response,
    Map<String, dynamic>? root, {
    String? requestId,
  }) {
    String? code;
    String? message;
    String? responseRequestId;
    String? deviceCode;
    final rawError = root?['error'];
    if (rawError is Map) {
      if (rawError['code'] is String) {
        code = rawError['code'] as String;
      }
      if (rawError['message'] is String) {
        message = rawError['message'] as String;
      }
      if (rawError['request_id'] is String) {
        responseRequestId = rawError['request_id'] as String;
      }
      if (rawError['device_code'] is String) {
        deviceCode = rawError['device_code'] as String;
      }
    }
    return RelayApiException(
      code: code ?? 'http_${response.statusCode}',
      message: message ?? '请求失败（HTTP ${response.statusCode}）',
      statusCode: response.statusCode,
      requestId: responseRequestId ?? requestId,
      deviceCode: deviceCode,
      retryAfter: _parseRetryAfter(response.headers['retry-after']),
    );
  }
}
