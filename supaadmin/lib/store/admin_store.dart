import 'dart:convert';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../admin_messenger.dart' show adminFormatError, adminScaffoldMessengerKey;
import '../config/admin_api_config.dart';
import '../models/app_config.dart';
import '../models/payment_txn.dart';
import '../models/promotional_offer.dart';

const _prefsKey = 'supaadmin_app_config_v2';
const _prefsKeyLegacy = 'supaadmin_app_config_v1';
const _prefsJwt = 'supaadmin_jwt_v1';
const _prefsKeyAppUpdate = 'supaadmin_app_update_policy_v1';

AppConfig _emptyProductionConfig() {
  return AppConfig(
    configVersion: 2,
    channels: [],
    carousel: [],
    premiumPackages: [],
    malipoPlans: [],
    liveMatches: [],
    notificationLog: [],
    users: [],
    customerCareWhatsapp: '212600000000',
  );
}

bool _looksLikeBundledDemo(AppConfig c) {
  if (c.users.any((u) => u.id.startsWith('usr_demo'))) return true;
  if (c.channels.isNotEmpty &&
      c.channels.length == 12 &&
      c.channels.first.name == 'Vero Sports HD') {
    return true;
  }
  return false;
}

Map<String, dynamic> _appUpdateSnapshot(AppConfig c) => {
      'forceUpdateEnabled': c.forceUpdateEnabled,
      'minAndroidBuild': c.minAndroidBuild,
      'minAndroidVersion': c.minAndroidVersion,
      'latestAndroidVersion': c.latestAndroidVersion,
      'latestAndroidBuild': c.latestAndroidBuild,
      'playStoreUrl': c.playStoreUrl,
    };

bool _appUpdateIsMeaningful(Map<String, dynamic> m) {
  if (m['forceUpdateEnabled'] == true) return true;
  if (((m['minAndroidBuild'] as num?)?.toInt() ?? 0) > 0) return true;
  if ((m['minAndroidVersion'] as String? ?? '').trim().isNotEmpty) return true;
  if ((m['latestAndroidVersion'] as String? ?? '').trim().isNotEmpty) return true;
  if (((m['latestAndroidBuild'] as num?)?.toInt() ?? 0) > 0) return true;
  return false;
}

void _applyAppUpdateSnapshot(AppConfig c, Map<String, dynamic> m) {
  c.forceUpdateEnabled = m['forceUpdateEnabled'] == true;
  c.minAndroidBuild = (m['minAndroidBuild'] as num?)?.toInt() ?? 0;
  c.minAndroidVersion = (m['minAndroidVersion'] as String? ?? '').trim();
  c.latestAndroidVersion = (m['latestAndroidVersion'] as String? ?? '').trim();
  c.latestAndroidBuild = (m['latestAndroidBuild'] as num?)?.toInt() ?? 0;
  final url = (m['playStoreUrl'] as String? ?? '').trim();
  if (url.isNotEmpty) c.playStoreUrl = url;
}

class AdminStore extends ChangeNotifier {
  AdminStore() {
    _config = _emptyProductionConfig();
  }

  late AppConfig _config;
  bool _loaded = false;
  bool get isLoaded => _loaded;

  String _jwt = '';

  String? _lastSyncError;
  bool _syncing = false;
  bool _needsServerPush = false;
  Future<void>? _pullInflight;
  bool _savingAppUpdatePolicy = false;
  Timer? _syncRetryTimer;
  List<PaymentTxn> _payments = const [];
  PaymentsSummary _paymentsSummary = const PaymentsSummary();
  int _paymentsTotal = 0;
  bool _loadingPayments = false;
  String? _paymentsError;
  String _paymentsFilter = 'all';
  String _paymentsQuery = '';
  final Set<String> _busyPaymentIds = <String>{};

  Map<String, int> _paymentHealthSummary = const {};
  List<Map<String, String?>> _paymentHealthRecent = const [];
  List<Map<String, String?>> _paymentDailyRevenue = const [];
  String _revenueTodayDay = '';
  bool _loadingPaymentHealth = false;

  String _paymentProvider = 'sonicpesa';
  bool? _paymentProviderConfigured;
  bool? _sonicConfigured;
  bool? _paymentProviderApiReady;
  String? _paymentProviderStatusHint;
  bool? _loadingPaymentProvider;
  bool? _savingPaymentProvider;

  List<PromotionalOffer> _offers = const [];
  bool _loadingOffers = false;
  int _offersServerClockOffsetMs = 0;

  AppConfig get config => _config;

  String? get lastSyncError => _lastSyncError;

  bool get syncingToServer => _syncing;
  bool get savingAppUpdatePolicy => _savingAppUpdatePolicy;
  List<PaymentTxn> get payments => _payments;
  PaymentsSummary get paymentsSummary => _paymentsSummary;
  int get paymentsTotal => _paymentsTotal;
  bool get loadingPayments => _loadingPayments;
  String? get paymentsError => _paymentsError;
  String get paymentsFilter => _paymentsFilter;
  String get paymentsQuery => _paymentsQuery;
  bool get paymentsHasMore => _payments.length < _paymentsTotal;
  bool isPaymentBusy(String orderId) => _busyPaymentIds.contains(orderId);

  Map<String, int> get paymentHealthSummary => _paymentHealthSummary;
  List<Map<String, String?>> get paymentHealthRecent => _paymentHealthRecent;
  List<Map<String, String?>> get paymentDailyRevenue => _paymentDailyRevenue;
  String get revenueTodayDay => _revenueTodayDay;
  bool get loadingPaymentHealth => _loadingPaymentHealth;

  String get paymentProvider => _paymentProvider;
  bool get paymentProviderConfigured => _paymentProviderConfigured ?? false;
  bool get sonicConfigured => _sonicConfigured ?? false;
  bool get loadingPaymentProvider => _loadingPaymentProvider ?? false;
  bool get savingPaymentProvider => _savingPaymentProvider ?? false;
  bool get paymentProviderApiReady => _paymentProviderApiReady ?? false;
  String? get paymentProviderStatusHint => _paymentProviderStatusHint;

  List<PromotionalOffer> get offers => _offers;
  bool get loadingOffers => _loadingOffers;
  int get offersServerClockOffsetMs => _offersServerClockOffsetMs;
  int get activeOffersCount {
    final now = DateTime.now().millisecondsSinceEpoch + _offersServerClockOffsetMs;
    return _offers.where((o) => o.isActive && o.expiresAtMs > now).length;
  }

  static bool _jsonBool(dynamic v) => v == true || v == 'true' || v == 1;

  /// Non-empty when key was compiled in (`kRailwayAdminApiKey` / `--dart-define=ADMIN_API_KEY=…`).
  bool get adminApiKeyIsFromBuild => false;

  /// Runtime prefs only — never exposes a build-time key (for Settings field).
  String get runtimeAdminApiKeyForEditing => _jwt;

  /// JWT token for auth.
  String get resolvedAdminApiKey => _jwt.trim();

  String get resolvedApiBaseUrl => apiBaseUrlFromBuild;

  bool get hasAdminSession => resolvedAdminApiKey.isNotEmpty;

  @Deprecated('Use hasAdminSession')
  bool get hasAdminApiKey => hasAdminSession;

  void _snack(String message) {
    final m = adminScaffoldMessengerKey.currentState;
    if (m == null) return;
    m.clearSnackBars();
    m.showSnackBar(SnackBar(content: Text(message)));
  }

  Map<String, String> _authHeaders({String contentType = ''}) {
    final key = resolvedAdminApiKey;
    return {
      'Accept': 'application/json',
      if (contentType.isNotEmpty) 'Content-Type': contentType,
      if (key.isNotEmpty) 'Authorization': 'Bearer $key',
    };
  }

