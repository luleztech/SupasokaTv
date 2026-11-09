/// One payment attempt as returned by `GET /api/v1/admin/payments`.
class PaymentTxn {
  const PaymentTxn({
    required this.orderId,
    required this.status,
    required this.amountTzs,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.providerReference,
    this.publicId,
    this.userName,
    this.phone,
    this.userNumber,
    this.planId,
    this.planLabel,
    this.provider,
    this.providerStatus,
    this.unlocked = false,
    this.needsAttention = false,
    this.activatedAtMs,
    this.premiumGrantedUntilMs,
    this.userPremiumUntilMs,
    this.approvedByAdmin = false,
  });

  /// SonicPesa order / transaction id.
  final String orderId;
  final String? providerReference;
  final String? publicId;
  final String? userName;
  final String? phone;
  final String? userNumber;
  final String? planId;
  final String? planLabel;
  final int amountTzs;
  final String? provider;
  final String status;
  final String? providerStatus;
  final bool unlocked;
  final bool needsAttention;
  final int? activatedAtMs;
  final int? premiumGrantedUntilMs;
  final int? userPremiumUntilMs;
  final bool approvedByAdmin;
  final int createdAtMs;
  final int updatedAtMs;

  /// Normalised bucket used for colours and filters.
  PaymentTxnState get state {
    if (unlocked) return PaymentTxnState.paid;
    final s = status.toUpperCase();
    if (s == 'COMPLETED') return PaymentTxnState.paidNotUnlocked;
    if (const {'FAILED', 'CANCELLED', 'EXPIRED', 'REJECTED', 'ERROR'}.contains(s)) {
      return PaymentTxnState.failed;
    }
    return PaymentTxnState.pending;
  }

  /// Best phone to show: the number used to pay, else the registered one.
  String get displayPhone {
    final p = (phone ?? '').trim();
    if (p.isNotEmpty) return p;
    return (userNumber ?? '').trim();
  }

  String get displayName {
    final n = (userName ?? '').trim();
    if (n.isNotEmpty) return n;
    return 'Bila jina';
  }

  factory PaymentTxn.fromJson(Map<String, dynamic> j) {
    int? i(dynamic v) {
      if (v == null) return null;
      if (v is num) return v.toInt();
      return int.tryParse('$v');
    }

    String? s(dynamic v) {
      final t = (v ?? '').toString().trim();
      return t.isEmpty ? null : t;
    }

    return PaymentTxn(
      orderId: s(j['orderId']) ?? '',
      providerReference: s(j['providerReference']),
      publicId: s(j['publicId']),
      userName: s(j['userName']),
      phone: s(j['phone']),
      userNumber: s(j['userNumber']),
      planId: s(j['planId']),
      planLabel: s(j['planLabel']),
      amountTzs: i(j['amountTzs']) ?? 0,
      provider: s(j['provider']),
      status: s(j['status']) ?? 'PENDING',
      providerStatus: s(j['providerStatus']),
      unlocked: j['unlocked'] == true,
      needsAttention: j['needsAttention'] == true,
      activatedAtMs: i(j['activatedAtMs']),
      premiumGrantedUntilMs: i(j['premiumGrantedUntilMs']),
      userPremiumUntilMs: i(j['userPremiumUntilMs']),
      approvedByAdmin: j['approvedByAdmin'] == true,
      createdAtMs: i(j['createdAtMs']) ?? 0,
      updatedAtMs: i(j['updatedAtMs']) ?? 0,
    );
  }
}

enum PaymentTxnState { paid, paidNotUnlocked, pending, failed }

class PaymentsSummary {
  const PaymentsSummary({
    this.total = 0,
    this.paid = 0,
    this.pending = 0,
    this.failed = 0,
    this.attention = 0,
    this.collectedTzs = 0,
    this.todayTzs = 0,
    this.todayCount = 0,
    this.weekTzs = 0,
    this.monthTzs = 0,
  });

  final int total;
  final int paid;
  final int pending;
  final int failed;
  final int attention;
  final int collectedTzs;
  final int todayTzs;
  final int todayCount;
  final int weekTzs;
  final int monthTzs;

  factory PaymentsSummary.fromJson(Map<String, dynamic> j) {
    int n(String k) {
      final v = j[k];
      if (v is num) return v.toInt();
      return int.tryParse('${v ?? 0}') ?? 0;
    }

    return PaymentsSummary(
      total: n('total'),
      paid: n('paid'),
      pending: n('pending'),
      failed: n('failed'),
      attention: n('attention'),
      collectedTzs: n('collectedTzs'),
      todayTzs: n('todayTzs'),
      todayCount: n('todayCount'),
      weekTzs: n('weekTzs'),
      monthTzs: n('monthTzs'),
    );
  }
}
