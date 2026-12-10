import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api.dart';
import 'call_page.dart';
import 'chat_page.dart';
import 'glass.dart';
import 'local_store.dart';
import 'picker.dart';
import 'profile.dart';
import 'push.dart';
import 'settings.dart';
import 'update_gate.dart';
import 'util.dart';

final ValueNotifier<int> totalUnread = ValueNotifier<int>(0);

/// Chats pinned on this phone.
class PinStore {
  static Set<int> ids = {};
  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    ids = (p.getStringList('pinned_chats') ?? []).map((e) => int.tryParse(e) ?? 0).where((e) => e > 0).toSet();
  }

  static Future<void> toggle(int id) async {
    if (!ids.add(id)) ids.remove(id);
    final p = await SharedPreferences.getInstance();
    await p.setStringList('pinned_chats', ids.map((e) => '$e').toList());
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  int tab = 0;
  Timer? _callPoll;
  String _lastShownCall = '';
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PinStore.load();
    UpdateChecker.check();
    setupPushNotifications();
    _callPoll = Timer.periodic(const Duration(seconds: 3), (_) => _checkIncoming());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) _checkIncoming();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _callPoll?.cancel();
    super.dispose();
  }

  Future<void> _checkIncoming() async {
    if (ActiveCall.busy || !mounted) return;
    try {
      final r = await Api.get('/api/calls/incoming');
      final calls = (r['calls'] as List?) ?? [];
      if (calls.isEmpty || !mounted || ActiveCall.busy) return;
      final c = Map<String, dynamic>.from(calls.first as Map);
      final id = c['call_id'].toString();
      if (id == _lastShownCall) return;
      _lastShownCall = id;
      ActiveCall.busy = true;
      await Navigator.of(context).push(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => IncomingCallPage(
          callId: id,
          peerId: asInt(c['caller_id']),
          peerName: nameOf(c),
          avatarUrl: (c['avatar_url'] ?? '').toString(),
          kind: (c['kind'] ?? 'audio').toString(),
        ),
      ));
      ActiveCall.busy = CallSession.I.active;
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      body: SafeArea(bottom: false, child: IndexedStack(index: tab, children: const [ChatsTab(), CallsTab(), ProfileTab()])),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(22, 0, 22, 10),
        child: _NavBar(index: tab, onChanged: (i) => setState(() => tab = i)),
      ),
    );
  }
}

class _NavBar extends StatelessWidget {
  final int index;
  final ValueChanged<int> onChanged;
  const _NavBar({required this.index, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    const icons = [Icons.chat_bubble_rounded, Icons.call_rounded, Icons.person_rounded];
    const labels = ['চ্যাট', 'কল', 'প্রোফাইল'];
    return Glass(
      radius: 30,
      blur: 30,
      padding: const EdgeInsets.all(5),
      child: SizedBox(
        height: 56,
        child: LayoutBuilder(builder: (context, box) {
          final w = box.maxWidth / icons.length;
          return Stack(children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              left: w * index,
              top: 0,
              bottom: 0,
              width: w,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(25),
                  color: alpha(p.accent, p.dark ? .30 : .20),
                  border: Border.all(color: alpha(Colors.white, p.dark ? .28 : .8)),
                ),
              ),
            ),
            Row(children: [
              for (int i = 0; i < icons.length; i++)
                Expanded(
                  child: Pressable(
                    onTap: () => onChanged(i),
                    scale: .94,
                    child: SizedBox(
                      height: 56,
                      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                        Stack(clipBehavior: Clip.none, children: [
                          Icon(icons[i], size: 23, color: index == i ? p.accent : p.muted),
                          if (i == 0)
                            Positioned(
                              right: -11,
                              top: -7,
                              child: ValueListenableBuilder<int>(valueListenable: totalUnread, builder: (_, n, __) => UnreadBadge(n)),
                            ),
                        ]),
                        const SizedBox(height: 2),
                        Text(labels[i], style: TextStyle(fontSize: 10.5, fontWeight: index == i ? FontWeight.w700 : FontWeight.w500, color: index == i ? p.accent : p.muted)),
                      ]),
                    ),
                  ),
                ),
            ]),
          ]);
        }),
      ),
    );
  }
}

