import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supasoka/config/api.dart';
import 'package:supasoka/models/promotional_offer.dart';
import 'package:supasoka/services/promotional_offer_service.dart';
import 'package:supasoka/services/push_notification_service.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/services/user_identity.dart';
import 'package:supasoka/theme/app_typography.dart';

/// Displays the live single-solid-color promotional offer popup with smooth
/// spring entrance animation and real-time remaining slots & countdown.
Future<void> showPromotionalOfferPopup(
  BuildContext context, {
  required ActiveOfferSnapshot initialSnapshot,
}) {
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Ofa Maalum',
    barrierColor: Colors.black.withValues(alpha: 0.72),
    transitionDuration: const Duration(milliseconds: 340),
    pageBuilder: (dialogCtx, _, _) {
      return PromotionalOfferDialog(initialSnapshot: initialSnapshot);
    },
    transitionBuilder: (ctx, animation, secondary, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutBack,
        reverseCurve: Curves.easeInCubic,
      );
      return BackdropFilter(
        filter: ui.ImageFilter.blur(
          sigmaX: 8 * animation.value,
          sigmaY: 8 * animation.value,
        ),
        child: FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.88, end: 1.0).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}

class PromotionalOfferDialog extends StatefulWidget {
  const PromotionalOfferDialog({
    super.key,
    required this.initialSnapshot,
    this.enableLivePolling = true,
  });

  final ActiveOfferSnapshot initialSnapshot;
  final bool enableLivePolling;

  @override
  State<PromotionalOfferDialog> createState() => _PromotionalOfferDialogState();
}

