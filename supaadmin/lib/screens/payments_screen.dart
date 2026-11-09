import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/payment_txn.dart';
import '../store/admin_store.dart';
import '../widgets/admin_page_header.dart';
import '../widgets/stagger_entrance.dart';

const _kGreen = Color(0xFF2ECC71);
const _kAmber = Color(0xFFFFB020);
const _kRed = Color(0xFFFF5A5F);
const _kBlue = Color(0xFF4DA3FF);

String formatTzs(int v) {
  final s = v.abs().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return '${v < 0 ? '-' : ''}$b';
}

String _two(int n) => n.toString().padLeft(2, '0');

String formatDateTime(int ms) {
  if (ms <= 0) return '—';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_two(d.day)}.${_two(d.month)}.${d.year}  ${_two(d.hour)}:${_two(d.minute)}';
}

String timeAgo(int ms) {
  if (ms <= 0) return '';
  final diff = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
  if (diff.inSeconds < 45) return 'sasa hivi';
  if (diff.inMinutes < 60) return 'dakika ${diff.inMinutes} zilizopita';
  if (diff.inHours < 24) return 'saa ${diff.inHours} zilizopita';
  if (diff.inDays < 30) return 'siku ${diff.inDays} zilizopita';
  return formatDateTime(ms);
}

class PaymentsScreen extends StatefulWidget {
  const PaymentsScreen({super.key});

  @override
  State<PaymentsScreen> createState() => _PaymentsScreenState();
}

