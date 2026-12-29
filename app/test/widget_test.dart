import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ha_relay_app/models.dart';
import 'package:ha_relay_app/relay_api.dart';
import 'package:ha_relay_app/relay_app.dart';
import 'package:ha_relay_app/store.dart';

const _listing = DeviceListing(
  user: RelayUser(userId: 'admin', displayName: '演示用户'),
  devices: [
    RelayDevice(deviceId: 'ha_001', name: '主屋 HAOS', online: true),
    RelayDevice(deviceId: 'ha_002', name: '车库 HAOS', online: false),
  ],
);

Map<String, List<EntityState>> _sampleEntities() => {
  'ha_001': const [
    EntityState(
      entityId: 'light.kitchen',
      state: 'off',
      attributes: {'friendly_name': '厨房灯'},
    ),
    EntityState(
      entityId: 'sensor.temperature',
      state: '24.5',
      attributes: {'friendly_name': '室内温度', 'unit_of_measurement': '°C'},
    ),
  ],
  'ha_002': const [
    EntityState(
      entityId: 'light.kitchen',
      state: 'on',
      attributes: {'friendly_name': '车库灯'},
    ),
  ],
};

class _RecordedCall {
  _RecordedCall({
    required this.deviceId,
    required this.action,
    required this.entityId,
    this.requestId,
  });

  final String deviceId;
  final String action;
  final String entityId;
  final String? requestId;
}

class _FakeRelayApi implements RelayApiClient {
  _FakeRelayApi({
    required this.listing,
    required Map<String, List<EntityState>> entities,
    this.failFirstCommands = 0,
  }) : entities = {
         for (final entry in entities.entries)
           entry.key: List<EntityState>.of(entry.value),
       };

  DeviceListing listing;
  final Map<String, List<EntityState>> entities;
  int failFirstCommands;
  Object? loginError;
  Object? listError;
  int loginCalls = 0;

  @override
  String baseUrl = '';

  @override
  String token = '';

  bool closed = false;
  final List<_RecordedCall> calls = [];

  @override
  Future<RelayUser> login({
    required String username,
    required String password,
  }) async {
    loginCalls++;
    final error = loginError;
    if (error != null) {
      throw error;
    }
    token = 'session-token';
    return listing.user;
  }

  @override
  Future<DeviceListing> listDevices() async {
    final error = listError;
    if (error != null) {
      throw error;
    }
    return listing;
  }

  @override
  Future<List<EntityState>> listEntities(String deviceId) async {
    calls.add(
      _RecordedCall(deviceId: deviceId, action: 'states.list', entityId: ''),
    );
    return List<EntityState>.of(entities[deviceId] ?? const []);
  }

  @override
  Future<EntityState> execute({
    required String deviceId,
    required String action,
    required String entityId,
    String? requestId,
  }) async {
    calls.add(
      _RecordedCall(
        deviceId: deviceId,
        action: action,
        entityId: entityId,
        requestId: requestId,
      ),
    );
    final list = entities.putIfAbsent(deviceId, () => <EntityState>[]);
    final idx = list.indexWhere((e) => e.entityId == entityId);
    final current = idx >= 0
        ? list[idx]
        : EntityState(entityId: entityId, state: 'off', attributes: const {});
    if (failFirstCommands > 0) {
      failFirstCommands--;
      throw RelayApiException(
        code: 'device_timeout',
        message: 'HAOS 未在时限内返回结果',
        statusCode: 504,
        requestId: requestId,
      );
    }
    final nextState = action.endsWith('.turn_on')
        ? 'on'
        : action.endsWith('.turn_off')
        ? 'off'
        : current.state;
    final next = EntityState(
      entityId: entityId,
      state: nextState,
      attributes: current.attributes,
    );
    if (idx >= 0) {
      list[idx] = next;
    } else {
      list.add(next);
    }
    return next;
  }

