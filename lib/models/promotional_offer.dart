import 'package:flutter/material.dart';

Color parseOfferSolidColor(String hex) {
  final clean = hex.trim().replaceFirst('#', '');
  if (clean.length == 6) {
    final v = int.tryParse('FF$clean', radix: 16);
    if (v != null) return Color(v);
  }
  return const Color(0xFFE63900);
}

String formatOfferDurationSwahili(int minutes) {
  if (minutes >= 24 * 60 && minutes % (24 * 60) == 0) {
    final days = minutes ~/ (24 * 60);
    return days == 1 ? 'Siku 1' : 'Siku $days';
  }
  if (minutes >= 60 && minutes % 60 == 0) {
    final hours = minutes ~/ 60;
    return hours == 1 ? 'Saa 1' : 'Masaa $hours';
  }
  return 'Dakika $minutes';
}

String formatOfferTzs(int amount) {
  final s = amount.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return 'TZS $buf';
}

/// Live promotional offer created by admin for free & expired users.
@immutable
class PromotionalOffer {
  const PromotionalOffer({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.offerType,
    required this.discountPriceTzs,
    required this.originalPriceTzs,
    required this.grantDurationMinutes,
    required this.expiresAtMs,
    required this.maxClaims,
    required this.claimedCount,
    required this.remainingClaims,
    required this.status,
    required this.solidColor,
  });

  final String id;
  final String title;
  final String subtitle;
  final String offerType; // 'free' | 'discount'
  final int discountPriceTzs;
  final int originalPriceTzs;
  final int grantDurationMinutes;
  final int expiresAtMs;
  final int maxClaims;
  final int claimedCount;
  final int remainingClaims;
  final String status; // 'active' | 'closed' | 'expired'
  final String solidColor;

  bool get isFree => offerType == 'free';
  bool get isDiscount => offerType == 'discount';
  bool get isOpen => status == 'active' && remainingClaims > 0;
  Color get color => parseOfferSolidColor(solidColor);

  /// Fraction of remaining slots (1.0 = full slots left, 0.0 = sold out).
  double get remainingRatio =>
      maxClaims <= 0 ? 0.0 : (remainingClaims / maxClaims).clamp(0.0, 1.0);

  int? get discountPercent {
    if (!isDiscount ||
        originalPriceTzs <= discountPriceTzs ||
        originalPriceTzs <= 0) {
      return null;
    }
    return (((originalPriceTzs - discountPriceTzs) / originalPriceTzs) * 100)
        .round();
  }

  String get grantDurationLabel =>
      formatOfferDurationSwahili(grantDurationMinutes);

  Duration remainingAt(int adjustedNowMs) {
    final diff = expiresAtMs - adjustedNowMs;
    return diff <= 0 ? Duration.zero : Duration(milliseconds: diff);
  }

  factory PromotionalOffer.fromJson(Map<String, dynamic> j) {
    final maxC = (j['maxClaims'] as num?)?.toInt() ?? 1;
    final claimed = (j['claimedCount'] as num?)?.toInt() ?? 0;
    final remaining = (j['remainingClaims'] as num?)?.toInt() ??
        (maxC - claimed).clamp(0, maxC);
    return PromotionalOffer(
      id: (j['id'] ?? '').toString().trim(),
      title: (j['title'] ?? '').toString().trim(),
      subtitle: (j['subtitle'] ?? '').toString().trim(),
      offerType: (j['offerType'] ?? 'free').toString().trim(),
      discountPriceTzs: (j['discountPriceTzs'] as num?)?.toInt() ?? 0,
      originalPriceTzs: (j['originalPriceTzs'] as num?)?.toInt() ?? 0,
      grantDurationMinutes:
          (j['grantDurationMinutes'] as num?)?.toInt() ?? 1440,
      expiresAtMs: (j['expiresAtMs'] as num?)?.toInt() ?? 0,
      maxClaims: maxC,
      claimedCount: claimed,
      remainingClaims: remaining,
      status: (j['status'] ?? 'closed').toString().trim(),
      solidColor: (j['solidColor'] ?? '#E63900').toString().trim(),
    );
  }
}

@immutable
class ActiveOfferSnapshot {
  const ActiveOfferSnapshot({
    required this.eligible,
    required this.offer,
    required this.serverNowMs,
    this.reason,
  });

  final bool eligible;
  final PromotionalOffer? offer;
  final int serverNowMs;
  final String? reason;

  int get clockOffsetMs => serverNowMs - DateTime.now().millisecondsSinceEpoch;
}

@immutable
class OfferClaimResult {
  const OfferClaimResult({
    required this.premiumUntilMs,
    required this.offer,
    required this.serverNowMs,
  });

  final int premiumUntilMs;
  final PromotionalOffer offer;
  final int serverNowMs;
}

@immutable
class OfferCheckoutStart {
  const OfferCheckoutStart({
    required this.orderId,
    required this.message,
  });

  final String orderId;
  final String message;
}
