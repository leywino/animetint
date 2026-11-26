import 'dart:convert';

import 'package:flutter_overlay_window/flutter_overlay_window.dart';

/// Narrow seam around the overlay plugin.
///
/// [SettingsProvider] only needs two operations, so hiding the static plugin
/// behind this interface keeps it unit-testable (no platform-channel stubs)
/// and gives one place to change how state reaches the overlay isolate.
abstract interface class OverlayGateway {
  Future<bool> isActive();

  Future<void> shareData(Map<String, dynamic> payload);
}

/// Default gateway backed by `flutter_overlay_window`.
class FlutterOverlayGateway implements OverlayGateway {
  const FlutterOverlayGateway();

  @override
  Future<bool> isActive() => FlutterOverlayWindow.isActive();

  @override
  Future<void> shareData(Map<String, dynamic> payload) =>
      FlutterOverlayWindow.shareData(jsonEncode(payload));
}
