import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/screens/home_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/theme/app_theme.dart';

const _statusBar = 40.0;

class _FakeStore extends ContentStore {
  @override
  List<Channel> get channels => const [];

  @override
  List<CarouselSlide> get carouselSlides => const [
        CarouselSlide(
          badge: 'MOTO',
          badgeIcon: '',
          title: 'Supa Sports',
          channelId: 1,
          img: '',
        ),
      ];

  @override
  bool get ready => true;
}

Future<void> _pump(WidgetTester tester) async {
  GoogleFonts.config.allowRuntimeFetching = false;
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ContentStore>.value(value: _FakeStore()),
        ChangeNotifierProvider<AppNav>.value(value: AppNav()),
      ],
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(padding: const EdgeInsets.only(top: _statusBar)),
          child: child!,
        ),
        home: const Scaffold(body: HomeScreen()),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('home has no greeting header or search icon', (tester) async {
    await _pump(tester);
    expect(find.textContaining('Habari za'), findsNothing);
    expect(find.byIcon(Ionicons.search_outline), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('carousel is full width from the very top, content clears the status bar',
      (tester) async {
    await _pump(tester);

    final carousel = tester.getRect(find.byType(PageView));
    expect(carousel.left, 0);
    expect(carousel.top, 0);
    expect(carousel.width, 400, reason: 'no side gaps');

    // No rounded corners / clipping around the banner.
    expect(
      find.ancestor(of: find.byType(PageView), matching: find.byType(ClipRRect)),
      findsNothing,
    );

    // Badge sits below the status bar, not under the clock.
    final badge = tester.getRect(find.text('MOTO'));
    expect(badge.top, greaterThanOrEqualTo(_statusBar));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 2));
  });
}
