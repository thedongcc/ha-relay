import 'models.dart';

class SavedConnection {
  const SavedConnection({
    required this.baseUrl,
    required this.username,
    this.password = '',
    this.token = '',
  });

  final String baseUrl;
  final String username;
  final String password;
  final String token;
}

/// A panel item bound to one `(deviceId, entityId)` pair.
/// The control kind (switch vs status display) is inferred automatically
/// from the entity domain rather than chosen manually.
class PanelItem {
  const PanelItem({
    this.id,
    required this.deviceId,
    required this.entityId,
    required this.title,
    this.sortOrder = 0,
  });

  final int? id;
  final String deviceId;
  final String entityId;
  final String title;
  final int sortOrder;

  ControlKind get kind => inferControlKind(entityId);

  PanelItem copyWith({
    int? id,
    String? deviceId,
    String? entityId,
    String? title,
    int? sortOrder,
  }) {
    return PanelItem(
      id: id ?? this.id,
      deviceId: deviceId ?? this.deviceId,
      entityId: entityId ?? this.entityId,
      title: title ?? this.title,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }
}

class CachedSnapshot {
  const CachedSnapshot({required this.devices, required this.entities});

  final List<RelayDevice> devices;
  final Map<String, List<EntityState>> entities;

  static const empty = CachedSnapshot(devices: [], entities: {});
}

/// Local persistence for connection credentials, per-HAOS panels, selected
/// HAOS device, cached device/entity snapshots and last sync timestamp.
abstract class AppStore {
  Future<SavedConnection?> loadConnection();
  Future<void> saveConnection(SavedConnection connection);

  Future<String?> loadSelectedDeviceId();
  Future<void> saveSelectedDeviceId(String? deviceId);

  Future<List<PanelItem>> listPanelItems({String? deviceId});
  Future<PanelItem> savePanelItem(PanelItem item);
  Future<void> removePanelItem({
    required String deviceId,
    required String entityId,
  });
  Future<void> deletePanelItem(int id);

  Future<CachedSnapshot> loadSnapshot();
  Future<void> saveSnapshot(
    List<RelayDevice> devices,
    Map<String, List<EntityState>> entities,
  );
  Future<void> clearSnapshot();

  Future<DateTime?> loadLastSyncedAt();
  Future<void> saveLastSyncedAt(DateTime? time);
}

/// In-memory [AppStore] used by tests and fallback environments.
class MemoryAppStore implements AppStore {
  MemoryAppStore({
    this.connection,
    this.selectedDeviceId,
    List<PanelItem>? panelItems,
    this.snapshot = CachedSnapshot.empty,
    this.lastSyncedAt,
  }) : panelItems = List<PanelItem>.of(panelItems ?? const []) {
    for (final item in this.panelItems) {
      if (item.id != null && item.id! >= _nextId) {
        _nextId = item.id! + 1;
      }
    }
  }

  SavedConnection? connection;
  String? selectedDeviceId;
  final List<PanelItem> panelItems;
  CachedSnapshot snapshot;
  DateTime? lastSyncedAt;
  int _nextId = 1;

  @override
  Future<SavedConnection?> loadConnection() async => connection;

  @override
  Future<void> saveConnection(SavedConnection value) async {
    connection = value;
  }

  @override
  Future<String?> loadSelectedDeviceId() async => selectedDeviceId;

  @override
  Future<void> saveSelectedDeviceId(String? deviceId) async {
    selectedDeviceId = deviceId;
  }

  @override
  Future<List<PanelItem>> listPanelItems({String? deviceId}) async {
    final items = deviceId == null
        ? List<PanelItem>.of(panelItems)
        : panelItems.where((item) => item.deviceId == deviceId).toList();
    items.sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      return byOrder != 0 ? byOrder : (a.id ?? 0).compareTo(b.id ?? 0);
    });
    return items;
  }

  @override
  Future<PanelItem> savePanelItem(PanelItem item) async {
    final title = item.title.trim();
    if (item.id != null) {
      final saved = item.copyWith(title: title);
      final idx = panelItems.indexWhere((e) => e.id == item.id);
      if (idx >= 0) {
        panelItems[idx] = saved;
      } else {
        panelItems.add(saved);
      }
      return saved;
    }
    final existingIdx = panelItems.indexWhere(
      (e) => e.deviceId == item.deviceId && e.entityId == item.entityId,
    );
    if (existingIdx >= 0) {
      final saved = item.copyWith(
        id: panelItems[existingIdx].id,
        title: title,
      );
      panelItems[existingIdx] = saved;
      return saved;
    }
    final saved = item.copyWith(id: _nextId++, title: title);
    panelItems.add(saved);
    return saved;
  }

  @override
  Future<void> removePanelItem({
    required String deviceId,
    required String entityId,
  }) async {
    panelItems.removeWhere(
      (e) => e.deviceId == deviceId && e.entityId == entityId,
    );
  }

  @override
  Future<void> deletePanelItem(int id) async {
    panelItems.removeWhere((e) => e.id == id);
  }

  @override
  Future<CachedSnapshot> loadSnapshot() async => snapshot;

  @override
  Future<void> saveSnapshot(
    List<RelayDevice> devices,
    Map<String, List<EntityState>> entities,
  ) async {
    snapshot = CachedSnapshot(
      devices: List<RelayDevice>.of(devices),
      entities: {
        for (final entry in entities.entries)
          entry.key: List<EntityState>.of(entry.value),
      },
    );
  }

  @override
  Future<void> clearSnapshot() async {
    snapshot = CachedSnapshot.empty;
    lastSyncedAt = null;
  }

  @override
  Future<DateTime?> loadLastSyncedAt() async => lastSyncedAt;

  @override
  Future<void> saveLastSyncedAt(DateTime? time) async {
    lastSyncedAt = time;
  }
}