import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _androidChannelId = 'supasoka_high_importance';
const _androidChannelName = 'Supasoka Notifications';
const _androidChannelDescription = 'Match alerts and app updates';

final _localNotifications = FlutterLocalNotificationsPlugin();
const _prefsNotifPrompted = 'supasoka_notif_prompted_v1';
const _prefsDirectTopic = 'supasoka_direct_user_topic_v1';
const _prefsGoalAlertsAll = 'supasoka_goal_alerts_all_v1';
const _prefsFollowedMatches = 'supasoka_followed_goal_matches_v1';
const _topicGoalAlertsAll = 'goal_alerts_all';
const _topicGoalAlertsTanzania = 'goal_alerts_tanzania';

bool _firebaseReady = false;

/// FCM is only wired for Android/iOS — desktop & web skip push entirely.
bool get _pushSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (!_pushSupported) return;
  await Firebase.initializeApp();
}

class PushNotificationService {
  PushNotificationService._();

  static bool get isSupported => _pushSupported;

  static bool get isReady => _firebaseReady;

  /// Emits `'ratiba'` (etc.) when the user taps a push notification that targets a tab.
  static final ValueNotifier<String?> pendingOpenTab = ValueNotifier<String?>(null);

  static Future<void> initialize() async {
    if (!_pushSupported) return;

    try {
      await Firebase.initializeApp();
      _firebaseReady = true;
    } catch (e, st) {
      _firebaseReady = false;
      if (kDebugMode) {
        debugPrint('Firebase.initializeApp failed: $e\n$st');
      }
      return;
    }

    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

    const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidSettings);
    await _localNotifications.initialize(settings: initSettings);

    const androidChannel = AndroidNotificationChannel(
      _androidChannelId,
      _androidChannelName,
      description: _androidChannelDescription,
      importance: Importance.high,
    );
    final androidPlugin = _localNotifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(androidChannel);

    final messaging = FirebaseMessaging.instance;
    await messaging.setForegroundNotificationPresentationOptions(
      alert: true,
      badge: true,
      sound: true,
    );

    await messaging.register();

    await messaging.subscribeToTopic('all_users');
    await _syncSavedGoalAlertTopics();

    FirebaseMessaging.onMessage.listen(_showForegroundNotification);
    FirebaseMessaging.onMessageOpenedApp.listen(_logOpenedNotification);

    final initial = await messaging.getInitialMessage();
    if (initial != null) {
      _logOpenedNotification(initial);
    }
  }

  static Future<bool> shouldShowPermissionPrompt() async {
    if (!_firebaseReady) return false;
    final settings = await FirebaseMessaging.instance.getNotificationSettings();
    final alreadyAllowed = settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
    if (alreadyAllowed) return false;
    return true;
  }

  static Future<bool> requestPermissionFromPrompt() async {
    if (!_firebaseReady) return false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsNotifPrompted, true);
    final settings = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    final allowed = settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
    if (allowed) {
      final messaging = FirebaseMessaging.instance;
      await messaging.register();
      await messaging.subscribeToTopic('all_users');
      await _syncSavedGoalAlertTopics();
    }
    return allowed;
  }

  static Future<void> _showForegroundNotification(RemoteMessage message) async {
    final n = message.notification;
    if (n == null) return;

    const android = AndroidNotificationDetails(
      _androidChannelId,
      _androidChannelName,
      channelDescription: _androidChannelDescription,
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    );
    const details = NotificationDetails(android: android);

    await _localNotifications.show(
      id: message.hashCode,
      title: n.title ?? 'Supasoka',
      body: n.body ?? '',
      notificationDetails: details,
      payload: jsonEncode(message.data),
    );
  }

  static void _logOpenedNotification(RemoteMessage message) {
    if (kDebugMode) debugPrint('Notification opened');
    final openTab = message.data['openTab']?.toString().trim();
    if (openTab != null && openTab.isNotEmpty) {
      pendingOpenTab.value = openTab;
    }
  }

  static String _matchGoalTopic(String matchId) {
    final clean = matchId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return 'match_goal_$clean';
  }

  static Future<void> _syncSavedGoalAlertTopics() async {
    if (!_firebaseReady) return;
    final messaging = FirebaseMessaging.instance;
    final enabled = await isGlobalGoalAlertsEnabled();
    if (enabled) {
      await messaging.subscribeToTopic(_topicGoalAlertsAll);
      await messaging.subscribeToTopic(_topicGoalAlertsTanzania);
    } else {
      await messaging.unsubscribeFromTopic(_topicGoalAlertsAll);
      await messaging.unsubscribeFromTopic(_topicGoalAlertsTanzania);
    }
  }

  static Future<bool> isGlobalGoalAlertsEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefsGoalAlertsAll) ?? true;
  }

  static Future<void> setGlobalGoalAlertsEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsGoalAlertsAll, enabled);
    if (!_firebaseReady) return;
    final messaging = FirebaseMessaging.instance;
    if (enabled) {
      await messaging.subscribeToTopic(_topicGoalAlertsAll);
      await messaging.subscribeToTopic(_topicGoalAlertsTanzania);
    } else {
      await messaging.unsubscribeFromTopic(_topicGoalAlertsAll);
      await messaging.unsubscribeFromTopic(_topicGoalAlertsTanzania);
    }
  }

  static Future<Set<String>> getFollowedMatchIds() async {
    final prefs = await SharedPreferences.getInstance();
    final list = prefs.getStringList(_prefsFollowedMatches) ?? const <String>[];
    return list.toSet();
  }

  static Future<bool> toggleMatchGoalAlert(String matchId) async {
    final id = matchId.trim();
    if (id.isEmpty) return false;
    final prefs = await SharedPreferences.getInstance();
    final current = (prefs.getStringList(_prefsFollowedMatches) ?? const <String>[]).toList();
    final already = current.contains(id);
    if (already) {
      current.remove(id);
    } else {
      current.add(id);
      if (current.length > 80) {
        current.removeRange(0, current.length - 80);
      }
    }
    await prefs.setStringList(_prefsFollowedMatches, current);

    if (_firebaseReady) {
      final topic = _matchGoalTopic(id);
      try {
        if (already) {
          await FirebaseMessaging.instance.unsubscribeFromTopic(topic);
        } else {
          await FirebaseMessaging.instance.subscribeToTopic(topic);
        }
      } catch (_) {}
    }
    return !already;
  }

  static Future<void> syncAudienceTopics({required bool isPremium}) async {
    if (!_firebaseReady) return;
    final messaging = FirebaseMessaging.instance;
    if (isPremium) {
      await messaging.subscribeToTopic('premium_users');
      await messaging.unsubscribeFromTopic('free_users');
    } else {
      await messaging.subscribeToTopic('free_users');
      await messaging.unsubscribeFromTopic('premium_users');
    }
  }

  static Future<void> syncDirectUserTopic(String publicId) async {
    if (!_firebaseReady) return;
    final raw = publicId.trim();
    if (raw.isEmpty) return;
    final topic = 'user_${raw.replaceAll(RegExp(r'[^a-zA-Z0-9_.~%-]'), '_')}';
    final prefs = await SharedPreferences.getInstance();
    final old = prefs.getString(_prefsDirectTopic);
    final messaging = FirebaseMessaging.instance;
    if (old != null && old.isNotEmpty && old != topic) {
      try {
        await messaging.unsubscribeFromTopic(old);
      } catch (_) {}
    }
    await messaging.subscribeToTopic(topic);
    await prefs.setString(_prefsDirectTopic, topic);
  }
}
