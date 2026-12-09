import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridge to the Android side (foreground service, Picture-in-Picture).
class Native {
  static const MethodChannel _ch = MethodChannel('ft/native');
  static final ValueNotifier<bool> inPip = ValueNotifier<bool>(false);

  static void init() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'pipChanged') inPip.value = call.arguments == true;
      return null;
    });
  }

  static Future<bool> _call(String name, [Map<String, dynamic>? args]) async {
    try {
      final r = await _ch.invokeMethod(name, args);
      return r == true;
    } catch (_) {
      return false;
    }
  }

  /// Keeps the microphone alive while the app is minimised.
  static Future<void> startCallService(String title, String text, {bool mediaProjection = false}) =>
      _call('startCallService', {'title': title, 'text': text, 'mediaProjection': mediaProjection});
  static Future<void> stopCallService() => _call('stopCallService');
  static Future<void> updateCallNotification(String title, String text) =>
      _call('updateCallNotification', {'title': title, 'text': text});
  static Future<void> setCallActive(bool active) => _call('setCallActive', {'active': active});
  static Future<bool> setCallAudioRoute(bool speaker) => _call('setCallAudioRoute', {'speaker': speaker});
  static Future<bool> resetCallAudioRoute() => _call('resetCallAudioRoute');
  static Future<int> getRingerMode() async {
    try {
      return (await _ch.invokeMethod<int>('getRingerMode')) ?? 0;
    } catch (_) {
      return 2;
    }
  }
  static Future<bool> enterPip() => _call('enterPip');
  static Future<void> exitPip() => _call('exitPip');
}
