import 'dart:convert';
import 'dart:typed_data';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';

final FlutterLocalNotificationsPlugin localNotifications = FlutterLocalNotificationsPlugin();
bool pushInitialized = false;

const int _callNotificationId = 7001;
const List<String> _ringRaw = ['ring_aurora', 'ring_pulse', 'ring_marimba'];

Future<void> _initLocal() async {
  const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
  await localNotifications.initialize(const InitializationSettings(android: androidInit));
}

/// Channels carry the sound, so every ringtone choice has its own channel.
Future<void> _createChannels() async {
  final impl = localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
  if (impl == null) return;
  await impl.createNotificationChannel(AndroidNotificationChannel(
    'ft_messages_v2',
    'Messages',
    description: 'New chat messages',
    importance: Importance.max,
    playSound: true,
    sound: const RawResourceAndroidNotificationSound('msg_in'),
    enableVibration: true,
  ));
  for (int i = 0; i < _ringRaw.length; i++) {
    await impl.createNotificationChannel(AndroidNotificationChannel(
      'ft_call_$i',
      'Incoming calls (${_ringRaw[i]})',
      description: 'Ringing for incoming calls',
      importance: Importance.max,
      playSound: true,
      sound: RawResourceAndroidNotificationSound(_ringRaw[i]),
      enableVibration: true,
      vibrationPattern: Int64List.fromList([0, 900, 600, 900, 600, 900, 600, 900]),
      audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
    ));
  }
}

/// Full-screen incoming call notification (works while the app is in the background or closed).
Future<void> _showIncomingCall(Map<String, dynamic> data) async {
  await _initLocal();
  await _createChannels();
  final prefs = await SharedPreferences.getInstance();
  final tone = (prefs.getInt('t_ring') ?? 0).clamp(0, _ringRaw.length - 1);
  final name = (data['caller_name'] ?? data['title'] ?? 'FAIRY TAIL').toString();
  final video = data['kind'] == 'video';
  await localNotifications.show(
    _callNotificationId,
    name,
    video ? 'ইনকামিং ভিডিও কল' : 'ইনকামিং ভয়েস কল',
    NotificationDetails(
      android: AndroidNotificationDetails(
        'ft_call_$tone',
        'Incoming calls',
        channelDescription: 'Ringing for incoming calls',
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.call,
        fullScreenIntent: true,
        ongoing: true,
        autoCancel: false,
        timeoutAfter: 45000,
        visibility: NotificationVisibility.public,
        icon: '@mipmap/ic_launcher',
        playSound: true,
        sound: RawResourceAndroidNotificationSound(_ringRaw[tone]),
        enableVibration: true,
        vibrationPattern: Int64List.fromList([0, 900, 600, 900, 600, 900, 600, 900]),
        audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
        additionalFlags: Int32List.fromList([4]), // FLAG_INSISTENT: keep ringing until answered
      ),
    ),
    payload: jsonEncode({'type': 'incoming_call', 'call_id': data['call_id']}),
  );
}

Future<void> cancelCallNotification() async {
  try {
    await localNotifications.cancel(_callNotificationId);
  } catch (_) {}
}

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  final type = message.data['type'];
  if (type == 'incoming_call') {
    await _showIncomingCall(message.data);
  } else if (type == 'call_cancelled') {
    await _initLocal();
    await cancelCallNotification();
  }
}

Future<void> setupPushNotifications() async {
  if (pushInitialized) return;
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    await _initLocal();
    await _createChannels();
    final impl = localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await impl?.requestNotificationsPermission();
    try {
      await impl?.requestFullScreenIntentPermission();
    } catch (_) {}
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
    // While the app is open, chats and calls are already visible inside it.
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      final type = message.data['type'];
      if (type == 'dm' || type == 'group' || type == 'incoming_call' || type == 'call_cancelled') return;
      await localNotifications.show(
        message.hashCode,
        message.notification?.title ?? 'FAIRY TAIL',
        message.notification?.body ?? 'নতুন নোটিফিকেশন এসেছে।',
        const NotificationDetails(
          android: AndroidNotificationDetails('ft_messages_v2', 'Messages', importance: Importance.max, priority: Priority.high, icon: '@mipmap/ic_launcher'),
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