  @override
  void close() {
    closed = true;
  }
}

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('启动自动登录、底部三界面切换、每台 HAOS 面板独立且自动匹配', (
    tester,
  ) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: const SavedConnection(
        baseUrl: 'http://relay.example.com:8080',
        username: 'admin',
        password: 'secret',
        token: 'old-token',
      ),
      snapshot: CachedSnapshot(
        devices: List<RelayDevice>.of(_listing.devices),
        entities: _sampleEntities(),
      ),
      lastSyncedAt: DateTime(2026, 12, 29, 12, 0, 0),
    );

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (baseUrl) {
          fake.baseUrl = baseUrl;
          return fake;
        },
      ),
    );
    await tester.pumpAndSettle();

    expect(fake.loginCalls, 1);
    expect(find.text('HAOS 面板'), findsOneWidget);
    expect(find.byKey(const Key('bottom-nav')), findsOneWidget);
    expect(
      fake.calls.where((c) => c.action == 'states.list'),
      isEmpty,
      reason: '进入页面不应自动同步',
    );

    // 切到“设置”，在隐藏的实体库中把 ha_001 的灯和温度加入面板（无需选开关/状态）
    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    expect(find.text('开关'), findsNothing);
    expect(find.text('状态显示'), findsNothing);

    await tester.tap(find.byKey(const Key('library-toggle-light.kitchen')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('library-toggle-sensor.temperature')));
    await tester.pumpAndSettle();

    // 切到“设备”，选择 ha_002 并跳回独立面板
    await tester.tap(find.byKey(const Key('nav-devices')));
    await tester.pumpAndSettle();
    expect(find.text('主屋 HAOS'), findsOneWidget);
    expect(find.text('车库 HAOS'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '切换面板').last);
    await tester.pumpAndSettle();
    expect(store.selectedDeviceId, 'ha_002');

    // ha_002 面板为空，且开关因离线禁用
    expect(find.textContaining('车库 HAOS 的面板还是空的'), findsOneWidget);

    // 切回主屋 HAOS，验证自动匹配为开关/状态并可控制
    await tester.tap(find.byKey(const Key('switcher-device-ha_001')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('panel-switch-ha_001|light.kitchen')), findsOneWidget);
    expect(
      find.byKey(const Key('panel-status-ha_001|sensor.temperature')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('panel-switch-ha_001|light.kitchen')));
    await tester.pumpAndSettle();
    expect(
      fake.calls.any(
        (c) =>
            c.deviceId == 'ha_001' &&
            c.entityId == 'light.kitchen' &&
            c.action == 'light.turn_on',
      ),
      isTrue,
    );
  });

  testWidgets('手动同步会拉取在线设备实体并更新缓存', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: const SavedConnection(
        baseUrl: 'http://relay.example.com:8080',
        username: 'admin',
        password: 'secret',
      ),
    );
    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('sync-button')));
    await tester.pumpAndSettle();

    final listedDevices = fake.calls
        .where((c) => c.action == 'states.list')
        .map((c) => c.deviceId)
        .toList();
    expect(listedDevices, ['ha_001']);
    expect(store.lastSyncedAt, isNotNull);
  });

  testWidgets('指令超时显示重试横幅且复用同一 request_id', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(
      listing: const DeviceListing(
        user: RelayUser(userId: 'admin', displayName: '演示用户'),
        devices: [RelayDevice(deviceId: 'ha_001', name: '主屋 HAOS', online: true)],
      ),
      entities: {
        'ha_001': const [
          EntityState(
            entityId: 'light.kitchen',
            state: 'off',
            attributes: {'friendly_name': '厨房灯'},
          ),
        ],
      },
      failFirstCommands: 1,
    );
    final store = MemoryAppStore(
      connection: const SavedConnection(
        baseUrl: 'http://relay.example.com:8080',
        username: 'admin',
        password: 'secret',
      ),
      panelItems: const [
        PanelItem(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'light.kitchen',
          title: '厨房灯',
        ),
      ],
      snapshot: CachedSnapshot(
        devices: const [
          RelayDevice(deviceId: 'ha_001', name: '主屋 HAOS', online: true),
        ],
        entities: {
          'ha_001': [
            EntityState(
              entityId: 'light.kitchen',
              state: 'off',
              attributes: {'friendly_name': '厨房灯'},
            ),
          ],
        },
      ),
    );
    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('panel-switch-ha_001|light.kitchen')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('retry-command-banner')), findsOneWidget);

    await tester.tap(find.byKey(const Key('retry-command-button')));
    await tester.pumpAndSettle();

    final cmds = fake.calls.where((c) => c.action == 'light.turn_on').toList();
    expect(cmds, hasLength(2));
    expect(cmds[0].requestId, cmds[1].requestId);
  });

  testWidgets('退出登录清除密码和会话并回到登录页', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: const SavedConnection(
        baseUrl: 'http://relay.example.com:8080',
        username: 'admin',
        password: 'secret',
        token: 'session-token',
      ),
    );
    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (baseUrl) {
          fake.baseUrl = baseUrl;
          return fake;
        },
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('nav-settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('logout-button')));
    await tester.pumpAndSettle();

    expect(find.text('连接并进入面板'), findsOneWidget);
    expect(store.connection?.password, isEmpty);
    expect(store.connection?.token, isEmpty);
    expect(store.connection?.baseUrl, 'http://relay.example.com:8080');
    expect(store.connection?.username, 'admin');
  });
}