import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ha_relay_app/devices_page.dart';
import 'package:ha_relay_app/models.dart';
import 'package:ha_relay_app/relay_api.dart';
import 'package:ha_relay_app/relay_app.dart';
import 'package:ha_relay_app/store.dart';

const _listing = DeviceListing(
  user: RelayUser(userId: 'admin', displayName: '演示用户'),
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

MemoryAppStore _loggedInStore({
  List<ControlCategory> categories = const [],
  List<CustomControl> controls = const [],
}) {
  return MemoryAppStore(
    connection: const SavedConnection(
      baseUrl: 'http://relay.example.com:8080',
      username: 'admin',
      token: 'session-token',
    ),
    categories: categories,
    controls: controls,
  );
}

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
  _FakeRelayApi fake,
  MemoryAppStore store, {
  String username = 'admin',
  String password = 'admin123',
  Duration? autoRefreshInterval,
}) {
  return RelayApp(
    store: store,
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

Future<void> _openEntitiesTab(WidgetTester tester) async {
  await tester.tap(find.text('全部实体'));
  await tester.pumpAndSettle();
}

Future<void> _openPanelTab(WidgetTester tester) async {
  await tester.tap(find.text('我的面板'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('连接页所有输入框使用普通明文键盘，不隐藏内容', (tester) async {
    _usePhoneSurface(tester);
    await tester.pumpWidget(
      RelayApp(
        store: MemoryAppStore(),
        initialBaseUrl: 'https://relay.example.com',
        initialUsername: 'admin',
        initialPassword: 'demo-password',
      ),
    );
    await tester.pump();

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

  testWidgets('连接页补全裸地址、校验必填项并保存登录信息', (tester) async {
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
        autoRefreshInterval: null,
      ),
    );
    await tester.pump();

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
    expect(store.connection, isNull);

    fake.loginError = null;
    await tester.enterText(find.byKey(const Key('password-field')), 'admin123');
    await tester.tap(find.byKey(const Key('connect-button')));
    await tester.pumpAndSettle();

    expect(find.text('我的面板'), findsOneWidget);
    expect(find.textContaining('2 台设备'), findsOneWidget);
    expect(store.connection, isNotNull);
    expect(store.connection!.baseUrl, 'http://relay.example.com:8080');
    expect(store.connection!.username, 'admin');
    expect(store.connection!.token, 'session-token');
  });

  testWidgets('保存的连接信息会自动登录', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store, password: ''));
    await tester.pumpAndSettle();

    expect(find.text('我的面板'), findsOneWidget);
    expect(find.textContaining('2 台设备'), findsOneWidget);
    expect(fake.baseUrl, 'http://relay.example.com:8080');
    expect(fake.token, 'session-token');
    expect(fake.loginCalls, 0, reason: '已有会话时应直接进入设备页');
  });

  testWidgets('保存的会话失效时清除令牌并提示重新输入密码', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    fake.listError = const RelayApiException(
      code: 'invalid_token',
      message: '登录已失效，请重新登录',
      statusCode: 401,
    );
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store, password: ''));
    await tester.pumpAndSettle();

    expect(find.text('连接到中继服务器'), findsOneWidget);
    expect(find.textContaining('登录已过期'), findsOneWidget);
    expect(store.connection!.token, isEmpty);
    expect(store.connection!.baseUrl, 'http://relay.example.com:8080');
    final urlField = tester.widget<TextField>(
      find.byKey(const Key('base-url-field')),
    );
    expect(urlField.controller!.text, 'http://relay.example.com:8080');
    final usernameField = tester.widget<TextField>(
      find.byKey(const Key('username-field')),
    );
    expect(usernameField.controller!.text, 'admin');
  });

  testWidgets('还没有控件时显示引导，快捷示例已经移除', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    expect(find.text('我的面板'), findsOneWidget);
    expect(find.text('全部实体'), findsOneWidget);
    expect(find.text('还没有自定义控件'), findsOneWidget);
    expect(find.byKey(const Key('go-entities-button')), findsOneWidget);
    expect(find.byKey(const Key('quick-demo-card')), findsNothing);
    expect(find.textContaining('快捷示例'), findsNothing);
    expect(find.textContaining('一键开关灯'), findsNothing);
  });

  testWidgets('全部实体默认不铺开，可搜索并把实体添加为开关和状态显示', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    await _openEntitiesTab(tester);
    expect(find.textContaining('共 2 台设备、4 个实体'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|light.kitchen')),
      findsNothing,
      reason: '未选择设备且未搜索时不应铺开所有实体',
    );

    // 创建分类
    await _openPanelTab(tester);
    await tester.tap(find.byKey(const Key('manage-categories-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('category-name-field')), '客厅');
    await tester.tap(find.byKey(const Key('category-add-button')));
    await tester.pumpAndSettle();
    expect(find.text('客厅'), findsWidgets);
    await tester.tap(find.byKey(const Key('category-manager-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('category-chip-1')), findsOneWidget);

    // 搜索厨房灯并添加为开关
    await _openEntitiesTab(tester);
    await tester.enterText(find.byKey(const Key('search-field')), 'kitchen');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|light.kitchen')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|switch.garden')),
      findsNothing,
    );

    await tester.tap(
      find.byKey(const ValueKey('entity-add-ha_001|light.kitchen')),
    );
    await tester.pumpAndSettle();
    expect(find.text('添加控件'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('control-title-field')))
          .controller!
          .text,
      '厨房灯',
    );
    await tester.tap(find.byKey(const Key('control-category-field')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('客厅').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('control-save-button')));
    await tester.pumpAndSettle();
    expect(store.controls, hasLength(1));
    expect(store.controls.single.entityId, 'light.kitchen');
    expect(store.controls.single.kind, ControlKind.toggle);
    expect(store.controls.single.categoryId, 1);

    // 搜索温度传感器并添加为状态显示（分类留空）
    await tester.tap(find.byKey(const Key('clear-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('search-field')), 'temperature');
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('entity-add-ha_001|sensor.temperature')),
    );
    await tester.pumpAndSettle();
    expect(find.text('添加控件'), findsOneWidget);
    await tester.tap(find.byKey(const Key('control-save-button')));
    await tester.pumpAndSettle();
    expect(store.controls, hasLength(2));
    expect(store.controls.last.entityId, 'sensor.temperature');
    expect(store.controls.last.kind, ControlKind.status);

    // 清空搜索后回到面板，显示两个控件
    await tester.tap(find.byKey(const Key('clear-search-button')));
    await tester.pumpAndSettle();
    await _openPanelTab(tester);
    expect(find.text('厨房灯'), findsOneWidget);
    expect(find.text('室内温度'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('control-status-ha_001|sensor.temperature')),
      findsOneWidget,
    );
    expect(find.text('24.5°C'), findsOneWidget);

    // 分类筛选：客厅只显示厨房灯
    await tester.tap(find.byKey(const ValueKey('category-chip-1')));
    await tester.pumpAndSettle();
    expect(find.text('厨房灯'), findsOneWidget);
    expect(find.text('室内温度'), findsNothing);
    await tester.tap(find.byKey(const Key('category-chip-all')));
    await tester.pumpAndSettle();
    expect(find.text('室内温度'), findsOneWidget);

    // 面板开关发送命令并更新状态
    await tester.tap(
      find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
    );
    await tester.pumpAndSettle();
    final firstCommand = _commands(fake).single;
    expect(firstCommand.deviceId, 'ha_001');
    expect(firstCommand.action, 'light.turn_on');
    expect(firstCommand.entityId, 'light.kitchen');
    expect(firstCommand.requestId, hasLength(32));
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
          )
          .value,
      isTrue,
    );

    await tester.tap(
      find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
    );
    await tester.pumpAndSettle();
    final secondCommand = _commands(fake).last;
    expect(secondCommand.action, 'light.turn_off');
    expect(secondCommand.requestId, isNot(firstCommand.requestId));

    // 搜索控件
    await tester.enterText(find.byKey(const Key('search-field')), '温度');
    await tester.pumpAndSettle();
    expect(find.text('室内温度'), findsOneWidget);
    expect(find.text('厨房灯'), findsNothing);
    await tester.tap(find.byKey(const Key('clear-search-button')));
    await tester.pumpAndSettle();

    // 编辑并删除控件
    await tester.tap(
      find.byKey(const ValueKey('control-edit-ha_001|light.kitchen')),
    );
    await tester.pumpAndSettle();
    expect(find.text('编辑控件'), findsOneWidget);
    await tester.tap(find.byKey(const Key('control-delete-button')));
    await tester.pumpAndSettle();
    expect(store.controls, hasLength(1));
    expect(find.text('厨房灯'), findsNothing);

    // 删除分类
    await tester.tap(find.byKey(const Key('manage-categories-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-delete-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('category-manager-close')));
    await tester.pumpAndSettle();
    expect(store.categories, isEmpty);
    expect(find.byKey(const ValueKey('category-chip-1')), findsNothing);
  });

  testWidgets('设备和实体筛选、设备搜索均可使用', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();
    await _openEntitiesTab(tester);

    // 选择设备后列出该设备的全部实体
    await tester.tap(find.byKey(const ValueKey('device-chip-ha_001')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|light.kitchen')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|fan.bedroom')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('entity-row-ha_002|switch.study')),
      findsNothing,
    );

    // 搜索实体名称
    await tester.enterText(find.byKey(const Key('search-field')), '风扇');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|fan.bedroom')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('entity-row-ha_001|light.kitchen')),
      findsNothing,
    );

    // 搜索不存在的实体
    await tester.enterText(find.byKey(const Key('search-field')), 'xyz-not-found');
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的实体'), findsOneWidget);
  });

  testWidgets('面板配置保存在本地存储中，重启后自动恢复', (tester) async {
    _usePhoneSurface(tester);
    final store = _loggedInStore(
      categories: const [ControlCategory(id: 1, name: '客厅')],
      controls: const [
        CustomControl(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'light.kitchen',
          title: '客厅主灯',
          kind: ControlKind.toggle,
          categoryId: 1,
        ),
        CustomControl(
          id: 2,
          deviceId: 'ha_001',
          entityId: 'sensor.temperature',
          title: '室内温度',
          kind: ControlKind.status,
        ),
      ],
    );
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    expect(find.text('客厅主灯'), findsOneWidget);
    expect(find.text('室内温度'), findsOneWidget);
    expect(find.byKey(const ValueKey('category-chip-1')), findsOneWidget);
    expect(
      tester
          .widget<Switch>(
            find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
          )
          .value,
      isFalse,
    );
    expect(find.text('24.5°C'), findsOneWidget);
  });

  testWidgets('退出登录会保留服务器地址和用户名，但清除会话令牌', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('logout-button')));
    await tester.pumpAndSettle();

    expect(find.text('连接到中继服务器'), findsOneWidget);
    expect(store.connection!.token, isEmpty);
    expect(store.connection!.baseUrl, 'http://relay.example.com:8080');
    final urlField = tester.widget<TextField>(
      find.byKey(const Key('base-url-field')),
    );
    expect(urlField.controller!.text, 'http://relay.example.com:8080');
    final passwordField = tester.widget<TextField>(
      find.byKey(const Key('password-field')),
    );
    expect(passwordField.controller!.text, isEmpty);
  });

  testWidgets('自定义控件的指令超时后显示重试横幅，重试复用同一个 request_id', (tester) async {
    _usePhoneSurface(tester);
    const singleListing = DeviceListing(
      user: RelayUser(userId: 'admin', displayName: '演示用户'),
      devices: [RelayDevice(deviceId: 'ha_001', name: '我的家', online: true)],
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
    final store = _loggedInStore(
      controls: const [
        CustomControl(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'light.kitchen',
          title: '厨房灯',
          kind: ControlKind.toggle,
        ),
      ],
    );
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('retry-command-banner')), findsNothing);
    final switchFinder = find.byKey(
      const ValueKey('control-switch-ha_001|light.kitchen'),
    );
    expect(tester.widget<Switch>(switchFinder).value, isFalse);

    await tester.tap(switchFinder);
    await tester.pumpAndSettle();

    final firstCommand = _commands(fake).single;
    expect(firstCommand.action, 'light.turn_on');
    expect(find.byKey(const Key('retry-command-banner')), findsOneWidget);
    expect(find.text('指令结果未确认'), findsOneWidget);
    expect(find.textContaining('HAOS 未在时限内返回结果'), findsWidgets);
    expect(
      tester.widget<Switch>(switchFinder).value,
      isFalse,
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
    expect(tester.widget<Switch>(switchFinder).value, isTrue);
  });

  testWidgets('刷新设备列表失败时保留当前面板并可重试', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore(
      controls: const [
        CustomControl(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'light.kitchen',
          title: '厨房灯',
          kind: ControlKind.toggle,
        ),
      ],
    );
    await tester.pumpWidget(_appWith(fake, store));
    await tester.pumpAndSettle();

    fake.listError = const RelayApiException(
      code: 'network_error',
      message: '无法连接中继服务器，请检查地址、端口和网络',
    );
    await tester.tap(find.byKey(const Key('refresh-list-button')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('list-error-banner')), findsOneWidget);
    expect(find.textContaining('刷新失败：无法连接中继服务器'), findsOneWidget);
    expect(find.text('厨房灯'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('control-switch-ha_001|light.kitchen')),
      findsOneWidget,
    );

    fake.listError = null;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('list-error-banner')), findsNothing);
    expect(find.text('厨房灯'), findsOneWidget);
  });

  testWidgets('同步概览显示在线设备，自动刷新可按开关暂停和恢复', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(
      _appWith(fake, store, autoRefreshInterval: const Duration(seconds: 10)),
    );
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
    final store = _loggedInStore(
      controls: const [
        CustomControl(
          id: 1,
          deviceId: 'ha_001',
          entityId: 'sensor.temperature',
          title: '室内温度',
          kind: ControlKind.status,
        ),
      ],
    );
    await tester.pumpWidget(
      _appWith(fake, store, autoRefreshInterval: const Duration(seconds: 10)),
    );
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
    expect(find.text('室内温度'), findsOneWidget);
    expect(find.text('24.5°C'), findsOneWidget);
    expect(find.text('在线设备 1 / 2'), findsOneWidget);

    fake.listEntitiesError = null;
    await tester.tap(find.widgetWithText(TextButton, '重试'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('list-error-banner')), findsNothing);
    expect(find.text('24.5°C'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('App 暂停时停止自动刷新，恢复前台后立即同步', (tester) async {
    _usePhoneSurface(tester);
    final fake = _FakeRelayApi(listing: _listing, entities: _sampleEntities());
    final store = _loggedInStore();
    await tester.pumpWidget(
      _appWith(fake, store, autoRefreshInterval: const Duration(seconds: 10)),
    );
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

  testWidgets('EntityTile 显示实体状态并可触发添加控件', (tester) async {
    var added = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              EntityTile(
                deviceId: 'ha_001',
                deviceName: '我的家',
                entityId: 'light.kitchen',
                state: const EntityState(
                  entityId: 'light.kitchen',
                  state: 'on',
                  attributes: {'friendly_name': '厨房灯'},
                ),
                deviceOnline: false,
                hasControl: true,
                onAdd: () => added = true,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('厨房灯'), findsOneWidget);
    expect(find.textContaining('light.kitchen · 已开启 · 我的家（离线）'), findsOneWidget);
    final addButton = find.byKey(
      const ValueKey('entity-add-ha_001|light.kitchen'),
    );
    expect(addButton, findsOneWidget);
    await tester.tap(addButton);
    expect(added, isTrue);
  });
}
