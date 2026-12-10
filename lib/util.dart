import 'dart:convert';
import 'package:flutter/material.dart';
import 'theme.dart';

/// Used to open screens from anywhere (e.g. tapping the floating call bar).
final GlobalKey<NavigatorState> appNavKey = GlobalKey<NavigatorState>();

List<int> _parts(String v) {
  final m = RegExp(r'\d+').allMatches(v).map((e) => int.parse(e.group(0)!)).toList();
  while (m.length < 3) {
    m.add(0);
  }
  return m.take(3).toList();
}

/// <0 if a is older than b.
int compareVersions(String a, String b) {
  final x = _parts(a);
  final y = _parts(b);
  for (int i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i] < y[i] ? -1 : 1;
  }
  return 0;
}

String two(int n) => n.toString().padLeft(2, '0');

DateTime _dt(int epoch) => DateTime.fromMillisecondsSinceEpoch(epoch * 1000);

bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

String clock(int epoch) {
  final d = _dt(epoch);
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
}

String dayLabel(int epoch) {
  final d = _dt(epoch);
  final now = DateTime.now();
  if (sameDay(d, now)) return 'আজ';
  if (sameDay(d, now.subtract(const Duration(days: 1)))) return 'গতকাল';
  return '${two(d.day)}/${two(d.month)}/${d.year}';
}

String listTime(int epoch) {
  final d = _dt(epoch);
  final now = DateTime.now();
  if (sameDay(d, now)) return clock(epoch);
  if (sameDay(d, now.subtract(const Duration(days: 1)))) return 'গতকাল';
  return '${two(d.day)}/${two(d.month)}/${d.year % 100}';
}

String lastSeenText(int epoch, bool online) {
  if (online) return 'অনলাইন';
  if (epoch <= 0) return 'অফলাইন';
  final d = _dt(epoch);
  final now = DateTime.now();
  if (sameDay(d, now)) return 'শেষ দেখা আজ ${clock(epoch)}';
  if (sameDay(d, now.subtract(const Duration(days: 1)))) return 'শেষ দেখা গতকাল ${clock(epoch)}';
  return 'শেষ দেখা ${two(d.day)}/${two(d.month)}/${d.year}';
}

String durText(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

String sizeText(int bytes) {
  if (bytes >= 1048576) return '${(bytes / 1048576).toStringAsFixed(1)} MB';
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

String compactCount(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
  return '$n';
}

String nameOf(Map<String, dynamic> m) {
  final dn = (m['display_name'] ?? '').toString();
  if (dn.isNotEmpty) return dn;
  final id = (m['identifier'] ?? '').toString();
  return id.isNotEmpty ? id : 'Member';
}

int asInt(dynamic v) {
  if (v is int) return v;
  if (v is double) return v.toInt();
  return int.tryParse(v?.toString() ?? '') ?? 0;
}

Map<String, dynamic> jsonMap(dynamic raw) {
  try {
    final d = jsonDecode(raw?.toString() ?? '');
    if (d is Map) return Map<String, dynamic>.from(d);
  } catch (_) {}
  return <String, dynamic>{};
}

/// One-line text for chat lists and reply previews.
String previewOf(Map<String, dynamic>? m) {
  if (m == null) return '';
  final type = (m['media_type'] ?? 'text').toString();
  final body = (m['body'] ?? '').toString();
  switch (type) {
    case 'image':
      return '📷 ছবি';
    case 'voice':
      return '🎤 ভয়েস মেসেজ';
    case 'sticker':
      return '$body স্টিকার';
    case 'file':
      return '📎 ${jsonMap(body)['name'] ?? 'ফাইল'}';
    case 'call':
      final j = jsonMap(body);
      if (j['kind'] == 'group') return '🎙️ কমিউনিটি কল';
      final video = j['kind'] == 'video';
      switch (j['outcome']) {
        case 'connected':
          return video ? '📹 ভিডিও কল' : '📞 ভয়েস কল';
        case 'declined':
          return video ? '📹 রিজেক্টেড ভিডিও কল' : '📞 রিজেক্টেড কল';
        default:
          return video ? '📹 মিসড ভিডিও কল' : '📞 মিসড কল';
      }
    case 'deleted':
      return '🚫 মেসেজ মুছে ফেলা হয়েছে';
    default:
      return body;
  }
}

const List<Color> _nameColors = [
  Color(0xFF4FC3F7),
  Color(0xFF81C784),
  Color(0xFFFFB74D),
  Color(0xFFF06292),
  Color(0xFFBA68C8),
  Color(0xFFFFD54F),
  Color(0xFF4DB6AC),
  Color(0xFFFF8A65),
];

Color nameColor(int id) => _nameColors[id.abs() % _nameColors.length];

void toast(BuildContext context, String message) {
  final p = Pal.of(context);
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message, style: TextStyle(color: p.text, fontSize: 14)),
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.dark ? const Color(0xF21B2440) : const Color(0xF2FFFFFF),
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: p.hairline)),
    ));
}
