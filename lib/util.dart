import 'package:flutter/material.dart';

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
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '${two(m)}:${two(s)}';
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
    case 'deleted':
      return '🚫 মেসেজ মুছে ফেলা হয়েছে';
    default:
      return body;
  }
}

const List<Color> _nameColors = [
  Color(0xFF7CF5C8),
  Color(0xFF8FB6FF),
  Color(0xFFFFB86B),
  Color(0xFFFF8FC2),
  Color(0xFFC9A7FF),
  Color(0xFFFFE27A),
  Color(0xFF6EE7F9),
  Color(0xFFFF9C8F),
];

Color nameColor(int id) => _nameColors[id.abs() % _nameColors.length];

void toast(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      backgroundColor: const Color(0xE6182046),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ));
}
