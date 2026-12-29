import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ha_relay_app/devices_page.dart';
import 'package:ha_relay_app/models.dart';
import 'package:ha_relay_app/relay_api.dart';
import 'package:ha_relay_app/relay_app.dart';

const _listing = DeviceListing(
  user: RelayUser(userId: 'demo_user', displayName: '演示用户'),
  devices: [
    RelayDevice(deviceId: 'ha_001', name: '我的家', online: true),
    RelayDevice(deviceId: 'ha_002', name: '书房', online: false),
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
      entityId: 'switch.garden',
      state: 'off',
      attributes: {'friendly_name': '花园插座'},
    ),
    EntityState(
      entityId: 'sensor.temperature',
      state: '24.5',
      attributes: {'friendly_name': '室内温度', 'unit_of_measurement': '°C'},
    ),
    EntityState(
      entityId: 'fan.bedroom',
      state: 'off',
      attributes: {'friendly_name': '卧室风扇'},
    ),
  ],
  'ha_002': const [
    EntityState(
      entityId: 'switch.study',
      state: 'off',
      attributes: {'friendly_name': '书房插座'},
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
  Object? listEntitiesError;
  String? lastUsername;
  String? lastPassword;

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
    lastUsername = username;
    lastPassword = password;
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
    final error = listEntitiesError;
    if (error != null) {
      throw error;
    }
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
    final index = list.indexWhere((item) => item.entityId == entityId);
    final current = index >= 0
        ? list[index]
        : EntityState(
            entityId: entityId,
            state: 'off',
            attributes: const {},
          );
    if (action == 'state.get') {
      return current;
    }
    if (failFirstCommands > 0) {
      failFirstCommands -= 1;
      throw RelayApiException(
        code: 'device_timeout',
        message: 'HAOS 未在时限内返回结果',
        statusCode: 504,
        requestId: requestId,
        deviceCode: 'ha_timeout',
      );
    }
    final nextValue = action.endsWith('.turn_on')
        ? 'on'
        : action.endsWith('.turn_off')
        ? 'off'
        : current.state;
    final next = EntityState(
      entityId: entityId,
      state: nextValue,
      attributes: current.attributes,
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

Iterable<_RecordedCall> _commands(_FakeRelayApi fake) => fake.calls.where(
  (call) => call.action != 'states.list' && call.action != 'state.get',
);

int _listCalls(_FakeRelayApi fake) =>
    fake.calls.where((call) => call.action == 'states.list').length;

void _usePhoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1170, 2532);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _appWith(
  _FakeRelayApi fake, {
  String username = 'admin',
  String password = 'admin123',
  Duration? autoRefreshInterval,
}) {
  return RelayApp(
    initialBaseUrl: 'relay.example.com:8080',
    initialUsername: username,
    initialPassword: password,
    autoRefreshInterval: autoRefreshInterval,
    apiFactory: (baseUrl) {
      fake.baseUrl = baseUrl;
      return fake;
    },
  );
}

void main() {
  testWidgets('连接页所有输入框使用普通明文键盘，不隐藏内容', (tester) async {
    _usePhoneSurface(tester);
    await tester.pumpWidget(
      const RelayApp(
        initialBaseUrl: 'https://relay.example.com',
        initialUsername: 'admin',
        initialPassword: 'demo-password',
      ),
    );

    final addressField = tester.widget<TextField>(
      find.byKey(const Key('base-url-field')),
    );
    final usernameField = tester.widget<TextField>(
      find.byKey(const Key('username-field')),
    );
    final passwordField = tester.widget<TextField>(
      find.byKey(const Key('password-field')),
    );
    for (final field in [addressField, usernameField, passwordField]) {
      expect(field.obscureText, isFalse);
      expect(field.keyboardType, TextInputType.text);
    }
    expect(find.byIcon(Icons.visibility_outlined), findsNothing);
    expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
    expect(find.textContaining('普通明文输入框'), findsOneWidget);
    expect(find.textContaining('安全键盘'), findsOneWidget);
  });

  testWidgets('连接页补全裸地址、校验必填项并显示登录失败信息', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(
      RelayApp(
        apiFactory: (baseUrl) {
          fake.baseUrl = baseUrl;
          return fake;
        },
      ),
    );

    expect(find.text('连接到中继服务器'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('base-url-field')), '');
    await tester.enterText(find.byKey(const Key('password-field')), 'pw');
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pump();
    expect(find.text('服务器地址不能为空'), findsOneWidget);
    expect(fake.calls, isEmpty, reason: '地址不合法时不应发起请求');

    await tester.enterText(
      find.byKey(const Key('base-url-field')),
      'relay.example.com:8080',
    );
    await tester.enterText(find.byKey(const Key('username-field')), '');
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pump();
    expect(find.text('请输入用户名'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('username-field')), 'admin');
    fake.loginError = const RelayApiException(
      code: 'invalid_credentials',
      message: '用户名或密码错误',
      statusCode: 401,
    );
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(fake.baseUrl, 'http://relay.example.com:8080');
    expect(fake.lastUsername, 'admin');
    expect(fake.lastPassword, 'pw');
    expect(find.textContaining('用户名或密码错误（invalid_credentials）'), findsOneWidget);
    expect(find.text('连接到中继服务器'), findsOneWidget);
    expect(fake.closed, isTrue);
  });

  testWidgets('连接后只读取在线设备的全部实体，并可开关灯光和风扇', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(_appWith(fake));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(find.text('我的家'), findsOneWidget);
    expect(find.text('书房'), findsOneWidget);
    expect(find.text('在线'), findsOneWidget);
    expect(find.text('离线'), findsOneWidget);
    expect(find.textContaining('演示用户 · 2 台设备'), findsOneWidget);
    expect(find.textContaining('设备离线，等待加载项重连'), findsOneWidget);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);
    expect(find.text('sensor.temperature · 24.5°C'), findsOneWidget);
    expect(find.text('fan.bedroom · 已关闭'), findsOneWidget);
    expect(find.text('卧室风扇'), findsOneWidget);

    final listCalls = fake.calls
        .where((call) => call.action == 'states.list')
        .toList();
    expect(listCalls.map((call) => call.deviceId).toSet(), {'ha_001'});
    expect(
      fake.calls.where((call) => call.action == 'state.get'),
      isEmpty,
      reason: '实体状态由 states.list 一次性读取，不再逐个 state.get',
    );

    await tester.ensureVisible(
      find.byKey(const ValueKey('entity-switch-light.kitchen')),
    );
    await tester.tap(find.byKey(const ValueKey('entity-switch-light.kitchen')));
    await tester.pumpAndSettle();

    final firstCommand = _commands(fake).single;
    expect(firstCommand.deviceId, 'ha_001');
    expect(firstCommand.action, 'light.turn_on');
    expect(firstCommand.entityId, 'light.kitchen');
    expect(firstCommand.requestId, hasLength(32));
    expect(find.text('light.kitchen · 已开启'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('entity-switch-light.kitchen')),
    );
    await tester.tap(find.byKey(const ValueKey('entity-switch-light.kitchen')));
    await tester.pumpAndSettle();

    final secondCommand = _commands(fake).last;
    expect(secondCommand.action, 'light.turn_off');
    expect(secondCommand.requestId, isNot(firstCommand.requestId));
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('entity-switch-fan.bedroom')),
    );
    await tester.tap(find.byKey(const ValueKey('entity-switch-fan.bedroom')));
    await tester.pumpAndSettle();

    final fanCommand = _commands(fake).last;
    expect(fanCommand.action, 'fan.turn_on');
    expect(fanCommand.entityId, 'fan.bedroom');
    expect(find.text('fan.bedroom · 已开启'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(fake.closed, isTrue);
    expect(find.text('连接到中继服务器'), findsOneWidget);
  });

  testWidgets('快捷示例的单个按钮可以一键开灯和关灯', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(_appWith(fake));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('quick-demo-card')), findsOneWidget);
    expect(find.text('快捷示例 · 一键开关灯'), findsOneWidget);
    expect(find.text('一键开灯'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('quick-demo-state')),
        matching: find.text('已关闭'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('quick-demo-toggle')));
    await tester.pumpAndSettle();

    final onCommand = _commands(fake).single;
    expect(onCommand.deviceId, 'ha_001');
    expect(onCommand.entityId, 'light.kitchen');
    expect(onCommand.action, 'light.turn_on');
    expect(onCommand.requestId, hasLength(32));
    expect(find.text('一键关灯'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('quick-demo-state')),
        matching: find.text('已开启'),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('quick-demo-toggle')));
    await tester.pumpAndSettle();

    final offCommand = _commands(fake).last;
    expect(offCommand.action, 'light.turn_off');
    expect(offCommand.requestId, isNot(onCommand.requestId));
    expect(find.text('一键开灯'), findsOneWidget);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);
  });

  testWidgets('指令超时后显示重试横幅，重试复用同一个 request_id', (tester) async {
    _usePhoneSurface(tester);
    const singleListing = DeviceListing(
      user: RelayUser(userId: 'demo_user', displayName: '演示用户'),
      devices: [
        RelayDevice(deviceId: 'ha_001', name: '我的家', online: true),
      ],
    );
    final fake = _FakeRelayApi(
      listing: singleListing,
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
    await tester.pumpWidget(_appWith(fake));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('retry-command-banner')), findsNothing);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('entity-switch-light.kitchen')),
    );
    await tester.tap(find.byKey(const ValueKey('entity-switch-light.kitchen')));
    await tester.pumpAndSettle();

    final firstCommand = _commands(fake).single;
    expect(firstCommand.action, 'light.turn_on');
    expect(find.byKey(const Key('retry-command-banner')), findsOneWidget);
    expect(find.text('指令结果未确认'), findsOneWidget);
    expect(find.textContaining('HAOS 未在时限内返回结果'), findsWidgets);
    expect(
      find.text('light.kitchen · 已关闭'),
      findsOneWidget,
      reason: '失败后不能假装开关已经切换成功',
    );

    await tester.tap(find.byKey(const Key('retry-command-button')));
    await tester.pumpAndSettle();

    final commands = _commands(fake).toList();
    expect(commands, hasLength(2));
    expect(commands.last.requestId, firstCommand.requestId);
    expect(commands.last.action, 'light.turn_on');
    expect(commands.last.entityId, 'light.kitchen');
    expect(find.byKey(const Key('retry-command-banner')), findsNothing);
    expect(find.text('light.kitchen · 已开启'), findsOneWidget);
  });

  testWidgets('刷新设备列表失败时保留当前设备并可重试', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(_appWith(fake));
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    fake.listError = const RelayApiException(
      code: 'network_error',
      message: '无法连接中继服务器，请检查地址、端口和网络',
    );
    await tester.tap(find.byKey(const Key('refresh-list-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('list-error-banner')), findsOneWidget);
    expect(find.textContaining('刷新失败：无法连接中继服务器'), findsOneWidget);
    expect(find.text('我的家'), findsOneWidget);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);

    fake.listError = null;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('list-error-banner')), findsNothing);
    expect(find.text('我的家'), findsOneWidget);
  });

  testWidgets('同步概览显示在线设备，自动刷新可按开关暂停和恢复', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(
      _appWith(fake, autoRefreshInterval: const Duration(seconds: 10)),
    );
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('sync-summary-card')), findsOneWidget);
    expect(find.text('在线设备 1 / 2'), findsOneWidget);
    expect(find.text('每 10 秒自动刷新'), findsOneWidget);
    expect(find.textContaining('最近同步 '), findsOneWidget);

    final initialLists = _listCalls(fake);
    expect(initialLists, 1);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(_listCalls(fake), initialLists + 1);
    expect(
      _commands(fake),
      isEmpty,
      reason: '自动刷新只能读取状态，不能操作设备',
    );

    await tester.tap(find.byKey(const Key('auto-refresh-switch')));
    await tester.pumpAndSettle();
    expect(find.text('自动刷新已暂停'), findsOneWidget);
    final pausedCount = fake.calls.length;

    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(fake.calls.length, pausedCount, reason: '暂停后不应继续轮询');

    await tester.tap(find.byKey(const Key('auto-refresh-switch')));
    await tester.pumpAndSettle();
    expect(find.text('每 10 秒自动刷新'), findsOneWidget);
    expect(_listCalls(fake), initialLists + 2);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('自动刷新遇到实体读取失败时显示提示且不清空已有状态', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(
      _appWith(fake, autoRefreshInterval: const Duration(seconds: 10)),
    );
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    fake.listEntitiesError = const RelayApiException(
      code: 'network_error',
      message: '自动刷新暂时失败',
      statusCode: 503,
    );
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('list-error-banner')), findsOneWidget);
    expect(find.textContaining('刷新失败：自动刷新暂时失败'), findsOneWidget);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);
    expect(find.text('在线设备 1 / 2'), findsOneWidget);

    fake.listEntitiesError = null;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('list-error-banner')), findsNothing);
    expect(find.text('light.kitchen · 已关闭'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('App 暂停时停止自动刷新，恢复前台后立即同步', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(
      _appWith(fake, autoRefreshInterval: const Duration(seconds: 10)),
    );
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    final beforePause = _listCalls(fake);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await tester.pump(const Duration(seconds: 21));
    await tester.pumpAndSettle();
    expect(_listCalls(fake), beforePause, reason: '后台不应继续轮询服务器');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(_listCalls(fake), beforePause + 1, reason: '回到前台应立即同步一次');

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('EntityTile 对离线设备禁用控制，传感器不显示开关，风扇可控制', (tester) async {
    var toggled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              EntityTile(
                entityId: 'light.kitchen',
                state: const EntityState(
                  entityId: 'light.kitchen',
                  state: 'on',
                  attributes: {'friendly_name': '厨房灯'},
                ),
                online: false,
                busy: false,
                loading: false,
                onRefresh: () {},
                onToggle: (_) => toggled = true,
              ),
              EntityTile(
                entityId: 'sensor.temperature',
                state: const EntityState(
                  entityId: 'sensor.temperature',
                  state: '24.5',
                  attributes: {
                    'friendly_name': '室内温度',
                    'unit_of_measurement': '°C',
                  },
                ),
                online: true,
                busy: false,
                loading: false,
                onRefresh: () {},
                onToggle: (_) => toggled = true,
              ),
              EntityTile(
                entityId: 'fan.bedroom',
                state: const EntityState(
                  entityId: 'fan.bedroom',
                  state: 'off',
                  attributes: {'friendly_name': '卧室风扇'},
                ),
                online: true,
                busy: false,
                loading: false,
                onRefresh: () {},
                onToggle: (_) => toggled = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('厨房灯'), findsOneWidget);
    expect(find.text('light.kitchen · 已开启'), findsOneWidget);
    expect(find.text('室内温度'), findsOneWidget);
    expect(find.text('sensor.temperature · 24.5°C'), findsOneWidget);
    expect(find.text('卧室风扇'), findsOneWidget);

    final offlineSwitch = tester.widget<Switch>(
      find.byKey(const ValueKey('entity-switch-light.kitchen')),
    );
    expect(offlineSwitch.onChanged, isNull);
    final offlineRefresh = tester.widget<IconButton>(
      find.byKey(const ValueKey('entity-refresh-light.kitchen')),
    );
    expect(offlineRefresh.onPressed, isNull);

    expect(
      find.byKey(const ValueKey('entity-switch-sensor.temperature')),
      findsNothing,
    );
    final sensorRefresh = tester.widget<IconButton>(
      find.byKey(const ValueKey('entity-refresh-sensor.temperature')),
    );
    expect(sensorRefresh.onPressed, isNotNull);

    final fanSwitch = tester.widget<Switch>(
      find.byKey(const ValueKey('entity-switch-fan.bedroom')),
    );
    expect(fanSwitch.onChanged, isNotNull);
    expect(toggled, isFalse);
  });
}
