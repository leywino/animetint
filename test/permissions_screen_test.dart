import 'package:animetint/pages/permissions_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('flutter.baseflow.com/permissions/methods');
  var granted = false;

  setUp(() {
    granted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'checkPermissionStatus') {
            // 0 = denied, 1 = granted.
            return granted ? 1 : 0;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('re-checks permissions after returning from system settings', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: PermissionScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Grant'), findsNWidgets(3));
    expect(find.byIcon(Icons.check_circle), findsNothing);

    // Simulate the user granting permissions in system settings and returning.
    granted = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();

    expect(find.text('Grant'), findsNothing);
    expect(find.byIcon(Icons.check_circle), findsNWidgets(3));
  });
}
