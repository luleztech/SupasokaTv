import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../admin_messenger.dart';
import '../models/promotional_offer.dart';
import '../store/admin_store.dart';

Future<bool?> showOfferEditorSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: const Color(0xFF0E121B),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => const _OfferEditorSheet(),
  );
}

class _OfferEditorSheet extends StatefulWidget {
  const _OfferEditorSheet();

  @override
  State<_OfferEditorSheet> createState() => _OfferEditorSheetState();
}

class _OfferEditorSheetState extends State<_OfferEditorSheet> {
  final _titleCtrl = TextEditingController();
  final _subtitleCtrl = TextEditingController();
  final _discountPriceCtrl = TextEditingController(text: '1500');
  final _originalPriceCtrl = TextEditingController(text: '5000');
  final _grantValueCtrl = TextEditingController(text: '3');
  final _expireValueCtrl = TextEditingController(text: '24');
  final _maxUsersCtrl = TextEditingController(text: '50');

  String _offerType = 'free'; // 'free' | 'discount'
  bool _grantInDays = true; // true = days, false = hours
  bool _expireInDays = false; // true = days, false = hours
  String _solidColorHex = kOfferSolidColors.first.hex;
  bool _notifyUsers = true;
  bool _submitting = false;

  @override
  void dispose() {
    _titleCtrl.dispose();
    _subtitleCtrl.dispose();
    _discountPriceCtrl.dispose();
    _originalPriceCtrl.dispose();
    _grantValueCtrl.dispose();
    _expireValueCtrl.dispose();
    _maxUsersCtrl.dispose();
    super.dispose();
  }

  int get _grantMinutes {
    final v = int.tryParse(_grantValueCtrl.text.trim()) ?? 1;
    final clamped = v.clamp(1, 365);
    return _grantInDays ? clamped * 24 * 60 : clamped * 60;
  }

  int get _expireMinutes {
    final v = int.tryParse(_expireValueCtrl.text.trim()) ?? 24;
    final clamped = v.clamp(1, 90 * 24);
    return _expireInDays ? clamped * 24 * 60 : clamped * 60;
  }

  int get _maxClaims => (int.tryParse(_maxUsersCtrl.text.trim()) ?? 50).clamp(1, 1000000);

