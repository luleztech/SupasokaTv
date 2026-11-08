import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/screens/profile_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/user_identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    UserIdentity.displayNameNotifier.value = null;
  });

  test('the id is minted once and never changes', () async {
    final first = await UserIdentity.getOrCreatePublicId();
    expect(first, matches(RegExp(r'^User-[A-Za-z2-9]{5}$')));
    for (var i = 0; i < 5; i++) {
      expect(await UserIdentity.getOrCreatePublicId(), first);
    }
  });

  test('a lost primary id is restored from the backup copy, not re-minted', () async {
    final first = await UserIdentity.getOrCreatePublicId();
    final p = await SharedPreferences.getInstance();
    await p.remove('supasoka_public_user_id');
    expect(await UserIdentity.getOrCreatePublicId(), first);
  });

  test('the typed name is saved, cleaned and never replaced by an id', () async {
    await UserIdentity.saveDisplayName('  Juma    Hamisi ');
    expect(await UserIdentity.getDisplayName(), 'Juma Hamisi');
    expect(UserIdentity.displayNameNotifier.value, 'Juma Hamisi');

    await UserIdentity.saveDisplayName('User-abcde');
    await UserIdentity.saveDisplayName('x');
    expect(await UserIdentity.getDisplayName(), 'Juma Hamisi');
  });

  testWidgets('profile shows the typed name together with the unique id', (tester) async {
    SharedPreferences.setMockInitialValues({
      'supasoka_public_user_id': 'User-Ab3dE',
      'supasoka_public_user_name': 'Juma Hamisi',
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<ContentStore>.value(
        value: ContentStore(),
        child: const MaterialApp(home: Scaffold(body: ProfileScreen())),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('profile-name')), findsOneWidget);
    expect(find.text('Juma Hamisi'), findsOneWidget);
    expect(find.text('User-Ab3dE'), findsOneWidget);
    expect(find.text('JH'), findsOneWidget);
  });
}
