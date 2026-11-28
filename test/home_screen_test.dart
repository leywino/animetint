import 'package:animetint/controller/filter_state_store.dart';
import 'package:animetint/controller/overlay_gateway.dart';
import 'package:animetint/controller/settings_provider.dart';
import 'package:animetint/pages/home_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeOverlayGateway implements OverlayGateway {
  bool active = false;
  int shows = 0;
  int hides = 0;
  int shares = 0;
  Map<String, dynamic>? lastPayload;

  @override
  Future<bool> isActive() async => active;

  @override
  Future<bool> shareData(Map<String, dynamic> payload) async {
    shares++;
    lastPayload = payload;
    return true;
  }

  @override
  Future<void> show() async {
    shows++;
    active = true;
  }

  @override
  Future<void> hide() async {
    hides++;
    active = false;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeOverlayGateway gateway;
  late MemoryFilterStateStore store;
  late SettingsProvider provider;

  const tileChannel = MethodChannel('com.leywin.animetint/tile');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tileChannel, (call) async => null);
    gateway = _FakeOverlayGateway();
    store = MemoryFilterStateStore();
    provider = SettingsProvider(
      await SharedPreferences.getInstance(),
      overlayGateway: gateway,
      store: store,
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tileChannel, null);
    provider.dispose();
  });

  Widget buildApp() => ChangeNotifierProvider<SettingsProvider>.value(
    value: provider,
    child: MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: const HomeScreen(),
    ),
  );

  Future<void> tearDownTree(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('the app bar switch starts and stops the overlay', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    final overlaySwitch = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(Switch),
    );

    await tester.tap(overlaySwitch);
    await tester.pumpAndSettle();

    expect(gateway.shows, 1);
    expect(gateway.shares, 1);
    expect(gateway.lastPayload, provider.toOverlayPayload());
    expect(tester.widget<Switch>(overlaySwitch).value, isTrue);

    await tester.tap(overlaySwitch);
    await tester.pumpAndSettle();

    expect(gateway.hides, 1);
    expect(tester.widget<Switch>(overlaySwitch).value, isFalse);

    await tearDownTree(tester);
  });

  testWidgets('native overlay state events drive the switch', (tester) async {
    const eventsChannel = EventChannel('com.leywin.animetint/events');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    MockStreamHandlerEventSink? events;
    messenger.setMockStreamHandler(
      eventsChannel,
      MockStreamHandler.inline(
        onListen: (arguments, sink) {
          events = sink;
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(eventsChannel, null));

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    final overlaySwitch = find.descendant(
      of: find.byType(AppBar),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(overlaySwitch).value, isFalse);

    events!.success({'type': 'overlayState', 'active': true});
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(overlaySwitch).value, isTrue);
    expect(gateway.shows, 0);

    events!.success({'type': 'overlayState', 'active': false});
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(overlaySwitch).value, isFalse);

    await tearDownTree(tester);
  });

  testWidgets('applying a preset highlights it as active', (tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilterChip, 'Warm Manga'));
    await tester.pumpAndSettle();

    expect(provider.activePreset?.id, 'builtin-warm-manga');
    // Once in the preset chip and once in the active-preset badge.
    expect(find.text('Warm Manga'), findsNWidgets(2));

    await tearDownTree(tester);
  });

  testWidgets('the appearance sheet changes the persisted theme', (
    tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Appearance'));
    await tester.pumpAndSettle();

    expect(find.text('Follow system'), findsOneWidget);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();

    expect(provider.theme, ThemeSettings.dark);
    await tearDownTree(tester);
  });

  testWidgets('reset asks for confirmation before restoring defaults', (
    tester,
  ) async {
    provider.tintIntensity = 0.5;
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reset to defaults'));
    await tester.pumpAndSettle();

    expect(find.text('Reset all settings?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Reset'));
    await tester.pumpAndSettle();

    expect(provider.tintIntensity, 0.15);
    await tearDownTree(tester);
  });

  testWidgets('the screen renders at 200% text scale without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    await tearDownTree(tester);
  });
}
