import 'dart:async';

import 'package:flutter/services.dart';

/// Thin wrapper around the native app exclusion integration.
class ExclusionController {
  ExclusionController._();

  static const MethodChannel _channel = MethodChannel(
    'com.leywin.animetint/tile',
  );

  static const Duration _timeout = Duration(seconds: 2);

  /// Returns the set of excluded package names from native SharedPreferences.
  static Future<Set<String>> getExcludedApps() async {
    try {
      final result = await _channel
          .invokeMethod<String>('getExcludedApps')
          .timeout(_timeout);
      if (result == null) return <String>{};
      // Parse JSON array string
      final list = _parseJsonArray(result);
      return list.toSet();
    } on Object {
      return <String>{};
    }
  }

  /// Returns the current foreground package name from native SharedPreferences.
  static Future<String?> getCurrentForegroundPackage() async {
    try {
      return await _channel
          .invokeMethod<String>('getCurrentForegroundPackage')
          .timeout(_timeout);
    } on Object {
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
    } on Object {
      return false;
    }
  }

  /// Opens the exclusion settings activity.
  static Future<void> openExclusionSettings() async {
    try {
      await _channel
          .invokeMethod<void>('openExclusionSettings')
          .timeout(_timeout);
    } on Object {
      // Ignore: best effort
    }
  }

  /// Sets the excluded packages list (called from Flutter settings).
  static Future<bool> setExcludedApps(Set<String> packages) async {
    try {
      final json = _encodeJsonArray(packages.toList());
      return await _channel
              .invokeMethod<bool>('setExcludedApps', {'packages': json})
              .timeout(_timeout) ??
          false;
    } on Object {
      return false;
    }
  }

  static List<String> _parseJsonArray(String json) {
    // Simple JSON array parsing without dart:convert dependency for the isolate
    if (json.startsWith('[') && json.endsWith(']')) {
      final content = json.substring(1, json.length - 1).trim();
      if (content.isEmpty) return <String>[];
      return content
          .split(',')
          .map((s) => s.trim().replaceAll('"', ''))
          .where((s) => s.isNotEmpty)
          .toList();
    }
    return <String>[];
  }

  static String _encodeJsonArray(List<String> items) {
    return '[${items.map((s) => '"$s"').join(',')}]';
  }
}