class _PromotionalOfferDialogState extends State<PromotionalOfferDialog>
    with SingleTickerProviderStateMixin {
  late PromotionalOffer _offer;
  late int _clockOffsetMs;
  late int _nowMs;

  late final AnimationController _pulseCtrl;
  Timer? _countdownTimer;
  Timer? _livePollTimer;
  Timer? _paymentPollTimer;

  final _phoneCtrl = TextEditingController();
  bool _showPhoneForm = false;
  bool _busy = false;
  bool _claimedSuccess = false;
  bool _offerClosedLive = false;
  String? _statusMessage;
  String? _errorMessage;
  String? _pendingOrderId;
  int? _unlockedUntilMs;

  @override
  void initState() {
    super.initState();
    _offer = widget.initialSnapshot.offer!;
    _clockOffsetMs = widget.initialSnapshot.clockOffsetMs;
    _nowMs = DateTime.now().millisecondsSinceEpoch;

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat(reverse: true);

    unawaited(_prefillSavedPhone());

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      final remaining = _offer.remainingAt(now + _clockOffsetMs);
      setState(() {
        _nowMs = now;
        if (remaining <= Duration.zero && !_claimedSuccess) {
          _offerClosedLive = true;
        }
      });
    });

    if (widget.enableLivePolling) {
      _livePollTimer = Timer.periodic(const Duration(seconds: 4), (_) {
        if (!mounted || _claimedSuccess) return;
        unawaited(_pollOfferLiveState());
      });
    }
  }

  Future<void> _prefillSavedPhone() async {
    final saved = await UserIdentity.getSavedPhoneNumber();
    if (mounted && saved != null && saved.isNotEmpty && _phoneCtrl.text.isEmpty) {
      _phoneCtrl.text = saved;
    }
  }

  Future<void> _pollOfferLiveState() async {
    final snap = await PromotionalOfferService.fetchActiveOffer();
    if (!mounted || _claimedSuccess) return;
    if (snap == null) return;

    final updated = snap.offer;
    setState(() {
      _clockOffsetMs = snap.clockOffsetMs;
      if (updated != null && updated.id == _offer.id) {
        _offer = updated;
        if (!updated.isOpen) _offerClosedLive = true;
      } else if (!snap.eligible &&
          (snap.reason == 'NO_ACTIVE_OFFER' || snap.reason == 'ALREADY_CLAIMED')) {
        _offerClosedLive = true;
      }
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _livePollTimer?.cancel();
    _paymentPollTimer?.cancel();
    _pulseCtrl.dispose();
    _phoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _onClaimFree() async {
    if (_busy || _offerClosedLive) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = 'Inakuandalia ofa yako...';
    });
    try {
      final result = await PromotionalOfferService.claimFreeOffer(_offer.id);
      if (result.premiumUntilMs > 0) {
        await SubscriptionStore.setPremiumUntilMs(result.premiumUntilMs);
        unawaited(PushNotificationService.syncAudienceTopics(isPremium: true));
      }
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      setState(() {
        _offer = result.offer;
        _unlockedUntilMs = result.premiumUntilMs;
        _claimedSuccess = true;
        _busy = false;
        _statusMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '').trim();
      setState(() {
        _busy = false;
        _statusMessage = null;
        _errorMessage = msg.isEmpty ? 'Imeshindwa kuchukua ofa.' : msg;
      });
      unawaited(_pollOfferLiveState());
    }
  }

  Future<void> _onStartDiscountPayment() async {
    if (_busy || _offerClosedLive) return;
    if (!_showPhoneForm) {
      HapticFeedback.selectionClick();
      setState(() {
        _showPhoneForm = true;
        _errorMessage = null;
      });
      return;
    }

    final phone = _phoneCtrl.text.trim();
    if (phone.length < 9) {
      setState(() {
        _errorMessage = 'Weka nambari sahihi ya simu (mf. 0712345678).';
      });
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _errorMessage = null;
      _statusMessage = 'Inatuma ombi la PIN kwenye simu yako...';
    });

    try {
      final start = await PromotionalOfferService.startDiscountCheckout(
        offerId: _offer.id,
        phone: phone,
        forceNew: _pendingOrderId != null,
      );
      if (!mounted) return;
      _pendingOrderId = start.orderId;
      setState(() {
        _statusMessage =
            'Ombi la PIN limetumwa! Weka PIN kwenye simu yako kuthibitisha ${formatOfferTzs(_offer.discountPriceTzs)}.';
      });
      _startPaymentStatusPoll(start.orderId);
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString().replaceFirst('Exception: ', '').trim();
      setState(() {
        _busy = false;
        _statusMessage = null;
        _errorMessage = msg.isEmpty ? 'Ombi la malipo halijakubaliwa.' : msg;
      });
    }
  }

  void _startPaymentStatusPoll(String orderId) {
    _paymentPollTimer?.cancel();
    var ticks = 0;
    _paymentPollTimer = Timer.periodic(const Duration(seconds: 3), (t) async {
      ticks++;
      if (!mounted || _claimedSuccess) {
        t.cancel();
        return;
      }
      if (ticks > 45) {
        t.cancel();
        if (mounted) {
          setState(() {
            _busy = false;
            _statusMessage = null;
            _errorMessage =
                'Muda wa kuthibitisha PIN umeisha. Kama hukupata PIN, bonyeza kujaribu tena.';
          });
        }
        return;
      }
      try {
        final statusMap = await paymentsApi.checkPaymentStatus(orderId);
        if (!mounted) return;
        final ps = (statusMap['status'] ?? statusMap['paymentStatus'] ?? '')
            .toString()
            .toUpperCase();
        final paid = statusMap['paid'] == true ||
            statusMap['completed'] == true ||
            ps == 'COMPLETED' ||
            ps == 'PAID' ||
            ps == 'SUCCESS';
        final failed = ps == 'FAILED' ||
            ps == 'CANCELLED' ||
            ps == 'REJECTED' ||
            ps == 'EXPIRED';

        if (paid) {
          t.cancel();
          final untilMs =
              (statusMap['premiumUntilMs'] as num?)?.toInt() ?? 0;
          if (untilMs > 0) {
            await SubscriptionStore.setPremiumUntilMs(untilMs);
          } else {
            await SubscriptionStore.syncPremiumFromBackend(force: true);
          }
          unawaited(PushNotificationService.syncAudienceTopics(isPremium: true));
          if (!mounted) return;
          HapticFeedback.heavyImpact();
          setState(() {
            _unlockedUntilMs = untilMs > 0
                ? untilMs
                : SubscriptionStore.premiumUntilNotifier.value
                    ?.millisecondsSinceEpoch;
            _claimedSuccess = true;
            _busy = false;
            _statusMessage = null;
            _errorMessage = null;
          });
        } else if (failed) {
          t.cancel();
          if (!mounted) return;
          setState(() {
            _busy = false;
            _statusMessage = null;
            _errorMessage = 'Malipo hayakukamilika. Jaribu tena.';
          });
        }
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final solid = _offer.color;
    final remainingDur = _offer.remainingAt(_nowMs + _clockOffsetMs);
    final isExpired = remainingDur <= Duration.zero;
    final closed = _offerClosedLive || isExpired || !_offer.isOpen;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            24,
            20,
            24 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Material(
            color: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: solid,
                borderRadius: BorderRadius.circular(28),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.48),
                    blurRadius: 36,
                    offset: const Offset(0, 18),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 18, 22, 22),
                  child: _claimedSuccess
                      ? _buildSuccessBody(solid)
                      : _buildOfferBody(solid, remainingDur, closed),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOfferBody(Color solid, Duration remainingDur, bool closed) {
    final pct = _offer.discountPercent;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top Bar: Live pill + Close button
        Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FadeTransition(
                    opacity: Tween<double>(begin: 0.35, end: 1.0)
                        .animate(_pulseCtrl),
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    closed
                        ? 'OFA IMEKWISHA'
                        : _offer.isFree
                            ? 'OFA MAALUM · BURE'
                            : pct != null
                                ? 'PUNGUZO LA $pct% · LIVE'
                                : 'OFA YA PUNGUZO · LIVE',
                    style: inter(10.5, weight: FontWeight.w900).copyWith(
                      color: Colors.white,
                      letterSpacing: 0.7,
                    ),
                  ),
                ],
              ),
            ),
            const Spacer(),
            Material(
              color: Colors.white.withValues(alpha: 0.14),
              shape: const CircleBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.of(context).pop(),
                child: const SizedBox(
                  width: 34,
                  height: 34,
                  child: Icon(Ionicons.close, color: Colors.white, size: 18),
                ),
              ),
            ),
          ],
        ),

        const SizedBox(height: 20),

        // Title & Subtitle
        Text(
          _offer.title,
          style: inter(24, weight: FontWeight.w900).copyWith(
            color: Colors.white,
            letterSpacing: -0.6,
            height: 1.12,
          ),
        ),
        if (_offer.subtitle.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            _offer.subtitle,
            style: inter(13.5, weight: FontWeight.w500).copyWith(
              color: Colors.white.withValues(alpha: 0.88),
              height: 1.35,
            ),
          ),
        ],

        const SizedBox(height: 18),

        // Value Highlight Card (Single-solid translucent surface)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(13),
                ),
                alignment: Alignment.center,
                child: Icon(
                  _offer.isFree ? Ionicons.gift_outline : Ionicons.pricetag_outline,
                  color: Colors.white,
                  size: 22,
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 2,
                      children: [
                        Text(
                          _offer.isFree
                              ? 'BURE KABISA'
                              : formatOfferTzs(_offer.discountPriceTzs),
                          style: inter(19, weight: FontWeight.w900).copyWith(
                            color: Colors.white,
                            letterSpacing: -0.3,
                          ),
                        ),
                        if (_offer.isDiscount &&
                            _offer.originalPriceTzs > _offer.discountPriceTzs)
                          Text(
                            formatOfferTzs(_offer.originalPriceTzs),
                            style: inter(12.5, weight: FontWeight.w600).copyWith(
                              color: Colors.white.withValues(alpha: 0.65),
                              decoration: TextDecoration.lineThrough,
                              decorationColor:
                                  Colors.white.withValues(alpha: 0.7),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Kifurushi cha ${_offer.grantDurationLabel} · Chaneli Zote',
                      style: inter(12.2, weight: FontWeight.w600).copyWith(
                        color: Colors.white.withValues(alpha: 0.88),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 16),

        // Live Countdown Timer Section
        Text(
          'OFA INAISHA BAADA YA',
          textAlign: TextAlign.center,
          style: inter(10.5, weight: FontWeight.w800).copyWith(
            color: Colors.white.withValues(alpha: 0.78),
            letterSpacing: 1.2,
          ),
        ),
        const SizedBox(height: 9),
        _LiveCountdownRow(duration: remainingDur),

        const SizedBox(height: 16),

        // Live Remaining Offers Counter + Smooth Animated Bar
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Icon(
                    Ionicons.people_outline,
                    size: 15,
                    color: Colors.white.withValues(alpha: 0.9),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      closed
                          ? 'Ofa zote zimechukuliwa'
                          : 'Ofa zilizobaki',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: inter(12.2, weight: FontWeight.w700).copyWith(
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 260),
                    child: Text(
                      '${_offer.remainingClaims} / ${_offer.maxClaims}',
                      key: ValueKey<int>(_offer.remainingClaims),
                      style: inter(13.5, weight: FontWeight.w900).copyWith(
                        color: Colors.white,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: TweenAnimationBuilder<double>(
                  tween: Tween<double>(end: _offer.remainingRatio),
                  duration: const Duration(milliseconds: 450),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, _) {
                    return LinearProgressIndicator(
                      value: closed ? 0.0 : value,
                      minHeight: 7,
                      backgroundColor: Colors.white.withValues(alpha: 0.2),
                      valueColor:
                          const AlwaysStoppedAnimation<Color>(Colors.white),
                    );
                  },
                ),
              ),
            ],
          ),
        ),

        // Inline Phone Field for Discount Checkout
        if (_offer.isDiscount && _showPhoneForm && !closed) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.35),
              ),
            ),
            child: TextField(
              controller: _phoneCtrl,
              enabled: !_busy,
              keyboardType: TextInputType.phone,
              style: inter(15, weight: FontWeight.w700)
                  .copyWith(color: Colors.white),
              cursorColor: Colors.white,
              decoration: InputDecoration(
                border: InputBorder.none,
                icon: const Icon(
                  Ionicons.call_outline,
                  color: Colors.white,
                  size: 19,
                ),
                hintText: 'Nambari ya simu (mf. 0712345678)',
                hintStyle: inter(13.5, weight: FontWeight.w500).copyWith(
                  color: Colors.white.withValues(alpha: 0.65),
                ),
              ),
            ),
          ),
        ],

        if (_statusMessage != null) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              const SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _statusMessage!,
                  style: inter(12.2, weight: FontWeight.w600).copyWith(
                    color: Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              ),
            ],
          ),
        ],

        if (_errorMessage != null) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _errorMessage!,
              style: inter(12.2, weight: FontWeight.w600).copyWith(
                color: Colors.white,
              ),
            ),
          ),
        ],

        const SizedBox(height: 18),

        // Pure White High-Contrast Solid CTA Button
        SizedBox(
          height: 52,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: solid,
              disabledBackgroundColor: Colors.white.withValues(alpha: 0.35),
              disabledForegroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: closed || _busy
                ? null
                : _offer.isFree
                    ? _onClaimFree
                    : _onStartDiscountPayment,
            child: _busy
                ? SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.6,
                      color: solid,
                    ),
                  )
                : Text(
                    closed
                        ? 'Ofa Imefungwa'
                        : _offer.isFree
                            ? 'Chukua Ofa Bure Sasa'
                            : _showPhoneForm
                                ? 'Lipa ${formatOfferTzs(_offer.discountPriceTzs)} Sasa'
                                : 'Pata Punguzo (${formatOfferTzs(_offer.discountPriceTzs)})',
                    style: inter(15, weight: FontWeight.w900).copyWith(
                      letterSpacing: -0.2,
                    ),
                  ),
          ),
        ),

        const SizedBox(height: 6),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(
            'Baadaye',
            style: inter(13, weight: FontWeight.w700).copyWith(
              color: Colors.white.withValues(alpha: 0.78),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSuccessBody(Color solid) {
    final expiryText = _unlockedUntilMs != null
        ? 'Kifurushi chako cha ${_offer.grantDurationLabel} kimewashwa kikamilifu.'
        : 'Chaneli zote za Supasoka zimefunguliwa sasa!';

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 10),
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: 0.18),
          ),
          alignment: Alignment.center,
          child: const Icon(
            Ionicons.checkmark_circle,
            color: Colors.white,
            size: 46,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Hongera! Umepata Ofa',
          textAlign: TextAlign.center,
          style: inter(23, weight: FontWeight.w900).copyWith(
            color: Colors.white,
            letterSpacing: -0.4,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          expiryText,
          textAlign: TextAlign.center,
          style: inter(14, weight: FontWeight.w500).copyWith(
            color: Colors.white.withValues(alpha: 0.9),
            height: 1.4,
          ),
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: solid,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: Text(
              'Anza Kutazama Sasa',
              style: inter(15, weight: FontWeight.w900),
            ),
          ),
        ),
      ],
    );
  }
}

