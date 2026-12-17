import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../admin_messenger.dart';
import '../models/promotional_offer.dart';
import '../store/admin_store.dart';
import '../widgets/admin_page_header.dart';
import '../widgets/offer_editor_sheet.dart';
import '../widgets/stagger_entrance.dart';

class OffersScreen extends StatefulWidget {
  const OffersScreen({super.key});

  @override
  State<OffersScreen> createState() => _OffersScreenState();
}

class _OffersScreenState extends State<OffersScreen> {
  Timer? _tickTimer;
  Timer? _pollTimer;
  int _nowMs = DateTime.now().millisecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(context.read<AdminStore>().refreshOffers());
    });
    _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _nowMs = DateTime.now().millisecondsSinceEpoch);
    });
    _pollTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (mounted) unawaited(context.read<AdminStore>().refreshOffers(silent: true));
    });
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _pollTimer?.cancel();
    super.dispose();
  }

  String _formatCountdown(Duration d) {
    if (d <= Duration.zero) return '00:00:00';
    final days = d.inDays;
    final hours = d.inHours % 24;
    final mins = d.inMinutes % 60;
    final secs = d.inSeconds % 60;
    final hh = hours.toString().padLeft(2, '0');
    final mm = mins.toString().padLeft(2, '0');
    final ss = secs.toString().padLeft(2, '0');
    return days > 0 ? '${days}d $hh:$mm:$ss' : '$hh:$mm:$ss';
  }

  Future<void> _closeOffer(AdminStore store, PromotionalOffer offer) async {
    try {
      await store.closeOffer(offer.id);
      adminShowSnack('Ofa "${offer.title}" imefungwa.');
    } catch (e) {
      adminShowSnack(adminFormatError(e));
    }
  }

  Future<void> _deleteOffer(AdminStore store, PromotionalOffer offer) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Futa Ofa?'),
        content: Text('Unataka kufuta ofa "${offer.title}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Ghairi'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Futa'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await store.deleteOffer(offer.id);
      adminShowSnack('Ofa imefutwa.');
    } catch (e) {
      adminShowSnack(adminFormatError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AdminStore>();
    final offers = store.offers;
    final serverSkew = store.offersServerClockOffsetMs;
    final adjustedNowMs = _nowMs + serverSkew;

    final activeOffers = offers.where((o) => o.isActive && o.expiresAtMs > adjustedNowMs).toList();
    final pastOffers = offers.where((o) => !activeOffers.contains(o)).toList();

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggerEntrance(
            index: 0,
            child: AdminPageHeader(
              title: 'Ofa Maalum',
              subtitle:
                  'Tengeneza ofa za bure au punguzo kwa watumiaji wa bure & walioisha muda pekee',
              icon: Icons.local_offer_rounded,
              actions: [
                OutlinedButton.icon(
                  onPressed: store.loadingOffers ? null : () => store.refreshOffers(),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh'),
                ),
                FilledButton.icon(
                  onPressed: () async {
                    final created = await showOfferEditorSheet(context);
                    if (created == true && context.mounted) {
                      adminShowSnack('Ofa mpya imeanza na inaonekana kwa watumiaji!');
                    }
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Unda Ofa'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: store.loadingOffers && offers.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : offers.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.local_offer_outlined,
                              size: 48,
                              color: Colors.white.withValues(alpha: 0.25),
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'Hakuna ofa bado',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: Colors.white70,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Bonyeza "Unda Ofa" kutuma ofa ya bure au punguzo la bei.',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.white.withValues(alpha: 0.45),
                              ),
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () => store.refreshOffers(),
                        child: ListView(
                          padding: const EdgeInsets.only(bottom: 100),
                          children: [
                            if (activeOffers.isNotEmpty) ...[
                              const Text(
                                'OFA INAYOENDELEA SASA (LIVE)',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.0,
                                  color: Color(0xFF4ADE80),
                                ),
                              ),
                              const SizedBox(height: 10),
                              for (final offer in activeOffers)
                                _ActiveOfferAdminCard(
                                  offer: offer,
                                  countdownText: _formatCountdown(
                                    offer.remainingTimeAt(adjustedNowMs),
                                  ),
                                  onClose: () => _closeOffer(store, offer),
                                  onDelete: () => _deleteOffer(store, offer),
                                ),
                              const SizedBox(height: 20),
                            ],
                            if (pastOffers.isNotEmpty) ...[
                              Text(
                                'HISTORIA YA OFA (${pastOffers.length})',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 1.0,
                                  color: Colors.white.withValues(alpha: 0.5),
                                ),
                              ),
                              const SizedBox(height: 10),
                              for (final offer in pastOffers)
                                _PastOfferTile(
                                  offer: offer,
                                  onDelete: () => _deleteOffer(store, offer),
                                ),
                            ],
                          ],
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}

class _ActiveOfferAdminCard extends StatelessWidget {
  const _ActiveOfferAdminCard({
    required this.offer,
    required this.countdownText,
    required this.onClose,
    required this.onDelete,
  });

  final PromotionalOffer offer;
  final String countdownText;
  final VoidCallback onClose;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: offer.color,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      offer.isFree ? 'LIVE · BURE KABISA' : 'LIVE · PUNGUZO',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        letterSpacing: 0.7,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.timer_outlined, size: 14, color: Colors.white),
                    const SizedBox(width: 5),
                    Text(
                      countdownText,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            offer.title,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              letterSpacing: -0.3,
            ),
          ),
          if (offer.subtitle.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              offer.subtitle,
              style: TextStyle(
                fontSize: 13,
                color: Colors.white.withValues(alpha: 0.88),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _statPill(
                offer.isFree ? 'Bei: BURE' : 'Bei: ${formatTzs(offer.discountPriceTzs)}',
              ),
              _statPill('Kifurushi: ${offer.grantDurationLabel}'),
              _statPill('Zimebaki: ${offer.remainingClaims} / ${offer.maxClaims}'),
            ],
          ),
          const SizedBox(height: 14),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: offer.claimProgress,
              minHeight: 8,
              backgroundColor: Colors.white.withValues(alpha: 0.22),
              valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Text(
                'Wamechukua: ${offer.claimedCount}',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white.withValues(alpha: 0.9),
                ),
              ),
              const Spacer(),
              Text(
                'Zimebaki: ${offer.remainingClaims}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: offer.color,
                ),
                onPressed: onClose,
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text(
                  'Funga Ofa',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.45)),
                ),
                onPressed: onDelete,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Futa'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _statPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

class _PastOfferTile extends StatelessWidget {
  const _PastOfferTile({required this.offer, required this.onDelete});

  final PromotionalOffer offer;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final statusLabel = offer.claimedCount >= offer.maxClaims
        ? 'IMEJAA'
        : offer.status == 'expired'
            ? 'IMEISHA MUDA'
            : 'IMEFUNGWA';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          Container(
            width: 12,
            height: 44,
            decoration: BoxDecoration(
              color: offer.color,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  offer.title,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${offer.isFree ? 'Bure' : formatTzs(offer.discountPriceTzs)} · ${offer.grantDurationLabel} · Waliochukua: ${offer.claimedCount}/${offer.maxClaims}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.white.withValues(alpha: 0.58),
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              statusLabel,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: Colors.white70,
              ),
            ),
          ),
          IconButton(
            onPressed: onDelete,
            icon: Icon(
              Icons.delete_outline,
              size: 19,
              color: Colors.white.withValues(alpha: 0.45),
            ),
          ),
        ],
      ),
    );
  }
}
