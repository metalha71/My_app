import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'api.dart';
import 'call_page.dart';
import 'chat_page.dart';
import 'glass.dart';
import 'settings.dart';
import 'util.dart';

/// "Profile" bottom tab (your own profile).
class ProfileTab extends StatelessWidget {
  const ProfileTab({super.key});
  @override
  Widget build(BuildContext context) => const ProfileBody(userId: null);
}

/// Anyone's profile, opened by tapping a name or avatar.
class ProfilePage extends StatelessWidget {
  final int userId;
  const ProfilePage({super.key, required this.userId});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          const ScreenBar(title: 'প্রোফাইল'),
          Expanded(child: ProfileBody(userId: userId)),
        ]),
      ),
    );
  }
}

class ProfileBody extends StatefulWidget {
  final int? userId; // null = me
  const ProfileBody({super.key, required this.userId});
  @override
  State<ProfileBody> createState() => _ProfileBodyState();
}

class _ProfileBodyState extends State<ProfileBody> {
  Map<String, dynamic> pr = {};
  bool loading = true;
  bool uploading = false;
  bool busy = false;

  bool get isMe => widget.userId == null || widget.userId == Session.userId;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final r = await Api.get(isMe ? '/api/profile' : '/api/profile/${widget.userId}');
      if (mounted) setState(() => pr = Map<String, dynamic>.from(r['profile'] as Map));
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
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
    final p = Pal.of(context);
    final name = TextEditingController(text: (pr['display_name'] ?? '').toString());
    final bio = TextEditingController(text: (pr['bio'] ?? '').toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: Glass(
          radius: 26,
          blur: 34,
          tint: p.sheet,
          strength: 3,
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('প্রোফাইল এডিট', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text)),
            const SizedBox(height: 16),
            GlassField(controller: name, hint: 'তোমার নাম', icon: Icons.badge_outlined),
            const SizedBox(height: 12),
            GlassField(controller: bio, hint: 'বায়ো', icon: Icons.info_outline_rounded, maxLines: 3),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(child: Pressable(onTap: () => Navigator.pop(ctx, false), minSize: 46, child: Text('বাতিল', style: TextStyle(color: p.muted, fontWeight: FontWeight.w600)))),
              const SizedBox(width: 8),
              Expanded(child: PrimaryButton(label: 'সেভ', onPressed: () => Navigator.pop(ctx, true))),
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

  Future<void> _toggleFollow() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final following = pr['is_following'] == true;
      final r = following ? await Api.delete('/api/follow/${pr['id']}') : await Api.post('/api/follow/${pr['id']}');
      setState(() {
        pr['is_following'] = r['is_following'] == true;
        pr['followers'] = r['followers'];
      });
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _toggleLike() async {
    try {
      final r = await Api.post('/api/profile/${pr['id']}/like');
      setState(() {
        pr['liked'] = r['liked'] == true;
        pr['likes'] = r['likes'];
      });
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  void _message() {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(group: false, peerId: asInt(pr['id']), title: nameOf(pr), avatarUrl: (pr['avatar_url'] ?? '').toString())));
  }

  void _openList(String kind) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => FollowListPage(userId: asInt(pr['id']), kind: kind)));
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    if (loading) return const Center(child: CircularProgressIndicator());
    final name = nameOf(pr.isEmpty ? {'identifier': Session.identifier} : pr);
    final bio = (pr['bio'] ?? '').toString();
    return RefreshIndicator(
      onRefresh: load,
      color: p.accent,
      backgroundColor: p.sheet,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, isMe ? 14 : 6, 16, isMe ? 130 : 30),
        children: [
          if (isMe)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(children: [
                Expanded(child: Text('প্রোফাইল', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: p.text))),
                IconBtn(icon: Icons.settings_rounded, size: 40, onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()))),
              ]),
            ),
          Glass(
            radius: 30,
            blur: 28,
            padding: const EdgeInsets.fromLTRB(18, 24, 18, 20),
            child: Column(children: [
              Pressable(
                onTap: isMe && !uploading ? _changeAvatar : null,
                child: Stack(alignment: Alignment.bottomRight, children: [
                  Avatar(url: (pr['avatar_url'] ?? '').toString(), name: name, radius: 52, online: !isMe && pr['online'] == true),
                  if (isMe)
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(shape: BoxShape.circle, color: p.accent, border: Border.all(color: p.bgBottom, width: 2)),
                      child: uploading
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.camera_alt_rounded, size: 16, color: Colors.white),
                    ),
                ]),
              ),
              const SizedBox(height: 14),
              Text(name, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.text)),
              const SizedBox(height: 3),
              Text('@${pr['identifier'] ?? Session.identifier}', style: TextStyle(color: p.muted, fontSize: 14)),
              if (!isMe) ...[
                const SizedBox(height: 3),
                Text(lastSeenText(asInt(pr['last_seen']), pr['online'] == true), style: TextStyle(color: pr['online'] == true ? p.success : p.faint, fontSize: 12.5)),
              ],
              if (isMe && pr['can_group_call'] == true) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: alpha(p.accent, .16)),
                  child: Text('কমিউনিটি কল শুরু করার অনুমতি আছে', style: TextStyle(fontSize: 11.5, color: p.accent, fontWeight: FontWeight.w700)),
                ),
              ],
              const SizedBox(height: 18),
              Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                _stat(p, asInt(pr['following']), 'ফলোয়িং', () => _openList('following')),
                _divider(p),
                _stat(p, asInt(pr['followers']), 'ফলোয়ার', () => _openList('followers')),
                _divider(p),
                _stat(p, asInt(pr['likes']), 'লাইক', null),
              ]),
              if (bio.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(bio, textAlign: TextAlign.center, style: TextStyle(height: 1.45, color: p.text, fontSize: 14.5)),
              ],
              const SizedBox(height: 18),
              if (isMe)
                Row(children: [
                  Expanded(child: PrimaryButton(label: 'এডিট প্রোফাইল', icon: Icons.edit_rounded, onPressed: _edit)),
                ])
              else ...[
                Row(children: [
                  Expanded(
                    child: pr['is_following'] == true
                        ? Pressable(
                            onTap: _toggleFollow,
                            child: Glass(radius: 18, shadow: false, padding: const EdgeInsets.symmetric(vertical: 14), child: Center(child: Text('ফলো করছ', style: TextStyle(fontWeight: FontWeight.w700, color: p.text)))),
                          )
                        : PrimaryButton(label: pr['follows_me'] == true ? 'ফলো ব্যাক' : 'ফলো করো', onPressed: busy ? null : _toggleFollow, busy: busy),
                  ),
                  const SizedBox(width: 10),
                  Expanded(child: Pressable(onTap: _message, child: Glass(radius: 18, shadow: false, padding: const EdgeInsets.symmetric(vertical: 14), child: Center(child: Text('মেসেজ', style: TextStyle(fontWeight: FontWeight.w700, color: p.text)))))),
                  const SizedBox(width: 10),
                  IconBtn(icon: pr['liked'] == true ? Icons.favorite_rounded : Icons.favorite_border_rounded, color: pr['liked'] == true ? p.danger : p.text, size: 50, onTap: _toggleLike),
                ]),
                const SizedBox(height: 12),
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  _miniAction(p, Icons.call_rounded, 'ভয়েস কল', () => openCall(context, peerId: asInt(pr['id']), peerName: name, avatarUrl: (pr['avatar_url'] ?? '').toString(), kind: 'audio')),
                  const SizedBox(width: 12),
                  _miniAction(p, Icons.videocam_rounded, 'ভিডিও কল', () => openCall(context, peerId: asInt(pr['id']), peerName: name, avatarUrl: (pr['avatar_url'] ?? '').toString(), kind: 'video')),
                ]),
              ],
            ]),
          ),
          const SizedBox(height: 14),
          Glass(
            radius: 22,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            onTap: isMe ? () => Navigator.push(context, MaterialPageRoute(builder: (_) => const VisitorsPage())) : null,
            child: Row(children: [
              Icon(Icons.visibility_rounded, color: p.accent),
              const SizedBox(width: 12),
              Expanded(child: Text('প্রোফাইল ভিউ', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600, color: p.text))),
              Text(compactCount(asInt(pr['views'])), style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: p.text)),
              if (isMe) ...[const SizedBox(width: 6), Icon(Icons.chevron_right_rounded, color: p.muted)],
            ]),
          ),
        ],
      ),
    );
  }

  Widget _divider(Pal p) => Container(width: 1, height: 28, color: p.hairline);

  Widget _stat(Pal p, int n, String label, VoidCallback? onTap) {
    return Pressable(
      onTap: onTap,
      minSize: 56,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(compactCount(n), style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: p.text)),
        const SizedBox(height: 2),
        Text(label, style: TextStyle(fontSize: 12.5, color: p.muted)),
      ]),
    );
  }

  Widget _miniAction(Pal p, IconData icon, String label, VoidCallback onTap) {
    return Pressable(
      onTap: onTap,
      minSize: 44,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(18), color: alpha(p.accent, .14)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 18, color: p.accent),
          const SizedBox(width: 7),
          Text(label, style: TextStyle(color: p.accent, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
      ),
    );
  }
}

