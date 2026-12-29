import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'relay_api.dart';
import 'relay_app.dart';
import 'store.dart';

/// A command that can be retried without changing its meaning. We always send
/// absolute on/off/brightness/value/option commands, never relative toggles.
class _PendingCommand {
  _PendingCommand({
    required this.deviceId,
    required this.action,
    required this.entityId,
    this.brightness,
    this.value,
    this.option,
    String? requestId,
  }) : requestId = requestId ?? generateRequestId();

  final String deviceId;
  final String action;
  final String entityId;
  final int? brightness;
  final num? value;
  final String? option;
  final String requestId;
}

class _FailedCommand {
  const _FailedCommand({required this.command, required this.message});

  final _PendingCommand command;
  final String message;
}

class HomeShellPage extends StatefulWidget {
  const HomeShellPage({
    super.key,
    required this.store,
    required this.apiFactory,
    required this.initialBaseUrl,
    required this.initialUsername,
    required this.initialPassword,
  });

  final AppStore store;
  final RelayApiFactory apiFactory;
  final String initialBaseUrl;
  final String initialUsername;
  final String initialPassword;

  @override
  State<HomeShellPage> createState() => _HomeShellPageState();
}

class _HomeShellPageState extends State<HomeShellPage> {
  final TextEditingController _baseUrlController = TextEditingController();
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _panelSearchController = TextEditingController();

  RelayApiClient? _api;
  List<RelayDevice> _devices = [];
  Map<String, List<EntityState>> _entities = {};
  List<PanelItem> _panelItems = [];
  Set<String> _busyEntities = {};
  Map<String, _FailedCommand> _failedCommands = {};
  String? _selectedDeviceId;
  String? _domainFilter;
  String _panelQuery = '';
  String? _configuredBase;
  String? _configuredUsername;
  String? _authName;
  String? _error;
  String? _syncError;
  DateTime? _lastSyncedAt;
  bool _loading = true;
  bool _connecting = false;
  bool _connected = false;
  bool _syncing = false;
  int _tabIndex = 0;

  @override
  void initState() {
    super.initState();
    _baseUrlController.text = widget.initialBaseUrl;
    _usernameController.text = widget.initialUsername;
    _passwordController.text = widget.initialPassword;
    _bootstrap();
  }

  @override
  void dispose() {
    _api?.close();
    _baseUrlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _panelSearchController.dispose();
    super.dispose();
  }

  RelayDevice? get _selectedDevice {
    for (final device in _devices) {
      if (device.deviceId == _selectedDeviceId) return device;
    }
    return null;
  }

  String _key(String deviceId, String entityId) => '$deviceId|$entityId';

  String _lastSyncedLabel(DateTime? time) {
    if (time == null) return '尚未同步';
    final local = time.toLocal();
    return '${_two(local.hour)}:${_two(local.minute)}:${_two(local.second)}';
  }

  String _lastSeenLabel(String? iso) {
    if (iso == null || iso.trim().isEmpty) return '从未上报';
    final time = DateTime.tryParse(iso)?.toLocal();
    if (time == null) return '未知';
    final diff = DateTime.now().difference(time);
    if (diff.isNegative || diff.inSeconds < 60) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    return '${_two(time.month)}-${_two(time.day)} ${_two(time.hour)}:${_two(time.minute)}';
  }

  Future<void> _bootstrap() async {
    SavedConnection? saved;
    String? selected;
    CachedSnapshot snapshot = CachedSnapshot.empty;
    DateTime? lastSynced;
    try {
      saved = await widget.store.loadConnection();
      selected = await widget.store.loadSelectedDeviceId();
      snapshot = await widget.store.loadSnapshot();
      lastSynced = await widget.store.loadLastSyncedAt();
    } catch (_) {
      // Local storage can be unavailable (for example on a fresh install with
      // a corrupt cache); the app still works online after saving settings.
    }
    if (!mounted) return;

    if (saved != null) {
      _baseUrlController.text = saved.baseUrl;
      _usernameController.text = saved.username;
      _passwordController.text = saved.password;
      _configuredBase = saved.baseUrl;
      _configuredUsername = saved.username;
    }

    var deviceId = selected;
    if (deviceId == null ||
        !snapshot.devices.any((device) => device.deviceId == deviceId)) {
      deviceId = snapshot.devices.isEmpty ? null : snapshot.devices.first.deviceId;
    }
    setState(() {
      _devices = List<RelayDevice>.of(snapshot.devices);
      _entities = {
        for (final entry in snapshot.entities.entries)
          entry.key: List<EntityState>.of(entry.value),
      };
      _lastSyncedAt = lastSynced;
      _selectedDeviceId = deviceId;
      _authName = saved?.username;
      _loading = false;
    });
    await _loadPanelItems(deviceId);

    if (saved != null &&
        saved.baseUrl.trim().isNotEmpty &&
        saved.username.trim().isNotEmpty &&
        saved.password.isNotEmpty) {
      await _connect(silent: true);
    }
  }

  Future<void> _loadPanelItems(String? deviceId) async {
    if (deviceId == null) {
      if (mounted && _selectedDeviceId == null) {
        setState(() => _panelItems = []);
      }
      return;
    }
    final items = await widget.store.listPanelItems(deviceId: deviceId);
    if (!mounted || _selectedDeviceId != deviceId) return;
    setState(() => _panelItems = items);
  }

