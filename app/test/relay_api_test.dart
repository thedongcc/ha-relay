import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ha_relay_app/models.dart';
import 'package:ha_relay_app/relay_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('RelayApiClient', () {
    test('normalizes bare addresses to http and rejects malformed input', () {
      expect(
        RelayApiClient.normalizeBaseUrl(' https://relay.example.com/// '),
        'https://relay.example.com',
      );
      expect(
        RelayApiClient.normalizeBaseUrl('192.168.1.10:8080'),
        'http://192.168.1.10:8080',
      );
      expect(
        RelayApiClient.normalizeBaseUrl('relay.example.com'),
        'http://relay.example.com',
      );
      expect(
        RelayApiClient.normalizeBaseUrl('http://relay.example.com:8080/ws/bridge'),
        'http://relay.example.com:8080',
      );
      expect(
        RelayApiClient.normalizeBaseUrl('192.168.1.10:8080/'),
        'http://192.168.1.10:8080',
      );
      expect(
        () => RelayApiClient.normalizeBaseUrl(''),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RelayApiClient.normalizeBaseUrl('ftp://relay.example.com'),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RelayApiClient.normalizeBaseUrl(
          'https://relay.example.com?debug=1',
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => RelayApiClient.normalizeBaseUrl('relay.example.com:8080#frag'),
        throwsA(isA<FormatException>()),
      );
    });

    test('login posts username and password and stores the session token', () async {
      late http.Request seen;
      final client = RelayApiClient(
        baseUrl: '192.168.1.10:8080',
        client: MockClient((request) async {
          seen = request;
          return http.Response(
            jsonEncode({
              'ok': true,
              'token': 'session-token-1',
              'user': {'user_id': 'admin', 'display_name': 'admin'},
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final user = await client.login(username: 'admin', password: 'secret');

      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'http://192.168.1.10:8080/api/v1/login');
      expect(jsonDecode(seen.body), {'username': 'admin', 'password': 'secret'});
      expect(seen.headers.containsKey('authorization'), isFalse);
      expect(user.userId, 'admin');
      expect(client.token, 'session-token-1');
    });

    test('login failure maps to a non-retryable RelayApiException', () async {
      final client = RelayApiClient(
        baseUrl: 'http://relay.example.com',
        client: MockClient((request) async {
          return http.Response(
            jsonEncode({
              'ok': false,
              'error': {'code': 'invalid_credentials', 'message': '用户名或密码错误'},
            }),
            401,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      await expectLater(
        client.login(username: 'admin', password: 'bad'),
        throwsA(
          isA<RelayApiException>()
              .having((error) => error.code, 'code', 'invalid_credentials')
              .having((error) => error.statusCode, 'statusCode', 401)
              .having((error) => error.isRetryable, 'isRetryable', isFalse)
              .having((error) => error.message, 'message', '用户名或密码错误'),
        ),
      );
      expect(client.token, isEmpty);
    });

    test('listDevices sends the session token and parses the listing', () async {
      late http.Request seen;
      final client = RelayApiClient(
        baseUrl: 'https://relay.example.com/',
        token: ' demo-token ',
        client: MockClient((request) async {
          seen = request;
          return http.Response(
            jsonEncode({
              'ok': true,
              'user': {'user_id': 'admin', 'display_name': 'admin'},
              'devices': [
                {
                  'device_id': 'ha_001',
                  'name': '我的家',
                  'online': true,
                  'connected_at': '2026-01-01T00:00:00Z',
                  'last_seen_at': '2026-01-01T00:00:00Z',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final listing = await client.listDevices();

      expect(seen.method, 'GET');
      expect(seen.url.toString(), 'https://relay.example.com/api/v1/devices');
      expect(seen.headers['authorization'], 'Bearer demo-token');
      expect(seen.headers['accept'], 'application/json');
      expect(listing.user.userId, 'admin');
      expect(listing.devices, hasLength(1));
      expect(listing.devices.single.deviceId, 'ha_001');
      expect(listing.devices.single.name, '我的家');
      expect(listing.devices.single.online, isTrue);
    });

    test('listEntities posts states.list and parses every entity', () async {
      late http.Request seen;
      final client = RelayApiClient(
        baseUrl: 'http://relay.example.com:8080',
        token: 'session-token',
        client: MockClient((request) async {
          seen = request;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'ok': true,
              'request_id': body['request_id'],
              'data': {
                'count': 2,
                'entities': [
                  {
                    'entity_id': 'light.kitchen',
                    'state': 'on',
                    'attributes': {'friendly_name': '厨房灯'},
                    'last_changed': '2026-01-01T00:00:00Z',
                    'last_updated': null,
                  },
                  {
                    'entity_id': 'sensor.temperature',
                    'state': '24.5',
                    'attributes': {
                      'friendly_name': '室内温度',
                      'unit_of_measurement': '°C',
                    },
                  },
                ],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final entities = await client.listEntities('ha_001');

      expect(seen.method, 'POST');
      expect(
        seen.url.toString(),
        'http://relay.example.com:8080/api/v1/devices/ha_001/commands',
      );
      expect(seen.headers['authorization'], 'Bearer session-token');
      final body = jsonDecode(seen.body) as Map<String, dynamic>;
      expect(body['action'], 'states.list');
      expect(body.keys, isNot(contains('entity_id')));
      expect(body['request_id'], isA<String>());
      expect(entities, hasLength(2));
      expect(entities.first.entityId, 'light.kitchen');
      expect(entities.first.isOn, isTrue);
      expect(entities.last.unit, '°C');
    });

    test(
      'execute posts an idempotent command and parses EntityState',
      () async {
        late http.Request seen;
        final client = RelayApiClient(
          baseUrl: 'https://relay.example.com',
          token: 'demo-token',
          client: MockClient((request) async {
            seen = request;
            return http.Response(
              jsonEncode({
                'ok': true,
                'request_id': 'req-1',
                'data': {
                  'entity_id': 'light.kitchen',
                  'state': 'on',
                  'attributes': {'friendly_name': '厨房灯', 'brightness': 255},
                  'last_changed': '2026-01-01T00:00:00Z',
                  'last_updated': null,
                },
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }),
        );

        final state = await client.execute(
          deviceId: 'ha_001',
          action: 'light.turn_on',
          entityId: 'light.kitchen',
          requestId: 'req-1',
        );

        expect(seen.method, 'POST');
        expect(
          seen.url.toString(),
          'https://relay.example.com/api/v1/devices/ha_001/commands',
        );
        expect(seen.headers['authorization'], 'Bearer demo-token');
        expect(seen.headers['content-type'], contains('application/json'));
        expect(jsonDecode(seen.body), {
          'request_id': 'req-1',
          'action': 'light.turn_on',
          'entity_id': 'light.kitchen',
        });
        expect(state.entityId, 'light.kitchen');
        expect(state.isOn, isTrue);
        expect(state.friendlyName, '厨房灯');
        expect(state.attributes['brightness'], 255);
        expect(state.lastChanged, '2026-01-01T00:00:00Z');
        expect(state.lastUpdated, isNull);
      },
    );

    test('maps a structured problem response to RelayApiException', () async {
      final client = RelayApiClient(
        baseUrl: 'https://relay.example.com',
        token: 'demo-token',
        client: MockClient((request) async {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'ok': false,
                'error': {
                  'code': 'device_timeout',
                  'message': 'HAOS 未在时限内返回结果',
                  'request_id': 'server-req',
                  'device_code': 'ha_timeout',
                },
              }),
            ),
            504,
            headers: {
              'content-type': 'application/problem+json; charset=utf-8',
              'retry-after': '2',
            },
          );
        }),
      );

      RelayApiException? captured;
      try {
        await client.execute(
          deviceId: 'ha_001',
          action: 'light.turn_on',
          entityId: 'light.kitchen',
          requestId: 'fixed-request-id',
        );
      } on RelayApiException catch (error) {
        captured = error;
      }

      expect(captured, isNotNull);
      expect(captured!.code, 'device_timeout');
      expect(captured.message, 'HAOS 未在时限内返回结果');
      expect(captured.statusCode, 504);
      expect(captured.requestId, 'server-req');
      expect(captured.deviceCode, 'ha_timeout');
      expect(captured.retryAfter, const Duration(seconds: 2));
      expect(captured.isRetryable, isTrue);
    });

    test('execute serializes optional control parameters only when present', () async {
      final requests = <http.Request>[];
      final client = RelayApiClient(
        baseUrl: 'https://relay.example.com',
        token: 'demo-token',
        client: MockClient((request) async {
          requests.add(request);
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final attributes = <String, dynamic>{'friendly_name': '测试实体'};
          if (body.containsKey('brightness')) {
            attributes['brightness'] = body['brightness'];
          }
          final state = body.containsKey('option')
              ? body['option']
              : body.containsKey('value')
              ? body['value'].toString()
              : 'on';
          return http.Response(
            jsonEncode({
              'ok': true,
              'request_id': body['request_id'],
              'data': {
                'entity_id': body['entity_id'],
                'state': state,
                'attributes': attributes,
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );

      final light = await client.execute(
        deviceId: 'ha_001',
        action: 'light.turn_on',
        entityId: 'light.kitchen',
        brightness: 128,
        requestId: 'req-light',
      );
      final number = await client.execute(
        deviceId: 'ha_001',
        action: 'number.set_value',
        entityId: 'number.demo_level',
        value: 37.5,
        requestId: 'req-number',
      );
      final select = await client.execute(
        deviceId: 'ha_001',
        action: 'select.select_option',
        entityId: 'select.demo_mode',
        option: 'sleep',
        requestId: 'req-select',
      );

      expect(jsonDecode(requests[0].body), {
        'request_id': 'req-light',
        'action': 'light.turn_on',
        'entity_id': 'light.kitchen',
        'brightness': 128,
      });
      expect(jsonDecode(requests[1].body), {
        'request_id': 'req-number',
        'action': 'number.set_value',
        'entity_id': 'number.demo_level',
        'value': 37.5,
      });
      expect(jsonDecode(requests[2].body), {
        'request_id': 'req-select',
        'action': 'select.select_option',
        'entity_id': 'select.demo_mode',
        'option': 'sleep',
      });
      expect(light.brightness, 128);
      expect(number.numericValue, 37.5);
      expect(select.currentOption, 'sleep');
    });

    test(
      'falls back to the outgoing request id when error body is absent',
      () async {
        final client = RelayApiClient(
          baseUrl: 'https://relay.example.com',
          token: 'demo-token',
          client: MockClient((request) async => http.Response('not json', 502)),
        );

        await expectLater(
          client.execute(
            deviceId: 'ha_001',
            action: 'light.turn_on',
            entityId: 'light.kitchen',
            requestId: 'fixed-request-id',
          ),
          throwsA(
            isA<RelayApiException>()
                .having((error) => error.code, 'code', 'http_502')
                .having(
                  (error) => error.requestId,
                  'requestId',
                  'fixed-request-id',
                )
                .having((error) => error.isRetryable, 'isRetryable', isTrue),
          ),
        );
      },
    );

    test('does not mark a 401 invalid_token as retryable', () async {
      final client = RelayApiClient(
        baseUrl: 'https://relay.example.com',
        token: 'bad-token',
        client: MockClient((request) async {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'ok': false,
                'error': {'code': 'invalid_token', 'message': '登录已失效，请重新登录'},
              }),
            ),
            401,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      await expectLater(
        client.listDevices(),
        throwsA(
          isA<RelayApiException>()
              .having((error) => error.code, 'code', 'invalid_token')
              .having((error) => error.statusCode, 'statusCode', 401)
              .having((error) => error.isRetryable, 'isRetryable', isFalse)
              .having((error) => error.message, 'message', '登录已失效，请重新登录'),
        ),
      );
    });

    test('maps a transport timeout to client_timeout', () async {
      final client = RelayApiClient(
        baseUrl: 'https://relay.example.com',
        token: 'demo-token',
        timeout: const Duration(milliseconds: 20),
        client: MockClient((request) async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          return http.Response('{}', 200);
        }),
      );

      await expectLater(
        client.listDevices(),
        throwsA(
          isA<RelayApiException>()
              .having((error) => error.code, 'code', 'client_timeout')
              .having((error) => error.isRetryable, 'isRetryable', isTrue)
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains('20 毫秒'),
                  contains('https://relay.example.com'),
                  contains('网络'),
                ),
              ),
        ),
      );
    });

    test(
      'default HTTP timeout leaves headroom for the server device timeout',
      () {
        expect(
          RelayApiClient.defaultTimeout,
          greaterThan(const Duration(seconds: 15)),
        );
        expect(RelayApiClient.defaultTimeout, const Duration(seconds: 30));
      },
    );

    test('generateRequestId returns fresh 32-character lowercase hex ids', () {
      final ids = List.generate(100, (_) => generateRequestId());
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
      }
      expect(ids.toSet(), hasLength(100));
    });

    test('infers control kinds and attribute helpers for supported domains', () {
      expect(inferControlKind('light.kitchen'), ControlKind.toggle);
      expect(inferControlKind('switch.plug'), ControlKind.toggle);
      expect(inferControlKind('button.scene'), ControlKind.button);
      expect(inferControlKind('scene.movie'), ControlKind.button);
      expect(inferControlKind('script.welcome'), ControlKind.button);
      expect(inferControlKind('number.level'), ControlKind.number);
      expect(inferControlKind('input_number.level'), ControlKind.number);
      expect(inferControlKind('select.mode'), ControlKind.select);
      expect(inferControlKind('input_select.mode'), ControlKind.select);
      expect(inferControlKind('sensor.temperature'), ControlKind.status);

      const light = EntityState(
        entityId: 'light.kitchen',
        state: 'on',
        attributes: {'brightness': 102},
      );
      expect(light.brightness, 102);
      expect(
        const EntityState(entityId: 'light.off', state: 'off', attributes: {}).brightness,
        isNull,
      );
      expect(
        light.isUnavailable,
        isFalse,
      );
      expect(
        const EntityState(entityId: 'light.x', state: 'unavailable', attributes: {}).isUnavailable,
        isTrue,
      );
      const number = EntityState(
        entityId: 'number.level',
        state: '42.5',
        attributes: {'min': 0, 'max': 100, 'step': 0.5},
      );
      expect(number.numericValue, 42.5);
      expect(number.numericAttribute('max'), 100);
      expect(number.numericAttribute('step'), 0.5);
      const select = EntityState(
        entityId: 'select.mode',
        state: 'normal',
        attributes: {'options': ['normal', 'sleep']},
      );
      expect(select.currentOption, 'normal');
      expect(select.options, ['normal', 'sleep']);
    });
  });
}