class _PaymentsScreenState extends State<PaymentsScreen> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  Timer? _poll;

  static const _filters = <(String, String, IconData)>[
    ('all', 'Zote', Icons.all_inclusive_rounded),
    ('paid', 'Zimelipwa', Icons.check_circle_outline_rounded),
    ('attention', 'Thibitisha', Icons.priority_high_rounded),
    ('pending', 'Zinasubiri', Icons.hourglass_bottom_rounded),
    ('failed', 'Zimeshindwa', Icons.cancel_outlined),
  ];

  @override
  void initState() {
    super.initState();
    final store = context.read<AdminStore>();
    _searchCtrl.text = store.paymentsQuery;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) store.refreshPayments();
    });
    // Live: new orders and gateway confirmations appear without pulling.
    _poll = Timer.periodic(const Duration(seconds: 20), (_) {
      if (!mounted) return;
      final s = context.read<AdminStore>();
      if (!s.loadingPayments) s.refreshPayments();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _poll?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 420), () {
      if (mounted) context.read<AdminStore>().refreshPayments(query: v);
    });
  }

  void _toast(String msg, {bool ok = true}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: ok ? const Color(0xFF14532D) : const Color(0xFF7F1D1D),
          content: Text(msg, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        ),
      );
  }

  Future<void> _copy(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    _toast('$label imenakiliwa');
  }

  Future<void> _approve(AdminStore store, PaymentTxn p) async {
    final noteCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Thibitisha malipo?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${p.displayName} (${p.publicId ?? '—'}) atapandishwa daraja '
              '${p.planLabel != null ? 'kwa kifurushi cha ${p.planLabel}' : ''} '
              'na kufunguliwa channel zote.',
              style: const TextStyle(height: 1.4),
            ),
            const SizedBox(height: 10),
            Text(
              'TZS ${formatTzs(p.amountTzs)} · ${p.displayPhone}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            const SizedBox(height: 4),
            SelectableText(
              'Order: ${p.orderId}',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 12),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: noteCtrl,
              maxLength: 80,
              decoration: const InputDecoration(
                isDense: true,
                labelText: 'Maelezo (hiari)',
                hintText: 'mf. nimeona pesa kwenye SonicPesa',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ghairi')),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: _kGreen, foregroundColor: Colors.black),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.verified_rounded),
            label: const Text('Thibitisha na upandishe'),
          ),
        ],
      ),
    );
    final note = noteCtrl.text.trim();
    noteCtrl.dispose();
    if (ok != true) return;
    final r = await store.approvePayment(p.orderId, note: note);
    _toast(r.message, ok: r.ok);
  }

  Future<void> _reject(AdminStore store, PaymentTxn p) async {
    final reasonCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Kataa muamala?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Muamala huu utawekwa kama haukulipwa. Mteja hatafunguliwa.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.75), height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              maxLength: 80,
              decoration: const InputDecoration(isDense: true, labelText: 'Sababu (hiari)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ghairi')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _kRed, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Kataa'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (ok != true) return;
    final r = await store.rejectPayment(p.orderId, reason: reason);
    _toast(r.message, ok: r.ok);
  }

  Future<void> _recheck(AdminStore store, PaymentTxn p) async {
    final r = await store.recheckPayment(p.orderId);
    _toast(r.message, ok: r.ok);
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AdminStore>();
    final cs = Theme.of(context).colorScheme;
    final s = store.paymentsSummary;
    final list = store.payments;

    return RefreshIndicator(
      onRefresh: () => store.refreshPayments(),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            sliver: SliverList(
              delegate: SliverChildListDelegate([
                StaggerEntrance(
                  index: 0,
                  child: AdminPageHeader(
                    title: 'Miamala',
                    subtitle: 'Kila malipo ya watumiaji — SonicPesa ID, hali, jina na namba. '
                        'Thibitisha ili kumpandisha mteja.',
                    icon: Icons.receipt_long_rounded,
                    actions: [
                      OutlinedButton.icon(
                        onPressed: store.loadingPayments ? null : () => store.refreshPayments(),
                        icon: store.loadingPayments
                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.refresh_rounded, size: 18),
                        label: const Text('Onyesha upya'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                StaggerEntrance(index: 1, child: _SummaryStrip(summary: s)),
                if (s.attention > 0 && store.paymentsFilter != 'attention') ...[
                  const SizedBox(height: 12),
                  _AttentionBanner(
                    count: s.attention,
                    onTap: () => store.refreshPayments(filter: 'attention'),
                  ),
                ],
                const SizedBox(height: 14),
                TextField(
                  controller: _searchCtrl,
                  onChanged: _onSearch,
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Tafuta Order ID, jina, User-ID au namba…',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.35)),
                    prefixIcon: Icon(Icons.search_rounded, color: cs.primary.withValues(alpha: 0.9)),
                    suffixIcon: _searchCtrl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _searchCtrl.clear();
                              store.refreshPayments(query: '');
                              setState(() {});
                            },
                          ),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 40,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _filters.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 8),
                    itemBuilder: (context, i) {
                      final f = _filters[i];
                      final selected = store.paymentsFilter == f.$1;
                      final badge = f.$1 == 'attention' && s.attention > 0 ? ' (${s.attention})' : '';
                      final accent = f.$1 == 'attention'
                          ? _kAmber
                          : f.$1 == 'failed'
                              ? _kRed
                              : f.$1 == 'paid'
                                  ? _kGreen
                                  : null;
                      return FilterChip(
                        avatar: Icon(f.$3, size: 16, color: selected ? Colors.white : (accent ?? Colors.white70)),
                        label: Text('${f.$2}$badge'),
                        selected: selected,
                        onSelected: (_) => store.refreshPayments(filter: f.$1),
                        selectedColor: (accent ?? cs.primary).withValues(alpha: 0.3),
                        checkmarkColor: Colors.white,
                        showCheckmark: false,
                        labelStyle: TextStyle(
                          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                          fontSize: 12.5,
                          color: selected ? Colors.white : Colors.white70,
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                if (store.paymentsError != null)
                  _ErrorBox(message: store.paymentsError!, onRetry: () => store.refreshPayments()),
              ]),
            ),
          ),
          if (list.isEmpty && !store.loadingPayments && store.paymentsError == null)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.inbox_rounded, size: 54, color: Colors.white.withValues(alpha: 0.25)),
                      const SizedBox(height: 10),
                      Text(
                        'Hakuna miamala kwenye kichujio hiki.',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.55)),
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
              sliver: SliverList.separated(
                itemCount: list.length + 1,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, i) {
                  if (i == list.length) {
                    if (store.paymentsHasMore) {
                      return Center(
                        child: TextButton.icon(
                          onPressed: store.loadingPayments ? null : () => store.refreshPayments(append: true),
                          icon: const Icon(Icons.expand_more_rounded),
                          label: Text('Pakia zaidi (${list.length}/${store.paymentsTotal})'),
                        ),
                      );
                    }
                    return list.isEmpty
                        ? const SizedBox.shrink()
                        : Center(
                            child: Text(
                              'Jumla: ${store.paymentsTotal}',
                              style: TextStyle(color: Colors.white.withValues(alpha: 0.35), fontSize: 12),
                            ),
                          );
                  }
                  final p = list[i];
                  return _TxnCard(
                    key: ValueKey(p.orderId),
                    txn: p,
                    busy: store.isPaymentBusy(p.orderId),
                    onCopy: _copy,
                    onApprove: () => _approve(store, p),
                    onReject: () => _reject(store, p),
                    onRecheck: () => _recheck(store, p),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}

// ───────────────────────── summary ─────────────────────────

class _SummaryStrip extends StatelessWidget {
  const _SummaryStrip({required this.summary});
  final PaymentsSummary summary;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [cs.primary.withValues(alpha: 0.32), const Color(0xFF12151c)],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'MAPATO YA LEO',
                      style: TextStyle(
                        fontSize: 11,
                        letterSpacing: 1.1,
                        fontWeight: FontWeight.w700,
                        color: Colors.white.withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        'TZS ${formatTzs(summary.todayTzs)}',
                        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: -0.5),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Malipo ${summary.todayCount} leo',
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _mini('Wiki', summary.weekTzs),
                  const SizedBox(height: 8),
                  _mini('Mwezi', summary.monthTzs),
                  const SizedBox(height: 8),
                  _mini('Jumla', summary.collectedTzs),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: _countTile('Zimelipwa', summary.paid, _kGreen, Icons.check_circle_rounded)),
            const SizedBox(width: 8),
            Expanded(child: _countTile('Zinasubiri', summary.pending, _kBlue, Icons.hourglass_bottom_rounded)),
            const SizedBox(width: 8),
            Expanded(child: _countTile('Thibitisha', summary.attention, _kAmber, Icons.priority_high_rounded)),
            const SizedBox(width: 8),
            Expanded(child: _countTile('Zimeshindwa', summary.failed, _kRed, Icons.cancel_rounded)),
          ],
        ),
      ],
    );
  }

  Widget _mini(String label, int v) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(label, style: TextStyle(fontSize: 10.5, color: Colors.white.withValues(alpha: 0.5))),
        Text(formatTzs(v), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
      ],
    );
  }

  Widget _countTile(String label, int n, Color c, IconData icon) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: c.withValues(alpha: 0.1),
        border: Border.all(color: c.withValues(alpha: 0.28)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 18, color: c),
          const SizedBox(height: 4),
          Text('$n', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: c)),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(label, style: TextStyle(fontSize: 10.5, color: Colors.white.withValues(alpha: 0.65))),
          ),
        ],
      ),
    );
  }
}

