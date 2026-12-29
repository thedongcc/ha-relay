import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'relay_api.dart';
import 'relay_app.dart';
import 'store.dart';

class HomeShellPage extends StatefulWidget {
  const HomeShellPage({
    super.key,
    required this.api,
    required this.store,
    required this.initialListing,
  });

  final RelayApiClient api;
  final AppStore store;
  final DeviceListing initialListing;

  @override
  State<HomeShellPage> createState() => _HomeShellPageState();
}

class _FailedCommand {
  const _FailedCommand({
    required this.deviceId,
    required this.action,
    required this.entityId,
    required this.requestId,
    required this.message,
  });

  final String deviceId;
  final String action;
  final String entityId;
  final String requestId;
  final String message;
}

class _HomeShellPageState extends State<HomeShellPage> {
  late RelayUser _user;
  late List<RelayDevice> _devices;
  final Map<String, EntityState> _states = {};
  final Map<String, List<String>> _entityIds = {};
  final Set<String> _loadedDevices = {};
  final Set<String> _busyEntities = {};
  final TextEditingController _panelSearchController = TextEditingController();
  final TextEditingController _librarySearchController = TextEditingController();

  List<PanelItem> _panelItems = [];
  String? _selectedDeviceId;
  String? _domainFilter;
  String _panelQuery = '';
  String _libraryQuery = '';
  int _tabIndex = 0;

  DateTime? _lastSyncedAt;
  bool _syncing = false;
  String? _syncError;
  _FailedCommand? _lastFailed;

  RelayApiClient get _api => widget.api;
  AppStore get _store => widget.store;

  String _stateKey(String deviceId, String entityId) => '$deviceId|$entityId';

  int get _onlineCount => _devices.where((d) => d.online).length;

  RelayDevice? get _currentDevice {
    if (_devices.isEmpty) {
      return null;
    }
    if (_selectedDeviceId != null) {
      for (final d in _devices) {
        if (d.deviceId == _selectedDeviceId) {
          return d;
        }
      }
    }
    return _devices.first;
  }