// ---------------------------------------------------------------- Chats tab
class ChatsTab extends StatefulWidget {
  const ChatsTab({super.key});
  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<ChatsTab> {
  Map<String, dynamic>? group;
  List<Map<String, dynamic>> chats = [];
  List<Map<String, dynamic>> customGroups = [];
  List<Map<String, dynamic>> found = [];
  Map<String, dynamic> retention = {};
  bool loading = true;
  String? error;
  Timer? _t;
  Timer? _deb;
  final search = TextEditingController();
  final searchFocus = FocusNode();
  String query = '';

  @override
  void initState() {
    super.initState();
    load();
    _t = Timer.periodic(const Duration(seconds: 5), (_) => load());
  }

  @override
  void dispose() {
    _t?.cancel();
    _deb?.cancel();
    search.dispose();
    searchFocus.dispose();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final results = await Future.wait([Api.get('/api/chats'), Api.get('/api/groups')]);
      final r = results[0];
      final list = ((r['chats'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final groupList = ((results[1]['groups'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      final g = r['group'] == null ? null : Map<String, dynamic>.from(r['group'] as Map);
      var unread = asInt(g?['unread']);
      for (final c in list) {
        unread += asInt(c['unread']);
      }
      totalUnread.value = unread;
      if (!mounted) return;
      setState(() {
        chats = list;
        customGroups = groupList;
        group = g;
        retention = r['retention'] is Map ? Map<String, dynamic>.from(r['retention'] as Map) : {};
        loading = false;
        error = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          loading = false;
          error = e.toString();
        });
      }
    }
  }

  void _onSearch(String v) {
    setState(() => query = v);
    _deb?.cancel();
    if (v.trim().isEmpty) {
      setState(() => found = []);
      return;
    }
    _deb = Timer(const Duration(milliseconds: 300), () async {
      try {
        final r = await Api.get('/api/users/search?q=${Uri.encodeQueryComponent(v.trim())}');
        final list = ((r['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        if (mounted && search.text.trim() == v.trim()) setState(() => found = list);
      } catch (_) {}
    });
  }

  void _openGroup() => Navigator.push(context, MaterialPageRoute(builder: (_) => const ChatPage(group: true, title: 'FAIRY TAIL কমিউনিটি'))).then((_) => load());

  Future<void> _createGroup() async {
    final p = Pal.of(context);
    final nameCtl = TextEditingController();
    final selected = <int>{};
    List<Map<String, dynamic>> users = [];
    try {
      final r = await Api.get('/api/users');
      users = ((r['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (e) {
      if (mounted) toast(context, e.toString());
      nameCtl.dispose();
      return;
    }
    if (!mounted) { nameCtl.dispose(); return; }
    final created = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setModal) => AlertDialog(
        backgroundColor: p.sheet,
        title: Text('নতুন গ্রুপ তৈরি', style: TextStyle(color: p.text, fontWeight: FontWeight.w800)),
        content: SizedBox(width: double.maxFinite, height: 420, child: Column(children: [
          TextField(controller: nameCtl, maxLength: 60, style: TextStyle(color: p.text),
            decoration: InputDecoration(labelText: 'গ্রুপের নাম', labelStyle: TextStyle(color: p.muted))),
          Align(alignment: Alignment.centerLeft, child: Text('মেম্বার বেছে নাও', style: TextStyle(color: p.muted, fontWeight: FontWeight.w700))),
          Expanded(child: users.isEmpty
            ? Center(child: Text('এখনো অন্য কোনো মেম্বার নেই', style: TextStyle(color: p.muted)))
            : ListView.builder(itemCount: users.length, itemBuilder: (_, i) {
                final u = users[i]; final id = asInt(u['id']); final checked = selected.contains(id);
                return CheckboxListTile(
                  value: checked, activeColor: p.accent, contentPadding: EdgeInsets.zero,
                  title: Text(nameOf(u), style: TextStyle(color: p.text)),
                  subtitle: Text('@${u['identifier']}', style: TextStyle(color: p.muted)),
                  onChanged: (v) => setModal(() { if (v == true) selected.add(id); else selected.remove(id); }),
                );
              })),
          Text('শুধু নির্বাচিত মেম্বাররাই এই প্রাইভেট গ্রুপ দেখতে পারবে।', style: TextStyle(color: p.muted, fontSize: 12)),
        ])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('বাতিল')),
          FilledButton(onPressed: () async {
            final n = nameCtl.text.trim();
            if (n.length < 2) { toast(context, 'গ্রুপের নাম অন্তত ২ অক্ষরের দাও।'); return; }
            try {
              final result = await Api.post('/api/groups', {'name': n, 'member_ids': selected.toList()});
              if (ctx.mounted) Navigator.pop(ctx, Map<String,dynamic>.from(result['group'] as Map));
            } catch (e) { if (ctx.mounted) toast(context, e.toString()); }
          }, child: const Text('গ্রুপ তৈরি')),
        ],
      )),
    );
    nameCtl.dispose();
    if (created != null && mounted) {
      await load();
      Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(
        group: true, groupId: asInt(created['id']), title: (created['name'] ?? 'Group').toString(),
      ))).then((_) => load());
    }
  }

  void _openCustomGroup(Map<String, dynamic> g) {
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatPage(
      group: true, groupId: asInt(g['id']), title: (g['name'] ?? 'Group').toString(),
    ))).then((_) => load());
  }

  void _openUser(Map<String, dynamic> u) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatPage(group: false, peerId: asInt(u['id']), title: nameOf(u), avatarUrl: (u['avatar_url'] ?? '').toString())),
    ).then((_) => load());
  }

