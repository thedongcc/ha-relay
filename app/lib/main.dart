import 'package:flutter/material.dart';

import 'relay_app.dart';

const String _defaultBaseUrl = String.fromEnvironment(
  'RELAY_BASE_URL',
  defaultValue: 'http://10.0.2.2:8080',
);
const String _defaultUserToken = String.fromEnvironment(
  'RELAY_USER_TOKEN',
  defaultValue: '',
);

void main() {
  runApp(
    const RelayApp(
      initialBaseUrl: _defaultBaseUrl,
      initialToken: _defaultUserToken,
    ),
  );
}
