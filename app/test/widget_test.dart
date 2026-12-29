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
      state: 'on',
      attributes: {'friendly_name': '厨房灯', 'brightness': 102},
    ),
    EntityState(
      entityId: 'switch.demo_plug',
      state: 'off',
      attributes: {'friendly_name': '演示插座'},
    ),
    EntityState(
      entityId: 'sensor.temperature',
      state: '24.5',
      attributes: {'friendly_name': '室内温度', 'unit_of_measurement': '°C'},
    ),
    EntityState(
      entityId: 'number.demo_level',
      state: '42',
      attributes: {
        'friendly_name': '目标亮度',
        'min': 0,
        'max': 100,
        'step': 1,
      },
    ),
    EntityState(
      entityId: 'select.demo_mode',
      state: 'normal',
      attributes: {
        'friendly_name': '模式',
        'options': ['normal', 'sleep', 'eco'],
      },
    ),
    EntityState(
      entityId: 'button.demo_scene',
      state: 'idle',
      attributes: {'friendly_name': '场景按钮'},
    ),
  ],
  'ha_002': const [
    EntityState(
      entityId: 'light.garage',
      state: 'off',
      attributes: {'friendly_name': '车库灯'},
    ),
  ],
};

const _savedConnection = SavedConnection(
  baseUrl: 'http://relay.example.com:8080',
  username: 'owner',
  password: 'secret',
  token: 'old-token',
);

class _RecordedCall {
  _RecordedCall({
    required this.deviceId,
    required this.action,
    required this.entityId,
    this.requestId,
    this.brightness,
    this.value,
    this.option,
  });

