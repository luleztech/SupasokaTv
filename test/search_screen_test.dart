import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/screens/search_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/theme/app_theme.dart';
import 'package:supasoka/widgets/channel_card.dart';

class _FakeStore extends ContentStore {
  _FakeStore(this._list);
  final List<Channel> _list;

  @override
  List<Channel> get channels => _list;

  @override
  bool get ready => true;
}

Channel _ch(int id, String name, String cat, {bool free = true}) => Channel(
      id: id,
      name: name,
      cat: cat,
      img: '',
      free: free,
      viewers: '0',
      streamUrl: 'https://example.com/$id.m3u8',
    );

final _channels = [
  _ch(1, 'Supa Sports 1', 'football'),
  _ch(2, 'Supa Sports 2', 'football', free: false),
  _ch(3, 'Habari TV', 'habari'),
  _ch(4, 'Movie Max', 'movies', free: false),
  _ch(5, 'Tamthilia Plus', 'tamthilia'),
  _ch(6, 'Mix Channel', 'entertainment'),
];

Future<AppNav> _pump(WidgetTester tester) async {
  GoogleFonts.config.allowRuntimeFetching = false;
  tester.view.physicalSize = const Size(800, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final nav = AppNav();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ContentStore>.value(value: _FakeStore(_channels)),
        ChangeNotifierProvider<AppNav>.value(value: nav),
      ],
      child: const MaterialApp(home: Scaffold(body: SearchScreen())),
    ),
  );
  await tester.pump();
  return nav;
}

void main() {
  testWidgets('lists every available channel by default', (tester) async {
    await _pump(tester);
    expect(find.byType(ChannelCard), findsNWidgets(_channels.length));
    expect(find.text('6 channel zote'), findsOneWidget);
  });

  testWidgets('rows are tight: no dead space between a title and the next poster', (tester) async {
    await _pump(tester);

    final cards = find.byType(ChannelCard);
    final first = tester.getRect(cards.at(0));
    final nextRow = tester.getRect(cards.at(2)); // 2 columns -> index 2 starts row 2
    final verticalGap = nextRow.top - first.bottom;

    expect(verticalGap, lessThanOrEqualTo(16),
        reason: 'row gap was ${verticalGap.toStringAsFixed(1)}px');
    expect(verticalGap, greaterThanOrEqualTo(8), reason: 'rows should still breathe');
    // The card fills its cell: portrait 3:4 poster + title slot, nothing left over.
    expect(first.height, closeTo(first.width * 4 / 3 + 32, 3));
  });

  testWidgets('every channel card has the orange-red border', (tester) async {
    await _pump(tester);
    final cards = find.byType(ChannelCard);
    expect(cards, findsNWidgets(_channels.length));
    for (var i = 0; i < _channels.length; i++) {
      final bordered = find.descendant(
        of: cards.at(i),
        matching: find.byWidgetPredicate((w) {
          if (w is! DecoratedBox) return false;
          final d = w.decoration;
          if (d is! BoxDecoration) return false;
          final b = d.border;
          return b is Border && b.top.color == kChannelCardBorder && b.top.width > 0;
        }),
      );
      expect(bordered, findsOneWidget, reason: 'card $i is missing its border');
    }
  });

  testWidgets('typing filters the list by name and category', (tester) async {
    await _pump(tester);

    await tester.enterText(find.byType(TextField), 'supa');
    await tester.pump();
    expect(find.byType(ChannelCard), findsNWidgets(2));

    await tester.enterText(find.byType(TextField), 'habari');
    await tester.pump();
    expect(find.byType(ChannelCard), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'zzz-nothing');
    await tester.pump();
    expect(find.byType(ChannelCard), findsNothing);
    expect(find.text('Hakuna channel iliyopatikana'), findsOneWidget);
  });

  testWidgets('category pills filter, and Zote pill shows all again', (tester) async {
    await _pump(tester);

    await tester.tap(find.text('Premium'));
    await tester.pump();
    expect(find.byType(ChannelCard), findsNWidgets(2));

    await tester.tap(find.text('Bure'));
    await tester.pump();
    expect(find.byType(ChannelCard), findsNWidgets(4));

    await tester.tap(find.text('Zote'));
    await tester.pump();
    expect(find.byType(ChannelCard), findsNWidgets(6));
  });

  testWidgets('Zote on Home resets search + filter and opens this tab with all channels',
      (tester) async {
    final nav = await _pump(tester);

    await tester.enterText(find.byType(TextField), 'movie');
    await tester.tap(find.text('Premium'));
    await tester.pump();
    expect(find.byType(ChannelCard), findsOneWidget);

    nav.showAllChannels();
    await tester.pump();
    await tester.pump();

    expect(nav.currentTab, AppTab.search);
    expect(find.byType(ChannelCard), findsNWidgets(6));
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
  });
}