  @override
  void initState() {
    super.initState();
    _user = widget.initialListing.user;
    _devices = widget.initialListing.devices;
    _selectedDeviceId = _devices.isNotEmpty ? _devices.first.deviceId : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_bootstrap());
      }
    });
  }

  @override
  void dispose() {
    _panelSearchController.dispose();
    _librarySearchController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      final savedDeviceId = await _store.loadSelectedDeviceId();
      final items = await _store.listPanelItems();
      final snapshot = await _store.loadSnapshot();
      final syncedAt = await _store.loadLastSyncedAt();
      if (!mounted) {
        return;
      }
      final mergedDevices = <RelayDevice>[];
      final seenIds = <String>{};
      for (final d in _devices) {
        mergedDevices.add(d);
        seenIds.add(d.deviceId);
      }
      for (final cached in snapshot.devices) {
        if (!seenIds.contains(cached.deviceId)) {
          mergedDevices.add(cached);
          seenIds.add(cached.deviceId);
        }
      }
      String? chosen = savedDeviceId;
      if (chosen == null ||
          (mergedDevices.isNotEmpty &&
              !mergedDevices.any((d) => d.deviceId == chosen))) {
        chosen = mergedDevices.isNotEmpty ? mergedDevices.first.deviceId : null;
      }
      setState(() {
        _devices = mergedDevices;
        _panelItems = items;
        _lastSyncedAt = syncedAt;
        _selectedDeviceId = chosen;
        snapshot.entities.forEach((deviceId, entities) {
          if (_entityIds.containsKey(deviceId)) {
            return;
          }
          _loadedDevices.add(deviceId);
          _entityIds[deviceId] =
              entities.map((e) => e.entityId).toList(growable: false);
          for (final entity in entities) {
            _states[_stateKey(deviceId, entity.entityId)] = entity;
          }
        });
      });
    } catch (_) {
      // Best-effort local cache hydration.
    }
  }

  Future<void> _selectDevice(String deviceId, {bool switchToPanel = false}) async {
    setState(() {
      _selectedDeviceId = deviceId;
      _domainFilter = null;
      if (switchToPanel) {
        _tabIndex = 0;
      }
    });
    try {
      await _store.saveSelectedDeviceId(deviceId);
    } catch (_) {
      // Ignore persistence error.
    }
  }

  Future<void> _sync() async {
    if (_syncing) {
      return;
    }
    setState(() {
      _syncing = true;
      _syncError = null;
      _lastFailed = null;
    });
    try {
      final listing = await _api.listDevices();
      if (!mounted) {
        return;
      }
      String? nextSelected = _selectedDeviceId;
      if (listing.devices.isNotEmpty &&
          (nextSelected == null ||
              !listing.devices.any((d) => d.deviceId == nextSelected))) {
        nextSelected = listing.devices.first.deviceId;
      }
      setState(() {
        _user = listing.user;
        _devices = listing.devices;
        _selectedDeviceId = nextSelected;
      });
      await _store.saveSelectedDeviceId(nextSelected);

      for (final device in listing.devices) {
        if (!device.online) {
          continue;
        }
        try {
          final entities = await _api.listEntities(device.deviceId);
          if (!mounted) {
            return;
          }
          setState(() {
            _loadedDevices.add(device.deviceId);
            _entityIds[device.deviceId] =
                entities.map((e) => e.entityId).toList(growable: false);
            for (final entity in entities) {
              _states[_stateKey(device.deviceId, entity.entityId)] = entity;
            }
          });
        } catch (error) {
          _handleFailure(error, deviceId: device.deviceId, quiet: true);
        }
      }
      if (!mounted) {
        return;
      }
      final now = DateTime.now();
      setState(() {
        _lastSyncedAt = now;
        _syncing = false;
      });
      unawaited(_persistSnapshot(now));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _syncing = false;
        _syncError = _describeError(error);
      });
    }
  }

  Map<String, List<EntityState>> _snapshotEntities() {
    final map = <String, List<EntityState>>{};
    for (final entry in _entityIds.entries) {
      final list = <EntityState>[];
      for (final entityId in entry.value) {
        final state = _states[_stateKey(entry.key, entityId)];
        if (state != null) {
          list.add(state);
        }
      }
      if (list.isNotEmpty) {
        map[entry.key] = list;
      }
    }
    return map;
  }

  Future<void> _persistSnapshot(DateTime syncedAt) async {
    try {
      await _store.saveSnapshot(
        List<RelayDevice>.of(_devices),
        _snapshotEntities(),
      );
      await _store.saveLastSyncedAt(syncedAt);
    } catch (_) {
      // Ignore cache write error.
    }
  }

  Future<void> _togglePanelMembership({
    required String deviceId,
    required String entityId,
    required String defaultTitle,
  }) async {
    final exists = _panelItems.any(
      (item) => item.deviceId == deviceId && item.entityId == entityId,
    );
    try {
      if (exists) {
        await _store.removePanelItem(deviceId: deviceId, entityId: entityId);
        if (!mounted) {
          return;
        }
        setState(() {
          _panelItems = _panelItems
              .where(
                (item) =>
                    !(item.deviceId == deviceId && item.entityId == entityId),
              )
              .toList(growable: false);
        });
        _showSnack('已从该 HAOS 面板移出');
      } else {
        final saved = await _store.savePanelItem(
          PanelItem(
            deviceId: deviceId,
            entityId: entityId,
            title: defaultTitle,
            sortOrder: _panelItems.length,
          ),
        );
        if (!mounted) {
          return;
        }
        setState(() {
          final next = List<PanelItem>.of(_panelItems)
            ..removeWhere(
              (item) =>
                  item.deviceId == saved.deviceId &&
                  item.entityId == saved.entityId,
            )
            ..add(saved);
          _panelItems = next;
        });
        _showSnack('已加入该 HAOS 面板（自动匹配为${saved.kind == ControlKind.toggle ? '开关' : '状态显示'}）');
      }
    } catch (_) {
      if (mounted) {
        _showSnack('更新面板绑定失败');
      }
    }
  }

  Future<void> _renamePanelItem(PanelItem item) async {
    final controller = TextEditingController(text: item.title);
    final nextTitle = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名控件'),
        content: TextField(
          key: const Key('rename-item-field'),
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '显示名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('rename-item-save'),
            onPressed: () => Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (nextTitle == null || nextTitle.isEmpty || !mounted) {
      return;
    }
    try {
      final saved = await _store.savePanelItem(item.copyWith(title: nextTitle));
      if (!mounted) {
        return;
      }
      setState(() {
        _panelItems = [
          for (final entry in _panelItems)
            if (entry.id == saved.id ||
                (entry.deviceId == saved.deviceId &&
                    entry.entityId == saved.entityId))
              saved
            else
              entry,
        ];
      });
    } catch (_) {
      if (mounted) {
        _showSnack('重命名失败');
      }
    }
  }

  Future<void> _toggleEntity(PanelItem item, bool turnOn) async {
    final domain = entityDomain(item.entityId);
    final service = turnOn ? 'turn_on' : 'turn_off';
    final action =
        kToggleDomains.contains(domain) ? '$domain.$service' : 'homeassistant.$service';
    await _sendAction(
      deviceId: item.deviceId,
      entityId: item.entityId,
      action: action,
      requestId: generateRequestId(),
    );
  }

  Future<void> _retryFailed() async {
    final failed = _lastFailed;
    if (failed == null) {
      return;
    }
    await _sendAction(
      deviceId: failed.deviceId,
      entityId: failed.entityId,
      action: failed.action,
      requestId: failed.requestId,
      isRetry: true,
    );
  }

  Future<void> _sendAction({
    required String deviceId,
    required String entityId,
    required String action,
    required String requestId,
    bool isRetry = false,
  }) async {
    final key = _stateKey(deviceId, entityId);
    if (_busyEntities.contains(key)) {
      return;
    }
    setState(() {
      _busyEntities.add(key);
      if (!isRetry) {
        _lastFailed = null;
      }
    });
    try {
      final state = await _api.execute(
        deviceId: deviceId,
        action: action,
        entityId: entityId,
        requestId: requestId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _states[key] = state;
        _lastFailed = null;
      });
      unawaited(_store.saveSnapshot(List<RelayDevice>.of(_devices), _snapshotEntities()));
    } catch (error) {
      _handleFailure(
        error,
        deviceId: deviceId,
        entityId: entityId,
        action: action,
        requestId: requestId,
      );
    } finally {
      if (mounted) {
        setState(() => _busyEntities.remove(key));
      }
    }
  }

  void _handleFailure(
    Object error, {
    String? deviceId,
    String? entityId,
    String? action,
    String? requestId,
    bool quiet = false,
  }) {
    if (!mounted) {
      return;
    }
    final code = error is RelayApiException ? error.code : 'unknown_error';
    final message = _describeError(error);
    final canRetry = error is RelayApiException &&
        error.isRetryable &&
        deviceId != null &&
        entityId != null &&
        action != null &&
        requestId != null;
    setState(() {
      if (code == 'device_offline' && deviceId != null) {
        _devices = [
          for (final d in _devices)
            if (d.deviceId == deviceId) d.copyWith(online: false) else d,
        ];
      }
      if (canRetry) {
        _lastFailed = _FailedCommand(
          deviceId: deviceId,
          action: action,
          entityId: entityId,
          requestId: requestId,
          message: message,
        );
      }
      if (quiet) {
        _syncError = message;
      }
    });
    if (!quiet) {
      _showSnack(message);
    }
  }

  String _describeError(Object error) {
    if (error is RelayApiException) {
      return '${error.message}（${error.code}）';
    }
    if (error is FormatException) {
      return error.message;
    }
    return '操作失败：$error';
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _clearCache() async {
    try {
      await _store.clearSnapshot();
    } catch (_) {
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _states.clear();
      _entityIds.clear();
      _loadedDevices.clear();
      _lastSyncedAt = null;
    });
    _showSnack('已清空本地实体缓存');
  }

  Future<void> _logout() async {
    try {
      await _store.saveConnection(
        SavedConnection(baseUrl: _api.baseUrl, username: _user.userId),
      );
    } catch (_) {
      // Ignore storage error.
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  String _formatSyncTime(DateTime? dt) {
    if (dt == null) {
      return '尚未同步';
    }
    String two(int v) => v.toString().padLeft(2, '0');
    final clock = '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
    final now = DateTime.now();
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
      return clock;
    }
    return '${two(dt.month)}-${two(dt.day)} $clock';
  }

  @override
  Widget build(BuildContext context) {
    final titles = ['HAOS 面板', 'HAOS 设备', '设置与实体库'];
    return Scaffold(
      backgroundColor: HaDarkTheme.background,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              titles[_tabIndex],
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            Text(
              '${_user.displayName} · 在线 $_onlineCount/${_devices.length}',
              style: const TextStyle(
                fontSize: 11.5,
                color: HaDarkTheme.textSecondary,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('sync-button'),
            tooltip: '手动同步',
            onPressed: _syncing ? null : _sync,
            icon: _syncing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: HaDarkTheme.accent,
                    ),
                  )
                : const Icon(Icons.sync_rounded),
          ),
          const SizedBox(width: 6),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: _syncing
              ? const LinearProgressIndicator(
                  minHeight: 2,
                  color: HaDarkTheme.accent,
                  backgroundColor: HaDarkTheme.border,
                )
              : const Divider(height: 2, thickness: 1, color: HaDarkTheme.border),
        ),
      ),
      body: RefreshIndicator(
        color: HaDarkTheme.accent,
        backgroundColor: HaDarkTheme.surfaceElevated,
        onRefresh: _sync,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
          children: [
            if (_syncError != null) ...[
              _BannerCard(
                key: const Key('sync-error-banner'),
                color: HaDarkTheme.danger,
                bgColor: HaDarkTheme.dangerSoft,
                text: '同步失败：$_syncError',
                actionLabel: '重试',
                onAction: _syncing ? null : _sync,
              ),
              const SizedBox(height: 10),
            ],
            if (_lastFailed != null) ...[
              _BannerCard(
                key: const Key('retry-command-banner'),
                color: HaDarkTheme.warning,
                bgColor: HaDarkTheme.warningSoft,
                text: '${_lastFailed!.message}（重试复用同一请求 ID）',
                actionLabel: '重试',
                actionKey: const Key('retry-command-button'),
                onAction: _retryFailed,
              ),
              const SizedBox(height: 10),
            ],
            if (_tabIndex == 0)
              ..._buildPanelTab()
            else if (_tabIndex == 1)
              ..._buildDevicesTab()
            else
              ..._buildSettingsTab(),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('bottom-nav'),
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) => setState(() => _tabIndex = idx),
        destinations: const [
          NavigationDestination(
            key: Key('nav-panel'),
            icon: Icon(Icons.space_dashboard_outlined),
            selectedIcon: Icon(Icons.space_dashboard_rounded),
            label: '面板',
          ),
          NavigationDestination(
            key: Key('nav-devices'),
            icon: Icon(Icons.router_outlined),
            selectedIcon: Icon(Icons.router_rounded),
            label: '设备',
          ),
          NavigationDestination(
            key: Key('nav-settings'),
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: '设置',
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- Tab 0: Panel
  List<Widget> _buildPanelTab() {
    final current = _currentDevice;
    if (current == null) {
      return [
        _EmptyCard(
          icon: Icons.router_outlined,
          title: '还没有 HAOS 设备',
          subtitle: '请确认 HAOS 加载项已连接中继，然后点击右上角“同步”拉取设备列表。',
          actionLabel: '立即同步',
          onAction: _sync,
        ),
      ];
    }

    final deviceItems = _panelItems
        .where((item) => item.deviceId == current.deviceId)
        .toList(growable: false);
    final domains = <String>{
      for (final item in deviceItems) entityDomain(item.entityId),
    }.toList()
      ..sort();

    final query = _panelQuery.trim().toLowerCase();
    final filtered = deviceItems.where((item) {
      if (_domainFilter != null && entityDomain(item.entityId) != _domainFilter) {
        return false;
      }
      if (query.isEmpty) {
        return true;
      }
      final state = _states[_stateKey(item.deviceId, item.entityId)];
      final haystack =
          '${item.title} ${item.entityId} ${state?.friendlyName ?? ''}'.toLowerCase();
      return haystack.contains(query);
    }).toList(growable: false);

    return [
      _DeviceSwitcherCard(
        devices: _devices,
        selectedDeviceId: current.deviceId,
        lastSyncedText: _formatSyncTime(_lastSyncedAt),
        onSelect: (id) => unawaited(_selectDevice(id)),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('panel-search-field'),
        controller: _panelSearchController,
        onChanged: (v) => setState(() => _panelQuery = v),
        decoration: InputDecoration(
          hintText: '搜索当前 HAOS 面板中的实体',
          prefixIcon: const Icon(Icons.search_rounded),
          isDense: true,
          suffixIcon: _panelQuery.isEmpty
              ? null
              : IconButton(
                  tooltip: '清空',
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () {
                    _panelSearchController.clear();
                    setState(() => _panelQuery = '');
                  },
                ),
        ),
      ),
      if (domains.length > 1) ...[
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _FilterChip(
                label: '全部',
                selected: _domainFilter == null,
                onTap: () => setState(() => _domainFilter = null),
              ),
              for (final dom in domains) ...[
                const SizedBox(width: 8),
                _FilterChip(
                  label: entityDomainLabel(dom),
                  selected: _domainFilter == dom,
                  onTap: () => setState(() => _domainFilter = dom),
                ),
              ],
            ],
          ),
        ),
      ],
      const SizedBox(height: 12),
      if (deviceItems.isEmpty)
        _EmptyCard(
          icon: Icons.add_box_outlined,
          title: '${current.name} 的面板还是空的',
          subtitle: '每台 HAOS 拥有独立面板。前往“设置 → 实体库配置”勾选要加入本面板的实体。',
          actionLabel: '前往实体库配置',
          actionKey: const Key('go-settings-library-button'),
          onAction: () => setState(() => _tabIndex = 2),
        )
      else if (filtered.isEmpty)
        const _EmptyCard(
          icon: Icons.filter_list_off_rounded,
          title: '没有匹配的控件',
          subtitle: '请调整搜索关键词或切换域筛选。',
        )
      else
        for (final item in filtered) ...[
          _HaTileCard(
            key: ValueKey('panel-tile-${item.deviceId}|${item.entityId}'),
            item: item,
            state: _states[_stateKey(item.deviceId, item.entityId)],
            deviceOnline: current.online,
            knownEntity:
                _entityIds[item.deviceId]?.contains(item.entityId) ?? false,
            loadedDevice: _loadedDevices.contains(item.deviceId),
            busy: _busyEntities.contains(_stateKey(item.deviceId, item.entityId)),
            onToggle: (turnOn) => unawaited(_toggleEntity(item, turnOn)),
            onRename: () => unawaited(_renamePanelItem(item)),
            onRemove: () => unawaited(
              _togglePanelMembership(
                deviceId: item.deviceId,
                entityId: item.entityId,
                defaultTitle: item.title,
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
    ];
  }

  // --------------------------------------------------------------- Tab 1: Devices
  List<Widget> _buildDevicesTab() {
    if (_devices.isEmpty) {
      return [
        _EmptyCard(
          icon: Icons.router_outlined,
          title: '暂无 HAOS 设备',
          subtitle: '点击右上角“同步”从服务器拉取已连接的 HAOS 节点。',
          actionLabel: '手动同步',
          onAction: _sync,
        ),
      ];
    }

    return [
      _InfoStrip(
        text: '上次同步：${_formatSyncTime(_lastSyncedAt)} · 点选任意 HAOS 切换独立面板',
        trailingLabel: _syncing ? '同步中…' : '手动同步',
        onTrailingTap: _syncing ? null : _sync,
      ),
      const SizedBox(height: 10),
      for (final device in _devices) ...[
        _DeviceOverviewCard(
          key: ValueKey('device-card-${device.deviceId}'),
          device: device,
          selected: device.deviceId == _selectedDeviceId,
          panelCount:
              _panelItems.where((i) => i.deviceId == device.deviceId).length,
          entityCount: _entityIds[device.deviceId]?.length ?? 0,
          onSelect: () => unawaited(_selectDevice(device.deviceId, switchToPanel: true)),
        ),
        const SizedBox(height: 10),
      ],
    ];
  }

  // ------------------------------------------------------------- Tab 2: Settings
  List<Widget> _buildSettingsTab() {
    final current = _currentDevice;
    final currentEntityIds =
        current == null ? const <String>[] : (_entityIds[current.deviceId] ?? const []);
    final query = _libraryQuery.trim().toLowerCase();
    final matchedEntities = currentEntityIds.where((entityId) {
      if (query.isEmpty) {
        return true;
      }
      final st = _states[_stateKey(current!.deviceId, entityId)];
      return '$entityId ${st?.friendlyName ?? ''}'.toLowerCase().contains(query);
    }).toList(growable: false);

    return [
      _SectionCard(
        title: '当前对接 HAOS 与实体库配置',
        subtitle: '全部实体默认隐藏在此处，勾选或点右侧按钮即可加入/移出当前 HAOS 面板（自动匹配开关或状态，不需手动选择）。',
        children: [
          if (_devices.isNotEmpty)
            DropdownButtonFormField<String>(
              key: const Key('settings-device-dropdown'),
              initialValue: current?.deviceId,
              dropdownColor: HaDarkTheme.surfaceElevated,
              decoration: const InputDecoration(
                labelText: '选择目标 HAOS 系统',
                prefixIcon: Icon(Icons.router_outlined),
              ),
              items: [
                for (final d in _devices)
                  DropdownMenuItem<String>(
                    value: d.deviceId,
                    child: Text(
                      '${d.name} (${d.online ? '在线' : '离线'})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  unawaited(_selectDevice(value));
                }
              },
            ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('library-search-field'),
            controller: _librarySearchController,
            onChanged: (v) => setState(() => _libraryQuery = v),
            decoration: InputDecoration(
              hintText: current == null
                  ? '请先同步 HAOS 设备'
                  : '在 ${current.name} 的实体库中搜索',
              prefixIcon: const Icon(Icons.search_rounded),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          if (current == null)
            const Text(
              '尚未同步任何 HAOS 设备。',
              style: TextStyle(color: HaDarkTheme.textSecondary, fontSize: 13),
            )
          else if (currentEntityIds.isEmpty)
            const Text(
              '该 HAOS 暂无本地实体缓存；请先点右上角“同步”。',
              style: TextStyle(color: HaDarkTheme.textSecondary, fontSize: 13),
            )
          else if (matchedEntities.isEmpty)
            const Text(
              '没有匹配的实体。',
              style: TextStyle(color: HaDarkTheme.textSecondary, fontSize: 13),
            )
          else
            for (final entityId in matchedEntities) ...[
              _LibraryEntityTile(
                key: ValueKey('library-entity-${current.deviceId}|$entityId'),
                entityId: entityId,
                state: _states[_stateKey(current.deviceId, entityId)],
                inPanel: _panelItems.any(
                  (i) => i.deviceId == current.deviceId && i.entityId == entityId,
                ),
                onToggle: () => unawaited(
                  _togglePanelMembership(
                    deviceId: current.deviceId,
                    entityId: entityId,
                    defaultTitle: defaultEntityTitle(
                      entityId,
                      _states[_stateKey(current.deviceId, entityId)],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 6),
            ],
        ],
      ),
      const SizedBox(height: 12),
      _SectionCard(
        title: '连接与缓存',
        subtitle: '已记住登录信息并自动登录；本地缓存仅在手动同步或切换状态时更新。',
        children: [
          _KvRow(label: '服务器地址', value: _api.baseUrl),
          _KvRow(label: '登录账号', value: _user.displayName),
          _KvRow(label: '上次同步', value: _formatSyncTime(_lastSyncedAt)),
          _KvRow(label: '已保存面板项', value: '${_panelItems.length} 项'),
          const SizedBox(height: 12),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                key: const Key('clear-cache-button'),
                onPressed: _clearCache,
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('清空本地缓存'),
              ),
              OutlinedButton.icon(
                key: const Key('logout-button'),
                onPressed: _logout,
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('退出登录并清密码'),
              ),
            ],
          ),
        ],
      ),
    ];
  }
}

class _DeviceSwitcherCard extends StatelessWidget {
  const _DeviceSwitcherCard({
    required this.devices,
    required this.selectedDeviceId,
    required this.lastSyncedText,
    required this.onSelect,
  });

  final List<RelayDevice> devices;
  final String selectedDeviceId;
  final String lastSyncedText;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final current = devices.firstWhere(
      (d) => d.deviceId == selectedDeviceId,
      orElse: () => devices.first,
    );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: current.online
                      ? HaDarkTheme.online
                      : HaDarkTheme.offline,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  current.name,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                    color: HaDarkTheme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _StatusTag(online: current.online),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '独立面板 · ${current.deviceId} · 上次同步 $lastSyncedText',
            style: const TextStyle(
              fontSize: 11.5,
              color: HaDarkTheme.textSecondary,
            ),
          ),
          if (devices.length > 1) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (var i = 0; i < devices.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    _DeviceChoicePill(
                      device: devices[i],
                      selected: devices[i].deviceId == selectedDeviceId,
                      onTap: () => onSelect(devices[i].deviceId),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _DeviceChoicePill extends StatelessWidget {
  const _DeviceChoicePill({
    required this.device,
    required this.selected,
    required this.onTap,
  });

  final RelayDevice device;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: ValueKey('switcher-device-${device.deviceId}'),
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? HaDarkTheme.accentSoft : HaDarkTheme.surfaceElevated,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? HaDarkTheme.accent : HaDarkTheme.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: device.online ? HaDarkTheme.online : HaDarkTheme.offline,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              device.name,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: selected
                    ? HaDarkTheme.accent
                    : HaDarkTheme.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HaTileCard extends StatelessWidget {
  const _HaTileCard({
    super.key,
    required this.item,
    required this.state,
    required this.deviceOnline,
    required this.knownEntity,
    required this.loadedDevice,
    required this.busy,
    required this.onToggle,
    required this.onRename,
    required this.onRemove,
  });

  final PanelItem item;
  final EntityState? state;
  final bool deviceOnline;
  final bool knownEntity;
  final bool loadedDevice;
  final bool busy;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRename;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final isToggle = item.kind == ControlKind.toggle;
    final isOn = state?.isOn ?? false;
    final domain = entityDomain(item.entityId);
    final statusText = state != null
        ? entityStateLabel(state)
        : !deviceOnline
        ? 'HAOS 离线'
        : (loadedDevice && !knownEntity ? '未发现实体' : '待同步');
    final canToggle =
        isToggle && deviceOnline && state != null && knownEntity && !busy;

    final badgeColor = !deviceOnline
        ? HaDarkTheme.offline
        : (isOn ? HaDarkTheme.online : HaDarkTheme.textSecondary);
    final iconBg = !deviceOnline
        ? HaDarkTheme.surfaceElevated
        : (isOn ? HaDarkTheme.onlineSoft : HaDarkTheme.surfaceElevated);

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isOn && deviceOnline
              ? HaDarkTheme.online.withValues(alpha: 0.45)
              : HaDarkTheme.border,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(domainIcon(domain), color: badgeColor, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: HaDarkTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${entityDomainLabel(domain)} · $statusText',
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
                Text(
                  item.entityId,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 11,
                    color: HaDarkTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (isToggle)
            Switch(
              key: ValueKey('panel-switch-${item.deviceId}|${item.entityId}'),
              value: isOn,
              activeThumbColor: const Color(0xFF0B1C10),
              activeTrackColor: HaDarkTheme.online,
              inactiveThumbColor: HaDarkTheme.textSecondary,
              inactiveTrackColor: HaDarkTheme.surfaceElevated,
              onChanged: canToggle ? onToggle : null,
            )
          else
            Container(
              key: ValueKey('panel-status-${item.deviceId}|${item.entityId}'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: HaDarkTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: HaDarkTheme.border),
              ),
              child: Text(
                statusText,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: HaDarkTheme.textPrimary,
                ),
              ),
            ),
          PopupMenuButton<String>(
            key: ValueKey('panel-menu-${item.deviceId}|${item.entityId}'),
            color: HaDarkTheme.surfaceElevated,
            icon: const Icon(Icons.more_vert_rounded, color: HaDarkTheme.textSecondary),
            onSelected: (value) {
              if (value == 'rename') {
                onRename();
              } else if (value == 'remove') {
                onRemove();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem<String>(value: 'rename', child: Text('重命名')),
              PopupMenuItem<String>(value: 'remove', child: Text('移出面板')),
            ],
          ),
        ],
      ),
    );
  }
}

class _DeviceOverviewCard extends StatelessWidget {
  const _DeviceOverviewCard({
    super.key,
    required this.device,
    required this.selected,
    required this.panelCount,
    required this.entityCount,
    required this.onSelect,
  });

  final RelayDevice device;
  final bool selected;
  final int panelCount;
  final int entityCount;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: selected ? HaDarkTheme.accent : HaDarkTheme.border,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: device.online
                  ? HaDarkTheme.onlineSoft
                  : HaDarkTheme.surfaceElevated,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              Icons.home_work_outlined,
              color: device.online ? HaDarkTheme.online : HaDarkTheme.offline,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  device.name,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: HaDarkTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${device.deviceId} · 面板 $panelCount 项 · 缓存实体 $entityCount 个',
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: HaDarkTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              _StatusTag(online: device.online),
              const SizedBox(height: 6),
              TextButton(
                onPressed: onSelect,
                child: Text(selected ? '当前面板' : '切换面板'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LibraryEntityTile extends StatelessWidget {
  const _LibraryEntityTile({
    super.key,
    required this.entityId,
    required this.state,
    required this.inPanel,
    required this.onToggle,
  });

  final String entityId;
  final EntityState? state;
  final bool inPanel;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final domain = entityDomain(entityId);
    final kindLabel = isToggleEntity(entityId) ? '自动开关' : '自动状态';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: HaDarkTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: inPanel
              ? HaDarkTheme.accent.withValues(alpha: 0.6)
              : HaDarkTheme.border,
        ),
      ),
      child: Row(
        children: [
          Icon(domainIcon(domain), size: 20, color: HaDarkTheme.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  defaultEntityTitle(entityId, state),
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: HaDarkTheme.textPrimary,
                  ),
                ),
                Text(
                  '$entityId · $kindLabel · ${entityStateLabel(state)}',
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 11,
                    color: HaDarkTheme.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          FilledButton.tonal(
            key: ValueKey('library-toggle-$entityId'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              backgroundColor:
                  inPanel ? HaDarkTheme.accentSoft : HaDarkTheme.surface,
              foregroundColor:
                  inPanel ? HaDarkTheme.accent : HaDarkTheme.textPrimary,
            ),
            onPressed: onToggle,
            child: Text(inPanel ? '已加入' : '加入'),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: HaDarkTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(
              fontSize: 12,
              color: HaDarkTheme.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }
}

class _KvRow extends StatelessWidget {
  const _KvRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12.5,
                color: HaDarkTheme.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              softWrap: true,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: HaDarkTheme.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusTag extends StatelessWidget {
  const _StatusTag({required this.online});

  final bool online;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: online ? HaDarkTheme.onlineSoft : HaDarkTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: online
              ? HaDarkTheme.online.withValues(alpha: 0.45)
              : HaDarkTheme.border,
        ),
      ),
      child: Text(
        online ? '在线' : '离线',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: online ? HaDarkTheme.online : HaDarkTheme.offline,
        ),
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? HaDarkTheme.accentSoft : HaDarkTheme.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? HaDarkTheme.accent : HaDarkTheme.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? HaDarkTheme.accent : HaDarkTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _BannerCard extends StatelessWidget {
  const _BannerCard({
    super.key,
    required this.color,
    required this.bgColor,
    required this.text,
    required this.actionLabel,
    this.actionKey,
    required this.onAction,
  });

  final Color color;
  final Color bgColor;
  final String text;
  final String actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: color, size: 19),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12.5, color: color, height: 1.35),
            ),
          ),
          TextButton(
            key: actionKey,
            onPressed: onAction,
            child: Text(actionLabel, style: TextStyle(color: color)),
          ),
        ],
      ),
    );
  }
}

class _InfoStrip extends StatelessWidget {
  const _InfoStrip({
    required this.text,
    required this.trailingLabel,
    required this.onTrailingTap,
  });

  final String text;
  final String trailingLabel;
  final VoidCallback? onTrailingTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 12,
                color: HaDarkTheme.textSecondary,
              ),
            ),
          ),
          TextButton(onPressed: onTrailingTap, child: Text(trailingLabel)),
        ],
      ),
    );
  }
}

class _EmptyCard extends StatelessWidget {
  const _EmptyCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.actionLabel,
    this.actionKey,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String? actionLabel;
  final Key? actionKey;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
      decoration: BoxDecoration(
        color: HaDarkTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: HaDarkTheme.border),
      ),
      child: Column(
        children: [
          Icon(icon, size: 42, color: HaDarkTheme.textSecondary),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: HaDarkTheme.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12.5,
              color: HaDarkTheme.textSecondary,
              height: 1.5,
            ),
          ),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 14),
            FilledButton(
              key: actionKey,
              onPressed: onAction,
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}