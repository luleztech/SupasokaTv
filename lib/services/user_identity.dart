import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/config/api_config.dart';

const _prefsPublicId = 'supasoka_public_user_id';
const _prefsPublicPhone = 'supasoka_public_user_phone';
const _prefsInstallMs = 'supasoka_install_time_ms';
const _prefsDisplayName = 'supasoka_public_user_name';

/// Random secret that identifies THIS handset to the server (one account = one device).
const _prefsDeviceSecret = 'supasoka_device_secret';

/// Second copy of the id so a damaged/partial preference write can never mint a new one.
const _prefsPublicIdBackup = 'supasoka_public_user_id_bak';

/// Local premium mirror only — never wipe the stable public id / phone on update.
const _localPremiumCacheKeys = <String>[
  'supasoka_premium_until_ms',
  'supasoka_premium_plan_id',
];

/// Suffix charset aligned with backend `^User-[A-Za-z2-9]{5}$` (no 0/O/1/l ambiguity).
const _suffixChars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789';

String _randomSuffix5() {
  final r = Random.secure();
  return List.generate(
    5,
    (_) => _suffixChars[r.nextInt(_suffixChars.length)],
  ).join();
}

/// Stable viewer id: `User-xxxxx`. Persisted across app updates; recovered by phone
/// when the backend still has an active subscription for that number.
class UserIdentity {
  UserIdentity._();

  /// On a true reinstall marker change, clear stale *local premium cache* only.
  /// Never delete `User-xxxxx` or phone — that caused subscribed users to lose access
  /// after updates / OEM data quirks. Server sync remains authoritative for expiry.
  static Future<bool> resetIdentityIfFreshInstall() async {
    final p = await SharedPreferences.getInstance();
    final info = await PackageInfo.fromPlatform();
    final installMs = info.installTime?.millisecondsSinceEpoch;
    if (installMs == null) return false;

    final storedInstallMs = p.getInt(_prefsInstallMs);
    if (storedInstallMs != null && storedInstallMs != installMs) {
      for (final key in _localPremiumCacheKeys) {
        await p.remove(key);
      }
      await p.setInt(_prefsInstallMs, installMs);
      if (kDebugMode) {
        debugPrint(
          'UserIdentity: install marker changed — kept public id/phone; cleared local premium cache',
        );
      }
      return true;
    }

    if (storedInstallMs == null) {
      await p.setInt(_prefsInstallMs, installMs);
    }
    return false;
  }

  /// Returns existing `User-xxxxx` or creates and persists a new one.
  ///
  /// Concurrent first-launch callers (sync, playback, payments) share one future so
  /// they can never mint different ids and split a customer across accounts.
  static Future<String>? _idInflight;

  static Future<String> getOrCreatePublicId() {
    final running = _idInflight;
    if (running != null) return running;
    final f = _loadOrCreatePublicId();
    _idInflight = f;
    return f.whenComplete(() => _idInflight = null);
  }

  static Future<String> _loadOrCreatePublicId() async {
    final p = await SharedPreferences.getInstance();
    var id = p.getString(_prefsPublicId)?.trim();
    if (id != null && id.isNotEmpty && _isValidPublicId(id)) {
      if (p.getString(_prefsPublicIdBackup) != id) {
        await p.setString(_prefsPublicIdBackup, id);
      }
      return id;
    }
    final backup = p.getString(_prefsPublicIdBackup)?.trim();
    if (backup != null && _isValidPublicId(backup)) {
      await p.setString(_prefsPublicId, backup);
      return backup;
    }
    id = 'User-${_randomSuffix5()}';
    await p.setString(_prefsPublicId, id);
    await p.setString(_prefsPublicIdBackup, id);
    return id;
  }

  /// Name the viewer typed on the payments screen. Shown in the profile next to the
  /// permanent `User-xxxxx` id. Observed by the profile so it updates instantly.
  static final ValueNotifier<String?> displayNameNotifier =
      ValueNotifier<String?>(null);

  static String _cleanName(String? raw) {
    var n = (raw ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
    if (n.length > 60) n = n.substring(0, 60).trim();
    return n;
  }

  static Future<String?> getDisplayName() async {
    final p = await SharedPreferences.getInstance();
    final n = _cleanName(p.getString(_prefsDisplayName));
    if (n.isEmpty) return null;
    if (displayNameNotifier.value != n) displayNameNotifier.value = n;
    return n;
  }

  static Future<void> saveDisplayName(String name) async {
    final n = _cleanName(name);
    if (n.length < 2 || _isValidPublicId(n)) return;
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsDisplayName, n);
    displayNameNotifier.value = n;
  }

