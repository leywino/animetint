import 'dart:async';

import 'package:flutter/services.dart';

/// Real overlay state changes pushed by the native side.
///
/// The Quick Settings tile toggles the overlay without any Flutter lifecycle
/// event, so HomeScreen listens here instead of polling [isActive].
class OverlayEvents {
  static const EventChannel _channel = EventChannel(
    'com.leywin.animetint/events',
  );

  /// `true` when the native overlay service is running.
  static Stream<bool> get overlayStateChanges => _channel
      .receiveBroadcastStream()
      .where((event) => event is Map && event['type'] == 'overlayState')
      .map((event) => (event as Map)['active'] == true)
      .handleError((Object error) {
        // A missing plugin (tests, unsupported platform) must not break the UI.
      });
}
