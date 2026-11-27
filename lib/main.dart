import 'dart:async';
import 'dart:developer';
import 'package:animetint/components/overlay.dart';
import 'package:animetint/pages/home_screen.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/pages/permissions_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final prefs = await SharedPreferences.getInstance();
  final firstLaunchCompleted = prefs.getBool("first_launch_completed") ?? false;

  runApp(MyApp(prefs: prefs, firstLaunchCompleted: firstLaunchCompleted));
}

class MyApp extends StatelessWidget {
  final SharedPreferences prefs;
  final bool firstLaunchCompleted;

  const MyApp({
    super.key,
    required this.prefs,
    required this.firstLaunchCompleted,
  });

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (context) => SettingsProvider(prefs),
      child: _AppRoot(firstLaunchCompleted: firstLaunchCompleted),
    );
  }
}

/// Watches only the theme, so tint/grain changes do not rebuild the app shell.
class _AppRoot extends StatefulWidget {
  final bool firstLaunchCompleted;

  const _AppRoot({required this.firstLaunchCompleted});

  @override
  State<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<_AppRoot> with WidgetsBindingObserver {
  static const _seedColor = Color(0xFFFFB74D);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Push the last debounced filter values before the process can be frozen.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(context.read<SettingsProvider>().flushOverlaySync());
    }
  }

  ThemeData _buildTheme(Brightness brightness) => ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: _seedColor,
      brightness: brightness,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.select<SettingsProvider, ThemeSettings>(
      (settings) => settings.theme,
    );
    return MaterialApp(
      title: 'AnimeTint',
      debugShowCheckedModeBanner: false,
      themeMode: theme.themeMode,
      darkTheme: _buildTheme(Brightness.dark),
      theme: _buildTheme(Brightness.light),
      home:
          widget.firstLaunchCompleted
              ? const HomeScreen()
              : const PermissionScreen(),
    );
  }
}

@pragma("vm:entry-point")
void overlayMain() async {
  log("✅ Overlay Entry Point Reached");

  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();

  runApp(
    ChangeNotifierProvider(
      // The overlay never manages presets, so skip parsing them here.
      create: (context) => SettingsProvider(prefs, loadPresets: false),
      child: const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: OverlayScreen(),
      ),
    ),
  );
}
