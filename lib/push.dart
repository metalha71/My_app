import 'dart:convert';
import 'dart:typed_data';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'api.dart';

final FlutterLocalNotificationsPlugin localNotifications = FlutterLocalNotificationsPlugin();
bool pushInitialized = false;

const String _messageChannel = 'fairy_tail_messages_v2';
const String _callChannel = 'fairy_tail_calls_v2';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    const init = InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher'));
    await localNotifications.initialize(init);
    await _createNotificationChannels();
    await _showRemoteNotification(message, background: true);
  } catch (e) {
    debugPrint('Background notification failed: $e');
  }
}

Future<void> _createNotificationChannels() async {
  final android = localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  await android?.createNotificationChannel(const AndroidNotificationChannel(
    _messageChannel,
    'FAIRY TAIL Messages',
    description: 'FAIRY TAIL chat and app notifications',
    importance: Importance.high,
    playSound: true,
    sound: RawResourceAndroidNotificationSound('msg_in'),
    enableVibration: true,
  ));
  await android?.createNotificationChannel(const AndroidNotificationChannel(
    _callChannel,
    'FAIRY TAIL Incoming Calls',
    description: 'Incoming voice and video calls',
    importance: Importance.max,
    playSound: true,
    sound: RawResourceAndroidNotificationSound('ring_aurora'),
    enableVibration: true,
  ));
}

Future<void> _showRemoteNotification(RemoteMessage message, {bool background = false}) async {
  final data = message.data;
  final type = data['type']?.toString() ?? '';
  final title = data['title']?.toString() ?? message.notification?.title ?? 'FAIRY TAIL';
  final body = data['body']?.toString() ?? message.notification?.body ?? 'নতুন নোটিফিকেশন এসেছে।';
  final isCall = type == 'incoming_call';
  final details = AndroidNotificationDetails(
    isCall ? _callChannel : _messageChannel,
    isCall ? 'FAIRY TAIL Incoming Calls' : 'FAIRY TAIL Messages',
    channelDescription: isCall ? 'Incoming voice and video calls' : 'FAIRY TAIL chat and app notifications',
    importance: isCall ? Importance.max : Importance.high,
    priority: Priority.max,
    category: isCall ? AndroidNotificationCategory.call : AndroidNotificationCategory.message,
    visibility: isCall ? NotificationVisibility.public : NotificationVisibility.private,
    fullScreenIntent: isCall,
    ongoing: false,
    autoCancel: true,
    playSound: true,
    enableVibration: true,
    sound: RawResourceAndroidNotificationSound(isCall ? 'ring_aurora' : 'msg_in'),
    audioAttributesUsage: isCall ? AudioAttributesUsage.ringtone : AudioAttributesUsage.notification,
    vibrationPattern: isCall
        ? Int64List.fromList([0, 700, 350, 700, 350, 1000])
        : Int64List.fromList([0, 250, 150, 250]),
    ticker: isCall ? 'ইনকামিং কল' : 'FAIRY TAIL',
  );
  await localNotifications.show(
    message.messageId?.hashCode ?? DateTime.now().millisecondsSinceEpoch.remainder(0x7fffffff),
    title,
    body,
    NotificationDetails(android: details),
    payload: jsonEncode(data),
  );
}

Future<void> setupPushNotifications() async {
  if (pushInitialized) return;
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    await localNotifications.initialize(const InitializationSettings(android: androidInit));
    await _createNotificationChannels();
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
      // Incoming calls are handled by the in-app full-screen call page while foregrounded.
      if (message.data['type'] == 'incoming_call') return;
      await _showRemoteNotification(message);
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
