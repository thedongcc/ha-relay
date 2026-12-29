import 'dart:async';

import 'package:flutter/material.dart';

import 'models.dart';
import 'relay_api.dart';
import 'store.dart';

/// Entity domains that expose simple turn_on / turn_off services in the UI.
const Set<String> kToggleDomains = {
  'light',
  'switch',
  'fan',
  'input_boolean',
};

String entityStateLabel(EntityState? state) {
  if (state == null) {
    return '状态未知';
  }
  if (state.state == 'on') {
    return '已开启';
  }
  if (state.state == 'off') {
    return '已关闭';
  }
  return '${state.state}${state.unit ?? ''}';
}

IconData domainIcon(String domain) {
  switch (domain) {
    case 'light':
      return Icons.lightbulb_outline_rounded;
    case 'switch':
      return Icons.toggle_on_outlined;
    case 'fan':
      return Icons.air_rounded;
    case 'input_boolean':
      return Icons.check_box_outlined;
    case 'sensor':
    case 'binary_sensor':
      return Icons.sensors_rounded;
    case 'climate':
      return Icons.thermostat_rounded;
    case 'cover':
      return Icons.curtains_outlined;
    case 'lock':
      return Icons.lock_outline_rounded;
    case 'camera':
      return Icons.videocam_outlined;
    default:
      return Icons.devices_other_rounded;
  }
}

class DevicesPage extends StatefulWidget {
  const DevicesPage({
    super.key,
    required this.api,
    required this.store,
    required this.initialListing,
  });

  final RelayApiClient api;
  final AppStore store;
  final DeviceListing initialListing;

  @override
  State<DevicesPage> createState() => _DevicesPageState();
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

class _DevicesPageState extends State<DevicesPage> {
  late RelayUser _user;
  late List<RelayDevice> _devices;
  final Map<String, EntityState> _states = {};
  final Map<String, List<String>> _entityIds = {};
  final Set<String> _loadedDevices = {};
  final Set<String> _busyEntities = {};
  final TextEditingController _searchController = TextEditingController();

  List<ControlCategory> _categories = [];
  List<CustomControl> _controls = [];

  DateTime? _lastSyncedAt;
  bool _syncing = false;
  String? _listError;
  _FailedCommand? _lastFailed;

  int _tabIndex = 0;
  String _query = '';
  int? _selectedCategoryId;
  String? _entityDeviceFilter;

  RelayApiClient get _api => widget.api;
  AppStore get _store => widget.store;

  String _stateKey(String deviceId, String entityId) => '$deviceId|$entityId';

  int get _onlineDeviceCount => _devices.where((device) => device.online).length;

  @override
  void initState() {
    super.initState();
    _user = widget.initialListing.user;
    _devices = widget.initialListing.devices;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_bootstrap());
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    try {
      final categories = await _store.listCategories();
      final controls = await _store.listControls();
      final snapshot = await _store.loadSnapshot();
      final lastSynced = await _store.loadLastSyncedAt();
      if (!mounted) {
        return;
      }
      setState(() {
        _categories = categories;
        _controls = controls;
        _lastSyncedAt = lastSynced;
        if (snapshot.devices.isNotEmpty) {
          final fresh = {for (final device in _devices) device.deviceId: device};
          _devices = snapshot.devices
              .map((cached) => fresh[cached.deviceId] ?? cached)
              .toList(growable: false);
        }
        snapshot.entities.forEach((deviceId, entities) {
          if (_entityIds.containsKey(deviceId)) {
            return;
          }
          _loadedDevices.add(deviceId);
          _entityIds[deviceId] = entities
              .map((entity) => entity.entityId)
              .toList(growable: false);
          for (final entity in entities) {
            _states[_stateKey(deviceId, entity.entityId)] = entity;
          }
        });
      });
    } catch (_) {
      // Local storage is best effort; the page still works without it.
    }
  }