  Timer? _channelReorderTimer;
  Timer? _carouselReorderTimer;

  bool _httpOk(http.Response res) => res.statusCode >= 200 && res.statusCode < 300;

  Future<bool> _putJson(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (!hasAdminSession) return false;
    final uri = Uri.parse('$resolvedApiBaseUrl$path');
    try {
      final res = await http
          .put(
            uri,
            headers: _authHeaders(contentType: 'application/json'),
            body: jsonEncode(body),
          )
          .timeout(timeout);
      return _httpOk(res);
    } catch (_) {
      return false;
    }
  }

  Future<bool> _deleteApi(String path, {Duration timeout = const Duration(seconds: 12)}) async {
    if (!hasAdminSession) return false;
    final uri = Uri.parse('$resolvedApiBaseUrl$path');
    try {
      final res = await http
          .delete(uri, headers: _authHeaders())
          .timeout(timeout);
      return _httpOk(res);
    } catch (_) {
      return false;
    }
  }

  /// Saves locally immediately, pushes to server in background (fast endpoints first).
  Future<void> _saveLocalThenBackground(Future<bool> Function() push) async {
    _normalizeConfigForServer();
    await _saveLocalConfigOnly();
    if (!hasAdminSession) return;
    unawaited(_runBackgroundSync(push));
  }

  Future<void> _runBackgroundSync(Future<bool> Function() push) async {
    final ok = await push();
    if (!ok) {
      _needsServerPush = true;
      await _pushConfigToServer();
    }
  }

  Future<bool> _pushChannelUpsert(ChannelDto c) =>
      _putJson('/api/v1/admin/channels/${c.id}', c.toJson());

  Future<bool> _pushChannelDelete(int id) =>
      _deleteApi('/api/v1/admin/channels/$id');

  Future<bool> _pushChannelReorder() => _putJson(
        '/api/v1/admin/channels/reorder',
        {'ids': _config.channels.map((c) => c.id).toList()},
      );

  Future<bool> _pushCarouselReplace() => _putJson(
        '/api/v1/admin/carousel',
        {'slides': _config.carousel.map((s) => s.toJson()).toList()},
      );

  Future<bool> _pushMalipoUpsert(MalipoPlanDto m) =>
      _putJson('/api/v1/admin/malipo-plans/${Uri.encodeComponent(m.id)}', m.toJson());

  Future<bool> _pushMalipoDelete(String id) =>
      _deleteApi('/api/v1/admin/malipo-plans/${Uri.encodeComponent(id)}');

  Future<bool> _pushLiveUpsert(LiveMatchDto m) =>
      _putJson('/api/v1/admin/live-matches/${m.id}', m.toJson());

  Future<bool> _pushLiveDelete(int id) =>
      _deleteApi('/api/v1/admin/live-matches/$id');

  Future<bool> _pushCustomerCareWhatsapp() => _putJson(
        '/api/v1/admin/settings/customer-care',
        {'customerCareWhatsapp': _config.customerCareWhatsapp},
      );

