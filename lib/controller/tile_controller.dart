import 'dart:async';

import 'package:flutter/services.dart';

/// Thin wrapper around the native Quick Settings tile integration.
///
/// The actual overlay state is owned by the native overlay service; this
/// channel only queries it and asks Android to refresh the tile. It never
/// stores overlay state on the Flutter side.
class TileController {
  TileController._();

  static const MethodChannel _channel = MethodChannel(
    'com.leywin.animetint/tile',
  );

  /// Native calls are best-effort; never let a stuck channel block the UI.
  static const Duration _timeout = Duration(seconds: 2);

  /// Returns the real overlay state as reported by the native overlay service.
  static Future<bool> isOverlayActive() async {
    try {
      return await _channel
              .invokeMethod<bool>('isOverlayActive')
              .timeout(_timeout) ??
          false;
    } on Object {
      // Platform, missing-plugin or timeout failures all mean "not running".
      return false;
    }
  }

  /// Asks Android to re-listen to the tile so it re-reads the overlay state.
  static Future<void> requestTileRefresh() async {
    try {
      await _channel.invokeMethod<void>('requestTileRefresh').timeout(_timeout);
    } on Object {
      // Ignore: tile refresh is best-effort.
    }
  }

  /// Prompts the user to add the AnimeTint tile (Android 13+).
  /// Returns true when the request was dispatched.
  static Future<bool> requestAddTile() async {
    try {
      return await _channel
              .invokeMethod<bool>('requestAddTile')
              .timeout(_timeout) ??
          false;
    } on Object {
      return false;
    }
  }

  /// Applies a preset by ID from the Quick Settings tile.
  /// This updates the overlay immediately and refreshes the tile state.
  static Future<bool> applyPresetById(String presetId) async {
    try {
      return await _channel
              .invokeMethod<bool>('applyPreset', {'presetId': presetId})
              .timeout(_timeout) ??
          false;
    } on Object {
      return false;
    }
  }
}
