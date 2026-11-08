import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supasoka/theme/brand_palette.dart';

/// Building blocks for the payments ("Fungua") screen.
/// Pure UI: no payment logic lives here.

const Color kPayMuted = Color(0xFF8B9CAF);
const Color kPaySurface = Color(0xFF0E1627);
const Color kPayLine = Color(0x1AFFFFFF);
const Color kPayGood = Color(0xFF34D399);
const Color kPayWarn = Color(0xFFFBBF24);
const Color kPayBad = Color(0xFFF87171);

/// 12000 -> "12,000".
String formatTsh(int value) {
  final s = value.abs().toString();
  final out = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) out.write(',');
    out.write(s[i]);
  }
  return value < 0 ? '-$out' : out.toString();
}

/// Dark backdrop with a soft orange glow at the top.
class PayBackdrop extends StatelessWidget {
  const PayBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF0B0F1A), BrandPalette.bgDeep],
            ),
          ),
        ),
        Positioned(
          top: -170,
          left: -60,
          right: -60,
          height: 420,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                colors: [
                  BrandPalette.orange.withValues(alpha: 0.22),
                  BrandPalette.orangeRed.withValues(alpha: 0.07),
                  Colors.transparent,
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Fades and slides its child up the first time it is built (optionally after a delay).
class PayAppear extends StatefulWidget {
  const PayAppear({super.key, required this.child, this.delay = Duration.zero});

  final Widget child;
  final Duration delay;

  @override
  State<PayAppear> createState() => _PayAppearState();
}

class _PayAppearState extends State<PayAppear> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  Timer? _t;

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _c.forward();
    } else {
      _t = Timer(widget.delay, () {
        if (mounted) _c.forward();
      });
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: _c, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 0.14), end: Offset.zero)
            .animate(CurvedAnimation(parent: _c, curve: Curves.easeOutCubic)),
        child: widget.child,
      ),
    );
  }
}

/// Big step title.
class PayScreenTitle extends StatelessWidget {
  const PayScreenTitle(this.title, {super.key, this.subtitle, this.fontSize = 30});

  final String title;
  final String? subtitle;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: fontSize,
            height: 1.1,
            fontWeight: FontWeight.w900,
            letterSpacing: -0.8,
            color: Colors.white,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            style: const TextStyle(
              fontSize: 14,
              height: 1.4,
              fontWeight: FontWeight.w500,
              color: kPayMuted,
            ),
          ),
        ],
      ],
    );
  }
}

/// Friendly "message" box: a small S avatar and a speech bubble.
class PayBubble extends StatelessWidget {
  const PayBubble({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            gradient: BrandPalette.orangeGradient,
          ),
          child: const Text(
            'S',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w900,
              fontStyle: FontStyle.italic,
              color: Colors.white,
              height: 1,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(6),
                topRight: Radius.circular(20),
                bottomLeft: Radius.circular(20),
                bottomRight: Radius.circular(20),
              ),
              color: Color.alphaBlend(
                BrandPalette.orange.withValues(alpha: 0.12),
                kPaySurface,
              ),
              border: Border.all(color: BrandPalette.orangeRed.withValues(alpha: 0.4)),
            ),
            child: child,
          ),
        ),
      ],
    );
  }
}

/// Bubble copy: normal text with optional bold highlights.
class PayBubbleText extends StatelessWidget {
  const PayBubbleText(this.spans, {super.key});

  final List<InlineSpan> spans;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        style: const TextStyle(
          fontSize: 15,
          height: 1.45,
          fontWeight: FontWeight.w500,
          color: Colors.white,
        ),
        children: spans,
      ),
    );
  }
}

class PayPlanOption {
  const PayPlanOption({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.amount,
    this.badge = '',
    this.tint = BrandPalette.orange,
  });

  final String id;
  final String title;
  final String subtitle;
  final int amount;
  final String badge;
  final Color tint;
}

/// Select box: tap to open the list of plans, tap a plan to pick it.
/// Once picked it shows a tick and "Umechagua kifurushi".
class PayPlanSelect extends StatelessWidget {
  const PayPlanSelect({
    super.key,
    required this.plans,
    required this.selectedId,
    required this.expanded,
    required this.onToggle,
    required this.onSelect,
  });

  final List<PayPlanOption> plans;
  final String? selectedId;
  final bool expanded;
  final VoidCallback onToggle;
  final ValueChanged<String> onSelect;

