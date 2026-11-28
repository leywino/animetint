import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:flutter/services.dart';

/// Thin wrapper around the native app exclusion integration.
///
/// The accessibility service owns the canonical list (`animetint_exclusion_prefs`);
/// these helpers only read and replace it through the tile channel.
class ExclusionController {
  ExclusionController._();

  static const MethodChannel _channel = MethodChannel(
    'com.leywin.animetint/tile',
  );

  static const Duration _timeout = Duration(seconds: 2);

  /// Returns the set of excluded package names from the native store.
  static Future<Set<String>> getExcludedApps() async {
    try {
      final result = await _channel
          .invokeMethod<String>('getExcludedApps')
          .timeout(_timeout);
      if (result == null || result.isEmpty) return <String>{};
      final decoded = jsonDecode(result);
      if (decoded is! List) return <String>{};
      return decoded.whereType<String>().where((p) => p.isNotEmpty).toSet();
    } on Object catch (error) {
      log('Unable to read excluded apps: $error');
      return <String>{};
    }
  }

  /// Returns the current foreground package name, or null when unknown.
  static Future<String?> getCurrentForegroundPackage() async {
    try {
      return await _channel
          .invokeMethod<String>('getCurrentForegroundPackage')
          .timeout(_timeout);
    } on Object catch (error) {
      log('Unable to read the foreground package: $error');
      return null;
    }
  }

  /// Checks if the accessibility service is enabled.
  static Future<bool> checkExclusionServiceEnabled() async {
    try {
      return await _channel
              .invokeMethod<bool>('checkExclusionServiceEnabled')
              .timeout(_timeout) ??
          false;
    } on Object catch (error) {
      log('Unable to read the exclusion service state: $error');
      return false;
    }
  }

  /// Opens the exclusion settings activity.
  static Future<void> openExclusionSettings() async {
    try {
      await _channel
          .invokeMethod<void>('openExclusionSettings')
          .timeout(_timeout);
    } on Object catch (error) {
      log('Unable to open the exclusion settings: $error');
    }
  }

  /// Replaces the excluded packages list.
  static Future<bool> setExcludedApps(Set<String> packages) async {
    try {
      final unique = packages.where((p) => p.isNotEmpty).toSet();
      return await _channel
              .invokeMethod<bool>('setExcludedApps', {
                'packages': jsonEncode(unique.toList()),
              })
              .timeout(_timeout) ??
          false;
    } on Object catch (error) {
      log('Unable to save excluded apps: $error');
      return false;
    }
  }
}
