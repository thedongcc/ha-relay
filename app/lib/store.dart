import 'models.dart';

/// Kind of user-created control shown on the custom panel.
enum ControlKind { toggle, status }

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

class ControlCategory {
  const ControlCategory({
    this.id,
    required this.name,
    this.sortOrder = 0,
  });

  final int? id;
  final String name;
  final int sortOrder;

  ControlCategory copyWith({int? id, String? name, int? sortOrder}) {
    return ControlCategory(
      id: id ?? this.id,
      name: name ?? this.name,
      sortOrder: sortOrder ?? this.sortOrder,
    );
  }
}

/// A user-created switch or status display matched to one device entity.
class CustomControl {
  const CustomControl({
    this.id,
    required this.deviceId,
    required this.entityId,
    required this.title,
    required this.kind,
    this.categoryId,
    this.sortOrder = 0,
  });

  final int? id;
  final String deviceId;
  final String entityId;
  final String title;
  final ControlKind kind;
  final int? categoryId;
  final int sortOrder;

  CustomControl copyWith({
    int? id,
    String? deviceId,
    String? entityId,
    String? title,
    ControlKind? kind,
    int? categoryId,
    bool clearCategory = false,
    int? sortOrder,
  }) {
    return CustomControl(
      id: id ?? this.id,
      deviceId: deviceId ?? this.deviceId,
      entityId: entityId ?? this.entityId,
      title: title ?? this.title,
      kind: kind ?? this.kind,
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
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

/// Persistent local storage for connection info, user categories, custom
/// controls and the latest device/entity snapshot.
abstract class AppStore {
  Future<SavedConnection?> loadConnection();
  Future<void> saveConnection(SavedConnection connection);

  Future<List<ControlCategory>> listCategories();
  Future<ControlCategory> saveCategory(ControlCategory category);
  Future<void> deleteCategory(int id);

  Future<List<CustomControl>> listControls();
  Future<CustomControl> saveControl(CustomControl control);
  Future<void> deleteControl(int id);

  Future<CachedSnapshot> loadSnapshot();
  Future<void> saveSnapshot(
    List<RelayDevice> devices,
    Map<String, List<EntityState>> entities,
  );

  Future<DateTime?> loadLastSyncedAt();
  Future<void> saveLastSyncedAt(DateTime time);
}

/// In-memory implementation used by tests and as a fallback.
class MemoryAppStore implements AppStore {
  MemoryAppStore({
    this.connection,
    List<ControlCategory>? categories,
    List<CustomControl>? controls,
    this.snapshot = CachedSnapshot.empty,
    this.lastSyncedAt,
  }) : categories = List<ControlCategory>.of(categories ?? const []),
       controls = List<CustomControl>.of(controls ?? const []) {
    for (final category in this.categories) {
      if (category.id != null && category.id! > _nextCategoryId) {
        _nextCategoryId = category.id! + 1;
      }
    }
    for (final control in this.controls) {
      if (control.id != null && control.id! > _nextControlId) {
        _nextControlId = control.id! + 1;
      }
    }
  }

  SavedConnection? connection;
  final List<ControlCategory> categories;
  final List<CustomControl> controls;
  CachedSnapshot snapshot;
  DateTime? lastSyncedAt;
  int _nextCategoryId = 1;
  int _nextControlId = 1;

  @override
  Future<SavedConnection?> loadConnection() async => connection;

  @override
  Future<void> saveConnection(SavedConnection value) async {
    connection = value;
  }

  @override
  Future<List<ControlCategory>> listCategories() async {
    final result = List<ControlCategory>.of(categories);
    result.sort(
      (a, b) => a.sortOrder != b.sortOrder
          ? a.sortOrder.compareTo(b.sortOrder)
          : (a.id ?? 0).compareTo(b.id ?? 0),
    );
    return result;
  }

  @override
  Future<ControlCategory> saveCategory(ControlCategory category) async {
    final name = category.name.trim();
    if (category.id == null) {
      final saved = category.copyWith(id: _nextCategoryId++, name: name);
      categories.add(saved);
      return saved;
    }
    final index = categories.indexWhere((item) => item.id == category.id);
    final saved = category.copyWith(name: name);
    if (index >= 0) {
      categories[index] = saved;
    } else {
      categories.add(saved);
    }
    return saved;
  }

  @override
  Future<void> deleteCategory(int id) async {
    categories.removeWhere((item) => item.id == id);
    for (var i = 0; i < controls.length; i++) {
      if (controls[i].categoryId == id) {
        controls[i] = controls[i].copyWith(clearCategory: true);
      }
    }
  }

  @override
  Future<List<CustomControl>> listControls() async {
    final result = List<CustomControl>.of(controls);
    result.sort(
      (a, b) => a.sortOrder != b.sortOrder
          ? a.sortOrder.compareTo(b.sortOrder)
          : (a.id ?? 0).compareTo(b.id ?? 0),
    );
    return result;
  }

  @override
  Future<CustomControl> saveControl(CustomControl control) async {
    if (control.id == null) {
      final existing = controls.indexWhere(
        (item) =>
            item.deviceId == control.deviceId &&
            item.entityId == control.entityId,
      );
      if (existing >= 0) {
        final saved = control.copyWith(id: controls[existing].id);
        controls[existing] = saved;
        return saved;
      }
      final saved = control.copyWith(id: _nextControlId++);
      controls.add(saved);
      return saved;
    }
    final index = controls.indexWhere((item) => item.id == control.id);
    if (index >= 0) {
      controls[index] = control;
    } else {
      controls.add(control);
    }
    return control;
  }

  @override
  Future<void> deleteControl(int id) async {
    controls.removeWhere((item) => item.id == id);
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
  Future<DateTime?> loadLastSyncedAt() async => lastSyncedAt;

  @override
  Future<void> saveLastSyncedAt(DateTime time) async {
    lastSyncedAt = time;
  }
}