  PayPlanOption? get _selected {
    for (final p in plans) {
      if (p.id == selectedId) return p;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final sel = _selected;
    final borderColor = expanded
        ? BrandPalette.orangeRed
        : sel != null
            ? kPayGood.withValues(alpha: 0.75)
            : BrandPalette.orangeRed.withValues(alpha: 0.55);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: kPaySurface,
            border: Border.all(color: borderColor, width: 2),
            boxShadow: expanded
                ? [
                    BoxShadow(
                      color: BrandPalette.orangeRed.withValues(alpha: 0.2),
                      blurRadius: 18,
                      spreadRadius: -4,
                    ),
                  ]
                : const [],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: BorderRadius.circular(18),
              onTap: () {
                HapticFeedback.selectionClick();
                onToggle();
              },
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
                child: Row(
                  children: [
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                      child: sel != null
                          ? Container(
                              key: const ValueKey('tick'),
                              width: 34,
                              height: 34,
                              decoration: const BoxDecoration(shape: BoxShape.circle, color: kPayGood),
                              child: const Icon(Icons.check_rounded, size: 22, color: Color(0xFF05080F)),
                            )
                          : Container(
                              key: const ValueKey('list'),
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: BrandPalette.orange.withValues(alpha: 0.16),
                              ),
                              child: const Icon(Icons.touch_app_rounded, size: 20, color: BrandPalette.orange),
                            ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: sel == null
                          ? const Text(
                              'Gusa hapa kuchagua kifurushi',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                              ),
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Umechagua kifurushi',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.3,
                                    color: kPayGood,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  sel.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 1),
                                Text(
                                  [if (sel.subtitle.isNotEmpty) sel.subtitle, 'TSh ${formatTsh(sel.amount)}']
                                      .join('  -  '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: kPayMuted,
                                  ),
                                ),
                              ],
                            ),
                    ),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: const Icon(Icons.keyboard_arrow_down_rounded, size: 30, color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: expanded
              ? Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Column(
                    children: [
                      for (var i = 0; i < plans.length; i++)
                        PayAppear(
                          key: ValueKey('opt-${plans[i].id}'),
                          delay: Duration(milliseconds: 50 * i),
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _PlanOptionRow(
                              plan: plans[i],
                              selected: plans[i].id == selectedId,
                              onTap: () {
                                HapticFeedback.selectionClick();
                                onSelect(plans[i].id);
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _PlanOptionRow extends StatelessWidget {
  const _PlanOptionRow({required this.plan, required this.selected, required this.onTap});

  final PayPlanOption plan;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? Color.alphaBlend(BrandPalette.orange.withValues(alpha: 0.16), kPaySurface)
          : kPaySurface,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 16, 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: selected ? BrandPalette.orangeRed : kPayLine,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: selected ? BrandPalette.orangeGradient : null,
                  border: selected
                      ? null
                      : Border.all(color: Colors.white.withValues(alpha: 0.28), width: 2),
                ),
                child: selected
                    ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            plan.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        if (plan.badge.trim().isNotEmpty) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              gradient: BrandPalette.orangeGradient,
                            ),
                            child: Text(
                              plan.badge.trim().toUpperCase(),
                              style: const TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 0.6,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (plan.subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        plan.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: kPayMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'TSh ${formatTsh(plan.amount)}',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum PayHelperTone { neutral, good, warn }

/// Large rounded text input used for the name and the phone number.
class PayInputField extends StatelessWidget {
  const PayInputField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.hint,
    required this.icon,
    required this.onChanged,
    this.onSubmitted,
    this.keyboardType = TextInputType.text,
    this.textInputAction = TextInputAction.done,
    this.textCapitalization = TextCapitalization.none,
    this.inputFormatters = const [],
    this.valid = false,
    this.trailingLabel,
    this.helper = '',
    this.helperTone = PayHelperTone.neutral,
    this.fontSize = 20,
    this.letterSpacing = 0.4,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final IconData icon;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final TextInputType keyboardType;
  final TextInputAction textInputAction;
  final TextCapitalization textCapitalization;
  final List<TextInputFormatter> inputFormatters;
  final bool valid;
  final String? trailingLabel;
  final String helper;
  final PayHelperTone helperTone;
  final double fontSize;
  final double letterSpacing;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: focusNode,
      builder: (context, _) {
        final focused = focusNode.hasFocus;
        final borderColor = valid
            ? kPayGood.withValues(alpha: 0.75)
            : focused
                ? BrandPalette.orangeRed
                : kPayLine;
        final helperColor = switch (helperTone) {
          PayHelperTone.good => kPayGood,
          PayHelperTone.warn => kPayWarn,
          PayHelperTone.neutral => kPayMuted,
        };
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: kPaySurface,
                border: Border.all(color: borderColor, width: focused || valid ? 2 : 1),
                boxShadow: focused
                    ? [
                        BoxShadow(
                          color: BrandPalette.orangeRed.withValues(alpha: 0.22),
                          blurRadius: 18,
                          spreadRadius: -4,
                        ),
                      ]
                    : const [],
              ),
              child: Row(
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 16),
                    child: Icon(icon, size: 24, color: focused ? BrandPalette.orange : kPayMuted),
                  ),
                  Expanded(
                    child: TextField(
                      controller: controller,
                      focusNode: focusNode,
                      keyboardType: keyboardType,
                      textInputAction: textInputAction,
                      textCapitalization: textCapitalization,
                      cursorColor: BrandPalette.orange,
                      inputFormatters: inputFormatters,
                      onSubmitted: onSubmitted,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: fontSize,
                        fontWeight: FontWeight.w800,
                        letterSpacing: letterSpacing,
                      ),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        counterText: '',
                        hintText: hint,
                        hintStyle: TextStyle(
                          color: kPayMuted.withValues(alpha: 0.5),
                          fontWeight: FontWeight.w600,
                          letterSpacing: letterSpacing,
                        ),
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
                      ),
                      onChanged: onChanged,
                    ),
                  ),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: valid
                        ? Padding(
                            key: const ValueKey('ok'),
                            padding: const EdgeInsets.only(right: 12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: kPayGood.withValues(alpha: 0.14),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.check_circle_rounded, size: 15, color: kPayGood),
                                  if ((trailingLabel ?? '').isNotEmpty) ...[
                                    const SizedBox(width: 5),
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(maxWidth: 96),
                                      child: Text(
                                        trailingLabel!,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w800,
                                          color: kPayGood,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : const SizedBox.shrink(key: ValueKey('empty')),
                  ),
                ],
              ),
            ),
            if (helper.isNotEmpty) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  helper,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.4,
                    fontWeight: FontWeight.w600,
                    color: helperColor,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Slim "done" row for a finished step, with a tick and a change link.
class PayDoneRow extends StatelessWidget {
  const PayDoneRow({super.key, required this.label, required this.value, required this.onChange});

  final String label;
  final String value;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kPaySurface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onChange,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 14, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: kPayGood.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: kPayGood),
                child: const Icon(Icons.check_rounded, size: 17, color: Color(0xFF05080F)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '$label  ',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: kPayMuted,
                        ),
                      ),
                      TextSpan(
                        text: value,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                'Badili',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  color: BrandPalette.orange,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class PayConfirmItem {
  const PayConfirmItem({
    required this.label,
    required this.value,
    required this.onChange,
    this.sub = '',
  });

  final String label;
  final String value;
  final String sub;
  final VoidCallback onChange;
}

/// "Hakiki taarifa": each line is ticked off one after the other.
class PayConfirmList extends StatefulWidget {
  const PayConfirmList({super.key, required this.items});

  final List<PayConfirmItem> items;

  @override
  State<PayConfirmList> createState() => _PayConfirmListState();
}

class _PayConfirmListState extends State<PayConfirmList> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: 380 + 330 * widget.items.length),
  )..forward();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.items.length;
    return Column(
      children: [
        for (var i = 0; i < n; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == n - 1 ? 0 : 10),
            child: _ConfirmRow(
              item: widget.items[i],
              animation: CurvedAnimation(
                parent: _c,
                curve: Interval(
                  (i * 330) / (380 + 330 * n),
                  (i * 330 + 520) / (380 + 330 * n),
                  curve: Curves.easeOutCubic,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ConfirmRow extends StatelessWidget {
  const _ConfirmRow({required this.item, required this.animation});

  final PayConfirmItem item;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final t = animation.value;
        return Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(offset: Offset(0, (1 - t) * 14), child: child),
        );
      },
      child: Container(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: kPaySurface,
          border: Border.all(color: kPayGood.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            ScaleTransition(
              scale: CurvedAnimation(parent: animation, curve: Curves.elasticOut),
              child: Container(
                width: 30,
                height: 30,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: kPayGood),
                child: const Icon(Icons.check_rounded, size: 20, color: Color(0xFF05080F)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.label,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: kPayMuted,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: Colors.white,
                    ),
                  ),
                  if (item.sub.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      item.sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: kPayMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            TextButton(
              onPressed: item.onChange,
              style: TextButton.styleFrom(
                foregroundColor: BrandPalette.orange,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text('Badili', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Filling bar with the percentage above it (0% -> 100%).
class PayProgressBar extends StatelessWidget {
  const PayProgressBar({super.key, required this.progress});

  final double progress;

  @override
  Widget build(BuildContext context) {
    final p = progress.clamp(0.0, 1.0);
    final done = p >= 1;
    return Column(
      children: [
        Text(
          '${(p * 100).round()}%',
          style: TextStyle(
            fontSize: 44,
            height: 1,
            fontWeight: FontWeight.w900,
            letterSpacing: -1,
            color: done ? kPayGood : Colors.white,
          ),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, c) {
            return Container(
              height: 14,
              width: c.maxWidth,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: Colors.white.withValues(alpha: 0.08),
              ),
              alignment: Alignment.centerLeft,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOut,
                width: (c.maxWidth * p).clamp(14.0, c.maxWidth),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  gradient: done
                      ? const LinearGradient(colors: [kPayGood, Color(0xFF10B981)])
                      : BrandPalette.orangeGradient,
                  boxShadow: [
                    BoxShadow(
                      color: (done ? kPayGood : BrandPalette.orangeRed).withValues(alpha: 0.5),
                      blurRadius: 12,
                      spreadRadius: -2,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

/// Big orange call-to-action. Grey and quiet while disabled.
class PayPrimaryButton extends StatelessWidget {
  const PayPrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.loading = false,
    this.height = 58,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool loading;
  final double height;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !loading;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: onPressed != null ? BrandPalette.orangeGradient : null,
        color: onPressed != null ? null : Colors.white.withValues(alpha: 0.07),
        boxShadow: onPressed != null
            ? [
                BoxShadow(
                  color: BrandPalette.orangeRed.withValues(alpha: 0.4),
                  blurRadius: 22,
                  spreadRadius: -6,
                  offset: const Offset(0, 10),
                ),
              ]
            : const [],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          splashColor: Colors.white.withValues(alpha: 0.2),
          onTap: enabled
              ? () {
                  HapticFeedback.mediumImpact();
                  onPressed!();
                }
              : null,
          child: Center(
            child: loading
                ? const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2.6, color: Colors.white),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[
                        Icon(
                          icon,
                          size: 22,
                          color: onPressed != null ? Colors.white : kPayMuted,
                        ),
                        const SizedBox(width: 9),
                      ],
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.2,
                            color: onPressed != null ? Colors.white : kPayMuted,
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

/// Sticky footer: order summary + the pay button, always visible.
class PayBottomBar extends StatelessWidget {
  const PayBottomBar({
    super.key,
    required this.buttonLabel,
    required this.onPressed,
    required this.submitting,
    this.summaryTitle,
    this.summaryAmount,
    this.bottomPadding = 0,
  });

  final String buttonLabel;
  final VoidCallback? onPressed;
  final bool submitting;
  final String? summaryTitle;
  final int? summaryAmount;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final showSummary = summaryTitle != null && summaryAmount != null && !keyboardOpen;
    return Container(
      padding: EdgeInsets.fromLTRB(20, 12, 20, 12 + bottomPadding),
      decoration: BoxDecoration(
        color: const Color(0xFF080C16),
        border: Border(top: BorderSide(color: Colors.white.withValues(alpha: 0.08))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: showSummary
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            summaryTitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: kPayMuted,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Text(
                          'TSh ${formatTsh(summaryAmount!)}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          PayPrimaryButton(
            label: buttonLabel,
            icon: onPressed != null ? Icons.bolt_rounded : Icons.lock_outline_rounded,
            loading: submitting,
            onPressed: onPressed,
          ),
        ],
      ),
    );
  }
}

/// Shown when no plans are available yet.
class PayEmptyPlans extends StatelessWidget {
  const PayEmptyPlans({super.key, required this.refreshing, required this.onRefresh});

  final bool refreshing;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        color: kPaySurface,
        border: Border.all(color: kPayLine),
      ),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: BrandPalette.orange.withValues(alpha: 0.14),
            ),
            child: const Icon(Icons.inventory_2_outlined, color: BrandPalette.orange, size: 28),
          ),
          const SizedBox(height: 14),
          const Text(
            'Hakuna vifurushi kwa sasa',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white),
          ),
          const SizedBox(height: 8),
          const Text(
            'Vifurushi vitaonekana hapa mara tu vitakapowekwa. Kwa sasa furahia channel za bure.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, height: 1.45, color: kPayMuted),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: refreshing ? null : onRefresh,
            icon: refreshing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: BrandPalette.orange),
                  )
                : const Icon(Icons.refresh_rounded, size: 20),
            label: Text(refreshing ? 'Inatafuta...' : 'Jaribu tena'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: BorderSide(color: BrandPalette.orangeRed.withValues(alpha: 0.6)),
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Dialogs / overlays
// ---------------------------------------------------------------------------

/// Dimmed, blurred full-screen layer holding one centered card.
class PayOverlay extends StatelessWidget {
  const PayOverlay({super.key, required this.child, this.maxWidth = 400});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black.withValues(alpha: 0.7),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 6, sigmaY: 6),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.94, end: 1),
                  duration: const Duration(milliseconds: 260),
                  curve: Curves.easeOutBack,
                  builder: (_, s, c) => Transform.scale(scale: s, child: c),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(28),
                      color: const Color(0xFF0E1627),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                      boxShadow: [
                        BoxShadow(
                          color: BrandPalette.orangeRed.withValues(alpha: 0.16),
                          blurRadius: 40,
                          spreadRadius: -10,
                        ),
                      ],
                    ),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Round tinted icon used at the top of dialogs.
class PayDialogIcon extends StatelessWidget {
  const PayDialogIcon({super.key, required this.icon, required this.color, this.size = 72});

  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.6, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.elasticOut,
      builder: (_, s, child) => Transform.scale(scale: s, child: child),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: 0.14),
          border: Border.all(color: color.withValues(alpha: 0.5), width: 2),
        ),
        child: Icon(icon, size: size * 0.5, color: color),
      ),
    );
  }
}

class PayDialogTitle extends StatelessWidget {
  const PayDialogTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: TextAlign.center,
      style: const TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w900,
        color: Colors.white,
        letterSpacing: -0.3,
        height: 1.2,
      ),
    );
  }
}

class PayDialogBody extends StatelessWidget {
  const PayDialogBody(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 14.5,
        height: 1.5,
        fontWeight: FontWeight.w500,
        color: Colors.white.withValues(alpha: 0.72),
      ),
    );
  }
}

/// Numbered list used in the "what happens next" dialog.
class PayNextSteps extends StatelessWidget {
  const PayNextSteps({super.key, required this.steps});

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: i == steps.length - 1 ? 0 : 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: BrandPalette.orangeRed.withValues(alpha: 0.16),
                    border: Border.all(color: BrandPalette.orangeRed.withValues(alpha: 0.6)),
                  ),
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w900,
                      color: BrandPalette.orange,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      steps[i],
                      style: const TextStyle(
                        fontSize: 14.5,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Countdown ring used while the user confirms the PIN on the phone.
class PayCountdownRing extends StatelessWidget {
  const PayCountdownRing({
    super.key,
    required this.remainingSeconds,
    required this.totalSeconds,
    this.size = 112,
  });

  final int remainingSeconds;
  final int totalSeconds;
  final double size;

  @override
  Widget build(BuildContext context) {
    final total = totalSeconds <= 0 ? 1 : totalSeconds;
    final fraction = (remainingSeconds / total).clamp(0.0, 1.0);
    final expired = remainingSeconds <= 0;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: size,
            height: size,
            child: expired
                ? const CircularProgressIndicator(strokeWidth: 7, color: BrandPalette.orange)
                : TweenAnimationBuilder<double>(
                    tween: Tween(begin: fraction, end: fraction),
                    duration: const Duration(milliseconds: 900),
                    builder: (_, v, _) => CircularProgressIndicator(
                      value: v,
                      strokeWidth: 7,
                      strokeCap: StrokeCap.round,
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      color: BrandPalette.orangeRed,
                    ),
                  ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                expired ? '...' : '$remainingSeconds',
                style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  height: 1,
                ),
              ),
              if (!expired)
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Text(
                    'sekunde',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kPayMuted),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
