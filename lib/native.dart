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
  static Future<void> startCallService(String title, String text, [int whenMs = 0, bool screenProjection = false]) => _call('startCallService', {'title': title, 'text': text, 'when': whenMs, 'screenProjection': screenProjection});

  /// Phone ringer switch: 0 silent, 1 vibrate only, 2 normal.
  static Future<int> ringerMode() async {
    try {
      final r = await _ch.invokeMethod('ringerMode');
      return r is int ? r : 2;
    } catch (_) {
      return 2;
    }
  }
  static Future<void> stopCallService() => _call('stopCallService');
  static Future<void> setCallActive(bool active) => _call('setCallActive', {'active': active});
  static Future<bool> enterPip() => _call('enterPip');
  static Future<void> exitPip() => _call('exitPip');
}
