import 'dart:async';
import 'package:flutter/material.dart';
import 'api.dart';
import 'glass.dart';
import 'util.dart';

/// Bottom sheet to choose a contact. Search finds any member; contacts are listed first.
/// With [callMode] each row has a voice and a video button and the result contains '_kind'.
Future<Map<String, dynamic>?> pickContact(BuildContext context, {String title = 'কন্টাক্ট বাছাই করো', bool callMode = false, bool includeCommunity = false}) {
  return showModalBottomSheet<Map<String, dynamic>>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _PickerSheet(title: title, callMode: callMode, includeCommunity: includeCommunity),
  );
}

class _PickerSheet extends StatefulWidget {
  final String title;
  final bool callMode;
  final bool includeCommunity;
  const _PickerSheet({required this.title, required this.callMode, required this.includeCommunity});
  @override
  State<_PickerSheet> createState() => _PickerSheetState();
}

class _PickerSheetState extends State<_PickerSheet> {
  List<Map<String, dynamic>> contacts = [];
  List<Map<String, dynamic>> found = [];
  bool loading = true;
  final q = TextEditingController();
  Timer? _deb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _deb?.cancel();
    q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Api.get('/api/users');
      contacts = ((r['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
    } catch (_) {}
    if (mounted) setState(() => loading = false);
  }

  void _onSearch(String v) {
    _deb?.cancel();
    if (v.trim().isEmpty) {
      setState(() => found = []);
      return;
    }
    _deb = Timer(const Duration(milliseconds: 300), () async {
      try {
        final r = await Api.get('/api/users/search?q=${Uri.encodeQueryComponent(v.trim())}');
        final list = ((r['users'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
        if (mounted && q.text.trim() == v.trim()) setState(() => found = list);
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final term = q.text.trim().toLowerCase();
    final shownContacts = term.isEmpty ? contacts : contacts.where((c) => nameOf(c).toLowerCase().contains(term) || (c['identifier'] ?? '').toString().toLowerCase().contains(term)).toList();
    final contactIds = contacts.map((c) => asInt(c['id'])).toSet();
    final others = found.where((u) => !contactIds.contains(asInt(u['id']))).toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: DraggableScrollableSheet(
        initialChildSize: .78,
        minChildSize: .45,
        maxChildSize: .95,
        expand: false,
        builder: (ctx, controller) => SheetGlass(
          padding: EdgeInsets.zero,
          child: Column(children: [
            const SizedBox(height: 10),
            Container(width: 40, height: 4, decoration: BoxDecoration(color: p.hairline, borderRadius: BorderRadius.circular(3))),
            Padding(padding: const EdgeInsets.fromLTRB(18, 14, 18, 8), child: Align(alignment: Alignment.centerLeft, child: Text(widget.title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: p.text)))),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
              child: GlassField(controller: q, hint: 'নাম বা username দিয়ে খোঁজো', icon: Icons.search_rounded, onChanged: (v) {
                setState(() {});
                _onSearch(v);
              }),
            ),
            Expanded(
              child: ListView(controller: controller, padding: const EdgeInsets.only(bottom: 20), children: [
                if (widget.includeCommunity && term.isEmpty)
                  _row(p, const Avatar(group: true, name: 'C', radius: 22), 'FAIRY TAIL কমিউনিটি', 'গ্রুপ চ্যাট', () => Navigator.pop(context, {'community': true})),
                if (loading) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
                if (shownContacts.isNotEmpty) _label(p, 'কন্টাক্ট'),
                for (final u in shownContacts) _user(p, u),
                if (others.isNotEmpty) _label(p, 'অন্যান্য মেম্বার'),
                for (final u in others) _user(p, u),
                if (!loading && shownContacts.isEmpty && others.isEmpty)
                  Padding(padding: const EdgeInsets.all(30), child: Center(child: Text(term.isEmpty ? 'এখনো কোনো কন্টাক্ট নেই।\nউপরে সার্চ করে মেম্বার খোঁজো।' : 'কাউকে পাওয়া যায়নি', textAlign: TextAlign.center, style: TextStyle(color: p.muted, height: 1.5)))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _label(Pal p, String t) => Padding(padding: const EdgeInsets.fromLTRB(20, 12, 20, 4), child: Text(t, style: TextStyle(fontSize: 12.5, letterSpacing: .6, color: p.muted, fontWeight: FontWeight.w700)));

  Widget _row(Pal p, Widget avatar, String title, String sub, VoidCallback onTap, {Widget? trailing}) {
    return Pressable(
      onTap: onTap,
      scale: .99,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Row(children: [
          avatar,
          const SizedBox(width: 14),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: p.text)),
            if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: p.muted)),
          ])),
          if (trailing != null) trailing,
        ]),
      ),
    );
  }

  Widget _user(Pal p, Map<String, dynamic> u) {
    final avatar = Avatar(url: (u['avatar_url'] ?? '').toString(), name: nameOf(u), radius: 22, online: u['online'] == true);
    final sub = '@${u['identifier'] ?? ''}';
    if (widget.callMode) {
      return _row(p, avatar, nameOf(u), sub, () {}, trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconBtn(icon: Icons.call_rounded, plain: true, color: p.success, onTap: () => Navigator.pop(context, {...u, '_kind': 'audio'})),
        IconBtn(icon: Icons.videocam_rounded, plain: true, color: p.accent, onTap: () => Navigator.pop(context, {...u, '_kind': 'video'})),
      ]));
    }
    return _row(p, avatar, nameOf(u), sub, () => Navigator.pop(context, u));
  }
}