  Future<void> _selectDevice(String deviceId) async {
    if (_selectedDeviceId == deviceId) return;
    setState(() {
      _selectedDeviceId = deviceId;
      _panelItems = [];
      _domainFilter = null;
      _panelQuery = '';
      _panelSearchController.clear();
    });
    await widget.store.saveSelectedDeviceId(deviceId);
    await _loadPanelItems(deviceId);
  }

  Future<bool> _connect({bool silent = false, bool switchToPanel = false}) async {
    if (_connecting) return false;
    final baseInput = _baseUrlController.text.trim();
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    final String base;
    try {
      base = RelayApiClient.normalizeBaseUrl(baseInput);
    } on FormatException catch (error) {
      final message = error.message;
      setState(() => _error = message);
      if (!silent) _showMessage(message, error: true);
      return false;
    }
    if (username.isEmpty || password.isEmpty) {
      const message = '请填写用户名和密码';
      setState(() => _error = message);
      if (!silent) _showMessage(message, error: true);
      return false;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });
    final api = widget.apiFactory(base);
    final previousApi = _api;
    try {
      final user = await api.login(username: username, password: password);
      final listing = await api.listDevices();
      if (!mounted) {
        api.close();
        return false;
      }

      final configChanged =
          _configuredBase != base || _configuredUsername != username;
      var nextSelected = _selectedDeviceId;
      if (nextSelected == null ||
          !listing.devices.any((device) => device.deviceId == nextSelected)) {
        nextSelected = listing.devices.isEmpty ? null : listing.devices.first.deviceId;
      }

      await widget.store.saveConnection(
        SavedConnection(
          baseUrl: base,
          username: username,
          password: password,
          token: api.token,
        ),
      );
      await widget.store.saveSelectedDeviceId(nextSelected);
      if (configChanged) {
        await widget.store.clearSnapshot();
        await widget.store.saveLastSyncedAt(null);
      }
      if (!mounted) {
        api.close();
        return false;
      }

      _api = api;
      previousApi?.close();
      setState(() {
        _connecting = false;
        _connected = true;
        _error = null;
        _syncError = null;
        _authName = user.displayName;
        _configuredBase = base;
        _configuredUsername = username;
        _devices = listing.devices;
        _selectedDeviceId = nextSelected;
        if (configChanged) {
          _entities = {};
          _panelItems = [];
          _lastSyncedAt = null;
          _failedCommands = {};
          _domainFilter = null;
          _panelQuery = '';
          _panelSearchController.clear();
        }
        if (switchToPanel) _tabIndex = 0;
      });
      await _loadPanelItems(nextSelected);
      if (!silent) _showMessage('连接成功');
      return true;
    } on RelayApiException catch (error) {
      api.close();
      if (!mounted) return false;
      setState(() {
        _connecting = false;
        _connected = false;
        _error = error.message;
      });
      if (!silent) _showMessage(error.message, error: true);
      return false;
    } catch (_) {
      api.close();
      if (!mounted) return false;
      const message = '保存连接失败，请稍后重试';
      setState(() {
        _connecting = false;
        _connected = false;
        _error = message;
      });
      if (!silent) _showMessage(message, error: true);
      return false;
    }
  }

  Future<void> _saveAndConnect() async {
    FocusScope.of(context).unfocus();
    await _connect(switchToPanel: true);
  }

  Future<void> _sync() async {
    if (_syncing) return;
    final api = _api;
    if (api == null || !_connected) {
      setState(() => _syncError = '尚未连接服务器，请先在“设置”中保存并连接');
      return;
    }
    setState(() {
      _syncing = true;
      _syncError = null;
    });
    try {
      final listing = await api.listDevices();
      final nextEntities = <String, List<EntityState>>{
        for (final entry in _entities.entries)
          entry.key: List<EntityState>.of(entry.value),
      };
      final failures = <String>[];
      for (final device in listing.devices) {
        if (!device.online) continue;
        try {
          nextEntities[device.deviceId] = await api.listEntities(device.deviceId);
        } on RelayApiException catch (error) {
          failures.add('${device.name}：${error.message}');
        }
      }
      final now = DateTime.now();
      if (!mounted) return;
      var nextSelected = _selectedDeviceId;
      if (nextSelected == null ||
          !listing.devices.any((device) => device.deviceId == nextSelected)) {
        nextSelected = listing.devices.isEmpty ? null : listing.devices.first.deviceId;
      }
      setState(() {
        _syncing = false;
        _devices = listing.devices;
        _entities = nextEntities;
        _lastSyncedAt = now;
        _error = null;
        _selectedDeviceId = nextSelected;
        _syncError = failures.isEmpty ? null : failures.join('\n');
      });
      await widget.store.saveSnapshot(listing.devices, nextEntities);
      await widget.store.saveLastSyncedAt(now);
      await widget.store.saveSelectedDeviceId(nextSelected);
      await _loadPanelItems(nextSelected);
    } on RelayApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncError = error.message;
      });
      _showMessage(error.message, error: true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncError = '同步失败，请检查服务器连接后重试';
      });
    }
  }

  Future<void> _runCommand(_PendingCommand command) async {
    final api = _api;
    final key = _key(command.deviceId, command.entityId);
    if (_busyEntities.contains(key)) return;
    if (api == null || !_connected) {
      _showMessage('尚未连接服务器，请先在“设置”中保存并连接', error: true);
      return;
    }
    setState(() {
      _busyEntities = {..._busyEntities, key};
      _failedCommands = {..._failedCommands}..remove(key);
    });
    try {
      final state = await api.execute(
        deviceId: command.deviceId,
        action: command.action,
        entityId: command.entityId,
        requestId: command.requestId,
        brightness: command.brightness,
        value: command.value,
        option: command.option,
      );
      if (!mounted) return;
      final states = List<EntityState>.of(_entities[command.deviceId] ?? const []);
      final index = states.indexWhere((item) => item.entityId == command.entityId);
      if (index >= 0) {
        states[index] = state;
      } else {
        states.add(state);
      }
      final now = DateTime.now();
      setState(() {
        final nextBusy = {..._busyEntities}..remove(key);
        _busyEntities = nextBusy;
        _entities = {..._entities, command.deviceId: states};
        _lastSyncedAt = now;
      });
      await widget.store.saveSnapshot(_devices, _entities);
      await widget.store.saveLastSyncedAt(now);
    } on RelayApiException catch (error) {
      if (!mounted) return;
      setState(() {
        final nextBusy = {..._busyEntities}..remove(key);
        _busyEntities = nextBusy;
        _failedCommands = {
          ..._failedCommands,
          key: _FailedCommand(command: command, message: error.message),
        };
      });
      _showMessage(error.message, error: true);
    } catch (_) {
      if (!mounted) return;
      const message = '操作未完成，请稍后重试';
      setState(() {
        final nextBusy = {..._busyEntities}..remove(key);
        _busyEntities = nextBusy;
        _failedCommands = {
          ..._failedCommands,
          key: _FailedCommand(command: command, message: message),
        };
      });
      _showMessage(message, error: true);
    }
  }

  Future<void> _toggleEntity(PanelItem item, bool turnOn) async {
    final domain = entityDomain(item.entityId);
    final action = turnOn ? '$domain.turn_on' : '$domain.turn_off';
    await _runCommand(
      _PendingCommand(
        deviceId: item.deviceId,
        action: action,
        entityId: item.entityId,
      ),
    );
  }

  Future<void> _setBrightness(PanelItem item, int brightness) async {
    final on = brightness > 0;
    await _runCommand(
      _PendingCommand(
        deviceId: item.deviceId,
        action: on ? 'light.turn_on' : 'light.turn_off',
        entityId: item.entityId,
        brightness: on ? brightness : null,
      ),
    );
  }

  Future<void> _setNumberValue(PanelItem item, double value) async {
    final domain = entityDomain(item.entityId);
    await _runCommand(
      _PendingCommand(
        deviceId: item.deviceId,
        action: '$domain.set_value',
        entityId: item.entityId,
        value: value,
      ),
    );
  }

  Future<void> _selectOption(PanelItem item, String option) async {
    final domain = entityDomain(item.entityId);
    await _runCommand(
      _PendingCommand(
        deviceId: item.deviceId,
        action: '$domain.select_option',
        entityId: item.entityId,
        option: option,
      ),
    );
  }

  Future<void> _runButtonEntity(PanelItem item) async {
    final domain = entityDomain(item.entityId);
    final action = switch (domain) {
      'button' => 'button.press',
      'scene' => 'scene.turn_on',
      'script' => 'script.turn_on',
      _ => '$domain.turn_on',
    };
    await _runCommand(
      _PendingCommand(
        deviceId: item.deviceId,
        action: action,
        entityId: item.entityId,
      ),
    );
  }

  Future<void> _changePanelEntity(
    String deviceId,
    EntityState entity,
    bool add,
  ) async {
    if (add) {
      await widget.store.savePanelItem(
        PanelItem(
          deviceId: deviceId,
          entityId: entity.entityId,
          title: defaultEntityTitle(entity.entityId, entity),
          sortOrder: _panelItems.length,
        ),
      );
    } else {
      await widget.store.removePanelItem(
        deviceId: deviceId,
        entityId: entity.entityId,
      );
    }
    if (deviceId == _selectedDeviceId) {
      await _loadPanelItems(deviceId);
    }
  }

  Future<void> _openEntityManager() async {
    final device = _selectedDevice;
    if (device == null) {
      _showMessage('请先在“设置”中保存服务器配置并连接', error: true);
      return;
    }
    FocusScope.of(context).unfocus();
    final entities = List<EntityState>.of(
      _entities[device.deviceId] ?? const <EntityState>[],
    );
    final selectedIds = _panelItems.map((item) => item.entityId).toSet();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _EntityManagerSheet(
        device: device,
        entities: entities,
        initialSelectedIds: selectedIds,
        onChanged: (entity, add) =>
            _changePanelEntity(device.deviceId, entity, add),
      ),
    );
  }

  Future<void> _clearEntityCache() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清空实体缓存？'),
        content: const Text('将清空本机缓存的实体状态；服务器配置、账号和已配置的控制面板会保留。下次进入需要重新同步。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.store.saveSnapshot(_devices, const {});
    await widget.store.saveLastSyncedAt(null);
    if (!mounted) return;
    setState(() {
      _entities = {};
      _lastSyncedAt = null;
      _failedCommands = {};
    });
    _showMessage('实体缓存已清空');
  }

  void _showMessage(String message, {bool error = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: error
              ? HaDarkTheme.dangerSoft
              : HaDarkTheme.surfaceElevated,
        ),
      );
  }

  void _switchTab(int index) {
    FocusScope.of(context).unfocus();
    setState(() => _tabIndex = index);
  }

  Future<void> _openDeviceFromList(String deviceId) async {
    await _selectDevice(deviceId);
    if (mounted) setState(() => _tabIndex = 0);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final titles = ['控制面板', 'HAOS 设备', '设置'];
    return Scaffold(
      appBar: AppBar(
        title: Text(
          titles[_tabIndex],
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
        ),
        actions: [
          if (_tabIndex == 0)
            IconButton(
              key: const ValueKey('sync-button'),
              tooltip: '同步全部状态',
              onPressed: _syncing || !_connected ? null : _sync,
              icon: _syncing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded),
            ),
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: _StatusBadge(
              label: _connected
                  ? '已连接'
                  : _connecting
                  ? '连接中'
                  : '未连接',
              color: _connected
                  ? HaDarkTheme.online
                  : _connecting
                  ? HaDarkTheme.warning
                  : HaDarkTheme.offline,
            ),
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          _buildPanel(showSync: true),
          _buildDeviceList(),
          _buildSettings(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: _switchTab,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.widgets_outlined),
            selectedIcon: Icon(Icons.widgets_rounded),
            label: '面板',
          ),
          NavigationDestination(
            icon: Icon(Icons.devices_outlined),
            selectedIcon: Icon(Icons.devices_rounded),
            label: '设备',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: '设置',
          ),
        ],
      ),
    );
  }

  Widget _buildPanel({required bool showSync}) {
    final device = _selectedDevice;
    final stateById = <String, EntityState>{
      if (device != null)
        for (final state in _entities[device.deviceId] ?? const <EntityState>[])
          state.entityId: state,
    };
    final domains = _panelItems.map((item) => entityDomain(item.entityId)).toSet();
    final activeDomain = domains.contains(_domainFilter) ? _domainFilter : null;
    final query = _panelQuery.trim().toLowerCase();
    final visible = _panelItems.where((item) {
      if (activeDomain != null && entityDomain(item.entityId) != activeDomain) {
        return false;
      }
      if (query.isEmpty) return true;
      final state = stateById[item.entityId];
      final haystack = '${item.title} ${state?.friendlyName ?? ''} ${item.entityId}'
          .toLowerCase();
      return haystack.contains(query);
    }).toList(growable: false);

    final topBanners = <Widget>[
      if (_error != null)
        _NoticeBanner(
          icon: Icons.cloud_off_outlined,
          message: _error!,
          color: HaDarkTheme.danger,
          actionLabel: '去设置',
          onAction: () => _switchTab(2),
        ),
      if (_error == null && !_connected && _devices.isNotEmpty)
        _NoticeBanner(
          icon: Icons.history_rounded,
          message: '当前显示的是上次缓存；连接服务器后可刷新为实时状态。',
          color: HaDarkTheme.warning,
          actionLabel: '去设置',
          onAction: () => _switchTab(2),
        ),
      if (_syncError != null && _connected)
        _NoticeBanner(
          icon: Icons.sync_problem_rounded,
          message: _syncError!,
          color: HaDarkTheme.warning,
          actionLabel: '重试',
          onAction: _syncing ? null : _sync,
        ),
    ];

    return CustomScrollView(
      key: const PageStorageKey('panel-scroll'),
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          sliver: SliverList.list(
            children: [
              for (final banner in topBanners) ...[
                banner,
                const SizedBox(height: 10),
              ],
              if (_connecting && !_connected)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
            ],
          ),
        ),
        if (device == null)
          SliverFillRemaining(
            hasScrollBody: false,
            child: _EmptyState(
              icon: Icons.link_off_rounded,
              title: _devices.isEmpty ? '还没有设备' : '请选择一个设备',
              message: _devices.isEmpty
                  ? '在“设置”里填写服务器地址、用户名和密码，保存后会自动连接并加载你的 HAOS 设备。'
                  : '在设备列表中选一个 HAOS，或回到设置恢复连接。',
              actionLabel: '打开设置',
              onAction: () => _switchTab(2),
            ),
          )
        else ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 0),
            sliver: SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_devices.length > 1) ...[
                    SizedBox(
                      height: 38,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _devices.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (context, index) {
                          final item = _devices[index];
                          return ChoiceChip(
                            key: ValueKey('device-chip-${item.deviceId}'),
                            label: Text(
                              '${item.name}${item.online ? '' : ' · 离线'}',
                            ),
                            selected: item.deviceId == _selectedDeviceId,
                            onSelected: (_) => _selectDevice(item.deviceId),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Row(
                    children: [
                      _IconBox(icon: domainIcon('home'), size: 38),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    device.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                _StatusBadge(
                                  label: device.online ? '在线' : '离线',
                                  color: device.online
                                      ? HaDarkTheme.online
                                      : HaDarkTheme.offline,
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${device.deviceId} · 最近在线 ${_lastSeenLabel(device.lastSeenAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: HaDarkTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        key: const ValueKey('manage-entities-button'),
                        onPressed: _openEntityManager,
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        label: const Text('管理实体'),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const ValueKey('panel-search'),
                    controller: _panelSearchController,
                    onChanged: (value) => setState(() => _panelQuery = value),
                    decoration: InputDecoration(
                      hintText: '搜索当前面板的名称或 entity_id',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _panelQuery.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              onPressed: () {
                                _panelSearchController.clear();
                                setState(() => _panelQuery = '');
                              },
                              icon: const Icon(Icons.close_rounded),
                            ),
                    ),
                  ),
                  if (domains.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: const Text('全部'),
                              selected: activeDomain == null,
                              onSelected: (_) => setState(() => _domainFilter = null),
                            ),
                          ),
                          for (final domain in domains.toList()..sort())
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(entityDomainLabel(domain)),
                                selected: activeDomain == domain,
                                onSelected: (_) =>
                                    setState(() => _domainFilter = domain),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _lastSyncedAt == null
                              ? '尚未同步实体状态'
                              : '最近同步 ${_lastSyncedLabel(_lastSyncedAt)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: HaDarkTheme.textSecondary,
                          ),
                        ),
                      ),
                      if (showSync)
                        TextButton.icon(
                          key: const ValueKey('sync-states-button'),
                          onPressed: _syncing || !_connected ? null : _sync,
                          icon: _syncing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: Text(_syncing ? '正在同步…' : '立即同步'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                ],
              ),
            ),
          ),
          if (_panelItems.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _EmptyState(
                icon: Icons.playlist_add_rounded,
                title: '控制面板还是空的',
                message: '点击“管理实体”，在全部 HAOS 实体中搜索灯光、开关、亮度、数值或场景，再加入当前面板。',
                actionLabel: '管理实体',
                onAction: _openEntityManager,
              ),
            )
          else if (visible.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: _EmptyState(
                icon: Icons.search_off_rounded,
                title: '没有匹配的实体',
                message: '换一个搜索关键词或类别试试。',
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 28),
              sliver: SliverList.builder(
                itemCount: visible.length,
                itemBuilder: (context, index) {
                  final item = visible[index];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildEntityCard(
                      item,
                      stateById[item.entityId],
                      device,
                    ),
                  );
                },
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildEntityCard(
    PanelItem item,
    EntityState? state,
    RelayDevice device,
  ) {
    final key = _key(item.deviceId, item.entityId);
    final busy = _busyEntities.contains(key);
    final failed = _failedCommands[key];
    final domain = entityDomain(item.entityId);
    final kind = item.kind;
    final canInteract =
        _connected && device.online && state != null && !state.isUnavailable;
    final title = defaultEntityTitle(item.entityId, state ?? _fallback(item));

    Widget controls;
    switch (kind) {
      case ControlKind.toggle:
        controls = Row(
          children: [
            Expanded(
              child: Text(
                entityStateLabel(state),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: state?.isOn == true
                      ? HaDarkTheme.online
                      : HaDarkTheme.textSecondary,
                ),
              ),
            ),
            if (busy)
              const Padding(
                padding: EdgeInsets.only(right: 8),
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            Switch.adaptive(
              key: ValueKey('toggle-${item.entityId}'),
              value: state?.isOn ?? false,
              onChanged: canInteract && !busy
                  ? (value) => _toggleEntity(item, value)
                  : null,
            ),
          ],
        );
      case ControlKind.button:
        final label = switch (domain) {
          'button' => '触发按钮',
          'scene' => '运行场景',
          'script' => '运行脚本',
          _ => '执行',
        };
        controls = Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.tonalIcon(
            key: ValueKey('action-${item.entityId}'),
            onPressed: canInteract && !busy ? () => _runButtonEntity(item) : null,
            icon: const Icon(Icons.play_arrow_rounded, size: 18),
            label: Text(label),
          ),
        );
      case ControlKind.number:
        controls = _NumberControl(
          entityKey: item.entityId,
          value: state?.numericValue,
          min: state?.numericAttribute('min') ?? 0,
          max: state?.numericAttribute('max') ?? 100,
          step: state?.numericAttribute('step') ?? 1,
          enabled: canInteract,
          busy: busy,
          onChanged: (value) => _setNumberValue(item, value),
        );
      case ControlKind.select:
        controls = _SelectControl(
          entityKey: item.entityId,
          state: state,
          enabled: canInteract,
          busy: busy,
          onChanged: (value) => _selectOption(item, value),
        );
      case ControlKind.status:
        controls = Text(
          entityStateLabel(state),
          style: const TextStyle(
            fontSize: 13,
            color: HaDarkTheme.textSecondary,
          ),
        );
    }

    final brightness = kind == ControlKind.toggle && domain == 'light'
        ? _BrightnessControl(
            entityKey: item.entityId,
            brightness: state?.brightness,
            enabled: canInteract,
            busy: busy,
            onChanged: (value) => _setBrightness(item, value),
          )
        : null;

    return _SurfaceCard(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _IconBox(icon: domainIcon(domain), active: state?.isOn == true),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${entityDomainLabel(domain)} · ${item.entityId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: HaDarkTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (kind == ControlKind.status) ...[
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: _StatusBadge(
                    label: entityStateLabel(state),
                    color: state?.isOn == true
                        ? HaDarkTheme.online
                        : HaDarkTheme.offline,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          controls,
          if (brightness != null) ...[const SizedBox(height: 4), brightness],
          if (failed != null) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: HaDarkTheme.dangerSoft,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: HaDarkTheme.danger.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: HaDarkTheme.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      failed.message,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  TextButton(
                    key: ValueKey('retry-${item.entityId}'),
                    onPressed: busy ? null : () => _runCommand(failed.command),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  EntityState _fallback(PanelItem item) => EntityState(
    entityId: item.entityId,
    state: 'unknown',
    attributes: {'friendly_name': item.title},
  );

  Widget _buildDeviceList() {
    if (_devices.isEmpty) {
      return _EmptyState(
        icon: Icons.devices_other_rounded,
        title: '还没有 HAOS 设备',
        message: '连接中继服务器后，这里会列出你有权限访问的所有 HAOS 及其在线状态。',
        actionLabel: '打开设置',
        onAction: () => _switchTab(2),
      );
    }
    final online = _devices.where((device) => device.online).length;
    return RefreshIndicator(
      onRefresh: _sync,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        itemCount: _devices.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _SurfaceCard(
                child: Row(
                  children: [
                    _IconBox(
                      icon: Icons.devices_rounded,
                      size: 42,
                      active: online > 0,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            '设备总览',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '共 ${_devices.length} 台 HAOS · $online 台在线',
                            key: const ValueKey('device-overview-count'),
                            style: const TextStyle(
                              fontSize: 12,
                              color: HaDarkTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (_syncing)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
              ),
            );
          }
          final device = _devices[index - 1];
          final selected = device.deviceId == _selectedDeviceId;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _SurfaceCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _IconBox(
                        icon: Icons.home_work_outlined,
                        size: 42,
                        active: device.online,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              device.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              device.deviceId,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                color: HaDarkTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _StatusBadge(
                        label: device.online ? '在线' : '离线',
                        color: device.online
                            ? HaDarkTheme.online
                            : HaDarkTheme.offline,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '最近在线：${_lastSeenLabel(device.lastSeenAt)}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: HaDarkTheme.textSecondary,
                          ),
                        ),
                      ),
                      FilledButton.tonal(
                        key: ValueKey('open-device-${device.deviceId}'),
                        onPressed: () => _openDeviceFromList(device.deviceId),
                        child: Text(selected ? '打开面板' : '切换到此设备'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSettings() {
    final connected = _connected && _api != null;
    final stateCount = _entities.values.fold<int>(0, (sum, list) => sum + list.length);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
      children: [
        _SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const _IconBox(icon: Icons.dns_outlined, size: 40),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '中继服务器',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        SizedBox(height: 2),
                        Text(
                          '账号只保存在这台手机上，用于自动登录',
                          style: TextStyle(
                            fontSize: 12,
                            color: HaDarkTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _StatusBadge(
                    label: connected
                        ? '已连接'
                        : _connecting
                        ? '连接中'
                        : '未连接',
                    color: connected
                        ? HaDarkTheme.online
                        : _connecting
                        ? HaDarkTheme.warning
                        : HaDarkTheme.offline,
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('base-url-field'),
                controller: _baseUrlController,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: '例如 192.168.1.10:8080 或 https://relay.example.com',
                  prefixIcon: Icon(Icons.link_rounded),
                  helperText: '不写 http:// 或 https:// 时默认使用 http://',
                  helperMaxLines: 2,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('username-field'),
                controller: _usernameController,
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '用户名',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('password-field'),
                controller: _passwordController,
                keyboardType: TextInputType.text,
                obscureText: false,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                  labelText: '密码（明文显示）',
                  prefixIcon: Icon(Icons.lock_open_rounded),
                  helperText: '关闭了安全键盘；密码只用于登录中继服务器',
                  helperMaxLines: 2,
                ),
                onSubmitted: (_) => _connecting ? null : _saveAndConnect(),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: HaDarkTheme.dangerSoft,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: HaDarkTheme.danger.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: HaDarkTheme.danger,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          key: const ValueKey('settings-error'),
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('save-connect-button'),
                  onPressed: _connecting ? null : _saveAndConnect,
                  icon: _connecting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          connected
                              ? Icons.cloud_done_outlined
                              : Icons.cloud_upload_outlined,
                        ),
                  label: Text(
                    _connecting
                        ? '正在连接…'
                        : connected
                        ? '保存并重新连接'
                        : '保存并连接',
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                connected
                    ? '当前登录：${_authName ?? '已登录'} · 启动时自动连接'
                    : '保存后会自动登录；下次启动直接进入面板并在后台连接。',
                style: const TextStyle(
                  fontSize: 12,
                  color: HaDarkTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '本地缓存',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 10),
              Text(
                '最近同步：${_lastSyncedLabel(_lastSyncedAt)}',
                style: const TextStyle(
                  fontSize: 13,
                  color: HaDarkTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'HAOS 设备：${_devices.length} 台 · 已缓存实体：$stateCount 个',
                style: const TextStyle(
                  fontSize: 13,
                  color: HaDarkTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                key: const ValueKey('clear-cache-button'),
                onPressed: _clearEntityCache,
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空实体缓存'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const _SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '使用说明',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 10),
              Text(
                '• 不再有单独的登录页面；启动直接进入控制面板。\n'
                '• 服务器地址、用户名和密码只在“设置”中填写，保存后自动登录。\n'
                '• 在控制面板点“管理实体”，可搜索全部 HAOS 实体并加入自己的面板。\n'
                '• 支持开关、灯光亮度、数值滑块、选项、按钮/场景/脚本；其他实体只读显示。',
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.7,
                  color: HaDarkTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _EntityManagerSheet extends StatefulWidget {
  const _EntityManagerSheet({
    required this.device,
    required this.entities,
    required this.initialSelectedIds,
    required this.onChanged,
  });

  final RelayDevice device;
  final List<EntityState> entities;
  final Set<String> initialSelectedIds;
  final Future<void> Function(EntityState entity, bool add) onChanged;

  @override
  State<_EntityManagerSheet> createState() => _EntityManagerSheetState();
}

class _EntityManagerSheetState extends State<_EntityManagerSheet> {
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _selected = {};
  final Set<String> _busy = {};
  String? _domainFilter;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.initialSelectedIds);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _toggle(EntityState entity) async {
    final id = entity.entityId;
    if (_busy.contains(id)) return;
    final adding = !_selected.contains(id);
    setState(() => _busy.add(id));
    try {
      await widget.onChanged(entity, adding);
      if (!mounted) return;
      setState(() {
        if (adding) {
          _selected.add(id);
        } else {
          _selected.remove(id);
        }
      });
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('保存面板失败，请重试')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final domains = widget.entities.map((entity) => entityDomain(entity.entityId)).toSet();
    final activeDomain = domains.contains(_domainFilter) ? _domainFilter : null;
    final query = _query.trim().toLowerCase();
    final visible = widget.entities.where((entity) {
      if (activeDomain != null && entityDomain(entity.entityId) != activeDomain) {
        return false;
      }
      if (query.isEmpty) return true;
      return '${defaultEntityTitle(entity.entityId, entity)} ${entity.entityId}'
          .toLowerCase()
          .contains(query);
    }).toList(growable: false);
    final height = MediaQuery.sizeOf(context).height * 0.9;

    return SafeArea(
      top: false,
      child: Container(
        height: height,
        decoration: const BoxDecoration(
          color: HaDarkTheme.surface,
          borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
          border: Border(top: BorderSide(color: HaDarkTheme.border)),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${widget.device.name} · 实体管理',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '全部 HAOS 实体 ${widget.entities.length} 个，已加入面板 ${_selected.length} 个',
                          key: const ValueKey('manager-summary'),
                          style: const TextStyle(
                            fontSize: 12,
                            color: HaDarkTheme.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('manager-close-button'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
              child: TextField(
                key: const ValueKey('manager-search'),
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: '搜索全部实体名称或 entity_id',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                          icon: const Icon(Icons.close_rounded),
                        ),
                ),
              ),
            ),
            if (domains.isNotEmpty)
              SizedBox(
                height: 36,
                child: ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  scrollDirection: Axis.horizontal,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: const Text('全部'),
                        selected: activeDomain == null,
                        onSelected: (_) => setState(() => _domainFilter = null),
                      ),
                    ),
                    for (final domain in domains.toList()..sort())
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            '${entityDomainLabel(domain)} ${widget.entities.where((e) => entityDomain(e.entityId) == domain).length}',
                          ),
                          selected: activeDomain == domain,
                          onSelected: (_) => setState(() => _domainFilter = domain),
                        ),
                      ),
                  ],
                ),
              ),
            const Divider(height: 18, color: HaDarkTheme.border),
            Expanded(
              child: visible.isEmpty
                  ? _EmptyState(
                      icon: widget.entities.isEmpty
                          ? Icons.cloud_sync_outlined
                          : Icons.search_off_rounded,
                      title: widget.entities.isEmpty
                          ? '还没有实体数据'
                          : '没有匹配的实体',
                      message: widget.entities.isEmpty
                          ? '请关闭本页，回到控制面板点“立即同步”，从 HAOS 拉取全部实体后再来管理。'
                          : '换一个搜索关键词或类别试试。',
                    )
                  : ListView.builder(
                      key: const ValueKey('manager-list'),
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 20),
                      itemCount: visible.length,
                      itemBuilder: (context, index) {
                        final entity = visible[index];
                        final id = entity.entityId;
                        final selected = _selected.contains(id);
                        final busy = _busy.contains(id);
                        final domain = entityDomain(id);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              _IconBox(
                                icon: domainIcon(domain),
                                size: 38,
                                active: entity.isOn,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      defaultEntityTitle(id, entity),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '$id · ${entityStateLabel(entity)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: HaDarkTheme.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              if (busy)
                                const Padding(
                                  padding: EdgeInsets.all(10),
                                  child: SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  ),
                                )
                              else if (selected)
                                OutlinedButton(
                                  key: ValueKey('manage-toggle-$id'),
                                  onPressed: () => _toggle(entity),
                                  child: const Text('移除'),
                                )
                              else
                                FilledButton.tonal(
                                  key: ValueKey('manage-toggle-$id'),
                                  onPressed: () => _toggle(entity),
                                  child: const Text('加入'),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BrightnessControl extends StatefulWidget {
  const _BrightnessControl({
    required this.entityKey,
    required this.brightness,
    required this.enabled,
    required this.busy,
    required this.onChanged,
  });

  final String entityKey;
  final int? brightness;
  final bool enabled;
  final bool busy;
  final Future<void> Function(int brightness) onChanged;

  @override
  State<_BrightnessControl> createState() => _BrightnessControlState();
}

class _BrightnessControlState extends State<_BrightnessControl> {
  double? _dragValue;

  int get _currentPercent {
    final value = widget.brightness;
    if (value == null || value <= 0) return 0;
    return (value * 100 / 255).round().clamp(1, 100);
  }

  void _commitPercent(double percent) {
    final value = percent.round().clamp(0, 100);
    if (value <= 0) {
      widget.onChanged(0);
    } else {
      widget.onChanged((value * 255 / 100).round().clamp(1, 255));
    }
  }

  void _step(int delta) {
    if (!widget.enabled || widget.busy) return;
    final base = (_dragValue ?? _currentPercent.toDouble()).round();
    final next = (base + delta).clamp(0, 100);
    setState(() => _dragValue = null);
    _commitPercent(next.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final percent = (_dragValue ?? _currentPercent.toDouble()).clamp(0, 100).toDouble();
    final canAdjust = widget.enabled && !widget.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.brightness_6_outlined,
              size: 18,
              color: HaDarkTheme.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              '亮度 ${percent.round()}%',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: HaDarkTheme.textSecondary,
              ),
            ),
            const Spacer(),
            IconButton(
              key: ValueKey('brightness-down-${widget.entityKey}'),
              tooltip: '降低亮度',
              visualDensity: VisualDensity.compact,
              onPressed: canAdjust ? () => _step(-10) : null,
              icon: const Icon(Icons.remove_circle_outline_rounded, size: 21),
            ),
            IconButton(
              key: ValueKey('brightness-up-${widget.entityKey}'),
              tooltip: '提高亮度',
              visualDensity: VisualDensity.compact,
              onPressed: canAdjust ? () => _step(10) : null,
              icon: const Icon(Icons.add_circle_outline_rounded, size: 21),
            ),
          ],
        ),
        Slider(
          key: ValueKey('brightness-slider-${widget.entityKey}'),
          value: percent,
          min: 0,
          max: 100,
          divisions: 20,
          label: '${percent.round()}%',
          onChanged: canAdjust
              ? (value) => setState(() => _dragValue = value)
              : null,
          onChangeEnd: canAdjust
              ? (value) {
                  setState(() => _dragValue = null);
                  _commitPercent(value);
                }
              : null,
        ),
      ],
    );
  }
}

class _NumberControl extends StatefulWidget {
  const _NumberControl({
    required this.entityKey,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.enabled,
    required this.busy,
    required this.onChanged,
  });

  final String entityKey;
  final double? value;
  final double min;
  final double max;
  final double step;
  final bool enabled;
  final bool busy;
  final Future<void> Function(double value) onChanged;

  @override
  State<_NumberControl> createState() => _NumberControlState();
}

class _NumberControlState extends State<_NumberControl> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final hasRange = widget.max > widget.min;
    final current = (widget.value ?? widget.min).clamp(widget.min, widget.max).toDouble();
    final value = (_dragValue ?? current).clamp(widget.min, widget.max).toDouble();
    final canAdjust = widget.enabled && !widget.busy && hasRange;
    final span = widget.max - widget.min;
    final divisions = widget.step > 0
        ? (span / widget.step).round().clamp(1, 1000)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.linear_scale_rounded,
              size: 18,
              color: HaDarkTheme.textSecondary,
            ),
            const SizedBox(width: 6),
            Text(
              '当前 ${_formatNumber(widget.value ?? widget.min)}${widget.value == null ? '' : ''}',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: HaDarkTheme.textSecondary,
              ),
            ),
          ],
        ),
        if (hasRange)
          Slider(
            key: ValueKey('number-slider-${widget.entityKey}'),
            value: value,
            min: widget.min,
            max: widget.max,
            divisions: divisions,
            label: _formatNumber(value),
            onChanged: canAdjust
                ? (next) => setState(() => _dragValue = next)
                : null,
            onChangeEnd: canAdjust
                ? (next) {
                    setState(() => _dragValue = null);
                    widget.onChanged(next);
                  }
                : null,
          ),
      ],
    );
  }
}

class _SelectControl extends StatelessWidget {
  const _SelectControl({
    required this.entityKey,
    required this.state,
    required this.enabled,
    required this.busy,
    required this.onChanged,
  });

  final String entityKey;
  final EntityState? state;
  final bool enabled;
  final bool busy;
  final Future<void> Function(String option) onChanged;

  @override
  Widget build(BuildContext context) {
    final options = <String>[];
    for (final option in state?.options ?? const <String>[]) {
      if (!options.contains(option)) options.add(option);
    }
    final current = state?.currentOption;
    if (current != null && !options.contains(current)) options.add(current);
    if (options.isEmpty) {
      return const Text(
        '没有可选选项',
        style: TextStyle(fontSize: 12, color: HaDarkTheme.textSecondary),
      );
    }
    final canChange = enabled && !busy && current != null;
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: HaDarkTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          key: ValueKey('select-$entityKey'),
          value: current != null && options.contains(current) ? current : null,
          isExpanded: true,
          dropdownColor: HaDarkTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(12),
          hint: Text(
            '选择${entityDomainLabel(entityDomain(entityKey))}',
            style: const TextStyle(fontSize: 13),
          ),
          items: [
            for (final option in options)
              DropdownMenuItem<String>(
                value: option,
                child: Text(option, style: const TextStyle(fontSize: 13)),
              ),
          ],
          onChanged: canChange
              ? (value) {
                  if (value != null && value != current) onChanged(value);
                }
              : null,
        ),
      ),
    );
  }
}

class _SurfaceCard extends StatelessWidget {
  const _SurfaceCard({required this.child, this.padding = const EdgeInsets.all(16)});

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: child,
    );
  }
}

class _IconBox extends StatelessWidget {
  const _IconBox({required this.icon, this.size = 36, this.active = false});

  final IconData icon;
  final double size;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: active ? HaDarkTheme.onlineSoft : HaDarkTheme.accentSoft,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(
        icon,
        size: size * 0.52,
        color: active ? HaDarkTheme.online : HaDarkTheme.accent,
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    required this.icon,
    required this.message,
    required this.color,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String message;
  final Color color;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(message, style: const TextStyle(fontSize: 12.5)),
          ),
          if (actionLabel != null)
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: color,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 36),
              ),
              child: Text(actionLabel!),
            ),
        ],
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 24, 28, 40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: HaDarkTheme.accentSoft,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(icon, size: 31, color: HaDarkTheme.accent),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                height: 1.55,
                color: HaDarkTheme.textSecondary,
              ),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 16),
              FilledButton.tonal(
                key: const ValueKey('empty-state-action'),
                onPressed: onAction,
                child: Text(actionLabel!),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _two(int value) => value.toString().padLeft(2, '0');

String _formatNumber(double value) {
  if (value == value.roundToDouble()) return value.round().toString();
  return value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}
