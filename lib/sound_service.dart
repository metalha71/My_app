import 'package:audioplayers/audioplayers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SoundService {
  static final AudioPlayer _click = AudioPlayer();
  static final AudioPlayer _calling = AudioPlayer();
  static final AudioPlayer _ring = AudioPlayer();
  static bool clickEnabled = true;

  static Future<void> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    clickEnabled = prefs.getBool('click_sound_enabled') ?? true;
  }

  static Future<void> setClickEnabled(bool enabled) async {
    clickEnabled = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('click_sound_enabled', enabled);
  }

  static Future<void> playClick() async {
    if (!clickEnabled) return;
    try {
      await _click.stop();
      await _click.play(AssetSource('sounds/fairy_click.wav'));
    } catch (_) {}
  }

  static Future<void> startCalling() async {
    try {
      await _calling.stop();
      await _calling.setReleaseMode(ReleaseMode.loop);
      await _calling.play(AssetSource('sounds/fairy_calling.wav'));
    } catch (_) {}
  }

  static Future<void> startRing() async {
    try {
      await _ring.stop();
      await _ring.setReleaseMode(ReleaseMode.loop);
      await _ring.play(AssetSource('sounds/fairy_ring.wav'));
    } catch (_) {}
  }

  static Future<void> stopCallSounds() async {
    try { await _calling.stop(); } catch (_) {}
    try { await _ring.stop(); } catch (_) {}
  }
}
