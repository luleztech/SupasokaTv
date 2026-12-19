import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../admin_messenger.dart';
import '../models/promotional_offer.dart';
import '../store/admin_store.dart';

enum _DurationUnit {
  minutes('Dakika', 1),
  hours('Masaa', 60),
  days('Siku', 24 * 60);

  const _DurationUnit(this.label, this.minutesMultiplier);
  final String label;
  final int minutesMultiplier;
}

const int _kMinGrantMinutes = 15;
const int _kMaxGrantMinutes = 365 * 24 * 60;
const int _kMinExpireMinutes = 5;
const int _kMaxExpireMinutes = 90 * 24 * 60;
const int _kMaxUsersLimit = 1000000;

Future<bool?> showOfferEditorSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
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
  final _discountPriceCtrl = TextEditingController(text: '1500');
  final _originalPriceCtrl = TextEditingController(text: '5000');
  final _grantValueCtrl = TextEditingController(text: '3');
  final _expireValueCtrl = TextEditingController(text: '24');
  final _maxUsersCtrl = TextEditingController(text: '50');

  String _offerType = 'free'; // 'free' | 'discount'
  _DurationUnit _grantUnit = _DurationUnit.days;
  _DurationUnit _expireUnit = _DurationUnit.hours;
  String _solidColorHex = kOfferSolidColors.first.hex;
  bool _notifyUsers = true;
  bool _submitting = false;

  @override
  void dispose() {
    _titleCtrl.dispose();
    _discountPriceCtrl.dispose();
    _originalPriceCtrl.dispose();
    _grantValueCtrl.dispose();
    _expireValueCtrl.dispose();
    _maxUsersCtrl.dispose();
    super.dispose();
  }

  int? _parseDigits(String raw) {
    final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isEmpty) return null;
    return int.tryParse(digits);
  }

  int get _discountPrice =>
      _offerType == 'discount' ? (_parseDigits(_discountPriceCtrl.text) ?? 0) : 0;

  int get _originalPrice =>
      _offerType == 'discount' ? (_parseDigits(_originalPriceCtrl.text) ?? 0) : 0;

  int? get _discountPercent {
    if (_offerType != 'discount') return null;
    if (_originalPrice <= _discountPrice || _originalPrice <= 0 || _discountPrice <= 0) {
      return null;
    }
    return (((_originalPrice - _discountPrice) / _originalPrice) * 100).round();
  }

  int? get _grantMinutes {
    final v = _parseDigits(_grantValueCtrl.text);
    if (v == null || v <= 0) return null;
    return v * _grantUnit.minutesMultiplier;
  }

  int? get _expireMinutes {
    final v = _parseDigits(_expireValueCtrl.text);
    if (v == null || v <= 0) return null;
    return v * _expireUnit.minutesMultiplier;
  }

  int? get _maxUsers => _parseDigits(_maxUsersCtrl.text);

  String? get _grantError {
    final mins = _grantMinutes;
    if (mins == null) return 'Weka namba ya muda wa kifurushi';
    if (mins < _kMinGrantMinutes) return 'Kiwango cha chini ni dakika 15';
    if (mins > _kMaxGrantMinutes) return 'Kiwango cha juu ni siku 365';
    return null;
  }

  String? get _expireError {
    final mins = _expireMinutes;
    if (mins == null) return 'Weka namba ya muda wa ofa kuisha';
    if (mins < _kMinExpireMinutes) return 'Kiwango cha chini ni dakika 5';
    if (mins > _kMaxExpireMinutes) return 'Kiwango cha juu ni siku 90';
    return null;
  }

  String? get _usersError {
    final n = _maxUsers;
    if (n == null || n < 1) return 'Weka angalau mtumiaji 1';
    if (n > _kMaxUsersLimit) return 'Kiwango cha juu ni watumiaji 1,000,000';
    return null;
  }

  String? get _priceError {
    if (_offerType != 'discount') return null;
    if (_discountPrice < 100) return 'Bei ya ofa iwe angalau TZS 100';
    return null;
  }

  String get _selectedColorLabel {
    for (final c in kOfferSolidColors) {
      if (c.hex == _solidColorHex) return c.label;
    }
    return 'Rangi';
  }

  Future<void> _submit() async {
    final title = _titleCtrl.text.trim();
    if (title.length < 2) {
      adminShowSnack('Andika kichwa cha ofa kwanza (angalau herufi 2).');
      return;
    }
    if (_priceError != null) {
      adminShowSnack(_priceError!);
      return;
    }
    if (_grantError != null) {
      adminShowSnack(_grantError!);
      return;
    }
    if (_expireError != null) {
      adminShowSnack(_expireError!);
      return;
    }
    if (_usersError != null) {
      adminShowSnack(_usersError!);
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() => _submitting = true);
    try {
      await context.read<AdminStore>().createOffer(
            title: title,
            offerType: _offerType,
            discountPriceTzs: _discountPrice,
            originalPriceTzs: _originalPrice,
            grantDurationMinutes: _grantMinutes!,
            offerExpiresInMinutes: _expireMinutes!,
            maxClaims: _maxUsers!,
            solidColor: _solidColorHex,
            notifyUsers: _notifyUsers,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      adminShowSnack(adminFormatError(e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.92;
    final solid = parseOfferSolidColor(_solidColorHex);

    final grantLabel = _grantMinutes != null
        ? formatOfferDurationSwahili(_grantMinutes!)
        : '—';
    final expireLabel = _expireMinutes != null
        ? formatOfferDurationSwahili(_expireMinutes!)
        : '—';
    final usersLabel = _maxUsers != null && _maxUsers! > 0
        ? '${_maxUsers!}'
        : '—';

    final previewTitle = _titleCtrl.text.trim().isEmpty
        ? (_offerType == 'free'
            ? 'Ofa ya Bure ${grantLabel == '—' ? '' : grantLabel}!'.trim()
            : 'Punguzo la ${_discountPrice > 0 ? formatTzs(_discountPrice) : 'TZS 0'}!')
        : _titleCtrl.text.trim();

    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(bottom: viewInsetsBottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 540,
            maxHeight: maxSheetHeight,
          ),
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0E1118),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              border: Border(
                top: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 32,
                  offset: const Offset(0, -10),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Handle + Header
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 14, 12),
                  child: Column(
                    children: [
                      Container(
                        width: 38,
                        height: 4,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            width: 40,
                            height: 40,
                            decoration: BoxDecoration(
                              color: solid.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(13),
                              border: Border.all(
                                color: solid.withValues(alpha: 0.35),
                              ),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.local_offer_rounded,
                              size: 19,
                              color: solid,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Unda Ofa Mpya',
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                    letterSpacing: -0.3,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Chagua chaguo kisha andika idadi unayotaka',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.white.withValues(alpha: 0.06),
                              foregroundColor: Colors.white.withValues(alpha: 0.72),
                            ),
                            icon: const Icon(Icons.close_rounded, size: 19),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: Colors.white.withValues(alpha: 0.06)),

                // Scrollable Form
                Flexible(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 16, 18, 22),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Live Offer Preview Card
                        _OfferPreviewBanner(
                          solid: solid,
                          offerType: _offerType,
                          discountPrice: _discountPrice,
                          originalPrice: _originalPrice,
                          discountPercent: _discountPercent,
                          previewTitle: previewTitle,
                          grantLabel: grantLabel,
                          expireLabel: expireLabel,
                          usersLabel: usersLabel,
                        ),

                        const SizedBox(height: 16),

                        // Offer Title Input
                        _FormCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _CardHeader(
                                icon: Icons.edit_note_rounded,
                                title: 'Kichwa cha Ofa',
                                accent: solid,
                              ),
                              const SizedBox(height: 10),
                              _StyledInputBox(
                                controller: _titleCtrl,
                                accent: solid,
                                hintText: 'mf. Ofa ya Bure Siku 3!',
                                textCapitalization: TextCapitalization.sentences,
                                onChanged: (_) => setState(() {}),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 12),

                        // Offer Type (Segmented Switch) + Conditional Price Inputs
                        _FormCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: _CardHeader(
                                      icon: Icons.sell_rounded,
                                      title: 'Aina ya Ofa',
                                      accent: solid,
                                    ),
                                  ),
                                  if (_discountPercent != null)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF10B981)
                                            .withValues(alpha: 0.16),
                                        borderRadius: BorderRadius.circular(99),
                                        border: Border.all(
                                          color: const Color(0xFF10B981)
                                              .withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Text(
                                        '-$_discountPercent%',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w800,
                                          color: Color(0xFF34D399),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              _TypeSegmentedControl(
                                selectedType: _offerType,
                                accent: solid,
                                onChanged: (type) {
                                  if (_offerType == type) return;
                                  HapticFeedback.selectionClick();
                                  setState(() => _offerType = type);
                                },
                              ),
                              AnimatedSize(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                child: _offerType == 'discount'
                                    ? Padding(
                                        padding: const EdgeInsets.only(top: 12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: _LabeledNumberInput(
                                                    label: 'Bei ya Ofa',
                                                    prefix: 'TZS',
                                                    hint: '1500',
                                                    controller: _discountPriceCtrl,
                                                    accent: solid,
                                                    hasError: _priceError != null,
                                                    onChanged: (_) =>
                                                        setState(() {}),
                                                  ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: _LabeledNumberInput(
                                                    label: 'Bei ya Kawaida (Hiari)',
                                                    prefix: 'TZS',
                                                    hint: '5000',
                                                    controller: _originalPriceCtrl,
                                                    accent: solid,
                                                    onChanged: (_) =>
                                                        setState(() {}),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            if (_priceError != null)
                                              _InlineErrorText(_priceError!),
                                          ],
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 12),

                        // Package Duration: Select unit + Type number
                        _UnitNumberCard(
                          icon: Icons.bolt_rounded,
                          title: 'Muda wa Kifurushi',
                          liveBadge: grantLabel,
                          controller: _grantValueCtrl,
                          selectedUnit: _grantUnit,
                          accent: solid,
                          hintText: '3',
                          errorText: _grantError,
                          onUnitChanged: (unit) {
                            HapticFeedback.selectionClick();
                            setState(() => _grantUnit = unit);
                          },
                          onNumberChanged: (_) => setState(() {}),
                        ),

                        const SizedBox(height: 12),

                        // Offer Expiry: Select unit + Type number
                        _UnitNumberCard(
                          icon: Icons.hourglass_bottom_rounded,
                          title: 'Ofa Itaisha Baada ya',
                          liveBadge: expireLabel,
                          controller: _expireValueCtrl,
                          selectedUnit: _expireUnit,
                          accent: solid,
                          hintText: '24',
                          errorText: _expireError,
                          onUnitChanged: (unit) {
                            HapticFeedback.selectionClick();
                            setState(() => _expireUnit = unit);
                          },
                          onNumberChanged: (_) => setState(() {}),
                        ),

                        const SizedBox(height: 12),

                        // Max Users: Clean direct number input
                        _FormCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        _CardHeader(
                                          icon: Icons.groups_rounded,
                                          title: 'Idadi ya Watumiaji',
                                          accent: solid,
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          'Kiwango cha juu cha wanaochukua',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            color: Colors.white
                                                .withValues(alpha: 0.45),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  SizedBox(
                                    width: 124,
                                    child: _StyledInputBox(
                                      controller: _maxUsersCtrl,
                                      accent: solid,
                                      hintText: '50',
                                      keyboardType: TextInputType.number,
                                      digitsOnly: true,
                                      textAlign: TextAlign.center,
                                      isLargeNumber: true,
                                      hasError: _usersError != null,
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                ],
                              ),
                              if (_usersError != null)
                                _InlineErrorText(_usersError!),
                            ],
                          ),
                        ),

                        const SizedBox(height: 12),

                        // Appearance Color & Push Notification
                        _FormCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: _CardHeader(
                                      icon: Icons.palette_rounded,
                                      title: 'Rangi ya Ofa',
                                      accent: solid,
                                    ),
                                  ),
                                  Text(
                                    _selectedColorLabel,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white.withValues(alpha: 0.5),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  for (final sw in kOfferSolidColors)
                                    _ColorSwatchDot(
                                      color: parseOfferSolidColor(sw.hex),
                                      selected: _solidColorHex == sw.hex,
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        setState(() => _solidColorHex = sw.hex);
                                      },
                                    ),
                                ],
                              ),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                                child: Divider(
                                  height: 1,
                                  color: Colors.white.withValues(alpha: 0.06),
                                ),
                              ),
                              Row(
                                children: [
                                  Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: _notifyUsers
                                          ? solid.withValues(alpha: 0.16)
                                          : Colors.white.withValues(alpha: 0.05),
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.notifications_active_rounded,
                                      size: 17,
                                      color: _notifyUsers
                                          ? solid
                                          : Colors.white.withValues(alpha: 0.45),
                                    ),
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const Text(
                                          'Tuma Push Notification',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: FontWeight.w700,
                                            color: Colors.white,
                                          ),
                                        ),
                                        const SizedBox(height: 1),
                                        Text(
                                          'Wajulishe watumiaji wa bure & walioisha muda',
                                          style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.white
                                                .withValues(alpha: 0.48),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: _notifyUsers,
                                    activeThumbColor: Colors.white,
                                    activeTrackColor: solid,
                                    onChanged: (v) {
                                      HapticFeedback.selectionClick();
                                      setState(() => _notifyUsers = v);
                                    },
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Sticky Bottom CTA Bar
                Container(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    12,
                    18,
                    viewInsetsBottom > 0 ? 12 : (safeBottom > 0 ? safeBottom + 8 : 18),
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E1118),
                    border: Border(
                      top: BorderSide(color: Colors.white.withValues(alpha: 0.07)),
                    ),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: solid.withValues(alpha: 0.32),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: solid,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: solid.withValues(alpha: 0.5),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          elevation: 0,
                        ),
                        onPressed: _submitting ? null : _submit,
                        icon: _submitting
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.rocket_launch_rounded, size: 19),
                        label: Text(
                          _submitting ? 'Inatuma Ofa...' : 'Anzisha Ofa Sasa',
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OfferPreviewBanner extends StatelessWidget {
  const _OfferPreviewBanner({
    required this.solid,
    required this.offerType,
    required this.discountPrice,
    required this.originalPrice,
    required this.discountPercent,
    required this.previewTitle,
    required this.grantLabel,
    required this.expireLabel,
    required this.usersLabel,
  });

  final Color solid;
  final String offerType;
  final int discountPrice;
  final int originalPrice;
  final int? discountPercent;
  final String previewTitle;
  final String grantLabel;
  final String expireLabel;
  final String usersLabel;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 240),
      curve: Curves.easeOutCubic,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: solid,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
        boxShadow: [
          BoxShadow(
            color: solid.withValues(alpha: 0.28),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        offerType == 'free'
                            ? 'BURE KABISA'
                            : formatTzs(discountPrice),
                        style: const TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                    if (offerType == 'discount' && originalPrice > discountPrice)
                      Text(
                        formatTzs(originalPrice),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: Colors.white.withValues(alpha: 0.72),
                          decoration: TextDecoration.lineThrough,
                          decorationColor: Colors.white.withValues(alpha: 0.72),
                        ),
                      ),
                    if (discountPercent != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          '-$discountPercent%',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            color: solid,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.people_alt_rounded,
                      size: 12,
                      color: Colors.white.withValues(alpha: 0.9),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      usersLabel,
                      style: const TextStyle(
                        fontSize: 11,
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
          const SizedBox(height: 11),
          Text(
            previewTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 17.5,
              fontWeight: FontWeight.w900,
              color: Colors.white,
              letterSpacing: -0.2,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.bolt_rounded,
                  size: 13.5,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'Kifurushi: $grantLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                  ),
                ),
                Container(
                  width: 1,
                  height: 12,
                  margin: const EdgeInsets.symmetric(horizontal: 10),
                  color: Colors.white.withValues(alpha: 0.24),
                ),
                Icon(
                  Icons.timer_outlined,
                  size: 13.5,
                  color: Colors.white.withValues(alpha: 0.85),
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    'Inaisha: $expireLabel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: Colors.white.withValues(alpha: 0.92),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FormCard extends StatelessWidget {
  const _FormCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF151924),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: child,
    );
  }
}

class _CardHeader extends StatelessWidget {
  const _CardHeader({
    required this.icon,
    required this.title,
    required this.accent,
  });

  final IconData icon;
  final String title;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: accent),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: -0.1,
            ),
          ),
        ),
      ],
    );
  }
}