  final String deviceId;
  final String action;
  final String entityId;
  final String? requestId;
  final int? brightness;
  final num? value;
  final String? option;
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
    if (error != null) throw error;
    token = 'session-token';
    return listing.user;
  }

  @override
  Future<DeviceListing> listDevices() async {
    final error = listError;
    if (error != null) throw error;
    return listing;
  }

  @override
  Future<List<EntityState>> listEntities(String deviceId) async {
    calls.add(
      _RecordedCall(
        deviceId: deviceId,
        action: 'states.list',
        entityId: '',
      ),
    );
    return List<EntityState>.of(entities[deviceId] ?? const []);
  }

  @override
  Future<EntityState> execute({
    required String deviceId,
    required String action,
    required String entityId,
    String? requestId,
    int? brightness,
    num? value,
    String? option,
  }) async {
    calls.add(
      _RecordedCall(
        deviceId: deviceId,
        action: action,
        entityId: entityId,
        requestId: requestId,
        brightness: brightness,
        value: value,
        option: option,
      ),
    );
    if (failFirstCommands > 0) {
      failFirstCommands--;
      throw RelayApiException(
        code: 'device_timeout',
        message: 'HAOS 未在时限内返回结果',
        statusCode: 504,
        requestId: requestId,
      );
    }
    final list = entities.putIfAbsent(deviceId, () => <EntityState>[]);
    final index = list.indexWhere((entity) => entity.entityId == entityId);
    final current = index >= 0
        ? list[index]
        : EntityState(entityId: entityId, state: 'off', attributes: const {});
    final attributes = Map<String, dynamic>.from(current.attributes);
    var nextState = current.state;
    if (action == 'light.turn_on') {
      nextState = 'on';
      if (brightness != null) {
        attributes['brightness'] = brightness;
      } else if ((attributes['brightness'] as num? ?? 0) <= 0) {
        attributes['brightness'] = 255;
      }
    } else if (action == 'light.turn_off') {
      nextState = 'off';
      attributes.remove('brightness');
    } else if (action == 'switch.turn_on') {
      nextState = 'on';
    } else if (action == 'switch.turn_off') {
      nextState = 'off';
    } else if (action.endsWith('.set_value') && value != null) {
      nextState = value == value.roundToDouble()
          ? value.round().toString()
          : value.toString();
    } else if (action.endsWith('.select_option') && option != null) {
      nextState = option;
    } else if (action == 'button.press') {
      nextState = 'pressed';
    } else if (action == 'scene.turn_on') {
      nextState = 'on';
    }
    final next = EntityState(
      entityId: entityId,
      state: nextState,
      attributes: attributes,
    );
    if (index >= 0) {
      list[index] = next;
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

Future<void> _tapNav(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text(label),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _panelScrollable() {
  return find
      .descendant(
        of: find.byKey(const PageStorageKey('panel-scroll')),
        matching: find.byType(Scrollable),
      )
      .first;
}

Future<void> _scrollPanelTo(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(
    target,
    220,
    scrollable: _panelScrollable(),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('首次启动直接进入主界面，没有登录门面或令牌输入框', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore();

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

    expect(fake.loginCalls, 0);
    expect(find.text('控制面板'), findsOneWidget);
    expect(find.text('还没有设备'), findsOneWidget);
    expect(find.byKey(const ValueKey('save-connect-button')), findsNothing);
    expect(find.byKey(const ValueKey('base-url-field')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('empty-state-action')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('base-url-field')), findsOneWidget);
    expect(find.byKey(const ValueKey('username-field')), findsOneWidget);
    final passwordField = tester.widget<TextField>(
      find.byKey(const ValueKey('password-field')),
    );
    expect(passwordField.obscureText, isFalse);
    expect(passwordField.keyboardType, TextInputType.text);
    final usernameField = tester.widget<TextField>(
      find.byKey(const ValueKey('username-field')),
    );
    expect(usernameField.obscureText, isFalse);
    expect(usernameField.keyboardType, TextInputType.text);
    expect(find.byKey(const ValueKey('token-field')), findsNothing);
    expect(find.textContaining('用户令牌'), findsNothing);
    expect(find.textContaining('安全键盘'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('base-url-field')),
      'relay.example.com:8080',
    );
    await tester.enterText(find.byKey(const ValueKey('username-field')), 'owner');
    await tester.enterText(find.byKey(const ValueKey('password-field')), 'secret');
    await tester.ensureVisible(find.byKey(const ValueKey('save-connect-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('save-connect-button')));
    await tester.pumpAndSettle();

    expect(fake.loginCalls, 1);
    expect(fake.baseUrl, 'http://relay.example.com:8080');
    expect(find.text('控制面板'), findsOneWidget);
    expect(find.text('控制面板还是空的'), findsOneWidget);
    expect(
      fake.calls.where((call) => call.action == 'states.list'),
      isEmpty,
      reason: '自动登录后不应批量拉取所有实体，由用户按需同步',
    );
    expect(store.connection?.baseUrl, 'http://relay.example.com:8080');
    expect(store.connection?.username, 'owner');
    expect(store.connection?.password, 'secret');
    expect(store.connection?.token, 'session-token');
    expect(store.selectedDeviceId, 'ha_001');
  });

  testWidgets('搜索全部实体加入面板，同步后可开灯、调亮度并控制各类实体', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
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

    // 还没有实体状态，先同步一次。
    await tester.tap(find.byKey(const ValueKey('sync-states-button')));
    await tester.pumpAndSettle();
    expect(
      fake.calls.where((call) => call.action == 'states.list').map((c) => c.deviceId),
      ['ha_001'],
      reason: '只拉取在线设备的实体',
    );
    expect(store.snapshot.entities['ha_001'], hasLength(6));
    expect(store.snapshot.entities.containsKey('ha_002'), isFalse);
    expect(store.lastSyncedAt, isNotNull);

    // 打开“全部实体”管理弹层，逐个搜索并加入五种控制示例。
    await tester.tap(find.byKey(const ValueKey('manage-entities-button')));
    await tester.pumpAndSettle();
    expect(find.text('全部 HAOS 实体 6 个，已加入面板 0 个'), findsOneWidget);

    Future<void> addFromLibrary(String query, String entityId) async {
      await tester.enterText(find.byKey(const ValueKey('manager-search')), query);
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('manage-toggle-$entityId')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('manage-toggle-$entityId')));
      await tester.pumpAndSettle();
    }

    await addFromLibrary('厨房', 'light.kitchen');
    await addFromLibrary('演示插座', 'switch.demo_plug');
    await addFromLibrary('目标亮度', 'number.demo_level');
    await addFromLibrary('模式', 'select.demo_mode');
    await addFromLibrary('场景按钮', 'button.demo_scene');
    expect(find.text('全部 HAOS 实体 6 个，已加入面板 5 个'), findsOneWidget);
    expect(find.text('移除'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('manager-close-button')));
    await tester.pumpAndSettle();

    // 调试亮度：初始 102/255（40%）。
    await _scrollPanelTo(tester, find.byKey(const ValueKey('toggle-light.kitchen')));
    await tester.tap(find.byKey(const ValueKey('toggle-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'light.turn_off');
    expect(fake.calls.last.brightness, isNull);

    await tester.tap(find.byKey(const ValueKey('toggle-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'light.turn_on');
    expect(fake.calls.last.brightness, isNull);

    await _scrollPanelTo(tester, find.byKey(const ValueKey('brightness-down-light.kitchen')));
    await tester.tap(find.byKey(const ValueKey('brightness-down-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'light.turn_on');
    expect(fake.calls.last.brightness, 230);
    expect((fake.entities['ha_001']!.first.attributes['brightness']), 230);

    await tester.tap(find.byKey(const ValueKey('brightness-up-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.brightness, 255);

    // 开关。
    await _scrollPanelTo(tester, find.byKey(const ValueKey('toggle-switch.demo_plug')));
    await tester.tap(find.byKey(const ValueKey('toggle-switch.demo_plug')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'switch.turn_on');
    expect(fake.calls.last.entityId, 'switch.demo_plug');

    // 数值实体：滑动结束发送 number.set_value + value。
    await _scrollPanelTo(
      tester,
      find.byKey(const ValueKey('number-slider-number.demo_level')),
    );
    tester
        .widget<Slider>(find.byKey(const ValueKey('number-slider-number.demo_level')))
        .onChangeEnd!(75);
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'number.set_value');
    expect(fake.calls.last.value, 75);
    expect(fake.entities['ha_001']!.firstWhere((e) => e.entityId == 'number.demo_level').state, '75');

    // 下拉选项。
    await _scrollPanelTo(tester, find.byKey(const ValueKey('select-select.demo_mode')));
    await tester.tap(find.byKey(const ValueKey('select-select.demo_mode')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('sleep').last);
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'select.select_option');
    expect(fake.calls.last.option, 'sleep');

    // 按钮实体。
    await _scrollPanelTo(tester, find.byKey(const ValueKey('action-button.demo_scene')));
    await tester.tap(find.byKey(const ValueKey('action-button.demo_scene')));
    await tester.pumpAndSettle();
    expect(fake.calls.last.action, 'button.press');
    expect(fake.calls.last.entityId, 'button.demo_scene');

    // 面板定义本地持久化，状态快照也已更新。
    expect(store.panelItems.map((item) => item.entityId).toSet(), {
      'light.kitchen',
      'switch.demo_plug',
      'number.demo_level',
      'select.demo_mode',
      'button.demo_scene',
    });
    expect(
      store.snapshot.entities['ha_001']!.firstWhere((e) => e.entityId == 'light.kitchen').attributes['brightness'],
      255,
    );
  });

  testWidgets('有保存配置时后台自动登录并直接显示缓存面板，但不自动同步', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
      panelItems: const [
        PanelItem(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'light.kitchen',
          title: '厨房灯',
        ),
      ],
      snapshot: CachedSnapshot(
        devices: List<RelayDevice>.of(_listing.devices),
        entities: _sampleEntities(),
      ),
      lastSyncedAt: DateTime(2026, 12, 29, 12, 0, 0),
    );

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    expect(fake.loginCalls, 1);
    expect(find.text('控制面板'), findsOneWidget);
    expect(find.byKey(const ValueKey('toggle-light.kitchen')), findsOneWidget);
    expect(find.textContaining('最近同步 12:00:00'), findsOneWidget);
    expect(
      fake.calls.where((call) => call.action == 'states.list'),
      isEmpty,
      reason: '启动只自动登录和列设备，不自动批量拉取全部实体',
    );
    expect(store.connection?.token, 'session-token');
    expect(store.connection?.password, 'secret');
  });

  testWidgets('手动同步只拉在线设备，离线 HAOS 面板独立且不可操作', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
      panelItems: const [
        PanelItem(id: 1, deviceId: 'ha_001', entityId: 'light.kitchen', title: '厨房灯'),
        PanelItem(id: 2, deviceId: 'ha_002', entityId: 'light.garage', title: '车库灯'),
      ],
    );

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('sync-button')));
    await tester.pumpAndSettle();
    expect(
      fake.calls.where((call) => call.action == 'states.list').map((call) => call.deviceId),
      ['ha_001'],
    );

    await _tapNav(tester, '设备');
    expect(find.text('共 2 台 HAOS · 1 台在线'), findsOneWidget);
    expect(find.text('主屋 HAOS'), findsOneWidget);
    expect(find.text('车库 HAOS'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('open-device-ha_002')));
    await tester.pumpAndSettle();
    expect(store.selectedDeviceId, 'ha_002');
    expect(find.text('控制面板'), findsOneWidget);
    await _scrollPanelTo(tester, find.byKey(const ValueKey('toggle-light.garage')));
    final commandsBefore = fake.calls.where((c) => c.action != 'states.list').length;
    await tester.tap(find.byKey(const ValueKey('toggle-light.garage')));
    await tester.pumpAndSettle();
    expect(
      fake.calls.where((c) => c.action != 'states.list').length,
      commandsBefore,
      reason: '离线设备的控件必须禁用',
    );

    // 多设备时面板顶部可通过设备 chip 切回，每台面板独立。
    await tester.tap(find.byKey(const ValueKey('device-chip-ha_001')));
    await tester.pumpAndSettle();
    expect(store.selectedDeviceId, 'ha_001');
    expect(find.byKey(const ValueKey('toggle-light.kitchen')), findsOneWidget);
  });

  testWidgets('命令失败展示重试，重试沿用同一幂等请求和参数', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(
      listing: _listing,
      entities: _sampleEntities(),
      failFirstCommands: 1,
    );
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
      panelItems: const [
        PanelItem(id: 1, deviceId: 'ha_001', entityId: 'light.kitchen', title: '厨房灯'),
      ],
      snapshot: CachedSnapshot(
        devices: List<RelayDevice>.of(_listing.devices),
        entities: _sampleEntities(),
      ),
      lastSyncedAt: DateTime(2026, 12, 29, 12, 0, 0),
    );

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    await _scrollPanelTo(tester, find.byKey(const ValueKey('brightness-up-light.kitchen')));
    await tester.tap(find.byKey(const ValueKey('brightness-up-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls, hasLength(1));
    expect(fake.calls.single.brightness, 128);
    expect(find.byKey(const ValueKey('retry-light.kitchen')), findsOneWidget);
    expect(find.text('HAOS 未在时限内返回结果'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('retry-light.kitchen')));
    await tester.pumpAndSettle();
    expect(fake.calls, hasLength(2));
    expect(fake.calls.last.action, 'light.turn_on');
    expect(fake.calls.last.brightness, 128);
    expect(fake.calls.last.requestId, isNotNull);
    expect(fake.calls.last.requestId, fake.calls.first.requestId);
    expect(find.byKey(const ValueKey('retry-light.kitchen')), findsNothing);
    expect(
      fake.entities['ha_001']!.first.attributes['brightness'],
      128,
    );
    expect(
      store.snapshot.entities['ha_001']!.first.attributes['brightness'],
      128,
    );
  });

  testWidgets('设置页保留明文输入和服务器配置，可清空实体缓存但不丢面板', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
      panelItems: const [
        PanelItem(id: 1, deviceId: 'ha_001', entityId: 'light.kitchen', title: '厨房灯'),
      ],
      snapshot: CachedSnapshot(
        devices: List<RelayDevice>.of(_listing.devices),
        entities: _sampleEntities(),
      ),
      lastSyncedAt: DateTime(2026, 12, 29, 12, 0, 0),
    );

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();
    await _tapNav(tester, '设置');

    final passwordField = tester.widget<TextField>(
      find.byKey(const ValueKey('password-field')),
    );
    expect(passwordField.obscureText, isFalse);
    expect(passwordField.keyboardType, TextInputType.text);
    final usernameField = tester.widget<TextField>(
      find.byKey(const ValueKey('username-field')),
    );
    expect(usernameField.obscureText, isFalse);
    expect(find.byKey(const ValueKey('token-field')), findsNothing);
    expect(find.textContaining('用户令牌'), findsNothing);
    expect(find.text('保存并重新连接'), findsOneWidget);
    expect(find.textContaining('当前登录：演示用户'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('clear-cache-button')),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    // 这是完整快照：ha_001 的 6 个实体 + ha_002 的 1 个离线实体。
    expect(find.textContaining('已缓存实体：7 个'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('clear-cache-button')));
    await tester.pumpAndSettle();
    expect(find.text('清空实体缓存？'), findsOneWidget);
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();

    expect(store.snapshot.entities, isEmpty);
    expect(store.snapshot.devices, hasLength(2));
    expect(store.panelItems, hasLength(1));
    expect(store.connection?.username, 'owner');
    expect(find.textContaining('已缓存实体：0 个'), findsOneWidget);
  });

  testWidgets('长实体名和设备名在面板与管理页完整换行显示，不省略截断', (tester) async {
    _usePhoneSurface(tester);
    const longEntityName =
        '一楼客厅沙发旁边落地阅读灯带超长名称完整显示测试（请勿截断这里的每一个字）';
    const longDeviceName = '主屋一楼客厅与花园露台联合智能家居控制主机（超长设备名称）';
    const entityId = 'light.sofa_reading_lamp';
    final device = const RelayDevice(
      deviceId: 'ha_001',
      name: longDeviceName,
      online: true,
    );
    final entities = {
      'ha_001': const [
        EntityState(
          entityId: entityId,
          state: 'on',
          attributes: {'friendly_name': longEntityName, 'brightness': 128},
        ),
      ],
    };
    final fake = _FakeRelayApi(
      listing: DeviceListing(user: _listing.user, devices: [device]),
      entities: entities,
    );
    final store = MemoryAppStore(
      connection: _savedConnection,
      selectedDeviceId: 'ha_001',
      panelItems: const [
        PanelItem(
          id: 1,
          deviceId: 'ha_001',
          entityId: entityId,
          title: '旧标题',
        ),
      ],
      snapshot: CachedSnapshot(
        devices: [device],
        entities: entities,
      ),
      lastSyncedAt: DateTime(2026, 12, 29, 12, 0, 0),
    );

    void expectFullName(String text) {
      final texts = tester.widgetList<Text>(find.text(text)).toList();
      expect(texts, isNotEmpty, reason: '应显示完整名称：$text');
      for (final widget in texts) {
        expect(widget.maxLines, isNull);
        expect(widget.overflow, isNot(TextOverflow.ellipsis));
      }
      expect(tester.takeException(), isNull);
    }

    await tester.pumpWidget(
      RelayApp(
        store: store,
        apiFactory: (_) => fake,
      ),
    );
    await tester.pumpAndSettle();

    expectFullName(longEntityName);
    expectFullName(longDeviceName);

    await tester.tap(find.byKey(const ValueKey('manage-entities-button')));
    await tester.pumpAndSettle();
    expectFullName(longEntityName);
    expectFullName('$longDeviceName · 实体管理');

    await tester.tap(find.byKey(const ValueKey('manager-close-button')));
    await tester.pumpAndSettle();
    await _tapNav(tester, '设备');
    expectFullName(longDeviceName);
  });
}