class FollowListPage extends StatefulWidget {
  final int userId;
  final String kind;
  const FollowListPage({super.key, required this.userId, required this.kind});
  @override
  State<FollowListPage> createState() => _FollowListPageState();
}

class _FollowListPageState extends State<FollowListPage> {
  List<Map<String, dynamic>> users = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.get('/api/profile/${widget.userId}/follows?kind=${widget.kind}');
      users = ((r['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          ScreenBar(title: widget.kind == 'following' ? 'ফলোয়িং' : 'ফলোয়ার'),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : users.isEmpty
                    ? Center(child: Text('কেউ নেই', style: TextStyle(color: p.muted)))
                    : ListView(padding: const EdgeInsets.all(14), children: [
                        for (final u in users)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 9),
                            child: Glass(
                              radius: 20,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfilePage(userId: asInt(u['id'])))),
                              child: Row(children: [
                                Avatar(url: (u['avatar_url'] ?? '').toString(), name: nameOf(u), radius: 22),
                                const SizedBox(width: 12),
                                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(nameOf(u), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: p.text)),
                                  Text('@${u['identifier']}', style: TextStyle(color: p.muted, fontSize: 12.5)),
                                ])),
                              ]),
                            ),
                          ),
                      ]),
          ),
        ]),
      ),
    );
  }
}

