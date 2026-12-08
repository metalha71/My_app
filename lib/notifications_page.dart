import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'glass.dart';
import 'util.dart';

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});
  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  List<Map<String, dynamic>> items = [];
  bool loading = true;
  String? error;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final r = await Api.get('/api/notifications');
      final list = ((r['notifications'] as List?) ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map)).toList();
      if (!mounted) return;
      setState(() { items = list; loading = false; error = null; });
      await Api.post('/api/notifications/read-all');
    } catch (e) {
      if (mounted) setState(() { loading = false; error = e.toString(); });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('নোটিফিকেশন', style: TextStyle(fontWeight: FontWeight.w900)),
        backgroundColor: Colors.transparent,
        actions: [IconButton(onPressed: load, icon: const Icon(Icons.refresh_rounded))],
      ),
      body: RefreshIndicator(
        onRefresh: load,
        color: AppColors.mint,
        child: loading
          ? const Center(child: CircularProgressIndicator(color: AppColors.mint))
          : ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
              children: [
                if (error != null) Glass(padding: const EdgeInsets.all(16), child: Text(error!, style: const TextStyle(color: AppColors.muted))),
                if (items.isEmpty && error == null)
                  const Padding(padding: EdgeInsets.all(40), child: Center(child: Text('এখনো কোনো নোটিফিকেশন নেই', style: TextStyle(color: AppColors.muted)))),
                for (final n in items)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Glass(
                      radius: 22,
                      padding: const EdgeInsets.all(16),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Container(
                          width: 42, height: 42,
                          decoration: BoxDecoration(color: alpha(AppColors.mint, .16), shape: BoxShape.circle),
                          child: const Icon(Icons.campaign_rounded, color: AppColors.mint),
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text((n['title'] ?? 'FAIRY TAIL').toString(), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                          const SizedBox(height: 5),
                          Text((n['body'] ?? '').toString(), style: const TextStyle(color: AppColors.muted, height: 1.4)),
                          if ((n['link'] ?? '').toString().trim().isNotEmpty) ...[
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton.icon(
                                onPressed: () async {
                                  final uri = Uri.tryParse((n['link'] ?? '').toString().trim());
                                  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
                                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('লিংকটি সঠিক নয়।')));
                                    return;
                                  }
                                  final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
                                  if (!opened && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('লিংক খোলা যায়নি।')));
                                  }
                                },
                                icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                label: const Text('Check Here', style: TextStyle(fontWeight: FontWeight.w800)),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.mint,
                                  foregroundColor: const Color(0xFF07152D),
                                  minimumSize: const Size.fromHeight(46),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Text(listTime(asInt(n['created_at'])), style: const TextStyle(color: Colors.white38, fontSize: 11)),
                        ])),
                      ]),
                    ),
                  ),
              ],
            ),
      ),
    );
  }
}