  /// Manual sync: fetches devices + entities, then stores the result locally.
  Future<void> _sync() async {
    if (_syncing) {
      return;
    }
    setState(() {
      _syncing = true;
      _listError = null;
      _lastFailed = null;
    });
    try {
      final listing = await _api.listDevices();
      if (!mounted) {
        return;
      }
      setState(() {
        _user = listing.user;
        _devices = listing.devices;
        _listError = null;
      });
      await _loadAllStates();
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
        _listError = _describe(error);
      });
    }
  }

  Future<void> _loadAllStates() async {
    for (final device in _devices) {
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
          _entityIds[device.deviceId] = entities
              .map((entity) => entity.entityId)
              .toList(growable: false);
          for (final entity in entities) {
            _states[_stateKey(device.deviceId, entity.entityId)] = entity;
          }
        });
      } catch (error) {
        _handleFailure(error, deviceId: device.deviceId, quiet: true);
      }
    }
  }

  Map<String, List<EntityState>> _currentEntitiesByDevice() {
    final result = <String, List<EntityState>>{};
    for (final entry in _entityIds.entries) {
      final items = <EntityState>[];
      for (final entityId in entry.value) {
        final state = _states[_stateKey(entry.key, entityId)];
        if (state != null) {
          items.add(state);
        }
      }
      if (items.isNotEmpty) {
        result[entry.key] = items;
      }
    }
    return result;
  }

  Future<void> _persistSnapshot(DateTime syncedAt) async {
    try {
      await _store.saveSnapshot(
        List<RelayDevice>.of(_devices),
        _currentEntitiesByDevice(),
      );
      await _store.saveLastSyncedAt(syncedAt);
    } catch (_) {
      // Ignore cache write failures.
    }
  }

  Future<void> _persistStateOnly() async {
    try {
      await _store.saveSnapshot(
        List<RelayDevice>.of(_devices),
        _currentEntitiesByDevice(),
      );
    } catch (_) {
      // Ignore cache write failures.
    }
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

  Future<void> _toggleControl(CustomControl control, bool turnOn) async {
    final domain = control.entityId.split('.').first;
    final service = turnOn ? 'turn_on' : 'turn_off';
    final action = kToggleDomains.contains(domain)
        ? '$domain.$service'
        : 'homeassistant.$service';
    await _sendAction(
      deviceId: control.deviceId,
      entityId: control.entityId,
      action: action,
      requestId: generateRequestId(),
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
      unawaited(_persistStateOnly());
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
    final message = error is RelayApiException
        ? error.message
        : error is FormatException
        ? error.message
        : error.toString();
    final canRetry =
        error is RelayApiException &&
        error.isRetryable &&
        deviceId != null &&
        entityId != null &&
        action != null &&
        requestId != null;
    setState(() {
      if (code == 'device_offline' && deviceId != null) {
        _devices = [
          for (final device in _devices)
            if (device.deviceId == deviceId)
              device.copyWith(online: false)
            else
              device,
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
        _listError = message;
      }
    });
    if (!quiet) {
      _showSnack(code == 'unknown_error' ? message : '$message（$code）');
    }
  }

  String _describe(Object error) {
    if (error is RelayApiException) {
      return '${error.message}（${error.code}）';
    }
    if (error is FormatException) {
      return error.message;
    }
    return error.toString();
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  RelayDevice? _findDevice(String deviceId) {
    for (final device in _devices) {
      if (device.deviceId == deviceId) {
        return device;
      }
    }
    return null;
  }

  CustomControl? _controlFor(String deviceId, String entityId) {
    for (final control in _controls) {
      if (control.deviceId == deviceId && control.entityId == entityId) {
        return control;
      }
    }
    return null;
  }

  String? _categoryName(int? categoryId) {
    if (categoryId == null) {
      return null;
    }
    for (final category in _categories) {
      if (category.id == categoryId) {
        return category.name;
      }
    }
    return null;
  }

  String _syncTimeLabel(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    final clock = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    final now = DateTime.now();
    if (time.year == now.year &&
        time.month == now.month &&
        time.day == now.day) {
      return clock;
    }
    return '${two(time.month)}-${two(time.day)} $clock';
  }

  Future<void> _logout() async {
    try {
      await _store.saveConnection(
        SavedConnection(
          baseUrl: _api.baseUrl,
          username: _user.userId,
        ),
      );
    } catch (_) {
      // Ignore storage errors while logging out.
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _openControlDialog({
    required String deviceId,
    required String entityId,
  }) async {
    final existing = _controlFor(deviceId, entityId);
    final device = _findDevice(deviceId);
    final state = _states[_stateKey(deviceId, entityId)];
    final result = await showDialog<_ControlDialogResult>(
      context: context,
      builder: (_) => _ControlDialog(
        deviceId: deviceId,
        deviceName: device?.name ?? deviceId,
        entityId: entityId,
        state: state,
        existing: existing,
        categories: List<ControlCategory>.of(_categories),
      ),
    );
    if (result == null || !mounted) {
      return;
    }
    if (result.delete && existing?.id != null) {
      try {
        await _store.deleteControl(existing!.id!);
      } catch (_) {
        return;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _controls = _controls
            .where((control) => control.id != existing.id)
            .toList(growable: false);
      });
      return;
    }
    final control = result.control;
    if (control == null) {
      return;
    }
    final CustomControl saved;
    try {
      saved = await _store.saveControl(control);
    } catch (_) {
      if (mounted) {
        _showSnack('保存控件失败');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      final list = List<CustomControl>.of(_controls);
      final index = list.indexWhere(
        (item) =>
            item.id == saved.id ||
            (item.deviceId == saved.deviceId &&
                item.entityId == saved.entityId),
      );
      if (index >= 0) {
        list[index] = saved;
      } else {
        list.add(saved);
      }
      list.sort((a, b) {
        final byOrder = a.sortOrder.compareTo(b.sortOrder);
        return byOrder != 0
            ? byOrder
            : (a.id ?? 0).compareTo(b.id ?? 0);
      });
      _controls = list;
    });
  }

  Future<void> _openCategoryManager() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _CategoryManagerSheet(store: _store),
    );
    if (!mounted) {
      return;
    }
    try {
      final categories = await _store.listCategories();
      final controls = await _store.listControls();
      if (!mounted) {
        return;
      }
      setState(() {
        _categories = categories;
        _controls = controls;
        if (_selectedCategoryId != null &&
            !categories.any((item) => item.id == _selectedCategoryId)) {
          _selectedCategoryId = null;
        }
      });
    } catch (_) {
      // Ignore storage read errors after closing the sheet.
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFFEEF3FF),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 20,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'HA Relay',
              style: TextStyle(
                fontSize: 21,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
                color: Color(0xFF10233F),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '${_user.displayName} · ${_devices.length} 台设备',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Color(0xFF64748B),
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            key: const Key('logout-button'),
            tooltip: '退出登录',
            onPressed: _logout,
            icon: const Icon(Icons.logout_rounded),
          ),
          const SizedBox(width: 6),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(3),
          child: _syncing
              ? const LinearProgressIndicator(minHeight: 2.5)
              : const SizedBox(height: 2.5),
        ),
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFEEF3FF), Color(0xFFF5F7FC), Color(0xFFF8FAFF)],
          ),
        ),
        child: RefreshIndicator(onRefresh: _sync, child: _buildBody()),
      ),
    );
  }

  Widget _buildBody() {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
      children: [
        if (_listError != null) ...[
          _buildListErrorBanner(),
          const SizedBox(height: 10),
        ],
        if (_lastFailed != null) ...[
          _buildRetryBanner(_lastFailed!),
          const SizedBox(height: 10),
        ],
        _buildSyncSummary(),
        const SizedBox(height: 10),
        _buildDeviceStatusBar(),
        const SizedBox(height: 12),
        _buildSearchField(),
        const SizedBox(height: 10),
        _buildTabSwitcher(),
        const SizedBox(height: 12),
        if (_tabIndex == 0)
          ..._buildPanelChildren()
        else
          ..._buildEntityChildren(),
      ],
    );
  }

  Widget _buildSyncSummary() {
    final syncText = _syncing
        ? '正在同步…'
        : _lastSyncedAt == null
        ? '尚未同步，点击右侧按钮手动同步'
        : '上次同步 ${_syncTimeLabel(_lastSyncedAt!)}（已保存到本地）';

    return Container(
      key: const Key('sync-summary-card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1D4ED8), Color(0xFF4338CA)],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x331D4ED8),
            blurRadius: 24,
            offset: Offset(0, 12),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withValues(alpha: 0.18)),
            ),
            child: Icon(
              _syncing ? Icons.sync_rounded : Icons.cloud_done_outlined,
              color: Colors.white,
              size: 23,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '在线设备 $_onlineDeviceCount / ${_devices.length}',
                  key: const Key('online-device-summary'),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  syncText,
                  key: const Key('last-sync-label'),
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    height: 1.35,
                    color: Color(0xE6FFFFFF),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const Key('sync-button'),
            onPressed: _syncing ? null : _sync,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 42),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF1D4ED8),
              disabledBackgroundColor: Colors.white.withValues(alpha: 0.6),
              disabledForegroundColor: const Color(0xFF1D4ED8),
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(13),
              ),
              textStyle: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            child: _syncing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Color(0xFF1D4ED8),
                    ),
                  )
                : const Text('同步'),
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceStatusBar() {
    return Container(
      key: const Key('device-status-bar'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE3E9F1)),
      ),
      child: _devices.isEmpty
          ? const Text(
              '暂无已同步的 HAOS 设备',
              style: TextStyle(fontSize: 12.5, color: Color(0xFF64748B)),
            )
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  const Text(
                    'HAOS',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(width: 8),
                  for (final device in _devices)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _DeviceStatusPill(device: device),
                    ),
                ],
              ),
            ),
    );
  }

  Widget _buildSearchField() {
    return TextField(
      key: const Key('search-field'),
      controller: _searchController,
      onChanged: (value) => setState(() => _query = value),
      decoration: InputDecoration(
        hintText: '搜索控件名、实体名称、entity_id 或设备',
        prefixIcon: const Icon(Icons.search_rounded),
        isDense: true,
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                key: const Key('clear-search-button'),
                tooltip: '清空搜索',
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _query = '');
                },
              ),
      ),
    );
  }

  Widget _buildTabSwitcher() {
    return Container(
      key: const Key('view-mode-switch'),
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFFE7EDF7),
        borderRadius: BorderRadius.circular(17),
      ),
      child: Row(
        children: [
          Expanded(
            child: _ViewTabButton(
              key: const Key('tab-panel-button'),
              label: '我的面板',
              icon: Icons.dashboard_customize_outlined,
              selected: _tabIndex == 0,
              onTap: () => setState(() => _tabIndex = 0),
            ),
          ),
          Expanded(
            child: _ViewTabButton(
              key: const Key('tab-entities-button'),
              label: '全部实体',
              icon: Icons.list_alt_rounded,
              selected: _tabIndex == 1,
              onTap: () => setState(() => _tabIndex = 1),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildPanelChildren() {
    if (_devices.isEmpty && _controls.isEmpty) {
      return const [_EmptyDevicesHint()];
    }
    final query = _query.trim().toLowerCase();
    final filtered = _controls.where((control) {
      if (_selectedCategoryId != null &&
          control.categoryId != _selectedCategoryId) {
        return false;
      }
      if (query.isEmpty) {
        return true;
      }
      final deviceName = _findDevice(control.deviceId)?.name ?? '';
      final haystack =
          '${control.title} ${control.entityId} $deviceName'.toLowerCase();
      return haystack.contains(query);
    }).toList(growable: false);

    return [
      _buildCategoryChips(),
      const SizedBox(height: 12),
      if (_controls.isEmpty)
        _buildEmptyPanel(
          title: '还没有自定义控件',
          message:
              '去“全部实体”里搜索或选择设备，点实体右侧的“+”添加为开关或状态显示。配置保存在本机数据库，下次打开自动恢复。',
          actionLabel: '去添加控件',
          actionKey: const Key('go-entities-button'),
          onAction: () => setState(() => _tabIndex = 1),
        )
      else if (filtered.isEmpty)
        _buildEmptyPanel(
          title: '没有匹配的控件',
          message: '可以清空搜索内容，或切换到“全部”分类查看所有控件。',
          actionLabel: '查看全部控件',
          actionKey: const Key('clear-panel-filter-button'),
          onAction: () {
            _searchController.clear();
            setState(() {
              _query = '';
              _selectedCategoryId = null;
            });
          },
        )
      else
        for (final control in filtered) _buildControlCard(control),
    ];
  }

  Widget _buildCategoryChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              key: const Key('category-chip-all'),
              label: const Text('全部'),
              selected: _selectedCategoryId == null,
              selectedColor: const Color(0xFF2563EB),
              backgroundColor: Colors.white,
              labelStyle: TextStyle(
                color: _selectedCategoryId == null
                    ? Colors.white
                    : const Color(0xFF334155),
                fontWeight: FontWeight.w700,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(99),
                side: BorderSide(
                  color: _selectedCategoryId == null
                      ? const Color(0xFF2563EB)
                      : const Color(0xFFE2E8F0),
                ),
              ),
              onSelected: (_) => setState(() => _selectedCategoryId = null),
            ),
          ),
          for (final category in _categories)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: ValueKey('category-chip-${category.id}'),
                label: Text(category.name),
                selected: _selectedCategoryId == category.id,
                selectedColor: const Color(0xFF2563EB),
                backgroundColor: Colors.white,
                labelStyle: TextStyle(
                  color: _selectedCategoryId == category.id
                      ? Colors.white
                      : const Color(0xFF334155),
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(99),
                  side: BorderSide(
                    color: _selectedCategoryId == category.id
                        ? const Color(0xFF2563EB)
                        : const Color(0xFFE2E8F0),
                  ),
                ),
                onSelected: (_) =>
                    setState(() => _selectedCategoryId = category.id),
              ),
            ),
          ActionChip(
            key: const Key('manage-categories-button'),
            avatar: const Icon(Icons.category_outlined, size: 18),
            label: const Text('管理分类'),
            onPressed: _openCategoryManager,
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyPanel({
    required String title,
    required String message,
    required String actionLabel,
    required Key actionKey,
    required VoidCallback onAction,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 24, 18, 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE3E9F1)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.widgets_outlined,
            size: 42,
            color: Color(0xFF94A3B8),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFF10233F),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton(
            key: actionKey,
            onPressed: onAction,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }

  Widget _buildControlCard(CustomControl control) {
    final key = _stateKey(control.deviceId, control.entityId);
    final device = _findDevice(control.deviceId);
    final deviceName = device?.name ?? control.deviceId;
    final deviceOnline = device?.online ?? false;
    final state = _states[key];
    final known =
        _entityIds[control.deviceId]?.contains(control.entityId) ?? false;
    final loaded = _loadedDevices.contains(control.deviceId);
    final busy = _busyEntities.contains(key);
    final categoryName = _categoryName(control.categoryId);
    final stateLabel = state != null
        ? entityStateLabel(state)
        : deviceOnline
        ? (loaded && !known ? '实体不存在' : '尚未同步')
        : '设备离线';
    final canToggle =
        control.kind == ControlKind.toggle &&
        deviceOnline &&
        state != null &&
        known &&
        !busy;
    final meta =
        '${control.entityId} · $stateLabel${categoryName != null ? ' · $categoryName' : ''}';

    return Container(
      key: ValueKey('control-card-${control.deviceId}|${control.entityId}'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 14, 4, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE8EDF5)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0D0F172A),
            blurRadius: 16,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFDBEAFE), Color(0xFFE0E7FF)],
              ),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              control.kind == ControlKind.toggle
                  ? Icons.toggle_on_outlined
                  : domainIcon(control.entityId.split('.').first),
              color: const Color(0xFF2563EB),
              size: 23,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  control.title,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                    color: Color(0xFF10233F),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: deviceOnline
                            ? const Color(0xFF16A34A)
                            : const Color(0xFF94A3B8),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        '$deviceName · ${deviceOnline ? '在线' : '离线'}',
                        softWrap: true,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: deviceOnline
                              ? const Color(0xFF166534)
                              : const Color(0xFF64748B),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  meta,
                  softWrap: true,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (control.kind == ControlKind.toggle)
            Switch(
              key: ValueKey(
                'control-switch-${control.deviceId}|${control.entityId}',
              ),
              value: state?.isOn ?? false,
              onChanged: canToggle
                  ? (value) => _toggleControl(control, value)
                  : null,
            )
          else
            Container(
              key: ValueKey(
                'control-status-${control.deviceId}|${control.entityId}',
              ),
              constraints: const BoxConstraints(maxWidth: 96),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                stateLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF334155),
                ),
              ),
            ),
          IconButton(
            key: ValueKey(
              'control-edit-${control.deviceId}|${control.entityId}',
            ),
            tooltip: '编辑控件',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: () => _openControlDialog(
              deviceId: control.deviceId,
              entityId: control.entityId,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildEntityChildren() {
    if (_devices.isEmpty) {
      return const [_EmptyDevicesHint()];
    }
    final query = _query.trim().toLowerCase();
    final totalEntities = _entityIds.values.fold<int>(
      0,
      (sum, items) => sum + items.length,
    );

    final children = <Widget>[
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: const Key('device-chip-all'),
                label: const Text('全部设备'),
                selected: _entityDeviceFilter == null,
                onSelected: (_) => setState(() => _entityDeviceFilter = null),
              ),
            ),
            for (final device in _devices)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  key: ValueKey('device-chip-${device.deviceId}'),
                  label: Text(
                    '${device.name}${device.online ? '' : '（离线）'}',
                  ),
                  selected: _entityDeviceFilter == device.deviceId,
                  onSelected: (_) =>
                      setState(() => _entityDeviceFilter = device.deviceId),
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
    ];

    if (_lastSyncedAt == null) {
      children.add(
        _buildEntityHintCard(
          title: '尚未同步设备与实体',
          message: '点击上方“同步”按钮，从服务器获取设备和全部实体并保存到本地；同步后可随时离线查看。',
        ),
      );
      return children;
    }

    if (_entityDeviceFilter == null && query.isEmpty) {
      children.add(
        _buildEntityHintCard(
          title: '共 ${_devices.length} 台设备、$totalEntities 个实体',
          message:
              '在上方搜索框输入实体名称、entity_id 或设备名，或者选择设备查看实体；点右侧的“+”可以把实体添加为开关或状态显示。',
        ),
      );
      return children;
    }

    final entries = <({RelayDevice device, String entityId})>[];
    for (final device in _devices) {
      if (_entityDeviceFilter != null &&
          device.deviceId != _entityDeviceFilter) {
        continue;
      }
      final ids = _entityIds[device.deviceId] ?? const <String>[];
      for (final entityId in ids) {
        if (query.isNotEmpty) {
          final state = _states[_stateKey(device.deviceId, entityId)];
          final haystack =
              '${state?.friendlyName ?? ''} $entityId ${device.name}'
                  .toLowerCase();
          if (!haystack.contains(query)) {
            continue;
          }
        }
        entries.add((device: device, entityId: entityId));
      }
    }

    if (entries.isEmpty) {
      children.add(
        _buildEntityHintCard(
          title: '没有找到匹配的实体',
          message:
              '可以换个关键词，或切换到其他设备；如果设备刚上线或刚修改过实体，请点击上方“同步”刷新本地数据。',
        ),
      );
      return children;
    }

    for (final entry in entries) {
      final state = _states[_stateKey(entry.device.deviceId, entry.entityId)];
      children.add(
        EntityTile(
          deviceId: entry.device.deviceId,
          deviceName: entry.device.name,
          entityId: entry.entityId,
          state: state,
          deviceOnline: entry.device.online,
          hasControl:
              _controlFor(entry.device.deviceId, entry.entityId) != null,
          onAdd: () => _openControlDialog(
            deviceId: entry.device.deviceId,
            entityId: entry.entityId,
          ),
        ),
      );
    }
    return children;
  }

  Widget _buildEntityHintCard({required String title, required String message}) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 22, 18, 20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE3E9F1)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.manage_search_rounded,
            size: 40,
            color: Color(0xFF94A3B8),
          ),
          const SizedBox(height: 10),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Color(0xFF10233F),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13,
              height: 1.5,
              color: Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildListErrorBanner() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      key: const Key('list-error-banner'),
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 18,
            color: colors.onErrorContainer,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '同步或刷新失败：$_listError',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colors.onErrorContainer,
                height: 1.4,
              ),
            ),
          ),
          TextButton(
            onPressed: _syncing ? null : _sync,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildRetryBanner(_FailedCommand failed) {
    return Container(
      key: const Key('retry-command-banner'),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.sync_problem_rounded,
            size: 20,
            color: Color(0xFFC2410C),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '指令结果未确认',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF9A3412),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${failed.message}。重试会复用同一请求 ID。',
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.4,
                    color: Color(0xFF9A3412),
                  ),
                ),
              ],
            ),
          ),
          TextButton(
            key: const Key('retry-command-button'),
            onPressed: _retryFailed,
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }
}