  Future<Map<String, dynamic>?> _readAppUpdatePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKeyAppUpdate);
    if (raw == null || raw.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      await prefs.remove(_prefsKeyAppUpdate);
      return null;
    }
  }

  Future<void> _writeAppUpdatePrefs(AppConfig c) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKeyAppUpdate, jsonEncode(_appUpdateSnapshot(c)));
  }

  Future<void> _overlayAppUpdateFromPrefs() async {
    final saved = await _readAppUpdatePrefs();
    if (saved != null && _appUpdateIsMeaningful(saved)) {
      _applyAppUpdateSnapshot(_config, saved);
    }
  }

  Future<bool> _pushAppUpdatePolicyToServer() async {
    if (!hasAdminSession) return false;

    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/settings/app-update');
    final headers = _authHeaders(contentType: 'application/json');
    final body = jsonEncode(_appUpdateSnapshot(_config));

    Future<http.Response> sendPut() =>
        http.put(uri, headers: headers, body: body).timeout(const Duration(seconds: 20));
    Future<http.Response> sendPost() =>
        http.post(uri, headers: headers, body: body).timeout(const Duration(seconds: 20));

    for (final send in [sendPut, sendPost]) {
      try {
        final res = await send();
        if (res.statusCode >= 200 && res.statusCode < 300) {
          _lastSyncError = null;
          return true;
        }
        if (res.statusCode != 404 && res.statusCode != 405) {
          _lastSyncError =
              'Update policy save failed (${res.statusCode}): ${res.body.length > 200 ? '${res.body.substring(0, 200)}…' : res.body}';
          return false;
        }
      } catch (e) {
        _lastSyncError = 'Update policy save failed: $e';
        return false;
      }
    }

    await _pushConfigToServer();
    return _lastSyncError == null || _lastSyncError!.isEmpty;
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    await p.remove('supaadmin_admin_jwt_v1');

    var jwt = p.getString(_prefsJwt);
    if (jwt == null || jwt.isEmpty) {
      // Migrate old API key to JWT if possible, but since we can't, just clear
    }

    _jwt = (jwt ?? '').trim();

    var raw = p.getString(_prefsKey);
    if (raw == null || raw.isEmpty) {
      raw = p.getString(_prefsKeyLegacy);
    }

    if (raw != null && raw.isNotEmpty) {
      try {
        final parsed = AppConfig.fromJsonString(raw);
        if (_looksLikeBundledDemo(parsed)) {
          _config = _emptyProductionConfig();
        } else {
          _config = parsed;
          if (_config.configVersion < 2) {
            _config.configVersion = 2;
          }
        }
      } catch (_) {
        _config = _emptyProductionConfig();
      }
    } else {
      _config = _emptyProductionConfig();
    }

    await _overlayAppUpdateFromPrefs();

    await p.setString(_prefsKey, _config.toJsonString());
    await _writeAppUpdatePrefs(_config);
    await p.remove(_prefsKeyLegacy);

    _loaded = true;
    notifyListeners();

    if (hasAdminSession) {
      await pullConfigFromServer();
      await Future.wait([refreshPaymentHealth(), refreshPaymentProvider()]);
    }
    _ensureAutoSyncRetryLoop();
  }

  static bool _isRateLimitedResponse(int statusCode, String body) {
    if (statusCode == 429) return true;
    final lower = body.toLowerCase();
    return lower.contains('rate limited') || lower.contains('too many requests');
  }

  /// Railway (and similar edges) throttle by IP. Retrying a 429 deepens the
  /// cool-down, so login must fail fast and ask the operator to wait.
  static int _retryAfterSeconds(http.Response res) {
    final header = res.headers['retry-after'] ?? res.headers['Retry-After'];
    if (header != null) {
      final asInt = int.tryParse(header.trim());
      if (asInt != null && asInt > 0) return asInt.clamp(15, 180);
      final when = DateTime.tryParse(header.trim());
      if (when != null) {
        final secs = when.difference(DateTime.now()).inSeconds;
        if (secs > 0) return secs.clamp(15, 180);
      }
    }
    return 60;
  }

  /// Prefix used by [LoginScreen] to start a local cooldown (do not retry).
  static const rateLimitedLoginPrefix = 'RATE_LIMITED:';

  Future<String?> login(String password) async {
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/auth/admin-login');
    // Network blips only — never retry HTTP 429 (edge budget).
    const maxNetworkAttempts = 2;
    Object? lastError;

    for (var attempt = 0; attempt < maxNetworkAttempts; attempt++) {
      try {
        final res = await http
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
              },
              body: jsonEncode({'password': password}),
            )
            .timeout(const Duration(seconds: 15));

        if (res.statusCode == 200) {
          final decoded = jsonDecode(res.body);
          if (decoded is Map && decoded['ok'] == true && decoded['token'] is String) {
            final token = decoded['token'] as String;
            await saveRuntimeSyncSettings(jwt: token);
            return null; // success
          }
          return 'Login failed: unexpected server response.';
        }

        if (res.statusCode == 401) {
          return 'Invalid password.';
        }

        if (_isRateLimitedResponse(res.statusCode, res.body)) {
          final wait = _retryAfterSeconds(res);
          return '$rateLimitedLoginPrefix$wait';
        }

        final snippet = res.body.length > 120 ? '${res.body.substring(0, 120)}…' : res.body;
        return 'Login failed: ${res.statusCode} $snippet';
      } catch (e) {
        lastError = e;
        if (attempt < maxNetworkAttempts - 1) {
          await Future<void>.delayed(Duration(milliseconds: 700 * (attempt + 1)));
          continue;
        }
      }
    }
    return 'Login error: $lastError';
  }

  Future<void> logout() async {
    await saveRuntimeSyncSettings(jwt: '');
  }

  Future<void> saveRuntimeSyncSettings({
    required String jwt,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    if (jwt.isEmpty) {
      await prefs.remove(_prefsJwt);
      _jwt = '';
    } else {
      await prefs.setString(_prefsJwt, jwt);
      _jwt = jwt;
    }

    notifyListeners();
    if (hasAdminSession) {
      await pullConfigFromServer();
      await Future.wait([refreshPaymentHealth(), refreshPaymentProvider()]);
    }
    _ensureAutoSyncRetryLoop();
  }

  @override
  void dispose() {
    _syncRetryTimer?.cancel();
    _channelReorderTimer?.cancel();
    _carouselReorderTimer?.cancel();
    super.dispose();
  }

  void _ensureAutoSyncRetryLoop() {
    _syncRetryTimer?.cancel();
    if (!hasAdminSession) return;
    _syncRetryTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!hasAdminSession || _syncing) return;
      if (_needsServerPush) {
        _pushConfigToServer();
      }
    });
  }

  void _normalizeConfigForServer() {
    final validChannelIds = _config.channels.map((c) => c.id).toSet();
    _config.carousel.removeWhere((s) => !validChannelIds.contains(s.channelId));
  }

  Future<void> pullConfigFromServer() {
    if (!hasAdminSession) return Future<void>.value();
    final existing = _pullInflight;
    if (existing != null) return existing;
    final run = _pullConfigFromServerBody();
    _pullInflight = run;
    return run.whenComplete(() {
      if (identical(_pullInflight, run)) _pullInflight = null;
    });
  }

  Future<void> _pullConfigFromServerBody() async {
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/export').replace(
      queryParameters: {'_': DateTime.now().millisecondsSinceEpoch.toString()},
    );
    try {
      http.Response? res;
      Object? netError;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          res = await http
              .get(
                uri,
                headers: {
                  ..._authHeaders(),
                  'Cache-Control': 'no-cache',
                },
              )
              .timeout(const Duration(seconds: 20));
          if (res.statusCode < 500) break;
          netError = 'HTTP ${res.statusCode}';
        } catch (e) {
          netError = e;
          res = null;
        }
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
      if (res == null) {
        _lastSyncError = 'Load failed: ${adminFormatError(netError ?? 'timeout')}';
        notifyListeners();
        return;
      }
      if (res.statusCode == 401 || res.statusCode == 403) {
        _lastSyncError =
            'Unauthorized — password si sahihi; ingia tena.';
        notifyListeners();
        return;
      }
      if (res.statusCode == 503) {
        _lastSyncError = 'API unavailable (503). Set DATABASE_URL and ADMIN_APP_PASSWORD on Railway.';
        notifyListeners();
        return;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        _lastSyncError = 'Load failed (${res.statusCode}): ${res.body.length > 180 ? '${res.body.substring(0, 180)}…' : res.body}';
        notifyListeners();
        return;
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) {
        _lastSyncError = 'Server did not return a JSON object.';
        notifyListeners();
        return;
      }
      final j = Map<String, dynamic>.from(decoded);
      if (j['ok'] != true) {
        _lastSyncError = 'Invalid export response (ok != true)';
        notifyListeners();
        return;
      }
      j.remove('ok');
      j.remove('configSyncedAt');
      final beforePull = _appUpdateSnapshot(_config);
      final savedPrefs = await _readAppUpdatePrefs();
      final localChannelUrls = <int, String>{
        for (final ch in _config.channels)
          if (normalizeStreamUrl(ch.url).isNotEmpty) ch.id: normalizeStreamUrl(ch.url),
      };
      final healed = <ChannelDto>[];
      try {
        _config = AppConfig.fromJson(j);
        // Server is the source of truth. If it has no link but this device still
        // has one, write that link back — showing it only on screen left the
        // player with nothing to open.
        for (final ch in _config.channels) {
          if (ch.url.isNotEmpty) continue;
          final local = localChannelUrls[ch.id];
          if (local == null || local.isEmpty) continue;
          ch.url = local;
          healed.add(ch);
        }
      } catch (e, st) {
        _lastSyncError = 'Could not parse server config: $e';
        assert(() {
          debugPrint('AppConfig.fromJson failed: $e\n$st');
          return true;
        }());
        notifyListeners();
        return;
      }

      final fromServer = _appUpdateSnapshot(_config);
      if (_appUpdateIsMeaningful(fromServer)) {
        _applyAppUpdateSnapshot(_config, fromServer);
      } else {
        final keep = savedPrefs ?? beforePull;
        if (_appUpdateIsMeaningful(keep)) {
          _applyAppUpdateSnapshot(_config, keep);
          unawaited(_pushAppUpdatePolicyToServer());
        }
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, _config.toJsonString());
      await _writeAppUpdatePrefs(_config);
      _lastSyncError = null;
      notifyListeners();
      for (final ch in healed) {
        unawaited(_pushChannelUpsert(ch));
      }
    } catch (e) {
      _lastSyncError = 'Could not load from server: $e';
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>?> _paymentsGet(
    Map<String, String> query, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse('$resolvedApiBaseUrl/api/v1/admin/payments').replace(
      queryParameters: {...query, '_': DateTime.now().millisecondsSinceEpoch.toString()},
    );
    final res = await http
        .get(uri, headers: {..._authHeaders(), 'Cache-Control': 'no-cache'})
        .timeout(timeout);
    if (res.statusCode == 404) {
      throw Exception('Backend haijasasishwa: deploy API mpya kwenye Railway (admin/payments).');
    }
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw Exception('Hakuna ruhusa — ingia tena kama admin.');
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('Seva ilijibu HTTP ${res.statusCode}');
    }
    final decoded = jsonDecode(res.body);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  /// Loads the transactions list. [append] fetches the next page.
  Future<void> refreshPayments({String? filter, String? query, bool append = false}) async {
    if (!hasAdminSession) return;
    if (filter != null) _paymentsFilter = filter;
    if (query != null) _paymentsQuery = query;
    _loadingPayments = true;
    _paymentsError = null;
    notifyListeners();
    try {
      final data = await _paymentsGet({
        'filter': _paymentsFilter,
        if (_paymentsQuery.trim().isNotEmpty) 'q': _paymentsQuery.trim(),
        'limit': '40',
        'offset': append ? '${_payments.length}' : '0',
      });
      if (data == null) throw Exception('Jibu la seva si sahihi');
      final items = [
        for (final e in (data['items'] as List<dynamic>? ?? const []))
          if (e is Map<String, dynamic>) PaymentTxn.fromJson(e),
      ];
      _payments = append ? [..._payments, ...items] : items;
      _paymentsTotal = (data['total'] as num?)?.toInt() ?? _payments.length;
      final s = data['summary'];
      if (s is Map<String, dynamic>) _paymentsSummary = PaymentsSummary.fromJson(s);
    } catch (e) {
      _paymentsError = adminFormatError(e);
    } finally {
      _loadingPayments = false;
      notifyListeners();
    }
  }

  /// Cheap poll used for the nav badge (does not touch the visible list).
  Future<void> refreshPaymentsBadge() async {
    if (!hasAdminSession) return;
    try {
      final data = await _paymentsGet({'filter': 'attention', 'limit': '1'}, timeout: const Duration(seconds: 12));
      final s = data?['summary'];
      if (s is Map<String, dynamic>) {
        final next = PaymentsSummary.fromJson(s);
        if (next.attention != _paymentsSummary.attention || next.total != _paymentsSummary.total) {
          _paymentsSummary = next;
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  void _replacePayment(Map<String, dynamic>? raw) {
    if (raw == null) return;
    final next = PaymentTxn.fromJson(raw);
    _payments = [for (final p in _payments) p.orderId == next.orderId ? next : p];
  }

  Future<({bool ok, String message})> _paymentAction(
    String orderId,
    String action,
    Map<String, dynamic> body,
    String Function(Map<String, dynamic> data) okMessage,
  ) async {
    if (!hasAdminSession) return (ok: false, message: 'Ingia kama admin kwanza');
    if (_busyPaymentIds.contains(orderId)) return (ok: false, message: 'Tafadhali subiri…');
    _busyPaymentIds.add(orderId);
    notifyListeners();
    try {
      final uri = Uri.parse(
        '$resolvedApiBaseUrl/api/v1/admin/payments/${Uri.encodeComponent(orderId)}/$action',
      );
      final res = await http
          .post(uri, headers: _authHeaders(contentType: 'application/json'), body: jsonEncode(body))
          .timeout(const Duration(seconds: 40));
      Map<String, dynamic> data = const {};
      try {
        final d = jsonDecode(res.body);
        if (d is Map<String, dynamic>) data = d;
      } catch (_) {}
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final err = (data['error'] ?? data['message'] ?? 'HTTP ${res.statusCode}').toString();
        return (ok: false, message: err);
      }
      _replacePayment(data['payment'] as Map<String, dynamic>?);
      unawaited(refreshPaymentsBadge());
      unawaited(refreshUsersFromServer());
      return (ok: true, message: okMessage(data));
    } catch (e) {
      return (ok: false, message: adminFormatError(e));
    } finally {
      _busyPaymentIds.remove(orderId);
      notifyListeners();
    }
  }

  Future<({bool ok, String message})> approvePayment(String orderId, {String note = ''}) {
    return _paymentAction(orderId, 'approve', {'note': note}, (d) {
      final until = (d['premiumUntilMs'] as num?)?.toInt();
      final already = d['alreadyUnlocked'] == true;
      if (already) return 'Mteja alikuwa tayari amefunguliwa';
      if (until == null) return 'Mteja amepandishwa daraja';
      final dt = DateTime.fromMillisecondsSinceEpoch(until);
      String two(int n) => n.toString().padLeft(2, '0');
      return 'Mteja amepandishwa hadi ${two(dt.day)}.${two(dt.month)}.${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
    });
  }

  Future<({bool ok, String message})> rejectPayment(String orderId, {String reason = ''}) {
    return _paymentAction(orderId, 'reject', {'reason': reason}, (_) => 'Muamala umekataliwa');
  }

  /// Re-checks the order with SonicPesa right now.
  Future<({bool ok, String message})> recheckPayment(String orderId) {
    return _paymentAction(orderId, 'refresh', const {}, (d) {
      final p = d['payment'];
      final unlocked = p is Map<String, dynamic> && p['unlocked'] == true;
      final gw = (d['gatewayStatus'] ?? '').toString();
      if (unlocked) return 'Imethibitishwa na SonicPesa — mteja amefunguliwa';
      return 'SonicPesa: ${gw.isEmpty ? 'bado haijathibitika' : gw}';
    });
  }

  Future<void> refreshUsersFromServer() => pullConfigFromServer();

  Future<void> refreshPaymentProvider() async {
    if (!hasAdminSession) return;
    _loadingPaymentProvider = true;
    notifyListeners();
    try {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/settings/payment-provider').replace(
        queryParameters: {'_': DateTime.now().millisecondsSinceEpoch.toString()},
      );
      final res = await http
          .get(uri, headers: {..._authHeaders(), 'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 18));
      if (res.statusCode == 404) {
        _paymentProviderApiReady = false;
        _paymentProviderStatusHint =
            'Backend haijasasishwa: deploy API mpya kwenye Railway (payment-provider routes).';
        return;
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        _paymentProviderApiReady = false;
        _paymentProviderStatusHint = 'Haikuweza kusoma mipangilio ya malipo (HTTP ${res.statusCode}).';
        return;
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic>) return;
      _paymentProviderApiReady = true;
      _paymentProviderStatusHint = null;
      _paymentProvider = (decoded['paymentProvider'] ?? 'sonicpesa').toString();
      _paymentProviderConfigured = _jsonBool(decoded['configured']);
      _sonicConfigured = _jsonBool(decoded['sonicConfigured']);
    } catch (_) {
      _paymentProviderApiReady = false;
      _paymentProviderStatusHint = 'Mtandao au seva haikupatikana.';
    } finally {
      _loadingPaymentProvider = false;
      notifyListeners();
    }
  }

  Future<bool> updatePaymentProvider(String next) async {
    if (!hasAdminSession || savingPaymentProvider) return false;
    if (!paymentProviderApiReady) {
      _snack(
        _paymentProviderStatusHint ??
            'Backend haijasasishwa. Deploy Supasoka API kwenye Railway kisha jaribu tena.',
      );
      return false;
    }
    if (!sonicConfigured) {
      _snack(
        'SONICPESA_API_KEY haipo kwenye Supasoka Railway. Nakili kutoka EaMax → Variables, kisha Redeploy.',
      );
      return false;
    }
    _savingPaymentProvider = true;
    notifyListeners();
    try {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/settings/payment-provider');
      final res = await http
          .put(
            uri,
            headers: _authHeaders(contentType: 'application/json'),
            body: jsonEncode({'paymentProvider': 'sonicpesa'}),
          )
          .timeout(const Duration(seconds: 22));
      Map<String, dynamic>? decoded;
      try {
        decoded = jsonDecode(res.body) as Map<String, dynamic>?;
      } catch (_) {}
      if (res.statusCode < 200 || res.statusCode >= 300) {
        final err = decoded?['error'];
        final msg = err is Map
            ? (err['message'] ?? err['code'])?.toString()
            : decoded?['error']?.toString();
        _snack(msg?.isNotEmpty == true ? msg! : 'Could not verify payment provider (${res.statusCode})');
        return false;
      }
      _paymentProvider = 'sonicpesa';
      _paymentProviderConfigured = decoded?['configured'] != false;
      await refreshPaymentProvider();
      _snack('SonicPesa — malipo yote yanaenda kwenye akaunti yako ya SonicPesa (sawa na EaMax).');
      return true;
    } catch (e) {
      _snack('Could not verify payment provider: $e');
      return false;
    } finally {
      _savingPaymentProvider = false;
      notifyListeners();
    }
  }

  Future<void> refreshPaymentHealth() async {
    if (!hasAdminSession) return;
    _loadingPaymentHealth = true;
    notifyListeners();
    try {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/payment-health').replace(
        queryParameters: {'_': DateTime.now().millisecondsSinceEpoch.toString()},
      );
      final res = await http
          .get(
            uri,
            headers: {
              ..._authHeaders(),
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return;
      }
      final decoded = jsonDecode(res.body);
      if (decoded is! Map<String, dynamic> || decoded['ok'] != true) {
        return;
      }
      final summaryRaw = decoded['summary'];
      if (summaryRaw is Map) {
        _paymentHealthSummary = {
          for (final e in summaryRaw.entries)
            e.key.toString(): int.tryParse('${e.value}') ?? 0,
        };
      }
      final recentRaw = decoded['recent'];
      if (recentRaw is List) {
        _paymentHealthRecent = recentRaw
            .whereType<Map>()
            .map(
              (r) => <String, String?>{
                'orderId': r['orderId']?.toString(),
                'publicId': r['publicId']?.toString(),
                'planId': r['planId']?.toString(),
                'amountTzs': r['amountTzs']?.toString(),
                'status': r['status']?.toString(),
                'createdAt': r['createdAt']?.toString(),
              },
            )
            .toList(growable: false);
      }
      final dailyRaw = decoded['dailyRevenue'];
      if (dailyRaw is List) {
        _paymentDailyRevenue = dailyRaw
            .whereType<Map>()
            .map(
              (r) => <String, String?>{
                'day': r['day']?.toString(),
                'count': r['count']?.toString(),
                'totalTzs': r['totalTzs']?.toString(),
              },
            )
            .toList(growable: false);
      } else {
        _paymentDailyRevenue = const [];
      }
      _revenueTodayDay = decoded['revenueTodayDay']?.toString() ?? '';
    } catch (_) {
      // Keep dashboard usable even if health endpoint is temporarily unavailable.
    } finally {
      _loadingPaymentHealth = false;
      notifyListeners();
    }
  }

  /// Ensures viewer accounts from `POST /public/register-user` are in the next import payload.
  Future<void> _mergeRegisteredUsersFromApi() async {
    if (!hasAdminSession) return;
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/users').replace(
      queryParameters: {'_': DateTime.now().millisecondsSinceEpoch.toString()},
    );
    try {
      final r = await http
          .get(
            uri,
            headers: {
              ..._authHeaders(),
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(const Duration(seconds: 22));
      if (r.statusCode < 200 || r.statusCode >= 300) return;
      final decoded = jsonDecode(r.body);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['ok'] != true) return;
      final list = decoded['users'];
      if (list is! List<dynamic>) return;
      final indexById = <String, int>{
        for (var i = 0; i < _config.users.length; i++) _config.users[i].id: i,
      };
      for (final raw in list) {
        if (raw is! Map) continue;
        final m = Map<String, dynamic>.from(raw);
        final id = '${m['id'] ?? ''}'.trim();
        if (id.isEmpty) continue;
        final fresh = UserDto.fromJson(m);
        final at = indexById[id];
        if (at != null) {
          // The server is the authority on a subscription. Keep the local list in step
          // so a stale copy never shows (or pushes back) an old expiry.
          _config.users[at] = fresh;
        } else {
          indexById[id] = _config.users.length;
          _config.users.add(fresh);
        }
      }
    } catch (_) {}
  }

  /// Public sync method — full catalog push (manual dashboard sync).
  Future<void> syncToServer() async {
    if (hasAdminSession) {
      await _mergeRegisteredUsersFromApi();
    }
    await _pushConfigToServer();
  }

  Future<void> _pushConfigToServer() async {
    if (!hasAdminSession) {
      _lastSyncError =
          'Hakuna JWT — ingia tena kwenye Mpangilio';
      notifyListeners();
      _snack(_lastSyncError!);
      return;
    }
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/import');
    _normalizeConfigForServer();
    _syncing = true;
    _lastSyncError = null;
    notifyListeners();

    Object? lastErr;
    http.Response? res;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        res = await http
            .post(
              uri,
              headers: {
                ..._authHeaders(contentType: 'application/json'),
                'Cache-Control': 'no-cache',
              },
              body: jsonEncode(_config.toCatalogSyncJson()),
            )
            .timeout(const Duration(seconds: 45));
        break;
      } catch (e) {
        lastErr = e;
        if (attempt < 2) {
          await Future<void>.delayed(Duration(milliseconds: 400 * (1 << attempt)));
        }
      }
    }

    try {
      if (res == null) {
        _lastSyncError = 'Sync failed: $lastErr';
        _needsServerPush = true;
      } else if (res.statusCode == 401 || res.statusCode == 403) {
        _lastSyncError = 'Unauthorized — login again with your admin password.';
        _needsServerPush = false;
      } else if (res.statusCode == 503) {
        _lastSyncError = 'Database unavailable (503). Check Railway DATABASE_URL.';
        _needsServerPush = true;
      } else if (res.statusCode >= 200 && res.statusCode < 300) {
        _lastSyncError = null;
        _needsServerPush = false;
      } else {
        _lastSyncError = 'Sync failed (${res.statusCode}): ${res.body.length > 200 ? '${res.body.substring(0, 200)}…' : res.body}';
        _needsServerPush = true;
      }
    } finally {
      _syncing = false;
      notifyListeners();
      if (_lastSyncError != null && _lastSyncError!.isNotEmpty) {
        _snack(_lastSyncError!);
      }
    }
  }

  Future<void> _persist() async {
    _normalizeConfigForServer();
    await _saveLocalConfigOnly();
    if (hasAdminSession) {
      await _pushConfigToServer();
    }
  }

  Future<void> _saveLocalConfigOnly() async {
    _normalizeConfigForServer();
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsKey, _config.toJsonString());
    await _writeAppUpdatePrefs(_config);
    notifyListeners();
  }

  Future<void> replaceConfig(AppConfig next) async {
    _config = next;
    await _persist();
  }

  Future<void> resetToDefaults() async {
    _config = _emptyProductionConfig();
    await _persist();
  }

  Future<void> setCustomerCareWhatsapp(String raw) async {
    _config.customerCareWhatsapp = normalizeCustomerCareWhatsapp(raw);
    await _saveLocalThenBackground(_pushCustomerCareWhatsapp);
  }

  Future<void> setAppUpdatePolicy({
    required bool forceUpdateEnabled,
    required int minAndroidBuild,
    required String minAndroidVersion,
    required String latestAndroidVersion,
    required int latestAndroidBuild,
    String? playStoreUrl,
  }) async {
    _config.forceUpdateEnabled = forceUpdateEnabled;
    _config.minAndroidBuild = minAndroidBuild < 0 ? 0 : minAndroidBuild;
    _config.minAndroidVersion = minAndroidVersion.trim();
    _config.latestAndroidVersion = latestAndroidVersion.trim();
    _config.latestAndroidBuild = latestAndroidBuild < 0 ? 0 : latestAndroidBuild;
    final storeUrl = playStoreUrl?.trim() ?? '';
    if (storeUrl.isNotEmpty) {
      _config.playStoreUrl = storeUrl;
    }

    await _writeAppUpdatePrefs(_config);
    await _saveLocalConfigOnly();

    if (!hasAdminSession) return;

    _savingAppUpdatePolicy = true;
    _lastSyncError = null;
    notifyListeners();

    try {
      await _pushAppUpdatePolicyToServer();
    } finally {
      _savingAppUpdatePolicy = false;
      notifyListeners();
      if (_lastSyncError != null && _lastSyncError!.isNotEmpty) {
        _snack(_lastSyncError!);
      }
    }
  }

  Future<void> upsertChannel(ChannelDto c) async {
    c.url = c.clearStreamUrl ? '' : normalizeStreamUrl(c.url);
    final i = _config.channels.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      final prev = _config.channels[i];
      final previousUrl = normalizeStreamUrl(prev.url);
      // A name/toggle save with a blank link must not erase the saved URL.
      // clearStreamUrl is set only when the editor field was cleared on purpose.
      if (!c.clearStreamUrl && c.url.isEmpty && previousUrl.isNotEmpty) {
        c.url = previousUrl;
      }
      _config.channels[i] = c;
    } else {
      _config.channels.add(c);
    }
    await _saveLocalThenBackground(() => _pushChannelUpsert(c));
  }

  Future<void> deleteChannel(int id) async {
    _config.channels.removeWhere((c) => c.id == id);
    await _saveLocalThenBackground(() => _pushChannelDelete(id));
  }

  /// `newIndex` arrives pre-adjusted for the removal at `oldIndex`
  /// (Flutter's `onReorderItem` contract) — don't decrement it again here.
  Future<void> reorderChannels(int oldIndex, int newIndex) async {
    final item = _config.channels.removeAt(oldIndex);
    _config.channels.insert(newIndex, item);
    _normalizeConfigForServer();
    await _saveLocalConfigOnly();
    _channelReorderTimer?.cancel();
    _channelReorderTimer = Timer(const Duration(milliseconds: 350), () {
      if (!hasAdminSession) return;
      unawaited(_runBackgroundSync(_pushChannelReorder));
    });
  }

  int nextChannelId() {
    if (_config.channels.isEmpty) return 0;
    return _config.channels.map((c) => c.id).reduce((a, b) => a > b ? a : b) + 1;
  }

  Future<void> upsertCarousel(int index, CarouselDto slide) async {
    if (index >= 0 && index < _config.carousel.length) {
      _config.carousel[index] = slide;
    } else {
      _config.carousel.add(slide);
    }
    await _saveLocalThenBackground(_pushCarouselReplace);
  }

  Future<void> removeCarouselAt(int index) async {
    if (index >= 0 && index < _config.carousel.length) {
      _config.carousel.removeAt(index);
      await _saveLocalThenBackground(_pushCarouselReplace);
    }
  }

  Future<void> addCarousel(CarouselDto slide) async {
    _config.carousel.add(slide);
    await _saveLocalThenBackground(_pushCarouselReplace);
  }

  /// `newIndex` arrives pre-adjusted for the removal at `oldIndex`
  /// (Flutter's `onReorderItem` contract) — don't decrement it again here.
  Future<void> reorderCarousel(int oldIndex, int newIndex) async {
    final item = _config.carousel.removeAt(oldIndex);
    _config.carousel.insert(newIndex, item);
    await _saveLocalConfigOnly();
    _carouselReorderTimer?.cancel();
    _carouselReorderTimer = Timer(const Duration(milliseconds: 350), () {
      if (!hasAdminSession) return;
      unawaited(_runBackgroundSync(_pushCarouselReplace));
    });
  }

  Future<void> upsertPackage(PackageDto p) async {
    final i = _config.premiumPackages.indexWhere((x) => x.id == p.id);
    if (i >= 0) {
      _config.premiumPackages[i] = p;
    } else {
      _config.premiumPackages.add(p);
    }
    await _persist();
  }

  Future<void> deletePackage(String id) async {
    _config.premiumPackages.removeWhere((p) => p.id == id);
    await _persist();
  }

  Future<void> upsertMalipo(MalipoPlanDto m) async {
    final i = _config.malipoPlans.indexWhere((x) => x.id == m.id);
    if (i >= 0) {
      _config.malipoPlans[i] = m;
    } else {
      _config.malipoPlans.add(m);
    }
    await _saveLocalThenBackground(() => _pushMalipoUpsert(m));
  }

  Future<void> deleteMalipo(String id) async {
    _config.malipoPlans.removeWhere((m) => m.id == id);
    await _saveLocalThenBackground(() => _pushMalipoDelete(id));
  }

  Future<void> upsertLive(LiveMatchDto m) async {
    final i = _config.liveMatches.indexWhere((x) => x.id == m.id);
    if (i >= 0) {
      _config.liveMatches[i] = m;
    } else {
      _config.liveMatches.add(m);
      _config.liveMatches.sort((a, b) => a.id.compareTo(b.id));
    }
    await _saveLocalThenBackground(() => _pushLiveUpsert(m));
  }

  Future<void> deleteLive(int id) async {
    _config.liveMatches.removeWhere((m) => m.id == id);
    await _saveLocalThenBackground(() => _pushLiveDelete(id));
  }

  int nextLiveId() {
    if (_config.liveMatches.isEmpty) return 0;
    return _config.liveMatches.map((m) => m.id).reduce((a, b) => a > b ? a : b) + 1;
  }

  /// Returns `true` when the server stored a notification row (push history).
  Future<bool> sendNotification({required String title, required String body, required String target}) async {
    if (hasAdminSession) {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/notify');
      final res = await http
          .post(
            uri,
            headers: _authHeaders(contentType: 'application/json'),
            body: jsonEncode({
              'title': title,
              'body': body,
              'target': target,
            }),
          )
          .timeout(const Duration(seconds: 25));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        String reason = '';
        try {
          final decoded = jsonDecode(res.body);
          if (decoded is Map) {
            final err = decoded['error'];
            if (err is String) {
              reason = err;
            } else if (err is Map && err['message'] != null) {
              reason = '${err['message']}';
            }
          }
        } catch (_) {}
        if (reason.trim().isEmpty) {
          reason = 'HTTP ${res.statusCode}';
        }
        throw Exception('Push send failed (${res.statusCode}): $reason');
      }
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map) {
          final persistFail = decoded['notificationPersistError'] != null &&
              decoded['notificationPersistError'].toString().trim().isNotEmpty;
          final n = decoded['notification'];
          if (n is Map) {
            final entry = NotificationEntryDto.fromJson(Map<String, dynamic>.from(n));
            _config.notificationLog.removeWhere((x) => x.id == entry.id);
            _config.notificationLog.insert(0, entry);
            notifyListeners();
            final p = await SharedPreferences.getInstance();
            await p.setString(_prefsKey, _config.toJsonString());
            return true;
          }
          if (persistFail) {
            return false;
          }
          final id = DateTime.now().millisecondsSinceEpoch.toString();
          _config.notificationLog.insert(
            0,
            NotificationEntryDto(
              id: id,
              title: title,
              body: body,
              target: target,
              createdAt: DateTime.now().toUtc().toIso8601String(),
            ),
          );
          notifyListeners();
          final p = await SharedPreferences.getInstance();
          await p.setString(_prefsKey, _config.toJsonString());
          return false;
        }
      } catch (_) {}
    }
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    _config.notificationLog.insert(
      0,
      NotificationEntryDto(
        id: id,
        title: title,
        body: body,
        target: target,
        createdAt: DateTime.now().toUtc().toIso8601String(),
      ),
    );
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsKey, _config.toJsonString());
    return false;
  }

  Future<String> checkPushHealth() async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/notify-health');
    final res = await http
        .get(
          uri,
          headers: {
            ..._authHeaders(),
            'Cache-Control': 'no-cache',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (res.statusCode >= 200 && res.statusCode < 300) {
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['message'] != null) {
          return '${decoded['message']}';
        }
      } catch (_) {}
      return 'Push configuration looks valid.';
    }
    String reason = '';
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is String) {
          reason = err;
        } else if (err is Map && err['message'] != null) {
          reason = '${err['message']}';
        }
      }
    } catch (_) {}
    if (reason.trim().isEmpty) {
      reason = 'HTTP ${res.statusCode}';
    }
    throw Exception(reason);
  }

  Future<void> sendExpiredReminder(UserDto user) async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/notify-user/${Uri.encodeComponent(user.id)}');
    const title = 'Kifurushi chako kimeisha';
    final body =
        'Mpendwa mteja, kifurushi chako kimeisha muda wake. Tafadhali lipia uendelee kufurahia vipindi vyetu bora sana.';
    final res = await http
        .post(
          uri,
          headers: _authHeaders(contentType: 'application/json'),
          body: jsonEncode({'title': title, 'body': body}),
        )
        .timeout(const Duration(seconds: 25));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String reason = '';
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map) {
          final err = decoded['error'];
          if (err is String) {
            reason = err;
          } else if (err is Map && err['message'] != null) {
            reason = '${err['message']}';
          }
        }
      } catch (_) {}
      throw Exception(reason.isEmpty ? 'HTTP ${res.statusCode}' : reason);
    }
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final persistRaw = decoded['notificationPersistError'];
        if (persistRaw != null && persistRaw.toString().trim().isNotEmpty) {
          _snack('Ujumbe umetumwa lakini historia haijahifadhiwa: ${persistRaw.toString().trim()}');
        }
        final n = decoded['notification'];
        if (n is Map) {
          final entry = NotificationEntryDto.fromJson(Map<String, dynamic>.from(n));
          _config.notificationLog.removeWhere((x) => x.id == entry.id);
          _config.notificationLog.insert(0, entry);
          notifyListeners();
          final p = await SharedPreferences.getInstance();
          await p.setString(_prefsKey, _config.toJsonString());
        }
      }
    } catch (_) {}
  }

  /// Sends the standard expired-subscription reminder to many viewers at once (server: `/notify-expired-batch`).
  Future<ExpiredBatchOutcome> sendExpiredRemindersBatch(List<UserDto> users) async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final ids = users.map((u) => u.id.trim()).where((id) => id.isNotEmpty).toList();
    const title = 'Kifurushi chako kimeisha';
    const body =
        'Mpendwa mteja, kifurushi chako kimeisha muda wake. Tafadhali lipia uendelee kufurahia vipindi vyetu bora sana.';
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/notify-expired-batch');
    final whole = await http
        .post(
          uri,
          headers: _authHeaders(contentType: 'application/json'),
          body: jsonEncode({'allExpired': true, 'title': title, 'body': body}),
        )
        .timeout(const Duration(seconds: 90));
    if (whole.statusCode >= 200 && whole.statusCode < 300) {
      return _expiredBatchFromResponse(whole);
    }
    if (whole.statusCode != 400) {
      throw Exception(_httpErrorReason(whole));
    }
    var sent = 0;
    var failed = 0;
    const chunkSize = 40;
    for (var i = 0; i < ids.length; i += chunkSize) {
      final chunk = ids.sublist(i, i + chunkSize > ids.length ? ids.length : i + chunkSize);
      final res = await http
          .post(
            uri,
            headers: _authHeaders(contentType: 'application/json'),
            body: jsonEncode({'ids': chunk, 'title': title, 'body': body}),
          )
          .timeout(const Duration(seconds: 50));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw Exception(_httpErrorReason(res));
      }
      final part = _expiredBatchFromResponse(res);
      sent += part.sent;
      failed += part.failed;
    }
    return ExpiredBatchOutcome(sent: sent, failed: failed);
  }

  String _httpErrorReason(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final err = decoded['error'];
        if (err is String && err.trim().isNotEmpty) return err.trim();
        if (err is Map && err['message'] != null) return '${err['message']}';
      }
    } catch (_) {}
    return 'HTTP ${res.statusCode}';
  }

  ExpiredBatchOutcome _expiredBatchFromResponse(http.Response res) {
    try {
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final persistRaw = decoded['notificationPersistError'];
        if (persistRaw != null && persistRaw.toString().trim().isNotEmpty) {
          _snack('Baadhi ya historia hazijahifadhiwa: ${persistRaw.toString().trim()}');
        }
        final sent = decoded['sent'];
        final failed = decoded['failed'];
        final s = sent is int ? sent : int.tryParse('$sent') ?? 0;
        final f = failed is int ? failed : int.tryParse('$failed') ?? 0;
        return ExpiredBatchOutcome(sent: s, failed: f);
      }
    } catch (_) {}
    return ExpiredBatchOutcome(sent: 0, failed: 0);
  }

  Future<void> deleteNotification(String id) async {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return;
    if (hasAdminSession) {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/notifications/${Uri.encodeComponent(trimmed)}');
      try {
        final res = await http
            .delete(
              uri,
              headers: _authHeaders(),
            )
            .timeout(const Duration(seconds: 25));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw Exception('Delete failed (${res.statusCode})');
        }
      } catch (e) {
        _snack('Delete notification failed: ${adminFormatError(e)}');
        return;
      }
    }
    _config.notificationLog.removeWhere((n) => n.id == trimmed);
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsKey, _config.toJsonString());
  }

  /// Clears the entire push history on the server (when signed in) and locally.
  /// Returns how many entries were removed from the local log.
  Future<int> clearAllNotifications() async {
    final count = _config.notificationLog.length;
    if (count == 0) return 0;
    if (hasAdminSession) {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/notifications');
      try {
        final res = await http
            .delete(
              uri,
              headers: _authHeaders(),
            )
            .timeout(const Duration(seconds: 25));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          throw Exception('Clear failed (${res.statusCode})');
        }
      } catch (e) {
        _snack('Clear notifications failed: ${adminFormatError(e)}');
        return 0;
      }
    }
    _config.notificationLog.clear();
    notifyListeners();
    final p = await SharedPreferences.getInstance();
    await p.setString(_prefsKey, _config.toJsonString());
    return count;
  }

  Future<void> upsertUser(UserDto u) async {
    final i = _config.users.indexWhere((x) => x.id == u.id);
    if (i >= 0) {
      _config.users[i] = u;
    } else {
      _config.users.add(u);
    }
    await _saveLocalConfigOnly();
  }

  /// Deletes the user (and their subscription) on the server first — only then
  /// drops them from the local list. Previously the local removal happened
  /// unconditionally even if the backend call failed, so the user vanished
  /// from the admin list while staying fully subscribed server-side.
  Future<void> deleteUser(String id) async {
    if (hasAdminSession) {
      final base = resolvedApiBaseUrl;
      final uri = Uri.parse('$base/api/v1/admin/users/${Uri.encodeComponent(id)}');
      try {
        final res = await http
            .delete(
              uri,
              headers: _authHeaders(),
            )
            .timeout(const Duration(seconds: 25));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          _snack('Kufuta mtumiaji kumeshindikana (${res.statusCode}). Jaribu tena.');
          return;
        }
      } catch (e) {
        _snack('Kufuta mtumiaji kumeshindikana: ${adminFormatError(e)}');
        return;
      }
    }
    _config.users.removeWhere((u) => u.id == id);
    await _saveLocalConfigOnly();
  }

  Future<bool> addUserPremiumDuration(String userId, Duration duration) async {
    final i = _config.users.indexWhere((x) => x.id == userId);
    if (i < 0) return false;
    final u = _config.users[i];
    final now = DateTime.now();
    var start = now;
    final existing = u.premiumUntilMs;
    if (existing != null) {
      final ex = DateTime.fromMillisecondsSinceEpoch(existing);
      if (ex.isAfter(now)) start = ex;
    }
    final end = start.add(duration);
    return setUserPremiumUntil(userId, end);
  }

  Future<bool> setUserPremiumUntil(String userId, DateTime? endUtc) async {
    final i = _config.users.indexWhere((x) => x.id == userId);
    if (i < 0) return false;
    final previous = _config.users[i];
    final next = endUtc == null
        ? previous.copyWith(clearPremiumUntilMs: true)
        : previous.copyWith(premiumUntilMs: endUtc.millisecondsSinceEpoch);
    _config.users[i] = next;
    notifyListeners();

    if (!hasAdminSession) {
      _lastSyncError = 'Ingia tena ili kuhifadhi premium kwenye seva.';
      _config.users[i] = previous;
      notifyListeners();
      _snack(_lastSyncError!);
      return false;
    }

    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/users/${Uri.encodeComponent(userId)}/premium');
    _syncing = true;
    _lastSyncError = null;
    notifyListeners();
    try {
      final res = await http
          .put(
            uri,
            headers: _authHeaders(contentType: 'application/json'),
            body: jsonEncode({
              'premiumUntilMs': endUtc?.millisecondsSinceEpoch,
            }),
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode >= 200 && res.statusCode < 300) {
        await _saveLocalConfigOnly();
        return true;
      }
      _config.users[i] = previous;
      _lastSyncError =
          'Premium haijahifadhiwa (${res.statusCode}). Jaribu tena.';
      await _saveLocalConfigOnly();
      return false;
    } catch (e) {
      _config.users[i] = previous;
      _lastSyncError = 'Premium haijahifadhiwa: ${adminFormatError(e)}';
      await _saveLocalConfigOnly();
      return false;
    } finally {
      _syncing = false;
      notifyListeners();
      if (_lastSyncError != null && _lastSyncError!.isNotEmpty) {
        _snack(_lastSyncError!);
      }
    }
  }

  Future<void> importJson(String raw) async {
    final next = AppConfig.fromJsonString(raw);
    await replaceConfig(next);
  }

  /// Irreversibly revokes premium for every currently-active user, including
  /// ones with a verified payment. Only call this after an explicit,
  /// unambiguous admin confirmation — there is no undo.
  Future<int> revokeAllPremium() async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final base = resolvedApiBaseUrl;
    final uri = Uri.parse('$base/api/v1/admin/maintenance/revoke-all-premium');
    final res = await http
        .post(uri, headers: _authHeaders(contentType: 'application/json'))
        .timeout(const Duration(seconds: 60));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String reason = '';
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map && decoded['error'] != null) {
          reason = '${decoded['error']}';
        }
      } catch (_) {}
      throw Exception(reason.isEmpty ? 'HTTP ${res.statusCode}' : reason);
    }
    final decoded = jsonDecode(res.body);
    final revoked = decoded is Map ? decoded['revoked'] : null;
    final count = revoked is int ? revoked : int.tryParse('$revoked') ?? 0;
    await refreshUsersFromServer();
    return count;
  }

  Future<void> refreshOffers({bool silent = false}) async {
    if (!hasAdminSession) return;
    if (!silent) {
      _loadingOffers = true;
      notifyListeners();
    }
    try {
      final uri = Uri.parse('$resolvedApiBaseUrl/api/v1/admin/offers');
      final res = await http
          .get(uri, headers: {..._authHeaders(), 'Cache-Control': 'no-cache'})
          .timeout(const Duration(seconds: 20));
      if (res.statusCode < 200 || res.statusCode >= 300) {
        if (!silent) _snack('Imeshindwa kupakia ofa (HTTP ${res.statusCode})');
        return;
      }
      final decoded = jsonDecode(res.body);
      if (decoded is Map) {
        final serverNow = (decoded['serverNowMs'] as num?)?.toInt();
        if (serverNow != null && serverNow > 0) {
          _offersServerClockOffsetMs =
              serverNow - DateTime.now().millisecondsSinceEpoch;
        }
        final raw = decoded['offers'];
        if (raw is List) {
          _offers = raw
              .whereType<Map>()
              .map((m) => PromotionalOffer.fromJson(Map<String, dynamic>.from(m)))
              .toList(growable: false);
        }
      }
    } catch (e) {
      if (!silent) _snack(adminFormatError(e));
    } finally {
      _loadingOffers = false;
      notifyListeners();
    }
  }

  Future<PromotionalOffer> createOffer({
    required String title,
    String subtitle = '',
    required String offerType,
    int discountPriceTzs = 0,
    int originalPriceTzs = 0,
    required int grantDurationMinutes,
    required int offerExpiresInMinutes,
    required int maxClaims,
    required String solidColor,
    bool notifyUsers = false,
  }) async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final uri = Uri.parse('$resolvedApiBaseUrl/api/v1/admin/offers');
    final res = await http
        .post(
          uri,
          headers: _authHeaders(contentType: 'application/json'),
          body: jsonEncode(<String, dynamic>{
            'title': title,
            'subtitle': subtitle,
            'offerType': offerType,
            'discountPriceTzs': discountPriceTzs,
            'originalPriceTzs': originalPriceTzs,
            'grantDurationMinutes': grantDurationMinutes,
            'offerExpiresInMinutes': offerExpiresInMinutes,
            'maxClaims': maxClaims,
            'solidColor': solidColor,
            'replaceActive': true,
            'notifyUsers': notifyUsers,
          }),
        )
        .timeout(const Duration(seconds: 30));
    final decoded = jsonDecode(res.body);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final err = decoded is Map ? decoded['error'] : null;
      throw Exception(err?.toString() ?? 'HTTP ${res.statusCode}');
    }
    if (decoded is Map) {
      final serverNow = (decoded['serverNowMs'] as num?)?.toInt();
      if (serverNow != null && serverNow > 0) {
        _offersServerClockOffsetMs =
            serverNow - DateTime.now().millisecondsSinceEpoch;
      }
    }
    final offerMap = decoded is Map && decoded['offer'] is Map
        ? Map<String, dynamic>.from(decoded['offer'] as Map)
        : <String, dynamic>{};
    final created = PromotionalOffer.fromJson(offerMap);
    // Apply optimistically right away so the modal closes instantly;
    // sync the full list silently in the background.
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _offers = <PromotionalOffer>[
      created,
      for (final existing in _offers)
        if (existing.id != created.id)
          existing.status == 'active'
              ? PromotionalOffer(
                  id: existing.id,
                  title: existing.title,
                  subtitle: existing.subtitle,
                  offerType: existing.offerType,
                  discountPriceTzs: existing.discountPriceTzs,
                  originalPriceTzs: existing.originalPriceTzs,
                  grantDurationMinutes: existing.grantDurationMinutes,
                  expiresAtMs: existing.expiresAtMs,
                  maxClaims: existing.maxClaims,
                  claimedCount: existing.claimedCount,
                  remainingClaims: existing.remainingClaims,
                  status: 'closed',
                  solidColor: existing.solidColor,
                  createdAtMs: existing.createdAtMs,
                  closedAtMs: existing.closedAtMs ?? nowMs,
                )
              : existing,
    ];
    notifyListeners();
    unawaited(refreshOffers(silent: true));
    return created;
  }

  Future<void> closeOffer(String offerId) async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final uri = Uri.parse(
      '$resolvedApiBaseUrl/api/v1/admin/offers/${Uri.encodeComponent(offerId)}/close',
    );
    final res = await http
        .post(uri, headers: _authHeaders(contentType: 'application/json'))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}');
    }
    await refreshOffers(silent: true);
  }

  Future<void> deleteOffer(String offerId) async {
    if (!hasAdminSession) {
      throw Exception('Not logged in. Please login again.');
    }
    final uri = Uri.parse(
      '$resolvedApiBaseUrl/api/v1/admin/offers/${Uri.encodeComponent(offerId)}',
    );
    final res = await http
        .delete(uri, headers: _authHeaders())
        .timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('HTTP ${res.statusCode}');
    }
    await refreshOffers(silent: true);
  }
}

class ExpiredBatchOutcome {
  ExpiredBatchOutcome({required this.sent, required this.failed});

  final int sent;
  final int failed;
}
