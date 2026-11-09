import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../admin_messenger.dart';
import '../models/app_config.dart';
import '../store/admin_store.dart';
import '../widgets/admin_page_header.dart';
import '../widgets/stagger_entrance.dart';
import 'payments_screen.dart' show formatTzs;
import '../widgets/user_manage_sheet.dart';

enum _UserFilter { all, premium, expired, free }

class UsersScreen extends StatefulWidget {
  const UsersScreen({super.key});

  @override
  State<UsersScreen> createState() => _UsersScreenState();
}

class _UsersScreenState extends State<UsersScreen> {
  _UserFilter _filter = _UserFilter.all;
  final _searchFocus = FocusNode();
  final _searchCtrl = TextEditingController();
  String _searchQuery = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  String _fmtJoinedMs(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.day)}.${two(d.month)}.${d.year}';
  }

  bool _matches(UserDto u, _UserFilter f) {
    switch (f) {
      case _UserFilter.all:
        return true;
      case _UserFilter.premium:
        return UserDto.isPremiumNow(u.premiumUntilMs);
      case _UserFilter.expired:
        return UserDto.isExpired(u.premiumUntilMs);
      case _UserFilter.free:
        return u.premiumUntilMs == null;
    }
  }

  bool _matchesSearch(UserDto u, String q) {
    final s = q.trim().toLowerCase();
    if (s.isEmpty) return true;
    return u.id.toLowerCase().contains(s) ||
        u.username.toLowerCase().contains(s) ||
        u.note.toLowerCase().contains(s) ||
        (u.userNumber ?? '').toLowerCase().contains(s);
  }

  List<UserDto> _filtered(List<UserDto> all) =>
      all.where((u) => _matches(u, _filter)).where((u) => _matchesSearch(u, _searchQuery)).toList();

  Future<void> _confirmDelete(BuildContext context, AdminStore store, UserDto u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Futa mtumiaji?'),
        content: Text('"${u.username}" — hatua hii haiwezi kutenduliwa kwenye simu ya mtumiaji bila sync.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ghairi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Futa')),
        ],
      ),
    );
    if (ok == true) await store.deleteUser(u.id);
  }

  Future<void> _sendExpiredReminderToAll(
    BuildContext context,
    AdminStore store,
    List<UserDto> expiredUsers,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tuma kwa wote walioisha?'),
        content: Text(
          'Tuma ukumbusho kwa kila mtumiaji ambaye premium imeisha. Orodha hii inaonyesha ${expiredUsers.length}.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ghairi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tuma wote')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final outcome = await store.sendExpiredRemindersBatch(expiredUsers);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            outcome.failed == 0
                ? 'Imetumwa kwa watumiaji ${outcome.sent}.'
                : 'Imetumwa: ${outcome.sent}. Imeshindikana: ${outcome.failed}.',
          ),
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imeshindikana: ${adminFormatError(e)}')),
      );
    }
  }

  Future<void> _sendExpiredReminder(BuildContext context, AdminStore store, UserDto u) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Tuma ukumbusho?'),
        content: Text('Tuma ukumbusho wa malipo kwa "${u.username}"?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ghairi')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Tuma')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await store.sendExpiredReminder(u);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Ujumbe wa ukumbusho umetumwa kwa ${u.username}.')),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imeshindikana kutuma ukumbusho: ${adminFormatError(e)}')),
      );
    }
  }

  String _statusShort(UserDto u) {
    if (UserDto.isPremiumNow(u.premiumUntilMs)) return 'Premium';
    if (u.premiumUntilMs != null) return 'Imeisha';
    return 'Bure';
  }

  Color _statusColor(BuildContext context, UserDto u) {
    final cs = Theme.of(context).colorScheme;
    if (UserDto.isPremiumNow(u.premiumUntilMs)) return const Color(0xFFFFD700);
    if (u.premiumUntilMs != null) return cs.error;
    return cs.primary;
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<AdminStore>();
    // Hide seeded/demo/legacy rows — Supasoka viewers register as `User-xxxxx`.
    final all = store.config.users.where((u) => u.id.startsWith('User-')).toList();
    final expiredForBulk = all.where((u) => UserDto.isExpired(u.premiumUntilMs)).toList();
    final list = _filtered(all);
    final cs = Theme.of(context).colorScheme;
    final emptyMsg = all.isEmpty
        ? 'Hakuna watumiaji kwenye kichujio hiki.'
        : (_searchQuery.trim().isNotEmpty
            ? 'Hakuna matokeo ya utafutaji.'
            : 'Hakuna watumiaji kwenye kichujio hiki.');

    int count(_UserFilter f) => all.where((u) => _matches(u, f)).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          StaggerEntrance(
            index: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AdminPageHeader(
                  title: 'Users',
                  subtitle: 'Premium · walioisha · bure — Dhibiti muda wa kila mtumiaji.',
                  icon: Icons.group_rounded,
                ),
                const SizedBox(height: 14),
                TextField(spellCheckConfiguration: SpellCheckConfiguration.disabled(),
                  controller: _searchCtrl,
                  focusNode: _searchFocus,
                  onChanged: (v) => setState(() => _searchQuery = v),
                  style: const TextStyle(color: Colors.white, fontSize: 15),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Tafuta kwa ID, jina, maelezo…',
                    hintStyle: TextStyle(color: Colors.white.withValues(alpha: 0.35)),
                    prefixIcon: Icon(Icons.search_rounded, color: cs.primary.withValues(alpha: 0.9)),
                    suffixIcon: _searchQuery.isNotEmpty
                        ? IconButton(
                            tooltip: 'Futa',
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _searchQuery = '');
                            },
                            icon: Icon(Icons.close_rounded, color: Colors.white.withValues(alpha: 0.45)),
                          )
                        : null,
                    filled: true,
                    fillColor: Colors.white.withValues(alpha: 0.06),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: cs.primary.withValues(alpha: 0.65), width: 1.5),
                    ),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 14),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _FilterChip(
                  label: 'Wote (${count(_UserFilter.all)})',
                  selected: _filter == _UserFilter.all,
                  onSelected: () => setState(() => _filter = _UserFilter.all),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Premium (${count(_UserFilter.premium)})',
                  selected: _filter == _UserFilter.premium,
                  onSelected: () => setState(() => _filter = _UserFilter.premium),
                  accent: const Color(0xFFFFD700),
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Walioisha (${count(_UserFilter.expired)})',
                  selected: _filter == _UserFilter.expired,
                  onSelected: () => setState(() => _filter = _UserFilter.expired),
                  accent: cs.error,
                ),
                const SizedBox(width: 8),
                _FilterChip(
                  label: 'Bure (${count(_UserFilter.free)})',
                  selected: _filter == _UserFilter.free,
                  onSelected: () => setState(() => _filter = _UserFilter.free),
                ),
              ],
            ),
          ),
          if (expiredForBulk.length > 1) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.tonalIcon(
                onPressed: () => _sendExpiredReminderToAll(context, store, expiredForBulk),
                icon: const Icon(Icons.notifications_active_rounded),
                label: Text('Tuma ukumbusho — wote walioisha (${expiredForBulk.length})'),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Expanded(
            child: RefreshIndicator(
              color: cs.primary,
              onRefresh: () => store.refreshUsersFromServer(),
              child: list.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(
                          height: 280,
                          child: Center(
                            child: Text(
                              emptyMsg,
                              style: TextStyle(color: Colors.white.withValues(alpha: 0.45)),
                            ),
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.zero,
                      itemCount: list.length,
                      itemBuilder: (context, i) {
                        final u = list[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: StaggerEntrance(
                            index: i,
                            child: _UserCard(
                              user: u,
                              joinedLabel: u.createdAtMs != null ? _fmtJoinedMs(u.createdAtMs!) : null,
                              statusLabel: _statusShort(u),
                              statusColor: _statusColor(context, u),
                              isExpired: UserDto.isExpired(u.premiumUntilMs),
                              onManage: () => showUserManageSheet(context, u),
                              onDelete: () => _confirmDelete(context, store, u),
                              onRemindExpired: () => _sendExpiredReminder(context, store, u),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onSelected,
    this.accent,
  });

  final String label;
  final bool selected;
  final VoidCallback onSelected;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final c = accent ?? cs.primary;
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onSelected(),
      selectedColor: c.withValues(alpha: 0.28),
      checkmarkColor: c,
      labelStyle: TextStyle(
        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
        fontSize: 12,
        color: selected ? Colors.white : Colors.white70,
      ),
    );
  }
}

class _CopyTag extends StatelessWidget {
  const _CopyTag({required this.icon, required this.text, required this.label});
  final IconData icon;
  final String text;
  final String label;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () async {
        await Clipboard.setData(ClipboardData(text: text));
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              backgroundColor: const Color(0xFF14532D),
              content: Text('$label imenakiliwa', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
            ),
          );
      },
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

class _UserCard extends StatelessWidget {
  const _UserCard({
    required this.user,
    this.joinedLabel,
    required this.statusLabel,
    required this.statusColor,
    required this.isExpired,
    required this.onManage,
    required this.onDelete,
    required this.onRemindExpired,
  });

  final UserDto user;
  final String? joinedLabel;
  final String statusLabel;
  final Color statusColor;
  final bool isExpired;
  final VoidCallback onManage;
  final VoidCallback onDelete;
  final VoidCallback onRemindExpired;

  bool get _hasName {
    final n = user.username.trim();
    return n.isNotEmpty && n != user.id;
  }

  String _expiryLine(UserDto u) {
    if (u.premiumUntilMs == null) return 'Premium: —';
    final d = DateTime.fromMillisecondsSinceEpoch(u.premiumUntilMs!);
    String two(int n) => n.toString().padLeft(2, '0');
    return 'Mwisho: ${two(d.day)}.${two(d.month)}.${d.year} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onManage,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
            gradient: const LinearGradient(
              colors: [Color(0xFF161a24), Color(0xFF12151c)],
            ),
          ),
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: cs.primary.withValues(alpha: 0.2),
                child: Text(
                  _hasName ? user.username[0].toUpperCase() : '?',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: cs.primary,
                    fontSize: 18,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _hasName ? user.username : 'Bila jina',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: _hasName ? null : Colors.white54,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _CopyTag(icon: Icons.fingerprint_rounded, text: user.id, label: 'ID'),
                        if (user.userNumber != null && user.userNumber!.isNotEmpty)
                          _CopyTag(icon: Icons.phone_rounded, text: user.userNumber!, label: 'Namba'),
                      ],
                    ),
                    if (user.paymentsCount > 0) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Amelipa mara ${user.paymentsCount} - TZS ${formatTzs(user.paidTzs)}',
                        style: const TextStyle(color: Color(0xFF2ECC71), fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                    ],
                    if (joinedLabel != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Alijiunga: $joinedLabel',
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.35), fontSize: 11),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Chip(
                          label: Text(
                            statusLabel,
                            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
                          ),
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: statusColor.withValues(alpha: 0.2),
                        ),
                        Chip(
                          label: Text(
                            _expiryLine(user),
                            style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: 0.85)),
                          ),
                          visualDensity: VisualDensity.compact,
                          padding: EdgeInsets.zero,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          backgroundColor: cs.surface.withValues(alpha: 0.16),
                        ),
                      ],
                    ),
                    if (user.note.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        user.note,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Colors.white.withValues(alpha: 0.4), fontSize: 11),
                      ),
                    ],
                  ],
                ),
              ),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isExpired)
                    IconButton.filledTonal(
                      tooltip: 'Tuma ukumbusho wa malipo',
                      onPressed: onRemindExpired,
                      icon: Icon(Icons.notifications_active_rounded, color: cs.primary),
                    ),
                  FilledButton.tonal(
                    onPressed: onManage,
                    child: const Text('Dhibiti'),
                  ),
                  IconButton(
                    onPressed: onDelete,
                    icon: Icon(Icons.delete_outline_rounded, size: 20, color: cs.error),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