class _ViewTabButton extends StatelessWidget {
  const _ViewTabButton({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(13),
          boxShadow: selected
              ? const [
                  BoxShadow(
                    color: Color(0x140F172A),
                    blurRadius: 10,
                    offset: Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 18,
              color: selected
                  ? const Color(0xFF2563EB)
                  : const Color(0xFF64748B),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: selected
                    ? const Color(0xFF1D4ED8)
                    : const Color(0xFF64748B),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceStatusPill extends StatelessWidget {
  const _DeviceStatusPill({required this.device});

  final RelayDevice device;

  @override
  Widget build(BuildContext context) {
    final online = device.online;
    final dotColor = online
        ? const Color(0xFF16A34A)
        : const Color(0xFF94A3B8);
    return Container(
      key: ValueKey('device-status-${device.deviceId}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: online ? const Color(0xFFECFDF5) : const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(
          color: online ? const Color(0xFFBBF7D0) : const Color(0xFFE2E8F0),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dotColor,
              boxShadow: online
                  ? [
                      BoxShadow(
                        color: dotColor.withValues(alpha: 0.35),
                        blurRadius: 4,
                        spreadRadius: 1,
                      ),
                    ]
                  : null,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            device.name,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: online
                  ? const Color(0xFF166534)
                  : const Color(0xFF64748B),
            ),
          ),
          const SizedBox(width: 5),
          Text(
            online ? '在线' : '离线',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: online
                  ? const Color(0xFF15803D)
                  : const Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyDevicesHint extends StatelessWidget {
  const _EmptyDevicesHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 36, 24, 32),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE3E9F1)),
      ),
      child: Column(
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: const Color(0xFFE8EFF9),
              borderRadius: BorderRadius.circular(24),
            ),
            child: const Icon(
              Icons.devices_other_rounded,
              size: 38,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 18),
          const Text(
            '还没有可访问的设备',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFF10233F),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '请确认 HAOS 中的 HA Relay Bridge 加载项已填写本服务器地址并启动；然后点击上方“同步”按钮获取设备列表并保存到本地。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.55,
              color: Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }
}

class EntityTile extends StatelessWidget {
  const EntityTile({
    super.key,
    required this.deviceId,
    required this.deviceName,
    required this.entityId,
    required this.state,
    required this.deviceOnline,
    required this.hasControl,
    required this.onAdd,
  });

  final String deviceId;
  final String deviceName;
  final String entityId;
  final EntityState? state;
  final bool deviceOnline;
  final bool hasControl;
  final VoidCallback onAdd;

  String get _domain => entityId.split('.').first;

  String get _title {
    final friendly = state?.friendlyName;
    if (friendly != null) {
      return friendly;
    }
    final dot = entityId.indexOf('.');
    final objectId = dot >= 0 ? entityId.substring(dot + 1) : entityId;
    return objectId.replaceAll('_', ' ');
  }

  @override
  Widget build(BuildContext context) {
    final value = state == null ? '状态未知' : entityStateLabel(state);
    return Container(
      key: ValueKey('entity-row-$deviceId|$entityId'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE8EDF5)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0A0F172A),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: const Color(0xFFEEF4FF),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              domainIcon(_domain),
              size: 21,
              color: deviceOnline
                  ? const Color(0xFF475569)
                  : const Color(0xFF94A3B8),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _title,
                  softWrap: true,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    color: deviceOnline
                        ? const Color(0xFF12253F)
                        : const Color(0xFF94A3B8),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  entityId,
                  softWrap: true,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: Color(0xFF7C8BA1),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '$value · $deviceName · ${deviceOnline ? '在线' : '离线'}',
                  softWrap: true,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: ValueKey('entity-add-$deviceId|$entityId'),
            tooltip: hasControl ? '编辑控件' : '添加控件',
            icon: Icon(
              hasControl
                  ? Icons.tune_rounded
                  : Icons.add_circle_outline_rounded,
              color: hasControl
                  ? const Color(0xFF16A34A)
                  : const Color(0xFF2563EB),
            ),
            onPressed: onAdd,
          ),
        ],
      ),
    );
  }
}

