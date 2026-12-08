import 'dart:convert';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'api.dart';

final FlutterLocalNotificationsPlugin localNotifications = FlutterLocalNotificationsPlugin();
bool pushInitialized = false;

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

Future<void> setupPushNotifications() async {
  if (pushInitialized) return;
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    await localNotifications.initialize(const InitializationSettings(android: androidInit));
    const notificationsChannel = AndroidNotificationChannel(
      'fairy_tail_notifications_v21',
      'FAIRY TAIL Notifications',
      description: 'Guild announcements and app notifications',
      importance: Importance.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound('fairy_notification'),
    );
    const callsChannel = AndroidNotificationChannel(
      'fairy_tail_calls_v21',
      'FAIRY TAIL Calls',
      description: 'Incoming voice calls',
      importance: Importance.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound('fairy_ring'),
    );
    final android = localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(notificationsChannel);
    await android?.createNotificationChannel(callsChannel);
    await localNotifications
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
    await FirebaseMessaging.instance.requestPermission(alert: true, badge: true, sound: true);
    final token = await FirebaseMessaging.instance.getToken();
    if (token != null && token.isNotEmpty) {
      await Api.post('/api/notifications/register', {'token': token, 'platform': 'android'});
    }
    FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
      try {
        await Api.post('/api/notifications/register', {'token': newToken, 'platform': 'android'});
      } catch (e) {
        debugPrint('FCM token refresh failed: $e');
      }
    });
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      final title = message.notification?.title ?? 'FAIRY TAIL';
      final body = message.notification?.body ?? 'নতুন নোটিফিকেশন এসেছে।';
      // Chat messages and calls are already visible in the app while it is open.
      final type = message.data['type'];
      if (type == 'dm' || type == 'group' || type == 'incoming_call') return;
      final channelId = type == 'admin_broadcast' ? 'fairy_tail_notifications_v21' : 'fairy_tail_notifications_v21';
      await localNotifications.show(
        message.hashCode,
        title,
        body,
        const NotificationDetails(
          android: AndroidNotificationDetails(
            channelId,
            'FAIRY TAIL Notifications',
            channelDescription: 'Guild announcements and app notifications',
            playSound: true,
            sound: RawResourceAndroidNotificationSound('fairy_notification'),
            importance: Importance.max,
            priority: Priority.high,
            icon: '@mipmap/ic_launcher',
          ),
        ),
        payload: jsonEncode(message.data),
      );
    });
    pushInitialized = true;
  } catch (e) {
    debugPrint('Push notification setup failed: $e');
  }
}

Future<void> unregisterPush() async {
  try {
    final fcm = await FirebaseMessaging.instance.getToken();
    if (fcm != null && fcm.isNotEmpty) {
      await Api.delete('/api/notifications/unregister', {'token': fcm, 'platform': 'android'});
    }
  } catch (_) {}
}