  void _openProfile(Map<String, dynamic> u) => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfilePage(userId: asInt(u['id']))));

  void _tileMenu(Map<String, dynamic> u) {
    final id = asInt(u['id']);
    final pinned = PinStore.ids.contains(id);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => SheetGlass(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          SheetItem(
            icon: pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
            label: pinned ? 'পিন সরাও' : 'চ্যাট পিন করো',
            onTap: () async {
              Navigator.pop(ctx);
              await PinStore.toggle(id);
              if (mounted) setState(() {});
            },
          ),
          SheetItem(icon: Icons.person_rounded, label: 'প্রোফাইল দেখো', onTap: () {
            Navigator.pop(ctx);
            _openProfile(u);
          }),
          SheetItem(
            icon: Icons.delete_sweep_rounded,
            label: 'চ্যাট ক্লিয়ার করো',
            color: Pal.of(context).danger,
            onTap: () async {
              Navigator.pop(ctx);
              try {
                await Api.delete('/api/chat/dm/$id/clear');
                await LocalStore.clearRoom(LocalStore.roomKey(group: false, peerId: id));
                await load();
              } catch (e) {
                if (mounted) toast(context, e.toString());
              }
            },
          ),
        ]),
      ),
    );
  }

  String _lastLine(Map<String, dynamic>? m, {bool showSender = false}) {
    if (m == null) return '';
    final mine = asInt(m['sender_id']) == Session.userId;
    final text = previewOf(m);
    if (m['media_type'] == 'call') return text;
    if (mine) return 'তুমি: $text';
    if (showSender) {
      final n = nameOf(m);
      if (n.isNotEmpty) return '$n: $text';
    }
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final q = query.trim().toLowerCase();
    var contacts = q.isEmpty ? List<Map<String, dynamic>>.from(chats) : chats.where((c) => nameOf(c).toLowerCase().contains(q) || (c['identifier'] ?? '').toString().toLowerCase().contains(q)).toList();
    contacts.sort((a, b) {
      final pa = PinStore.ids.contains(asInt(a['id'])) ? 0 : 1;
      final pb = PinStore.ids.contains(asInt(b['id'])) ? 0 : 1;
      return pa.compareTo(pb);
    });
    final contactIds = chats.map((c) => asInt(c['id'])).toSet();
    final others = found.where((u) => !contactIds.contains(asInt(u['id']))).toList();
    final gl = group?['last_message'] is Map ? Map<String, dynamic>.from(group!['last_message'] as Map) : null;
    final showGroup = q.isEmpty || 'fairy tail কমিউনিটি community'.contains(q);

    return RefreshIndicator(
      onRefresh: load,
      color: p.accent,
      backgroundColor: p.sheet,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 120),
        children: [
          Row(children: [
            const AppMark(size: 38),
            const SizedBox(width: 12),
            Expanded(child: Text('চ্যাট', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: p.text))),
            IconBtn(icon: Icons.group_add_rounded, size: 40, onTap: _createGroup),
            const SizedBox(width: 6),
            IconBtn(icon: Icons.edit_square, size: 40, onTap: () => searchFocus.requestFocus()),
            const SizedBox(width: 6),
            IconBtn(icon: Icons.settings_rounded, size: 40, onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()))),
          ]),
          const SizedBox(height: 14),
          Glass(
            radius: 16,
            blur: 16,
            shadow: false,
            child: TextField(
              controller: search,
              focusNode: searchFocus,
              onChanged: _onSearch,
              style: TextStyle(color: p.text, fontSize: 15.5),
              cursorColor: p.accent,
              decoration: InputDecoration(
                hintText: 'মেম্বার খোঁজো...',
                hintStyle: TextStyle(color: p.faint),
                prefixIcon: Icon(Icons.search_rounded, color: p.muted),
                suffixIcon: query.isEmpty ? null : IconBtn(icon: Icons.close_rounded, plain: true, size: 36, color: p.muted, onTap: () {
                  search.clear();
                  _onSearch('');
                }),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          const SizedBox(height: 14),
          if (error != null && chats.isEmpty) Glass(padding: const EdgeInsets.all(18), child: Text(error!, style: TextStyle(color: p.muted))),
          if (showGroup)
            _tile(p,
                avatar: const Avatar(radius: 27, group: true, name: 'C'),
                title: 'FAIRY TAIL কমিউনিটি',
                subtitle: gl == null ? 'সবার সাথে কথা বলো' : _lastLine(gl, showSender: true),
                time: gl == null ? '' : listTime(asInt(gl['created_at'])),
                unread: asInt(group?['unread']),
                onTap: _openGroup,
                highlight: true),
          if (customGroups.isNotEmpty) ...[
            Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 8), child: Text('তোমার গ্রুপ', style: TextStyle(fontSize: 13, color: p.muted, fontWeight: FontWeight.w700))),
            for (final g in customGroups)
              _tile(p, avatar: Avatar(radius: 27, group: true, name: (g['name'] ?? 'G').toString()),
                title: (g['name'] ?? 'Group').toString(),
                subtitle: (g['last_body'] ?? '${asInt(g['member_count'])} জন মেম্বার').toString(),
                time: g['last_created_at'] == null ? '' : listTime(asInt(g['last_created_at'])),
                unread: 0, onTap: () => _openCustomGroup(g), highlight: true),
          ],
          if (loading) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
          for (final c in contacts)
            _tile(p,
                avatar: Pressable(onTap: () => _openProfile(c), child: Avatar(url: (c['avatar_url'] ?? '').toString(), name: nameOf(c), radius: 27, online: c['online'] == true)),
                title: nameOf(c),
                subtitle: c['last_message'] == null ? 'চ্যাট শুরু করো' : _lastLine(Map<String, dynamic>.from(c['last_message'] as Map)),
                time: c['last_message'] == null ? '' : listTime(asInt((c['last_message'] as Map)['created_at'])),
                unread: asInt(c['unread']),
                pinned: PinStore.ids.contains(asInt(c['id'])),
                onTap: () => _openUser(c),
                onLongPress: () => _tileMenu(c)),
          if (others.isNotEmpty) ...[
            Padding(padding: const EdgeInsets.fromLTRB(4, 14, 4, 8), child: Text('সার্চ রেজাল্ট', style: TextStyle(fontSize: 12.5, letterSpacing: .6, color: p.muted, fontWeight: FontWeight.w700))),
            for (final u in others)
              _tile(p,
                  avatar: Pressable(onTap: () => _openProfile(u), child: Avatar(url: (u['avatar_url'] ?? '').toString(), name: nameOf(u), radius: 27, online: u['online'] == true)),
                  title: nameOf(u),
                  subtitle: '@${u['identifier']}',
                  time: '',
                  unread: 0,
                  onTap: () => _openUser(u)),
          ],
          if (!loading && q.isNotEmpty && contacts.isEmpty && others.isEmpty)
            Padding(padding: const EdgeInsets.all(30), child: Center(child: Text('কাউকে পাওয়া যায়নি', style: TextStyle(color: p.muted)))),
          if (!loading && q.isEmpty && chats.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
              child: Text('এখনো কারো সাথে চ্যাট নেই।\nউপরের সার্চ বক্সে নাম লিখে মেম্বার খুঁজে চ্যাট শুরু করো।', textAlign: TextAlign.center, style: TextStyle(color: p.muted, height: 1.55)),
            ),
          const SizedBox(height: 18),
          if (retention.isNotEmpty)
            Center(
              child: Text('কমিউনিটির মেসেজ ${retention['group_hours']} ঘণ্টা ও পার্সোনাল মেসেজ ${retention['dm_days']} দিন পর অটো ডিলিট হয়',
                  textAlign: TextAlign.center, style: TextStyle(color: p.faint, fontSize: 11)),
            ),
        ],
      ),
    );
  }

  Widget _tile(Pal p, {required Widget avatar, required String title, required String subtitle, required String time, required int unread, required VoidCallback onTap, VoidCallback? onLongPress, bool highlight = false, bool pinned = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Glass(
        radius: 22,
        blur: 20,
        strength: highlight ? 1.5 : 1,
        tint: highlight ? p.accent : null,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Row(children: [
          avatar,
          const SizedBox(width: 13),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: p.text))),
                if (pinned) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.push_pin_rounded, size: 13, color: p.muted)),
                if (time.isNotEmpty) Text(time, style: TextStyle(fontSize: 11.5, color: unread > 0 ? p.accent : p.muted, fontWeight: unread > 0 ? FontWeight.w700 : FontWeight.w400)),
              ]),
              const SizedBox(height: 3),
              Row(children: [
                Expanded(child: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13.5, color: p.muted))),
                if (unread > 0) ...[const SizedBox(width: 8), UnreadBadge(unread)],
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------- Calls tab
class CallsTab extends StatefulWidget {
  const CallsTab({super.key});
  @override
  State<CallsTab> createState() => _CallsTabState();
}