  int get _discountPrice => int.tryParse(_discountPriceCtrl.text.trim()) ?? 0;
  int get _originalPrice => int.tryParse(_originalPriceCtrl.text.trim()) ?? 0;

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.length < 2) {
      adminShowSnack('Weka kichwa cha ofa (angalau herufi 2).');
      return;
    }
    if (_offerType == 'discount' && _discountPrice < 100) {
      adminShowSnack('Weka bei ya punguzo (angalau TZS 100).');
      return;
    }

    setState(() => _submitting = true);
    try {
      final store = context.read<AdminStore>();
      await store.createOffer(
        title: title,
        subtitle: _subtitleCtrl.text.trim(),
        offerType: _offerType,
        discountPriceTzs: _offerType == 'discount' ? _discountPrice : 0,
        originalPriceTzs: _offerType == 'discount' ? _originalPrice : 0,
        grantDurationMinutes: _grantMinutes,
        offerExpiresInMinutes: _expireMinutes,
        maxClaims: _maxClaims,
        solidColor: _solidColorHex,
        notifyUsers: _notifyUsers,
      );
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      adminShowSnack(adminFormatError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    final solid = parseOfferSolidColor(_solidColorHex);
    final previewTitle = _titleCtrl.text.trim().isEmpty
        ? (_offerType == 'free' ? 'Ofa ya Bure Siku 3!' : 'Punguzo Maalum la Leo!')
        : _titleCtrl.text.trim();

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 20 + bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 16),
            const Text(
              'Unda Ofa Maalum',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                letterSpacing: -0.4,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Kwa watumiaji wa bure na walioisha muda pekee — itajitokeza moja kwa moja wakifungua app.',
              style: TextStyle(
                fontSize: 12.5,
                color: Colors.white.withValues(alpha: 0.6),
              ),
            ),
            const SizedBox(height: 16),

            // Live Single-Solid-Color Popup Preview
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: solid,
                borderRadius: BorderRadius.circular(18),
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
                        child: Text(
                          _offerType == 'free' ? 'OFA YA BURE KABISA' : 'PUNGUZO MAALUM',
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                            letterSpacing: 0.7,
                          ),
                        ),
                      ),
                      const Spacer(),
                      Text(
                        'Watumiaji $_maxClaims',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white.withValues(alpha: 0.88),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Text(
                    previewTitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _offerType == 'free'
                        ? 'Kifurushi: ${formatOfferDurationSwahili(_grantMinutes)} BURE · Inaisha baada ya ${formatOfferDurationSwahili(_expireMinutes)}'
                        : 'Bei: ${formatTzs(_discountPrice)} · Muda: ${formatOfferDurationSwahili(_grantMinutes)} · Inaisha baada ya ${formatOfferDurationSwahili(_expireMinutes)}',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.white.withValues(alpha: 0.88),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // Title & optional message
            TextField(
              controller: _titleCtrl,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Kichwa cha Ofa (Title)',
                hintText: 'mf. Ofa ya Bure Siku 3! / Punguzo la 70%!',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _subtitleCtrl,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Maelezo mafupi (Si lazima)',
                hintText: 'mf. Wahi sasa kabla nafasi hazijaisha!',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),

            // Offer Type toggle
            const _FieldLabel('Aina ya Ofa'),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: 'free',
                  icon: Icon(Icons.card_giftcard_rounded),
                  label: Text('Bure Kabisa'),
                ),
                ButtonSegment(
                  value: 'discount',
                  icon: Icon(Icons.percent_rounded),
                  label: Text('Punguzo la Bei'),
                ),
              ],
              selected: {_offerType},
              onSelectionChanged: (s) => setState(() => _offerType = s.first),
            ),

            if (_offerType == 'discount') ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _discountPriceCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Bei ya Ofa (TZS)',
                        hintText: '1500',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _originalPriceCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'Bei ya Kawaida (TZS)',
                        hintText: '5000',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ],

            const SizedBox(height: 16),
            // Grant duration: Offer stands for how long
            const _FieldLabel('Kifurushi kitadumu muda gani? (Stand for)'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _presetChip('Saa 12', () {
                  setState(() {
                    _grantInDays = false;
                    _grantValueCtrl.text = '12';
                  });
                }),
                _presetChip('Siku 1', () {
                  setState(() {
                    _grantInDays = true;
                    _grantValueCtrl.text = '1';
                  });
                }),
                _presetChip('Siku 3', () {
                  setState(() {
                    _grantInDays = true;
                    _grantValueCtrl.text = '3';
                  });
                }),
                _presetChip('Siku 7', () {
                  setState(() {
                    _grantInDays = true;
                    _grantValueCtrl.text = '7';
                  });
                }),
                _presetChip('Siku 30', () {
                  setState(() {
                    _grantInDays = true;
                    _grantValueCtrl.text = '30';
                  });
                }),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _grantValueCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Muda wa Kifurushi',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Masaa')),
                    ButtonSegment(value: true, label: Text('Siku')),
                  ],
                  selected: {_grantInDays},
                  onSelectionChanged: (s) => setState(() => _grantInDays = s.first),
                ),
              ],
            ),

            const SizedBox(height: 16),
            // Offer expiry window: Offer will expire after how long
            const _FieldLabel('Ofa itaisha muda baada ya? (Expires after)'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _presetChip('Saa 1', () {
                  setState(() {
                    _expireInDays = false;
                    _expireValueCtrl.text = '1';
                  });
                }),
                _presetChip('Masaa 6', () {
                  setState(() {
                    _expireInDays = false;
                    _expireValueCtrl.text = '6';
                  });
                }),
                _presetChip('Masaa 24', () {
                  setState(() {
                    _expireInDays = false;
                    _expireValueCtrl.text = '24';
                  });
                }),
                _presetChip('Siku 2', () {
                  setState(() {
                    _expireInDays = true;
                    _expireValueCtrl.text = '2';
                  });
                }),
                _presetChip('Siku 3', () {
                  setState(() {
                    _expireInDays = true;
                    _expireValueCtrl.text = '3';
                  });
                }),
                _presetChip('Siku 7', () {
                  setState(() {
                    _expireInDays = true;
                    _expireValueCtrl.text = '7';
                  });
                }),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _expireValueCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Muda wa Ofa Kuisha',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Masaa')),
                    ButtonSegment(value: true, label: Text('Siku')),
                  ],
                  selected: {_expireInDays},
                  onSelectionChanged: (s) => setState(() => _expireInDays = s.first),
                ),
              ],
            ),

            const SizedBox(height: 16),
            // Max claims: Send offer to how many users
            const _FieldLabel('Idadi ya watumiaji watakaochukua ofa (Max Users)'),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final n in [20, 50, 100, 250, 500, 1000])
                  _presetChip('$n', () {
                    setState(() => _maxUsersCtrl.text = '$n');
                  }),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _maxUsersCtrl,
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                labelText: 'Idadi ya Watumiaji',
                helperText: 'Ofa itajifunga yenyewe pindi watumiaji wote wakichukua.',
                border: OutlineInputBorder(),
              ),
            ),

            const SizedBox(height: 16),
            // Single Solid Color picker
            const _FieldLabel('Rangi Moja Imara ya Ofa (Single Solid Color)'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final sw in kOfferSolidColors)
                  GestureDetector(
                    onTap: () => setState(() => _solidColorHex = sw.hex),
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: parseOfferSolidColor(sw.hex),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _solidColorHex == sw.hex
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.2),
                          width: _solidColorHex == sw.hex ? 3 : 1,
                        ),
                      ),
                      child: _solidColorHex == sw.hex
                          ? const Icon(Icons.check, color: Colors.white, size: 20)
                          : null,
                    ),
                  ),
              ],
            ),

            const SizedBox(height: 14),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _notifyUsers,
              onChanged: (v) => setState(() => _notifyUsers = v),
              title: const Text(
                'Tuma Push Notification sasa',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              subtitle: Text(
                'Wajulishe watumiaji wa bure na walioisha muda punde ofa ikianzishwa.',
                style: TextStyle(fontSize: 11.5, color: Colors.white.withValues(alpha: 0.55)),
              ),
            ),

            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: solid,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: _submitting ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white),
                    )
                  : const Icon(Icons.rocket_launch_rounded),
              label: Text(
                _submitting ? 'Inatuma Ofa...' : 'Anzisha Ofa Sasa',
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _presetChip(String label, VoidCallback onTap) {
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      onPressed: onTap,
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        color: Colors.white.withValues(alpha: 0.85),
      ),
    );
  }
}
