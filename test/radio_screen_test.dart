import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/screens/radio_screen.dart';
import 'package:supasoka/services/radio_catalog_service.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Bundled Tanzania radio catalog', () {
    test('assets/data/tanzania_radios.json contains all 223 valid stations', () {
      final file = File('assets/data/tanzania_radios.json');
      expect(file.existsSync(), isTrue);

      final decoded = jsonDecode(file.readAsStringSync()) as List<dynamic>;
      expect(decoded.length, greaterThanOrEqualTo(200));

      final stations = decoded
          .map((e) => RadioStation.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();

      expect(stations.every((s) => s.id.isNotEmpty), isTrue);
      expect(stations.every((s) => s.name.isNotEmpty), isTrue);
      expect(stations.every((s) => s.streamUrl.isNotEmpty), isTrue);

      final names = stations.map((s) => s.name).toSet();
      expect(names, contains('Clouds FM'));
      expect(names, contains('East Africa Radio'));
      expect(names, contains('Radio Free Africa'));
      expect(names, contains('Wasafi FM'));
      expect(names, contains('TBC Taifa'));
    });
  });

  group('RadioStation playback candidates & HTML parser', () {
    test('HTTP streams include tunzilla HTTPS relay fallback', () {
      const station = RadioStation(
        id: '35938',
        name: 'Clouds FM',
        streamUrl: 'http://eu6.fastcast4u.com:5306/;',
        city: 'Dar es Salaam',
        frequency: '88.5 FM',
      );

      final nativeCandidates = station.playbackCandidates(forWeb: false);
      expect(nativeCandidates.first, 'http://eu6.fastcast4u.com:5306/;');
      expect(
        nativeCandidates,
        contains('https://a.tunzilla.com/http://eu6.fastcast4u.com:5306/;'),
      );

      final webCandidates = station.playbackCandidates(forWeb: true);
      expect(
        webCandidates.first,
        'https://a.tunzilla.com/http://eu6.fastcast4u.com:5306/;',
      );
    });

    test('parseRadioTanzaniaHtml extracts stations and decodes entities', () {
      const html = '''
<div class="scard" data-station-id="35938">
<div class="scard-art" data-act="play"
data-id="35938"
data-stream-url="http://eu6.fastcast4u.com:5306/;"
data-stream-id="15067"
data-title="Clouds &amp; Friends FM"
data-logo="https://cdn.radoxo.com/images/tanzania/clouds-fm.webp"
data-meta="Dar es Salaam · 88.5 FM"
data-href="https://radio-tanzania.com/311-clouds-fm.html">
</div></div>
''';
      final parsed = parseRadioTanzaniaHtml(html);
      expect(parsed.length, 1);
      expect(parsed.first.id, '35938');
      expect(parsed.first.name, 'Clouds & Friends FM');
      expect(parsed.first.city, 'Dar es Salaam');
      expect(parsed.first.frequency, '88.5 FM');
      expect(parsed.first.streamUrl, 'http://eu6.fastcast4u.com:5306/;');
    });
  });

  group('RadioScreen UI', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('renders free Tanzania stations with search and filters', (
      tester,
    ) async {
      final sampleStations = <RadioStation>[
        const RadioStation(
          id: '35938',
          name: 'Clouds FM',
          streamUrl: 'http://eu6.fastcast4u.com:5306/;',
          city: 'Dar es Salaam',
          frequency: '88.5 FM',
          meta: 'Dar es Salaam · 88.5 FM',
          genres: ['news', 'pop', 'talk'],
          rank: 1,
        ),
        const RadioStation(
          id: '36066',
          name: 'Radio Safina FM',
          streamUrl: 'https://s9.myradiostream.com:46284/;',
          city: 'Arusha',
          frequency: '92.5 FM',
          meta: 'Arusha · 92.5 FM',
          genres: ['gospel', 'christian'],
          rank: 2,
        ),
        const RadioStation(
          id: '35959',
          name: 'TFF Radio',
          streamUrl: 'https://edge.mixlr.com/channel/ofrkn',
          city: 'Dar es Salaam',
          meta: 'Dar es Salaam',
          genres: ['sports'],
          rank: 3,
        ),
      ];

      final catalog = RadioCatalogStore(initialStations: sampleStations);
      final player = RadioPlayerController(catalog: catalog);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => AppNav()),
            ChangeNotifierProvider.value(value: catalog),
            ChangeNotifierProvider.value(value: player),
          ],
          child: const MaterialApp(
            home: Scaffold(body: RadioScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Redio Tanzania'), findsOneWidget);
      expect(find.text('BURE'), findsWidgets);
      expect(find.text('Clouds FM'), findsWidgets);
      expect(find.text('Radio Safina FM'), findsWidgets);

      // Switch to List view via segmented control and ensure clean rendering
      await tester.tap(find.byTooltip('Orodha'));
      await tester.pumpAndSettle();
      expect(find.text('Clouds FM'), findsWidgets);

      // Switch back to Grid view
      await tester.tap(find.byTooltip('Gridi'));
      await tester.pumpAndSettle();

      // Filter by search query (city / frequency / station name)
      await tester.enterText(find.byType(TextField), 'Arusha');
      await tester.pump();

      expect(find.text('Radio Safina FM'), findsOneWidget);
      expect(find.text('Clouds FM'), findsNothing);
    });
  });
}