class _AttentionBanner extends StatelessWidget {
  const _AttentionBanner({required this.count, required this.onTap});
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: _kAmber.withValues(alpha: 0.12),
            border: Border.all(color: _kAmber.withValues(alpha: 0.5)),
          ),
          child: Row(
            children: [
              const Icon(Icons.warning_amber_rounded, color: _kAmber),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Miamala $count inasubiri uthibitisho wako — mteja amelipa lakini hajafunguliwa.',
                  style: const TextStyle(fontWeight: FontWeight.w600, height: 1.3, fontSize: 13),
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: _kAmber),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorBox extends StatelessWidget {
  const _ErrorBox({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: _kRed.withValues(alpha: 0.12),
        border: Border.all(color: _kRed.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          const Icon(Icons.error_outline_rounded, color: _kRed),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: const TextStyle(fontSize: 13, height: 1.3))),
          TextButton(onPressed: onRetry, child: const Text('Jaribu')),
        ],
      ),
    );
  }
}

// ───────────────────────── transaction card ─────────────────────────

class _TxnCard extends StatelessWidget {
  const _TxnCard({
    super.key,
    required this.txn,
    required this.busy,
    required this.onCopy,
    required this.onApprove,
    required this.onReject,
    required this.onRecheck,
  });

  final PaymentTxn txn;
  final bool busy;
  final Future<void> Function(String label, String value) onCopy;
  final VoidCallback onApprove;
  final VoidCallback onReject;
  final VoidCallback onRecheck;

