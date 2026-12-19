import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/models/ratiba_match.dart';
import 'package:supasoka/screens/ratiba_screen.dart';
import 'package:supasoka/services/ratiba_service.dart';
import 'package:supasoka/theme/app_theme.dart';

class _FakeRatibaStore extends RatibaStore {
  _FakeRatibaStore(this._fixture);

  final RatibaDayData _fixture;

  @override
  RatibaDayData? get currentData => _fixture;

  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> loadSelectedDate({bool silent = false}) async {}

  @override
  Future<List<RatibaIncident>> fetchIncidents(String matchId, {bool force = false}) async {
    return const [
      RatibaIncident(
        minute: "67'",
        teamSide: 'home',
        type: 'goal',
        playerName: 'Kibu Denis',
        assistName: 'C. Chama',
        scoreAfter: '2 - 1',
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('RatibaScreen renders Tanzania League, live scores, and match sheet without overflow',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    const tzMatch = RatibaMatch(
      id: 'tz1',
      leagueId: '26057',
      leagueName: 'NBC Premier League (Ligi Kuu)',
      countryName: 'Tanzania',
      countryCode: 'tanzania',
      leagueBadgeUrl: '',
      countryFlagUrl: '',
      isTanzania: true,
      priority: 1,
      dateKey: '2026-12-19',
      kickoffTime: '16:00',
      startEpochMs: 1797685200000,
      status: 'live',
      statusText: "67'",
      homeTeam: RatibaTeam(
        id: '1',
        name: 'Simba SC',
        shortName: 'SIM',
        logoUrl: '',
        colorHex: '#DC2626',
      ),
      awayTeam: RatibaTeam(
        id: '2',
        name: 'Young Africans',
        shortName: 'YAN',
        logoUrl: '',
        colorHex: '#16A34A',
      ),
      homeScore: 2,
      awayScore: 1,
      halfTimeHome: 1,
      halfTimeAway: 1,
    );

    const fixture = RatibaDayData(
      date: '2026-12-19',
      serverNowMs: 1797685200000,
      liveCount: 1,
      totalMatches: 1,
      leagues: [
        RatibaLeagueGroup(
          id: '26057',
          name: 'NBC Premier League (Ligi Kuu)',
          countryName: 'Tanzania',
          countryCode: 'tanzania',
          badgeUrl: '',
          flagUrl: '',
          isTanzania: true,
          priority: 1,
          liveCount: 1,
          matches: [tzMatch],
        ),
      ],
      tanzaniaUpcoming: [tzMatch],
      tanzaniaRecent: [],
    );

    final store = _FakeRatibaStore(fixture);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppNav>(create: (_) => AppNav()),
          ChangeNotifierProvider<RatibaStore>.value(value: store),
        ],
        child: const MaterialApp(
          home: Scaffold(body: RatibaScreen()),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('Ratiba'), findsOneWidget);
    expect(find.text('NBC Premier League (Ligi Kuu)'), findsOneWidget);
    expect(find.text('Simba SC'), findsOneWidget);
    expect(find.text('Young Africans'), findsOneWidget);
    expect(find.text("67'"), findsOneWidget);

    // Open live match details sheet & verify goal scorer timeline
    await tester.tap(find.text('Simba SC'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Kibu Denis'), findsOneWidget);
    expect(find.text('Washa Arifa za Magoli kwa Mechi Hii'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });
}