class _ControlDialogResult {
  const _ControlDialogResult.save(this.control) : delete = false;
  const _ControlDialogResult.delete() : control = null, delete = true;

  final CustomControl? control;
  final bool delete;
}

class _ControlDialog extends StatefulWidget {
  const _ControlDialog({
    required this.deviceId,
    required this.deviceName,
    required this.entityId,
    required this.state,
    required this.existing,
    required this.categories,
  });

  final String deviceId;
  final String deviceName;
  final String entityId;
  final EntityState? state;
  final CustomControl? existing;
  final List<ControlCategory> categories;

  @override
  State<_ControlDialog> createState() => _ControlDialogState();
}

class _ControlDialogState extends State<_ControlDialog> {
  late final TextEditingController _titleController;
  late ControlKind _kind;
  int _categoryValue = 0;
  String? _titleError;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _titleController = TextEditingController(
      text: existing?.title ?? widget.state?.friendlyName ?? widget.entityId,
    );
    final domain = widget.entityId.split('.').first;
    _kind =
        existing?.kind ??
        (kToggleDomains.contains(domain)
            ? ControlKind.toggle
            : ControlKind.status);
    _categoryValue = existing?.categoryId ?? 0;
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  void _save() {
    final title = _titleController.text.trim();
    if (title.isEmpty) {
      setState(() => _titleError = '请输入显示名称');
      return;
    }
    final existing = widget.existing;
    final control = CustomControl(
      id: existing?.id,
      deviceId: widget.deviceId,
      entityId: widget.entityId,
      title: title,
      kind: _kind,
      categoryId: _categoryValue == 0 ? null : _categoryValue,
      sortOrder: existing?.sortOrder ?? 0,
    );
    Navigator.of(context).pop(_ControlDialogResult.save(control));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '添加控件' : '编辑控件'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${widget.deviceName} · ${widget.entityId}',
              style: const TextStyle(
                fontSize: 12,
                color: Color(0xFF64748B),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('control-title-field'),
              controller: _titleController,
              decoration: InputDecoration(
                labelText: '显示名称',
                errorText: _titleError,
              ),
            ),
            const SizedBox(height: 14),
            const Text(
              '控件类型',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF334155),
              ),
            ),
            const SizedBox(height: 6),
            SegmentedButton<ControlKind>(
              segments: const [
                ButtonSegment<ControlKind>(
                  value: ControlKind.toggle,
                  label: Text('开关'),
                  icon: Icon(Icons.toggle_on_outlined),
                ),
                ButtonSegment<ControlKind>(
                  value: ControlKind.status,
                  label: Text('状态显示'),
                  icon: Icon(Icons.sensors_rounded),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (selection) =>
                  setState(() => _kind = selection.first),
            ),
            const SizedBox(height: 14),
            DropdownButtonFormField<int>(
              key: const Key('control-category-field'),
              initialValue: _categoryValue,
              decoration: const InputDecoration(labelText: '分类'),
              items: [
                const DropdownMenuItem<int>(value: 0, child: Text('未分类')),
                for (final category in widget.categories)
                  if (category.id != null)
                    DropdownMenuItem<int>(
                      value: category.id!,
                      child: Text(category.name),
                    ),
              ],
              onChanged: (value) =>
                  setState(() => _categoryValue = value ?? 0),
            ),
          ],
        ),
      ),
      actions: [
        if (widget.existing != null)
          TextButton(
            key: const Key('control-delete-button'),
            onPressed: () =>
                Navigator.of(context).pop(const _ControlDialogResult.delete()),
            child: const Text(
              '删除',
              style: TextStyle(color: Color(0xFFB91C1C)),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('control-save-button'),
          onPressed: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _CategoryManagerSheet extends StatefulWidget {
  const _CategoryManagerSheet({required this.store});

  final AppStore store;

  @override
  State<_CategoryManagerSheet> createState() => _CategoryManagerSheetState();
}

class _CategoryManagerSheetState extends State<_CategoryManagerSheet> {
  final TextEditingController _nameController = TextEditingController();
  List<ControlCategory> _categories = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final items = await widget.store.listCategories();
    if (!mounted) {
      return;
    }
    setState(() {
      _categories = items;
      _loading = false;
    });
  }

  Future<void> _add() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入分类名称');
      return;
    }
    if (_categories.any(
      (category) => category.name.toLowerCase() == name.toLowerCase(),
    )) {
      setState(() => _error = '分类已存在');
      return;
    }
    try {
      await widget.store.saveCategory(
        ControlCategory(name: name, sortOrder: _categories.length),
      );
    } catch (_) {
      if (mounted) {
        setState(() => _error = '保存失败（名称可能重复）');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    _nameController.clear();
    setState(() => _error = null);
    await _reload();
  }

  Future<void> _rename(ControlCategory category) async {
    final controller = TextEditingController(text: category.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名分类'),
        content: TextField(
          key: const Key('category-rename-field'),
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '分类名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('category-rename-save'),
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (newName == null || newName.isEmpty || !mounted) {
      return;
    }
    try {
      await widget.store.saveCategory(category.copyWith(name: newName));
    } catch (_) {
      if (mounted) {
        setState(() => _error = '重命名失败（名称可能重复）');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    await _reload();
  }

  Future<void> _delete(ControlCategory category) async {
    if (category.id == null) {
      return;
    }
    await widget.store.deleteCategory(category.id!);
    if (!mounted) {
      return;
    }
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset + 16),
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '管理分类',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF10233F),
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('category-manager-close'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('完成'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('category-name-field'),
                    controller: _nameController,
                    onSubmitted: (_) => _add(),
                    decoration: InputDecoration(
                      labelText: '新分类名称',
                      errorText: _error,
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const Key('category-add-button'),
                  onPressed: _add,
                  child: const Text('添加'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_categories.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(
                  child: Text(
                    '还没有分类',
                    style: TextStyle(color: Color(0xFF64748B)),
                  ),
                ),
              )
            else
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final category in _categories)
                      ListTile(
                        key: ValueKey('category-row-${category.id}'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(category.name),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              key: ValueKey(
                                'category-rename-${category.id}',
                              ),
                              tooltip: '重命名',
                              icon: const Icon(Icons.edit_outlined),
                              onPressed: () => _rename(category),
                            ),
                            IconButton(
                              key: ValueKey(
                                'category-delete-${category.id}',
                              ),
                              tooltip: '删除',
                              icon: const Icon(Icons.delete_outline_rounded),
                              onPressed: () => _delete(category),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