  /// Persist a server-recovered id (active subscription found by phone).
  static Future<void> adoptPublicId(String publicId) async {
    final id = publicId.trim();
    if (!_isValidPublicId(id)) return;
    final p = await SharedPreferences.getInstance();
    final current = p.getString(_prefsPublicId)?.trim();
    if (current == id) return;
    await p.setString(_prefsPublicId, id);
    await p.setString(_prefsPublicIdBackup, id);
    if (kDebugMode) {
      debugPrint('UserIdentity: adopted recovered public id');
    }
  }

  static bool _isValidPublicId(String id) {
    if (!id.startsWith('User-') || id.length != 10) return false;
    final suffix = id.substring(5);
    return RegExp(r'^[A-Za-z2-9]{5}$').hasMatch(suffix);
  }

  static Future<void> savePhoneNumber(String phone) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsPublicPhone, phone.trim());
  }

  static Future<String?> getSavedPhoneNumber() async {
    final p = await SharedPreferences.getInstance();
    final phone = p.getString(_prefsPublicPhone)?.trim();
    if (phone == null || phone.isEmpty) return null;
    return phone;
  }

  static String? _deviceToken;

  /// Random per-install secret. The server stores only its hash on the account, so only
  /// this handset is treated as the owner. Reinstalling creates a new one, which is why a
  /// reinstall has to go through the name + phone restore.
  static Future<String> getDeviceToken() async {
    final cached = _deviceToken;
    if (cached != null) return cached;
    final p = await SharedPreferences.getInstance();
    var token = p.getString(_prefsDeviceSecret)?.trim() ?? '';
    if (token.length < 24) {
      final r = Random.secure();
      const chars =
          'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
      token = List.generate(40, (_) => chars[r.nextInt(chars.length)]).join();
      await p.setString(_prefsDeviceSecret, token);
    }
    _deviceToken = token;
    return token;
  }

  /// Header every account-bound request carries.
  static Future<Map<String, String>> deviceHeaders() async => {
    'X-Supasoka-Device': await getDeviceToken(),
  };

  /// True when the server last said this account belongs to another handset.
  static final ValueNotifier<bool> deviceMismatchNotifier = ValueNotifier<bool>(
    false,
  );

  static Map<String, dynamic>? _decodeMap(String body) {
    try {
      final j = jsonDecode(body);
      return j is Map<String, dynamic> ? j : null;
    } catch (_) {
      return null;
    }
  }

  /// Does [name] already belong to another account? `null` when the server is unreachable
  /// (the server still enforces the rules on every later request).
  static Future<({String status, bool activeSubscription})?> checkName(
    String name,
  ) async {
    final base = apiConfigUrl.trim();
    if (base.isEmpty) return null;
    final origin = base.replaceAll(RegExp(r'/$'), '');
    try {
      final res = await http
          .post(
            Uri.parse('$origin/api/v1/public/name-check'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              ...await deviceHeaders(),
            },
            body: jsonEncode({
              'publicId': await getOrCreatePublicId(),
              'name': name,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) return null;
      final j = _decodeMap(res.body);
      if (j == null || j['ok'] != true) return null;
      return (
        status: '${j['status'] ?? 'available'}',
        activeSubscription: j['activeSubscription'] == true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Name + phone restore. On `restored` the account (id, name, phone) is adopted here and
  /// this handset becomes the account's only device.
  static Future<RestoreAccountResult> restoreAccount({
    required String name,
    required String phone,
  }) async {
    final base = apiConfigUrl.trim();
    if (base.isEmpty) return const RestoreAccountResult('error');
    final origin = base.replaceAll(RegExp(r'/$'), '');
    try {
      final res = await http
          .post(
            Uri.parse('$origin/api/v1/public/restore-account'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              ...await deviceHeaders(),
            },
            body: jsonEncode({
              'publicId': await getOrCreatePublicId(),
              'name': name,
              'phone': phone,
            }),
          )
          .timeout(const Duration(seconds: 20));
      final j = _decodeMap(res.body);
      if (res.statusCode == 429) return const RestoreAccountResult('throttled');
      if (res.statusCode != 200 || j == null || j['ok'] != true) {
        return const RestoreAccountResult('error');
      }
      final result = '${j['result'] ?? 'error'}';
      final rawUntil = j['premiumUntilMs'];
      final untilMs = rawUntil is num ? rawUntil.toInt() : null;
      final id = '${j['publicId'] ?? ''}'.trim();
      final restoredName = _cleanName('${j['profileUsername'] ?? ''}');
      if (result == 'restored' && _isValidPublicId(id) && untilMs != null) {
        await adoptPublicId(id);
        await saveDisplayName(restoredName.length >= 2 ? restoredName : name);
        await savePhoneNumber(phone);
        deviceMismatchNotifier.value = false;
      }
      return RestoreAccountResult(
        result,
        publicId: _isValidPublicId(id) ? id : null,
        premiumUntilMs: untilMs,
        mayContinueAsNew: j['mayContinueAsNew'] == true,
      );
    } catch (_) {
      return const RestoreAccountResult('error');
    }
  }

  /// Upserts this device on the server. When [phone] matches an active subscriber,
  /// the server returns the old `publicId` and we adopt it locally.
  static Future<({String publicId, bool recovered, int? premiumUntilMs})>
  registerWithBackend({String? phone, String? name}) async {
    final base = apiConfigUrl.trim();
    final localId = await getOrCreatePublicId();
    if (name != null) await saveDisplayName(name);
    final displayName = await getDisplayName();
    if (base.isEmpty) {
      return (publicId: localId, recovered: false, premiumUntilMs: null);
    }

    final origin = base.replaceAll(RegExp(r'/$'), '');
    final uri = Uri.parse('$origin/api/v1/public/register-user').replace(
      queryParameters: {'_': DateTime.now().millisecondsSinceEpoch.toString()},
    );
    final body = <String, dynamic>{
      'publicId': localId,
      'profileUsername': displayName ?? localId,
      'displayName': ?displayName,
    };
    final phoneTrim = phone?.trim();
    if (phoneTrim != null && phoneTrim.isNotEmpty) {
      body['phone'] = phoneTrim;
    }

    try {
      final res = await http
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Cache-Control': 'no-cache',
              'Accept': 'application/json',
              ...await deviceHeaders(),
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        if (phoneTrim != null && phoneTrim.isNotEmpty) {
          await savePhoneNumber(phoneTrim);
        }
        try {
          final j = jsonDecode(res.body);
          if (j is Map<String, dynamic>) {
            deviceMismatchNotifier.value = j['deviceMismatch'] == true;
            final serverId = '${j['publicId'] ?? ''}'.trim();
            final recovered = j['recovered'] == true;
            final rawUntil = j['premiumUntilMs'];
            final premiumUntilMs = rawUntil is int
                ? rawUntil
                : rawUntil is num
                ? rawUntil.toInt()
                : null;
            if (_isValidPublicId(serverId)) {
              await adoptPublicId(serverId);
              // Recovered account: bring the name it was registered with back too.
              final serverName = _cleanName('${j['profileUsername'] ?? ''}');
              if (displayName == null &&
                  serverName.length >= 2 &&
                  serverName != serverId) {
                await saveDisplayName(serverName);
              }
              return (
                publicId: serverId,
                recovered: recovered || serverId != localId,
                premiumUntilMs: premiumUntilMs,
              );
            }
          }
        } catch (_) {
          /* older servers may still return `{ ok: true }` only */
        }
        return (publicId: localId, recovered: false, premiumUntilMs: null);
      }
      if (kDebugMode) {
        debugPrint('UserIdentity.registerWithBackend: HTTP ${res.statusCode}');
      }
    } catch (e, _) {
      if (kDebugMode) {
        debugPrint(
          'UserIdentity.registerWithBackend failed (${e.runtimeType})',
        );
      }
    }
    return (publicId: localId, recovered: false, premiumUntilMs: null);
  }
}

/// Outcome of the name + phone restore (see [UserIdentity.restoreAccount]).
class RestoreAccountResult {
  const RestoreAccountResult(
    this.result, {
    this.publicId,
    this.premiumUntilMs,
    this.mayContinueAsNew = false,
  });

  /// restored | expired | no_match | not_found | throttled | error
  final String result;
  final String? publicId;
  final int? premiumUntilMs;
  final bool mayContinueAsNew;
}
