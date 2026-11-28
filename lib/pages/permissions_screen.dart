import 'dart:async';
import 'dart:math' as math;

import 'package:animetint/pages/home_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PermissionScreen extends StatefulWidget {
  const PermissionScreen({super.key});

  @override
  State<PermissionScreen> createState() => _PermissionScreenState();
}

class _PermissionScreenState extends State<PermissionScreen>
    with WidgetsBindingObserver {
  bool _overlayGranted = false;
  bool _batteryGranted = false;
  bool _notificationsGranted = false;

  /// Ignores stale permission reads when several are in flight.
  int _checkToken = 0;
  bool _requestInFlight = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_checkPermissions());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The user may have granted a permission in system settings and returned.
    if (state == AppLifecycleState.resumed) {
      unawaited(_checkPermissions());
    }
  }

  Future<void> _checkPermissions() async {
    final token = ++_checkToken;
    final overlayGranted = await Permission.systemAlertWindow.isGranted;
    final batteryGranted =
        await Permission.ignoreBatteryOptimizations.isGranted;
    final notificationsGranted = await Permission.notification.isGranted;
    if (!mounted || token != _checkToken) return;
    setState(() {
      _overlayGranted = overlayGranted;
      _batteryGranted = batteryGranted;
      _notificationsGranted = notificationsGranted;
    });
  }

  Future<void> _requestOverlayPermission() => _request(
    Permission.systemAlertWindow,
    label: "Overlay Permission",
    apply: (granted) => _overlayGranted = granted,
  );

  Future<void> _requestBatteryPermission() => _request(
    Permission.ignoreBatteryOptimizations,
    label: "Battery Optimization",
    apply: (granted) => _batteryGranted = granted,
  );

  Future<void> _requestNotificationPermission() => _request(
    Permission.notification,
    label: "Notifications",
    apply: (granted) => _notificationsGranted = granted,
  );

  /// Serializes permission requests: a second tap while the system dialog is
  /// open must not queue another request or open a duplicate dialog.
  Future<void> _request(
    Permission permission, {
    required String label,
    required void Function(bool granted) apply,
  }) async {
    if (_requestInFlight) return;
    _requestInFlight = true;
    try {
      final status = await permission.request();
      if (!mounted) return;
      setState(() => apply(status.isGranted));
      if (status.isPermanentlyDenied) {
        _openAppSettingsDialog(label);
      }
    } finally {
      _requestInFlight = false;
    }
  }

  void _openAppSettingsDialog(String permissionName) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder:
          (context) => AlertDialog(
            title: Text("$permissionName Required"),
            content: Text(
              "To enable $permissionName, please open settings and grant the required permission.",
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("Cancel"),
              ),
              FilledButton(
                onPressed: () async {
                  Navigator.pop(context);
                  await openAppSettings();
                },
                child: const Text("Open Settings"),
              ),
            ],
          ),
    );
  }

  Future<void> _completeSetup() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool("first_launch_completed", true);
    if (mounted) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (context) => const HomeScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Scroll on short screens while keeping the button at the bottom
            // when there is room.
            return SingleChildScrollView(
              padding: const EdgeInsets.all(24.0),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: math.max(0.0, constraints.maxHeight - 48),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 20),
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Icon(
                            Icons.layers_rounded,
                            size: 40,
                            color: colorScheme.onPrimaryContainer,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          "Welcome to AnimeTint",
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          "To overlay custom screen filters and reduce eye strain smoothly, we need a couple of permissions.",
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(color: colorScheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 32),
                        _buildPermissionTile(
                          title: "Display over other apps",
                          subtitle:
                              "Mandatory for applying the color & noise filter.",
                          isGranted: _overlayGranted,
                          onPressed: _requestOverlayPermission,
                        ),
                        const SizedBox(height: 16),
                        _buildPermissionTile(
                          title: "Ignore battery optimizations",
                          subtitle:
                              "Recommended to keep the overlay active seamlessly.",
                          isGranted: _batteryGranted,
                          onPressed: _requestBatteryPermission,
                        ),
                        const SizedBox(height: 16),
                        _buildPermissionTile(
                          title: "Allow notifications",
                          subtitle:
                              "Shows the required status notification while the filter is running.",
                          isGranted: _notificationsGranted,
                          onPressed: _requestNotificationPermission,
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 24),
                      child: FilledButton(
                        onPressed: _overlayGranted ? _completeSetup : null,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          minimumSize: const Size(double.infinity, 50),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: const Text(
                          "Get Started",
                          style: TextStyle(fontSize: 16),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildPermissionTile({
    required String title,
    required String subtitle,
    required bool isGranted,
    required VoidCallback onPressed,
  }) {
    return Card(
      elevation: 0,
      color: Theme.of(
        context,
      ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(subtitle),
        ),
        trailing:
            isGranted
                ? const Icon(Icons.check_circle, color: Colors.green, size: 28)
                : FilledButton.tonal(
                  onPressed: onPressed,
                  child: const Text("Grant"),
                ),
      ),
    );
  }
}
