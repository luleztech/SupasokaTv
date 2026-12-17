import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supasoka/config/api_config.dart';
import 'package:supasoka/models/promotional_offer.dart';
import 'package:supasoka/services/app_update_service.dart';
import 'package:supasoka/services/tanzania_phone.dart';
import 'package:supasoka/services/user_identity.dart';

/// Client API for checking live promotional offers, claiming free offers, and
/// starting discounted mobile-money checkout for free & expired users.
class PromotionalOfferService {
  PromotionalOfferService._();

  static String get _origin => apiConfigUrl.replaceAll(RegExp(r'/$'), '');

  static String _extractError(http.Response res, String fallback) {
    try {
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is Map && err['message'] != null) {
          return err['message'].toString();
        }
        if (err is String && err.trim().isNotEmpty) return err.trim();
        if (decoded['message'] is String &&
            (decoded['message'] as String).trim().isNotEmpty) {
          return (decoded['message'] as String).trim();
        }
      }
    } catch (_) {}
    return fallback;
  }

  /// Checks if an active promotional offer is available for the current user.
  /// Returns `eligible: false, offer: null` for currently active premium users.
  static Future<ActiveOfferSnapshot?> fetchActiveOffer() async {
    try {
      final publicId = await UserIdentity.getOrCreatePublicId();
      final headers = await appVersionHeaders();
      final uri = Uri.parse('$_origin/api/v1/public/offers/active').replace(
        queryParameters: {'publicId': publicId},
      );
      final res = await http
          .get(
            uri,
            headers: {
              'Accept': 'application/json',
              'Cache-Control': 'no-cache',
              ...headers,
            },
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final decoded = jsonDecode(utf8.decode(res.bodyBytes));
      if (decoded is! Map) return null;

      final eligible = decoded['eligible'] == true;
      final serverNowMs = (decoded['serverNowMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch;
      final rawOffer = decoded['offer'];
      final offer = rawOffer is Map
          ? PromotionalOffer.fromJson(Map<String, dynamic>.from(rawOffer))
          : null;

      return ActiveOfferSnapshot(
        eligible: eligible && offer != null && offer.isOpen,
        offer: offer,
        serverNowMs: serverNowMs,
        reason: decoded['reason']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Claims a totally-free promotional offer atomically on the server.
  static Future<OfferClaimResult> claimFreeOffer(String offerId) async {
    final publicId = await UserIdentity.getOrCreatePublicId();
    final savedPhone = await UserIdentity.getSavedPhoneNumber();
    final headers = await appVersionHeaders();
    final uri = Uri.parse(
      '$_origin/api/v1/public/offers/${Uri.encodeComponent(offerId)}/claim',
    );
    final res = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            ...headers,
          },
          body: jsonEncode(<String, dynamic>{
            'publicId': publicId,
            if (savedPhone != null && savedPhone.isNotEmpty) 'phone': savedPhone,
          }),
        )
        .timeout(const Duration(seconds: 20));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception(_extractError(res, 'Imeshindwa kuchukua ofa. Jaribu tena.'));
    }

    final decoded =
        jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final premiumUntilMs = (decoded['premiumUntilMs'] as num?)?.toInt() ?? 0;
    final serverNowMs = (decoded['serverNowMs'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch;
    final offerMap = decoded['offer'] is Map
        ? Map<String, dynamic>.from(decoded['offer'] as Map)
        : <String, dynamic>{};

    return OfferClaimResult(
      premiumUntilMs: premiumUntilMs,
      offer: PromotionalOffer.fromJson(offerMap),
      serverNowMs: serverNowMs,
    );
  }

  /// Starts real mobile-money checkout for a discounted promotional offer.
  static Future<OfferCheckoutStart> startDiscountCheckout({
    required String offerId,
    required String phone,
    bool forceNew = false,
  }) async {
    final normalized = TanzaniaPhone.normalize(phone.trim());
    if (normalized == null || normalized.isEmpty) {
      throw Exception('Weka nambari sahihi ya simu ya Tanzania (mf. 0712345678).');
    }

    final publicId = await UserIdentity.getOrCreatePublicId();
    await UserIdentity.savePhoneNumber(normalized);
    final headers = await appVersionHeaders();
    final uri = Uri.parse(
      '$_origin/api/v1/public/offers/${Uri.encodeComponent(offerId)}/checkout',
    );
    final res = await http
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            ...headers,
          },
          body: jsonEncode(<String, dynamic>{
            'publicId': publicId,
            'phone': normalized,
            if (forceNew) 'forceNew': true,
          }),
        )
        .timeout(const Duration(seconds: 90));

    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception(
        _extractError(res, 'Ombi la malipo ya ofa halijakubaliwa.'),
      );
    }

    final decoded =
        jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final orderId =
        (decoded['orderId'] ?? decoded['order_id'] ?? '').toString().trim();
    if (orderId.isEmpty) {
      throw Exception('Seva haikurudisha namba ya oda.');
    }
    return OfferCheckoutStart(
      orderId: orderId,
      message: (decoded['message'] ?? 'Ombi la PIN limetumwa kwenye simu yako.')
          .toString(),
    );
  }
}
