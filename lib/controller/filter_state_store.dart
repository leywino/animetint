import 'dart:developer';

import 'package:animetint/controller/filter_state.dart';
import 'package:flutter/services.dart';

/// Persistence for the canonical [FilterState].
abstract interface class FilterStateStore {
  /// Returns the stored state, or null when nothing has been stored yet.
  Future<FilterState?> read();

  /// Persists [state] as a whole. Implementations must apply every key.
  Future<void> write(FilterState state);
}

/// Canonical store shared with the native Quick Settings tile, the overlay
/// service and the exclusion activity (`animetint_prefs`).
///
/// Only the main Flutter engine has this channel registered; the overlay
/// isolate receives its values through overlay payloads instead of reading
/// preferences independently.
class NativeFilterStateStore implements FilterStateStore {
  static const MethodChannel channel = MethodChannel(
    'com.leywin.animetint/settings',
  );

  const NativeFilterStateStore();

  @override
  Future<FilterState?> read() async {
    try {
      final values = await channel.invokeMapMethod<Object?, Object?>(
        'readFilterState',
      );
      if (values == null || values.isEmpty) return null;
      return FilterState.fromMap(values);
    } on MissingPluginException {
      // Tests and non-Android platforms: no native store.
      return null;
    } on PlatformException catch (error) {
      log('Unable to read native filter state: ${error.message}');
      return null;
    }
  }

  @override
  Future<void> write(FilterState state) async {
    try {
      await channel.invokeMethod<bool>('writeFilterState', state.toMap());
    } on MissingPluginException {
      // Nothing to persist without the native side.
    } on PlatformException catch (error) {
      log('Unable to persist native filter state: ${error.message}');
    }
  }
}

/// In-memory store used by tests and as the fallback when the native store is
/// unavailable, so the provider still behaves like a working store.
class MemoryFilterStateStore implements FilterStateStore {
  FilterState? value;
  int writes = 0;

  MemoryFilterStateStore([this.value]);

  @override
  Future<FilterState?> read() async => value;

  @override
  Future<void> write(FilterState state) async {
    value = state;
    writes++;
  }
}
