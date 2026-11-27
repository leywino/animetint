import 'dart:convert';

import 'package:flutter_overlay_window/flutter_overlay_window.dart';

/// Seam around the platform overlay so controllers can be unit tested without
/// a real Android service.
abstract interface class OverlayGateway {
  Future<bool> isActive();

  /// Returns true when the overlay isolate acknowledged the payload.
  Future<bool> shareData(Map<String, dynamic> payload);

  /// Creates the full-screen click-through overlay window.
  Future<void> show();

  /// Removes the overlay window.
  Future<void> hide();
}

/// Default gateway backed by `flutter_overlay_window`.
class FlutterOverlayGateway implements OverlayGateway {
  const FlutterOverlayGateway();

  @override
  Future<bool> isActive() => FlutterOverlayWindow.isActive();

  @override
  Future<bool> shareData(Map<String, dynamic> payload) async {
    final reply = await FlutterOverlayWindow.shareData(jsonEncode(payload));
    return reply != null;
  }

  @override
  Future<void> show() => FlutterOverlayWindow.showOverlay(
    height: WindowSize.fullCover,
    width: WindowSize.matchParent,
    flag: OverlayFlag.clickThrough,
    overlayTitle: 'AnimeTint',
    overlayContent: 'Screen filter active',
    enableDrag: false,
    visibility: NotificationVisibility.visibilityPublic,
  );

  @override
  Future<void> hide() => FlutterOverlayWindow.closeOverlay();
}