class _LiveCountdownRow extends StatelessWidget {
  const _LiveCountdownRow({required this.duration});

  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final safe = duration.isNegative ? Duration.zero : duration;
    final days = safe.inDays;
    final hours = safe.inHours % 24;
    final mins = safe.inMinutes % 60;
    final secs = safe.inSeconds % 60;

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (days > 0) ...[
            _TimeTile(value: days.toString().padLeft(2, '0'), label: 'SIKU'),
            _colon(),
          ],
          _TimeTile(value: hours.toString().padLeft(2, '0'), label: 'SAA'),
          _colon(),
          _TimeTile(value: mins.toString().padLeft(2, '0'), label: 'DAK'),
          _colon(),
          _TimeTile(value: secs.toString().padLeft(2, '0'), label: 'SEK'),
        ],
      ),
    );
  }

  Widget _colon() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Text(
        ':',
        style: inter(20, weight: FontWeight.w900).copyWith(
          color: Colors.white.withValues(alpha: 0.65),
        ),
      ),
    );
  }
}

class _TimeTile extends StatelessWidget {
  const _TimeTile({required this.value, required this.label});

  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 60,
      padding: const EdgeInsets.symmetric(vertical: 9),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: inter(21, weight: FontWeight.w900).copyWith(
              color: Colors.white,
              height: 1.05,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: inter(9, weight: FontWeight.w800).copyWith(
              color: Colors.white.withValues(alpha: 0.72),
              letterSpacing: 0.8,
            ),
          ),
        ],
      ),
    );
  }
}