  (String, Color, IconData) get _statusStyle {
    switch (txn.state) {
      case PaymentTxnState.paid:
        return (txn.approvedByAdmin ? 'IMETHIBITISHWA' : 'IMELIPWA', _kGreen, Icons.check_circle_rounded);
      case PaymentTxnState.paidNotUnlocked:
        return ('IMELIPWA — HAIJAFUNGULIWA', _kAmber, Icons.warning_amber_rounded);
      case PaymentTxnState.pending:
        return ('INASUBIRI', _kBlue, Icons.hourglass_bottom_rounded);
      case PaymentTxnState.failed:
        return (txn.status == 'REJECTED' ? 'IMEKATALIWA' : 'IMESHINDWA', _kRed, Icons.cancel_rounded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final (label, color, icon) = _statusStyle;
    final canApprove = !txn.unlocked && txn.publicId != null && txn.planId != null;
    final canReject = !txn.unlocked && txn.state != PaymentTxnState.failed;
    final canRecheck = !txn.unlocked && txn.state != PaymentTxnState.failed;
    final initial = txn.displayName.isNotEmpty ? txn.displayName[0].toUpperCase() : '?';

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(colors: [Color(0xFF171b26), Color(0xFF12151c)]),
        border: Border.all(
          color: txn.needsAttention ? _kAmber.withValues(alpha: 0.6) : Colors.white.withValues(alpha: 0.08),
          width: txn.needsAttention ? 1.4 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: color.withValues(alpha: 0.14),
            child: Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 11.5, letterSpacing: 0.4),
                  ),
                ),
                Text(
                  timeAgo(txn.createdAtMs),
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 22,
                      backgroundColor: cs.primary.withValues(alpha: 0.2),
                      child: Text(initial, style: TextStyle(fontWeight: FontWeight.w800, color: cs.primary, fontSize: 17)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            txn.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          'TZS ${formatTzs(txn.amountTzs)}',
                          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                        ),
                        if ((txn.planLabel ?? '').isNotEmpty)
                          Text(
                            txn.planLabel!,
                            style: TextStyle(color: Colors.white.withValues(alpha: 0.55), fontSize: 11.5),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (txn.publicId != null)
                      _CopyChip(
                        icon: Icons.fingerprint_rounded,
                        text: txn.publicId!,
                        onTap: () => onCopy('ID', txn.publicId!),
                      ),
                    if (txn.displayPhone.isNotEmpty)
                      _CopyChip(
                        icon: Icons.phone_rounded,
                        text: txn.displayPhone,
                        onTap: () => onCopy('Namba', txn.displayPhone),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                _OrderRow(                  label: 'SonicPesa ID',
                  value: txn.orderId,
                  onTap: () => onCopy('Order ID', txn.orderId),
                ),
                if (txn.providerReference != null) ...[
                  const SizedBox(height: 6),
                  _OrderRow(
                    label: 'Reference',
                    value: txn.providerReference!,
                    onTap: () => onCopy('Reference', txn.providerReference!),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    _meta(Icons.schedule_rounded, formatDateTime(txn.createdAtMs)),
                    if ((txn.provider ?? '').isNotEmpty) _meta(Icons.account_balance_wallet_outlined, txn.provider!),
                    _meta(Icons.sync_alt_rounded, 'Gateway: ${txn.providerStatus ?? txn.status}'),
                    if (txn.unlocked && txn.userPremiumUntilMs != null)
                      _meta(Icons.workspace_premium_rounded, 'Hadi ${formatDateTime(txn.userPremiumUntilMs!)}', color: _kGreen),
                  ],
                ),
                if (canApprove || canRecheck || canReject) ...[
                  const SizedBox(height: 14),
                  if (busy)
                    const LinearProgressIndicator(minHeight: 3)
                  else
                    Row(
                      children: [
                        if (canApprove)
                          Expanded(
                            flex: 3,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: _kGreen,
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onPressed: onApprove,
                              icon: const Icon(Icons.verified_rounded, size: 18),
                              label: const Text('Thibitisha', style: TextStyle(fontWeight: FontWeight.w800)),
                            ),
                          ),
                        if (canRecheck) ...[
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                              onPressed: onRecheck,
                              icon: const Icon(Icons.sync_rounded, size: 18),
                              label: const Text('Hakiki'),
                            ),
                          ),
                        ],
                        if (canReject) ...[
                          const SizedBox(width: 8),
                          IconButton.outlined(
                            tooltip: 'Kataa',
                            style: IconButton.styleFrom(foregroundColor: _kRed, side: const BorderSide(color: _kRed)),
                            onPressed: onReject,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ],
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _meta(IconData icon, String text, {Color? color}) {
    final c = color ?? Colors.white.withValues(alpha: 0.5);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: c),
        const SizedBox(width: 4),
        Text(text, style: TextStyle(fontSize: 11.5, color: c)),
      ],
    );
  }
}

class _CopyChip extends StatelessWidget {
  const _CopyChip({required this.icon, required this.text, required this.onTap});
  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: Colors.white.withValues(alpha: 0.06),
          border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: Colors.white60),
            const SizedBox(width: 5),
            Flexible(child: Text(text, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600))),
            const SizedBox(width: 5),
            const Icon(Icons.copy_rounded, size: 11, color: Colors.white38),
          ],
        ),
      ),
    );
  }
}

class _OrderRow extends StatelessWidget {
  const _OrderRow({required this.label, required this.value, required this.onTap});
  final String label;
  final String value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: Colors.black.withValues(alpha: 0.28),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
        ),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 11, color: Colors.white.withValues(alpha: 0.5), fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.copy_rounded, size: 14, color: Colors.white38),
          ],
        ),
      ),
    );
  }
}
