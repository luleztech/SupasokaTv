import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:supaadmin/app_theme.dart';
import 'package:supaadmin/store/admin_store.dart';
import 'package:supaadmin/widgets/offer_editor_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Offer editor sheet renders cleanly and updates live preview',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final store = AdminStore();
    await store.load();

    await tester.pumpWidget(
      ChangeNotifierProvider<AdminStore>.value(
        value: store,
        child: MaterialApp(
          theme: adminTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showOfferEditorSheet(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Unda Ofa Mpya'), findsOneWidget);
    expect(find.text('BURE KABISA'), findsOneWidget);
    expect(find.text('Kifurushi: Siku 3'), findsOneWidget);
    expect(find.text('Inaisha: Siku 1'), findsOneWidget);

    // Switch to Punguzo la Bei -> price inputs appear
    await tester.tap(find.text('Punguzo la Bei'));
    await tester.pumpAndSettle();
    expect(find.text('Bei ya Ofa'), findsOneWidget);
    expect(find.text('Bei ya Kawaida (Hiari)'), findsOneWidget);
    expect(find.text('-70%'), findsWidgets);

    // Switch Muda wa Kifurushi unit from Siku -> Masaa and type custom number
    final masaaOption = find.text('Masaa').first;
    await tester.ensureVisible(masaaOption);
    await tester.pumpAndSettle();
    await tester.tap(masaaOption);
    await tester.pumpAndSettle();
    expect(find.text('Kifurushi: Masaa 3'), findsOneWidget);

    final grantField = find.widgetWithText(TextField, '3');
    await tester.enterText(grantField, '12');
    await tester.pumpAndSettle();
    expect(find.text('Kifurushi: Masaa 12'), findsOneWidget);

    // Scroll to bottom to verify all sections render without overflow
    await tester.ensureVisible(find.text('Tuma Push Notification'));
    await tester.pumpAndSettle();
    expect(find.text('Tuma Push Notification'), findsOneWidget);

    // Verify no overflow errors occurred
    expect(tester.takeException(), isNull);
  });
}