class VisitorsPage extends StatefulWidget {
  const VisitorsPage({super.key});
  @override
  State<VisitorsPage> createState() => _VisitorsPageState();
}

class _VisitorsPageState extends State<VisitorsPage> {
  List<Map<String, dynamic>> visitors = [];
  int total = 0;
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await Api.get('/api/profile/visitors');
      visitors = ((r['visitors'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      total = asInt(r['total_views']);
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          ScreenBar(title: 'প্রোফাইল ভিজিটর', subtitle: '$total ভিউ • ${visitors.length} জন'),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : visitors.isEmpty
                    ? Center(child: Text('এখনো কেউ তোমার প্রোফাইল দেখেনি', style: TextStyle(color: p.muted)))
                    : ListView(padding: const EdgeInsets.all(14), children: [
                        for (final v in visitors)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 9),
                            child: Glass(
                              radius: 20,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfilePage(userId: asInt(v['user_id'])))),
                              child: Row(children: [
                                Avatar(url: (v['avatar_url'] ?? '').toString(), name: nameOf(v), radius: 22),
                                const SizedBox(width: 12),
                                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                  Text(nameOf(v), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5, color: p.text)),
                                  Text('${listTime(asInt(v['last_visit']))} • ${asInt(v['visits'])} বার দেখেছে', style: TextStyle(color: p.muted, fontSize: 12.5)),
                                ])),
                              ]),
                            ),
                          ),
                      ]),
          ),
        ]),
      ),
    );
  }
}
