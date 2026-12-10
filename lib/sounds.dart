import 'package:audioplayers/audioplayers.dart';
import 'theme.dart';

const List<String> ringtoneNames = ['Aurora', 'Pulse', 'Marimba'];
const List<String> _ringFiles = ['ring_aurora', 'ring_pulse', 'ring_marimba'];

class Sfx {
  static AudioPlayer? _ring;
  static AudioPlayer? _fx;

  static AudioPlayer get _r => _ring ??= AudioPlayer();
  static AudioPlayer get _f => _fx ??= AudioPlayer();

  static Future<void> playRingtone([int? index]) async {
    try {
      await _r.setAudioContext(AudioContext(
        android: const AudioContextAndroid(usageType: AndroidUsageType.notificationRingtone, contentType: AndroidContentType.sonification),
      ));
      final i = (index ?? ThemeController.instance?.ringtone ?? 0).clamp(0, _ringFiles.length - 1);
      await _r.stop();
      await _r.setReleaseMode(ReleaseMode.loop);
      await _r.play(AssetSource('sounds/${_ringFiles[i]}.wav'));
    } catch (_) {}
  }

  static Future<void> playRingback() async {
    try {
      // outgoing ring is heard in the ear speaker, like a normal phone call
      await _r.setAudioContext(AudioContext(
        android: const AudioContextAndroid(
          isSpeakerphoneOn: false,
          audioMode: AndroidAudioMode.inCommunication,
          usageType: AndroidUsageType.voiceCommunication,
          contentType: AndroidContentType.speech,
        ),
      ));
      await _r.stop();
      await _r.setReleaseMode(ReleaseMode.loop);
      await _r.play(AssetSource('sounds/ringback.wav'), volume: .8);
    } catch (_) {}
  }

  static Future<void> stopRing() async {
    try {
      await _ring?.stop();
    } catch (_) {}
  }

  static Future<void> _once(String name, {double volume = 1}) async {
    try {
      await _f.stop();
      await _f.setReleaseMode(ReleaseMode.release);
      await _f.play(AssetSource('sounds/$name.wav'), volume: volume);
    } catch (_) {}
  }

  static Future<void> messageIn() async {
    if (ThemeController.instance?.msgSounds == false) return;
    await _once('msg_in', volume: .7);
  }

  static Future<void> callConnect() => _once('call_connect', volume: .8);
  static Future<void> callEnd() => _once('call_end', volume: .8);
}