class _CallsTabState extends State<CallsTab> {
  List<Map<String, dynamic>> calls = [];
  bool loading = true;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    load();
    _t = Timer.periodic(const Duration(seconds: 8), (_) => load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    try {
      final r = await Api.get('/api/calls/history');
      if (!mounted) return;
      setState(() {
        calls = ((r['calls'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _newCall() async {
    final u = await pickContact(context, title: 'কাকে কল করবে?', callMode: true);
    if (u == null || !mounted) return;
    await openCall(context, peerId: asInt(u['id']), peerName: nameOf(u), avatarUrl: (u['avatar_url'] ?? '').toString(), kind: (u['_kind'] ?? 'audio').toString());
    load();
  }

  ({IconData icon, Color color, String text}) _style(Pal p, Map<String, dynamic> c) {
    final out = c['direction'] == 'outgoing';
    switch (c['outcome']) {
      case 'connected':
        return (icon: out ? Icons.call_made_rounded : Icons.call_received_rounded, color: p.success, text: durText(asInt(c['duration'])));
      case 'missed':
        return (icon: Icons.call_missed_rounded, color: p.danger, text: 'মিসড কল');
      case 'declined':
        return (icon: Icons.call_received_rounded, color: p.danger, text: 'রিজেক্ট করেছ');
      case 'rejected':
        return (icon: Icons.call_made_rounded, color: p.danger, text: 'রিজেক্ট করেছে');
      case 'ongoing':
        return (icon: Icons.call_rounded, color: p.success, text: 'চলছে');
      default:
        return (icon: Icons.call_made_rounded, color: p.muted, text: 'উত্তর দেয়নি');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Stack(children: [
      RefreshIndicator(
        onRefresh: load,
        color: p.accent,
        backgroundColor: p.sheet,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 130),
          children: [
            Text('কল', style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: p.text)),
            const SizedBox(height: 14),
            if (loading) const Padding(padding: EdgeInsets.all(30), child: Center(child: CircularProgressIndicator())),
            if (!loading && calls.isEmpty)
              Glass(
                radius: 24,
                padding: const EdgeInsets.all(26),
                child: Column(children: [
                  Icon(Icons.call_rounded, size: 40, color: p.accent),
                  const SizedBox(height: 12),
                  Text('এখনো কোনো কল নেই।\nনিচের বাটনে চাপ দিয়ে কাউকে কল করো।', textAlign: TextAlign.center, style: TextStyle(color: p.muted, height: 1.5)),
                ]),
              ),
            for (final c in calls) _callTile(p, c),
          ],
        ),
      ),
      Positioned(
        right: 20,
        bottom: 104,
        child: Pressable(
          onTap: _newCall,
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [p.accent, p.accent2]),
              border: Border.all(color: alpha(Colors.white, .4)),
              boxShadow: [BoxShadow(color: alpha(p.accent, .45), blurRadius: 22, offset: const Offset(0, 8))],
            ),
            child: const Icon(Icons.add_call, color: Colors.white, size: 26),
          ),
        ),
      ),
    ]);
  }

  Widget _callTile(Pal p, Map<String, dynamic> c) {
    final s = _style(p, c);
    final name = nameOf(c);
    final video = c['kind'] == 'video';
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Glass(
        radius: 22,
        blur: 20,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ProfilePage(userId: asInt(c['peer_id'])))),
        child: Row(children: [
          Avatar(url: (c['avatar_url'] ?? '').toString(), name: name, radius: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: s.color == p.danger ? p.danger : p.text)),
              const SizedBox(height: 3),
              Row(children: [
                Icon(s.icon, size: 14, color: s.color),
                const SizedBox(width: 5),
                Flexible(child: Text('${video ? 'ভিডিও' : 'ভয়েস'} • ${s.text} • ${listTime(asInt(c['created_at']))}', overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: p.muted))),
              ]),
            ]),
          ),
          IconBtn(
            icon: video ? Icons.videocam_rounded : Icons.call_rounded,
            plain: true,
            color: p.accent,
            onTap: () async {
              await openCall(context, peerId: asInt(c['peer_id']), peerName: name, avatarUrl: (c['avatar_url'] ?? '').toString(), kind: video ? 'video' : 'audio');
              load();
            },
          ),
        ]),
      ),
    );
  }
}
