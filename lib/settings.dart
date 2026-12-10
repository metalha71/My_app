import 'package:flutter/material.dart';
import 'api.dart';
import 'glass.dart';
import 'local_store.dart';
import 'main.dart';
import 'push.dart';
import 'sounds.dart';
import 'util.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  Future<void> _logout(BuildContext context) async {
    await LocalStore.backupNow();
    LocalStore.reset();
    await unregisterPush();
    try {
      await Api.post('/api/logout');
    } catch (_) {}
    await Session.clear();
    if (!context.mounted) return;
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AuthPage()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final c = ThemeScope.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          const ScreenBar(title: 'সেটিংস'),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(14, 6, 14, 30), children: [
              _section(p, 'থিম'),
              Glass(
                radius: 22,
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    _seg(p, 'ডার্ক', Icons.dark_mode_rounded, c.mode == 'dark', () => c.update(mode: 'dark')),
                    const SizedBox(width: 8),
                    _seg(p, 'লাইট', Icons.light_mode_rounded, c.mode == 'light', () => c.update(mode: 'light')),
                    const SizedBox(width: 8),
                    _seg(p, 'অটো', Icons.brightness_auto_rounded, c.mode == 'system', () => c.update(mode: 'system')),
                  ]),
                  const SizedBox(height: 18),
                  Text('কালার থিম', style: TextStyle(color: p.muted, fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Wrap(spacing: 14, runSpacing: 12, children: [
                    for (int i = 0; i < accentPacks.length; i++) _swatch(p, accentPacks[i], c.accent == i, () => c.update(accent: i)),
                  ]),
                  const SizedBox(height: 18),
                  Text('লেখার সাইজ', style: TextStyle(color: p.muted, fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Row(children: [
                    _seg(p, 'ছোট', null, c.textSize == 0, () => c.update(textSize: 0)),
                    const SizedBox(width: 8),
                    _seg(p, 'সাধারণ', null, c.textSize == 1, () => c.update(textSize: 1)),
                    const SizedBox(width: 8),
                    _seg(p, 'বড়', null, c.textSize == 2, () => c.update(textSize: 2)),
                  ]),
                ]),
              ),
              _section(p, 'সাউন্ড'),
              Glass(
                radius: 22,
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(children: [
                  for (int i = 0; i < ringtoneNames.length; i++)
                    Pressable(
                      onTap: () {
                        c.update(ringtone: i);
                        Sfx.playRingtone(i);
                        Future.delayed(const Duration(milliseconds: 2800), Sfx.stopRing);
                      },
                      scale: .99,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
                        child: Row(children: [
                          Icon(Icons.music_note_rounded, color: p.accent, size: 22),
                          const SizedBox(width: 14),
                          Expanded(child: Text('রিংটোন • ${ringtoneNames[i]}', style: TextStyle(fontSize: 15.5, color: p.text))),
                          if (c.ringtone == i) Icon(Icons.check_circle_rounded, color: p.accent),
                        ]),
                      ),
                    ),
                  Divider(color: p.hairline, height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    child: Row(children: [
                      Icon(Icons.notifications_active_rounded, color: p.accent, size: 22),
                      const SizedBox(width: 14),
                      Expanded(child: Text('নতুন মেসেজের হালকা সাউন্ড', style: TextStyle(fontSize: 15.5, color: p.text))),
                      Switch(value: c.msgSounds, activeColor: p.accent, onChanged: (v) => c.update(msgSounds: v)),
                    ]),
                  ),
                ]),
              ),
              _section(p, 'নোটিফিকেশন ও অ্যাকাউন্ট'),
              Glass(
                radius: 22,
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(children: [
                  _row(p, Icons.notifications_rounded, 'নোটিফিকেশন টেস্ট', p.accent, () async {
                    try {
                      await Api.post('/api/notifications/test');
                      if (context.mounted) toast(context, 'টেস্ট নোটিফিকেশন পাঠানো হয়েছে।');
                    } catch (e) {
                      if (context.mounted) toast(context, e.toString());
                    }
                  }),
                  Divider(color: p.hairline, height: 1),
                  _row(p, Icons.logout_rounded, 'Logout', p.danger, () => _logout(context)),
                ]),
              ),
              const SizedBox(height: 22),
              Center(child: Text('FAIRY TAIL • v3.0\n@${Session.identifier}', textAlign: TextAlign.center, style: TextStyle(color: p.faint, fontSize: 11.5, height: 1.6))),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _section(Pal p, String t) => Padding(
        padding: const EdgeInsets.fromLTRB(6, 18, 6, 8),
        child: Text(t, style: TextStyle(fontSize: 12.5, letterSpacing: .8, color: p.muted, fontWeight: FontWeight.w700)),
      );

  Widget _row(Pal p, IconData icon, String label, Color color, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      scale: .99,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 14),
          Expanded(child: Text(label, style: TextStyle(fontSize: 15.5, color: color == p.danger ? p.danger : p.text))),
        ]),
      ),
    );
  }

  Widget _seg(Pal p, String label, IconData? icon, bool selected, VoidCallback onTap) {
    return Expanded(
      child: Pressable(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: selected ? alpha(p.accent, .22) : alpha(p.text, .06),
            border: Border.all(color: selected ? p.accent : p.hairline, width: selected ? 1.4 : 1),
          ),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            if (icon != null) ...[Icon(icon, size: 18, color: selected ? p.accent : p.muted), const SizedBox(width: 6)],
            Text(label, style: TextStyle(fontWeight: selected ? FontWeight.w700 : FontWeight.w500, color: selected ? p.accent : p.text, fontSize: 14)),
          ]),
        ),
      ),
    );
  }

  Widget _swatch(Pal p, AccentPack pack, bool selected, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      minSize: 48,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [pack.accent, pack.accent2]),
            border: Border.all(color: selected ? p.text : alpha(Colors.white, .35), width: selected ? 2.4 : 1),
          ),
          child: selected ? const Icon(Icons.check_rounded, color: Colors.white, size: 22) : null,
        ),
        const SizedBox(height: 4),
        Text(pack.name, style: TextStyle(fontSize: 11, color: selected ? p.text : p.muted)),
      ]),
    );
  }
}
