import 'package:flutter/material.dart';

import 'relay_app.dart';
import 'sqlite_store.dart';

const String _defaultBaseUrl = String.fromEnvironment(
  'RELAY_BASE_URL',
  defaultValue: 'http://10.0.2.2:8080',
);
const String _defaultUsername = String.fromEnvironment(
  'RELAY_USERNAME',
  defaultValue: 'admin',
);
const String _defaultPassword = String.fromEnvironment(
  'RELAY_PASSWORD',
  defaultValue: '',
);

void main() {
  runApp(
    RelayApp(
      store: SqliteAppStore(),
      initialBaseUrl: _defaultBaseUrl,
      initialUsername: _defaultUsername,
      initialPassword: _defaultPassword,
    ),
  );
}
