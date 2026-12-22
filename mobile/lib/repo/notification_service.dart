import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

class NotificationService {
  static final NotificationService _instance = NotificationService._internal();
  factory NotificationService() => _instance;

  NotificationService._internal();

  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  int? activeConversationId;

  Future<void> init() async {
    if (_initialized || kIsWeb) {
      _initialized = true;
      return;
    }

    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');
    const darwinSettings = DarwinInitializationSettings();
    const linuxSettings =
        LinuxInitializationSettings(defaultActionName: 'Open notification');
    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: darwinSettings,
      macOS: darwinSettings,
      linux: linuxSettings,
    );

    try {
      await _plugin.initialize(settings: initSettings);
      final androidPlugin =
          _plugin.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      await androidPlugin?.requestNotificationsPermission();
      final iosPlugin =
          _plugin.resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>();
      await iosPlugin?.requestPermissions(
        alert: true,
        badge: true,
        sound: true,
      );
      _initialized = true;
    } catch (e) {
      debugPrint('Notification init warning: $e');
    }
  }

  Future<void> showMessageNotification({
    required int conversationId,
    required String senderName,
    required String body,
    bool playSound = true,
  }) async {
    // Avoid notifying users about messages in the conversation they are viewing
    if (activeConversationId == conversationId) return;
    if (kIsWeb) return;
    if (!_initialized) {
      await init();
    }

    final androidDetails = AndroidNotificationDetails(
      'veyra_messages',
      'Veyra Messages',
      channelDescription: 'New incoming chat messages',
      importance: Importance.high,
      priority: Priority.high,
      playSound: playSound,
    );
    final darwinDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: playSound,
    );
    final details = NotificationDetails(
      android: androidDetails,
      iOS: darwinDetails,
    );

    try {
      await _plugin.show(
        id: conversationId,
        title: senderName,
        body: body,
        notificationDetails: details,
      );
    } catch (e) {
      debugPrint('Show notification warning: $e');
    }
  }

  Future<void> cancelForConversation(int conversationId) async {
    if (kIsWeb || !_initialized) return;
    try {
      await _plugin.cancel(id: conversationId);
    } catch (_) {}
  }

  Future<void> cancelAll() async {
    if (kIsWeb || !_initialized) return;
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }
}
