import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/models/promotional_offer.dart';
import 'package:supasoka/widgets/promotional_offer_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PromotionalOffer model', () {
    test('calculates discount percentage, remaining ratio, and Swahili duration', () {
      final now = DateTime.now().millisecondsSinceEpoch;
      final offer = PromotionalOffer(
        id: 'ofr_1',
        title: 'Punguzo la Wiki',
        subtitle: 'Kwa watumiaji wa bure pekee',
        offerType: 'discount',
        discountPriceTzs: 1500,
        originalPriceTzs: 5000,
        grantDurationMinutes: 7 * 24 * 60,
        expiresAtMs: now + 3600 * 1000,
        maxClaims: 100,
        claimedCount: 40,
        remainingClaims: 60,
        status: 'active',
        solidColor: '#1D4ED8',
      );

      expect(offer.discountPercent, 70);
      expect(offer.remainingRatio, closeTo(0.6, 0.001));
      expect(offer.grantDurationLabel, 'Siku 7');
      expect(offer.color, const Color(0xFF1D4ED8));
    });
  });

  group('PromotionalOfferDialog UI', () {
    testWidgets('renders single-solid-color free offer with live remaining and countdown', (
      tester,
    ) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final offer = PromotionalOffer(
        id: 'ofr_free_1',
        title: 'Ofa ya Bure Siku 3!',
        subtitle: 'Wahi sasa kabla nafasi hazijaisha.',
        offerType: 'free',
        discountPriceTzs: 0,
        originalPriceTzs: 0,
        grantDurationMinutes: 3 * 24 * 60,
        expiresAtMs: now + 2 * 3600 * 1000 + 15 * 60 * 1000,
        maxClaims: 50,
        claimedCount: 14,
        remainingClaims: 36,
        status: 'active',
        solidColor: '#059669',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromotionalOfferDialog(
              initialSnapshot: ActiveOfferSnapshot(
                eligible: true,
                offer: offer,
                serverNowMs: now,
              ),
              enableLivePolling: false,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Ofa ya Bure Siku 3!'), findsOneWidget);
      expect(find.text('BURE KABISA'), findsOneWidget);
      expect(find.text('36 / 50'), findsOneWidget);
      expect(find.text('Chukua Ofa Bure Sasa'), findsOneWidget);
      expect(find.text('SAA'), findsOneWidget);
      expect(find.text('DAK'), findsOneWidget);
      expect(find.text('SEK'), findsOneWidget);
    });

    testWidgets('discount offer expands phone input cleanly when CTA tapped', (
      tester,
    ) async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final offer = PromotionalOffer(
        id: 'ofr_disc_1',
        title: 'Punguzo la 70% Leo!',
        subtitle: 'Okoa pesa sasa',
        offerType: 'discount',
        discountPriceTzs: 1500,
        originalPriceTzs: 5000,
        grantDurationMinutes: 7 * 24 * 60,
        expiresAtMs: now + 3 * 3600 * 1000,
        maxClaims: 100,
        claimedCount: 25,
        remainingClaims: 75,
        status: 'active',
        solidColor: '#E63900',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PromotionalOfferDialog(
              initialSnapshot: ActiveOfferSnapshot(
                eligible: true,
                offer: offer,
                serverNowMs: now,
              ),
              enableLivePolling: false,
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('TZS 1,500'), findsOneWidget);
      expect(find.text('75 / 100'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.text('Pata Punguzo (TZS 1,500)'));
      await tester.pump();

      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Lipa TZS 1,500 Sasa'), findsOneWidget);
    });
  });
}