class _TypeSegmentedControl extends StatelessWidget {
  const _TypeSegmentedControl({
    required this.selectedType,
    required this.accent,
    required this.onChanged,
  });

  final String selectedType;
  final Color accent;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1017),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _SegmentOption(
              label: 'Bure Kabisa',
              icon: Icons.card_giftcard_rounded,
              selected: selectedType == 'free',
              accent: accent,
              onTap: () => onChanged('free'),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: _SegmentOption(
              label: 'Punguzo la Bei',
              icon: Icons.local_offer_rounded,
              selected: selectedType == 'discount',
              accent: accent,
              onTap: () => onChanged('discount'),
            ),
          ),
        ],
      ),
    );
  }
}

class _SegmentOption extends StatelessWidget {
  const _SegmentOption({
    required this.label,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? accent : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: accent.withValues(alpha: 0.28),
                    blurRadius: 10,
                    offset: const Offset(0, 3),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 16,
              color: selected
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.52),
            ),
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: selected
                      ? Colors.white
                      : Colors.white.withValues(alpha: 0.6),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UnitNumberCard extends StatelessWidget {
  const _UnitNumberCard({
    required this.icon,
    required this.title,
    required this.liveBadge,
    required this.controller,
    required this.selectedUnit,
    required this.accent,
    required this.hintText,
    required this.onUnitChanged,
    required this.onNumberChanged,
    this.errorText,
  });

  final IconData icon;
  final String title;
  final String liveBadge;
  final TextEditingController controller;
  final _DurationUnit selectedUnit;
  final Color accent;
  final String hintText;
  final ValueChanged<_DurationUnit> onUnitChanged;
  final ValueChanged<String> onNumberChanged;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    return _FormCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _CardHeader(icon: icon, title: title, accent: accent),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: accent.withValues(alpha: 0.28)),
                ),
                child: Text(
                  liveBadge,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.white.withValues(alpha: 0.92),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 11),
          Row(
            children: [
              Expanded(
                flex: 4,
                child: _StyledInputBox(
                  controller: controller,
                  accent: accent,
                  hintText: hintText,
                  keyboardType: TextInputType.number,
                  digitsOnly: true,
                  textAlign: TextAlign.center,
                  isLargeNumber: true,
                  hasError: errorText != null,
                  onChanged: onNumberChanged,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 7,
                child: Container(
                  padding: const EdgeInsets.all(3.5),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0D1017),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.07),
                    ),
                  ),
                  child: Row(
                    children: [
                      for (final unit in _DurationUnit.values)
                        Expanded(
                          child: GestureDetector(
                            onTap: () => onUnitChanged(unit),
                            behavior: HitTestBehavior.opaque,
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              curve: Curves.easeOutCubic,
                              padding: const EdgeInsets.symmetric(
                                vertical: 10,
                                horizontal: 4,
                              ),
                              decoration: BoxDecoration(
                                color: selectedUnit == unit
                                    ? accent
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(9.5),
                              ),
                              alignment: Alignment.center,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  unit.label,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: selectedUnit == unit
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.55),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (errorText != null) _InlineErrorText(errorText!),
        ],
      ),
    );
  }
}

