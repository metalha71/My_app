import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

Color alpha(Color c, double o) => c.withAlpha((o.clamp(0.0, 1.0) * 255).round());

class AccentPack {
  final String name;
  final Color accent;
  final Color accent2;
  final Color orbA;
  final Color orbB;
  final Color orbC;
  const AccentPack(this.name, this.accent, this.accent2, this.orbA, this.orbB, this.orbC);
}

const List<AccentPack> accentPacks = [
  AccentPack('Ocean', Color(0xFF0A84FF), Color(0xFF5E5CE6), Color(0xFF2F6BFF), Color(0xFF7B5CFF), Color(0xFF1FB6E8)),
  AccentPack('Emerald', Color(0xFF1FB86A), Color(0xFF0E9F9A), Color(0xFF18B26B), Color(0xFF0E8FA6), Color(0xFF5ACB7A)),
  AccentPack('Violet', Color(0xFF9B5DE5), Color(0xFF5E5CE6), Color(0xFF8E4DE0), Color(0xFF4F5BD5), Color(0xFFD16BE6)),
  AccentPack('Sunset', Color(0xFFFF8A1F), Color(0xFFFF3B5C), Color(0xFFFF7A1A), Color(0xFFE5325A), Color(0xFFFFB02E)),
  AccentPack('Rose', Color(0xFFF0386B), Color(0xFFA23BD6), Color(0xFFE62E63), Color(0xFF8E3AD0), Color(0xFFFF6B8A)),
  AccentPack('Graphite', Color(0xFF7D8BA6), Color(0xFF55627C), Color(0xFF55627C), Color(0xFF3E4A63), Color(0xFF7D8BA6)),
];

/// Resolved colour palette for the current mode + accent.
class Pal {
  final bool dark;
  final AccentPack pack;
  const Pal(this.dark, this.pack);

  static Pal of(BuildContext context) {
    final c = ThemeScope.of(context);
    final dark = c.mode == 'dark' || (c.mode == 'system' && WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark);
    return Pal(dark, accentPacks[c.accent.clamp(0, accentPacks.length - 1)]);
  }

  Color get accent => pack.accent;
  Color get accent2 => pack.accent2;
  Color get onAccent => Colors.white;
  Color get bgTop => dark ? const Color(0xFF070B16) : const Color(0xFFF1F4FA);
  Color get bgBottom => dark ? const Color(0xFF0C1427) : const Color(0xFFDCE5F4);
  Color get text => dark ? const Color(0xFFF5F7FB) : const Color(0xFF0D1320);
  Color get muted => dark ? const Color(0xFFA6B0C8) : const Color(0xFF566176);
  Color get faint => dark ? const Color(0x66FFFFFF) : const Color(0x73000000);
  Color get hairline => dark ? const Color(0x1FFFFFFF) : const Color(0x1A000000);
  Color get danger => const Color(0xFFFF453A);
  Color get success => const Color(0xFF30D158);
  Color get glassA => dark ? const Color(0x22FFFFFF) : const Color(0xB8FFFFFF);
  Color get glassB => dark ? const Color(0x0AFFFFFF) : const Color(0x66FFFFFF);
  Color get sheet => dark ? const Color(0xFF121A2E) : const Color(0xFFF4F7FC);
  Color get bubbleOtherA => dark ? const Color(0x3DFFFFFF) : const Color(0xEBFFFFFF);
  Color get bubbleOtherB => dark ? const Color(0x24FFFFFF) : const Color(0xD6FFFFFF);
  Color get bubbleOtherText => dark ? const Color(0xFFF5F7FB) : const Color(0xFF0D1320);
  Color get orbAlpha => dark ? const Color(0x00000000) : const Color(0x00000000);
  double get orbStrength => dark ? .42 : .34;
}

class ThemeController extends ChangeNotifier {
  static ThemeController? instance;

  String mode = 'dark'; // dark | light | system
  int accent = 0;
  int textSize = 1; // 0 small, 1 normal, 2 large
  int ringtone = 0;
  bool msgSounds = true;

  double get textScale => const [0.92, 1.0, 1.14][textSize.clamp(0, 2)];

  static Future<ThemeController> load() async {
    final c = ThemeController();
    try {
      final p = await SharedPreferences.getInstance();
      c.mode = p.getString('t_mode') ?? 'dark';
      c.accent = p.getInt('t_accent') ?? 0;
      c.textSize = p.getInt('t_text') ?? 1;
      c.ringtone = p.getInt('t_ring') ?? 0;
      c.msgSounds = p.getBool('t_msgsnd') ?? true;
    } catch (_) {}
    instance = c;
    return c;
  }

  Future<void> _save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('t_mode', mode);
      await p.setInt('t_accent', accent);
      await p.setInt('t_text', textSize);
      await p.setInt('t_ring', ringtone);
      await p.setBool('t_msgsnd', msgSounds);
    } catch (_) {}
  }

  /// Re-read system brightness (used when the phone switches dark/light).
  void refresh() => notifyListeners();

  void update({String? mode, int? accent, int? textSize, int? ringtone, bool? msgSounds}) {
    if (mode != null) this.mode = mode;
    if (accent != null) this.accent = accent;
    if (textSize != null) this.textSize = textSize;
    if (ringtone != null) this.ringtone = ringtone;
    if (msgSounds != null) this.msgSounds = msgSounds;
    notifyListeners();
    _save();
  }
}

class ThemeScope extends InheritedNotifier<ThemeController> {
  const ThemeScope({super.key, required ThemeController controller, required super.child}) : super(notifier: controller);

  static ThemeController of(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<ThemeScope>();
    return s?.notifier ?? ThemeController.instance ?? ThemeController();
  }
}
