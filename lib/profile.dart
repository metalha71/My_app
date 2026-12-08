import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'api.dart';
import 'glass.dart';
import 'main.dart';
import 'push.dart';
import 'sound_service.dart';
import 'util.dart';

class ProfileTab extends StatefulWidget {
  const ProfileTab({super.key});
  @override
  State<ProfileTab> createState() => _ProfileTabState();
}

class _ProfileTabState extends State<ProfileTab> {
  Map<String, dynamic> p = {};
  bool loading = true;
  bool uploading = false;
  bool clickSound = true;

  @override
  void initState() {
    super.initState();
    load();
    _loadSound();
  }

  Future<void> _loadSound() async {
    await SoundService.loadSettings();
    if (mounted) setState(() => clickSound = SoundService.clickEnabled);
  }

  Future<void> load() async {
    try {
      final r = await Api.get('/api/profile');
      if (mounted) setState(() => p = Map<String, dynamic>.from(r['profile'] as Map));
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  Future<void> _changeAvatar() async {
    try {
      final x = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 800, imageQuality: 85);
      if (x == null) return;
      setState(() => uploading = true);
      final up = await Api.upload('/api/chat/image', x.path, filename: 'avatar.jpg');
      await Api.patch('/api/profile', {'avatar_url': up['media_url']});
      await load();
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => uploading = false);
  }

  Future<void> _edit() async {
    final name = TextEditingController(text: (p['display_name'] ?? '').toString());
    final bio = TextEditingController(text: (p['bio'] ?? '').toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: Glass(
          radius: 28,
          blur: 30,
          tint: const Color(0xFF1B2A5C),
          strength: 1.5,
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('প্রোফাইল এডিট', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
            const SizedBox(height: 16),
            GlassField(controller: name, hint: 'তোমার নাম', icon: Icons.badge_outlined),
            const SizedBox(height: 12),
            GlassField(controller: bio, hint: 'বায়ো', icon: Icons.info_outline_rounded, maxLines: 3),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('বাতিল', style: TextStyle(color: AppColors.muted)))),
              const SizedBox(width: 8),
              Expanded(child: GlassButton(label: 'সেভ', onPressed: () => Navigator.pop(ctx, true))),
            ]),
          ]),
        ),
      ),
    );
    if (ok != true) return;
    try {
      await Api.patch('/api/profile', {'display_name': name.text.trim(), 'bio': bio.text.trim()});
      await load();
      if (mounted) toast(context, 'প্রোফাইল আপডেট হয়েছে।');
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> _testPush() async {
    try {
      await Api.post('/api/notifications/test');
      if (mounted) toast(context, 'টেস্ট নোটিফিকেশন পাঠানো হয়েছে।');
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  Future<void> _logout() async {
    await unregisterPush();
    try {
      await Api.post('/api/logout');
    } catch (_) {}
    await Session.clear();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AuthPage()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final name = nameOf(p.isEmpty ? {'identifier': Session.identifier} : p);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 130),
      children: [
        const Text('প্রোফাইল', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
        const SizedBox(height: 18),
        Glass(
          radius: 32,
          blur: 26,
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            GestureDetector(
              onTap: uploading ? null : _changeAvatar,
              child: Stack(alignment: Alignment.bottomRight, children: [
                Avatar(url: (p['avatar_url'] ?? '').toString(), name: name, radius: 52),
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.mint,
                    border: Border.all(color: AppColors.bgBottom, width: 2),
                  ),
                  child: uploading
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF05122B)))
                      : const Icon(Icons.camera_alt_rounded, size: 16, color: Color(0xFF05122B)),
                ),
              ]),
            ),
            const SizedBox(height: 16),
            Text(name, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            Text('@${p['identifier'] ?? Session.identifier}', style: const TextStyle(color: AppColors.muted)),
            if ((p['bio'] ?? '').toString().isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(p['bio'].toString(), textAlign: TextAlign.center, style: const TextStyle(height: 1.45, color: Colors.white70)),
            ],
            const SizedBox(height: 18),
            SizedBox(width: 200, child: GlassButton(label: 'এডিট প্রোফাইল', icon: Icons.edit_rounded, onPressed: loading ? null : _edit)),
          ]),
        ),
        const SizedBox(height: 14),
        Glass(
          radius: 26,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(children: [
            SwitchListTile(
              secondary: const Icon(Icons.touch_app_rounded, color: AppColors.mint),
              title: const Text('ক্লিক সাউন্ড'),
              subtitle: const Text('বাটনে চাপ দিলে ছোট সাউন্ড বাজবে', style: TextStyle(fontSize: 12, color: AppColors.muted)),
              value: clickSound,
              activeColor: AppColors.mint,
              onChanged: (v) async { setState(() => clickSound = v); await SoundService.setClickEnabled(v); },
            ),
            Divider(color: alpha(Colors.white, .1), height: 1),
            ListTile(
              leading: const Icon(Icons.notifications_active_rounded, color: AppColors.mint),
              title: const Text('নোটিফিকেশন টেস্ট'),
              subtitle: const Text('নোটিফিকেশন ঠিকমতো আসছে কি না দেখো', style: TextStyle(fontSize: 12, color: AppColors.muted)),
              onTap: _testPush,
            ),
            Divider(color: alpha(Colors.white, .1), height: 1),
            const ListTile(
              leading: Icon(Icons.videocam_off_rounded, color: AppColors.muted),
              title: Text('ভিডিও কল'),
              subtitle: Text('শীঘ্রই আসছে', style: TextStyle(fontSize: 12, color: AppColors.muted)),
            ),
            Divider(color: alpha(Colors.white, .1), height: 1),
            ListTile(
              leading: const Icon(Icons.logout_rounded, color: AppColors.danger),
              title: const Text('Logout', style: TextStyle(color: AppColors.danger)),
              onTap: _logout,
            ),
          ]),
        ),
        const SizedBox(height: 20),
        const Center(child: Text('FAIRY TAIL • v2.1', style: TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 2))),
      ],
    );
  }
}