class _LabeledNumberInput extends StatelessWidget {
  const _LabeledNumberInput({
    required this.label,
    required this.prefix,
    required this.hint,
    required this.controller,
    required this.accent,
    required this.onChanged,
    this.hasError = false,
  });

  final String label;
  final String prefix;
  final String hint;
  final TextEditingController controller;
  final Color accent;
  final ValueChanged<String> onChanged;
  final bool hasError;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: Colors.white.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 6),
        _StyledInputBox(
          controller: controller,
          accent: accent,
          hintText: hint,
          prefixText: '$prefix ',
          keyboardType: TextInputType.number,
          digitsOnly: true,
          isLargeNumber: true,
          hasError: hasError,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _StyledInputBox extends StatelessWidget {
  const _StyledInputBox({
    required this.controller,
    required this.accent,
    required this.hintText,
    required this.onChanged,
    this.prefixText,
    this.keyboardType,
    this.textCapitalization = TextCapitalization.none,
    this.textAlign = TextAlign.start,
    this.digitsOnly = false,
    this.isLargeNumber = false,
    this.hasError = false,
  });

  final TextEditingController controller;
  final Color accent;
  final String hintText;
  final ValueChanged<String> onChanged;
  final String? prefixText;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final TextAlign textAlign;
  final bool digitsOnly;
  final bool isLargeNumber;
  final bool hasError;

  @override
  Widget build(BuildContext context) {
    final borderColor = hasError
        ? const Color(0xFFF87171)
        : Colors.white.withValues(alpha: 0.08);
    final focusColor = hasError ? const Color(0xFFF87171) : accent;

    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      textCapitalization: textCapitalization,
      textAlign: textAlign,
      onChanged: onChanged,
      inputFormatters: digitsOnly
          ? [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(9),
            ]
          : null,
      style: TextStyle(
        fontSize: isLargeNumber ? 16 : 14.5,
        fontWeight: isLargeNumber ? FontWeight.w800 : FontWeight.w600,
        color: Colors.white,
        fontFeatures: isLargeNumber
            ? const [FontFeature.tabularFigures()]
            : null,
      ),
      cursorColor: accent,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: const Color(0xFF0D1017),
        hintText: hintText,
        hintStyle: TextStyle(
          color: Colors.white.withValues(alpha: 0.28),
          fontWeight: FontWeight.w600,
        ),
        prefixText: prefixText,
        prefixStyle: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: Colors.white.withValues(alpha: 0.45),
        ),
        contentPadding: EdgeInsets.symmetric(
          horizontal: isLargeNumber ? 12 : 14,
          vertical: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: borderColor),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: borderColor),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(13),
          borderSide: BorderSide(color: focusColor, width: 1.6),
        ),
      ),
    );
  }
}

class _InlineErrorText extends StatelessWidget {
  const _InlineErrorText(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 7, left: 2),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 13,
            color: Color(0xFFF87171),
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: Color(0xFFF87171),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ColorSwatchDot extends StatelessWidget {
  const _ColorSwatchDot({
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Colors.white
                : Colors.white.withValues(alpha: 0.16),
            width: selected ? 2.6 : 1,
          ),
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.55),
                    blurRadius: 12,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: selected
            ? const Icon(
                Icons.check_rounded,
                color: Colors.white,
                size: 18,
              )
            : null,
      ),
    );
  }
}
