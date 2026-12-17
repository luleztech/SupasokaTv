import 'package:flutter/material.dart';

/// Curated single-solid-color palette admins can pick for offer popups.
const List<({String hex, String label})> kOfferSolidColors = [
  (hex: '#E63900', label: 'Supasoka Orange'),
  (hex: '#1D4ED8', label: 'Royal Blue'),
  (hex: '#059669', label: 'Emerald'),
  (hex: '#DC2626', label: 'Crimson'),
  (hex: '#6D28D9', label: 'Violet'),
  (hex: '#0F172A', label: 'Obsidian'),
];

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

String formatTzs(int amount) {
  final s = amount.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return 'TZS $buf';
}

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
    required this.createdAtMs,
    this.closedAtMs,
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
  final int createdAtMs;
  final int? closedAtMs;

  bool get isFree => offerType == 'free';
  bool get isDiscount => offerType == 'discount';
  bool get isActive => status == 'active' && remainingClaims > 0;
  Color get color => parseOfferSolidColor(solidColor);

  double get claimProgress =>
      maxClaims <= 0 ? 1.0 : (claimedCount / maxClaims).clamp(0.0, 1.0);

  int? get discountPercent {
    if (!isDiscount || originalPriceTzs <= discountPriceTzs || originalPriceTzs <= 0) {
      return null;
    }
    return (((originalPriceTzs - discountPriceTzs) / originalPriceTzs) * 100).round();
  }

  String get grantDurationLabel => formatOfferDurationSwahili(grantDurationMinutes);

  Duration remainingTimeAt(int nowMs) {
    final diff = expiresAtMs - nowMs;
    return diff <= 0 ? Duration.zero : Duration(milliseconds: diff);
  }

  factory PromotionalOffer.fromJson(Map<String, dynamic> j) {
    final maxC = (j['maxClaims'] as num?)?.toInt() ?? 1;
    final claimed = (j['claimedCount'] as num?)?.toInt() ?? 0;
    final remaining = (j['remainingClaims'] as num?)?.toInt() ??
        (maxC - claimed).clamp(0, maxC);
    return PromotionalOffer(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      offerType: (j['offerType'] ?? 'free').toString(),
      discountPriceTzs: (j['discountPriceTzs'] as num?)?.toInt() ?? 0,
      originalPriceTzs: (j['originalPriceTzs'] as num?)?.toInt() ?? 0,
      grantDurationMinutes: (j['grantDurationMinutes'] as num?)?.toInt() ?? 1440,
      expiresAtMs: (j['expiresAtMs'] as num?)?.toInt() ?? 0,
      maxClaims: maxC,
      claimedCount: claimed,
      remainingClaims: remaining,
      status: (j['status'] ?? 'closed').toString(),
      solidColor: (j['solidColor'] ?? '#E63900').toString(),
      createdAtMs: (j['createdAtMs'] as num?)?.toInt() ?? 0,
      closedAtMs: (j['closedAtMs'] as num?)?.toInt(),
    );
  }
}
