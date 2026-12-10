import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// সার্ভারের ঠিকানা (Bot-Hosting). এটা বদলাতে হলে শুধু এই লাইনটা বদলাও।
const String apiBaseUrl = 'https://fairytail.apps.bot-hosting.cloud';

/// এই বিল্ডের ভার্সন। অ্যাডমিন প্যানেলে APK আপলোডের সময় ঠিক এই ভার্সনটাই লিখতে হবে (pubspec.yaml-এর version-এর সাথেও মেলাতে হবে)।
const String appVersion = '3.1.1';

/// Set when the server says this app version is too old.
class UpdateState {
  static final ValueNotifier<String?> required = ValueNotifier<String?>(null);
}

class ApiException implements Exception {
  final String message;
  final int status;
  ApiException(this.message, [this.status = 0]);
  @override
  String toString() => message;
}

class Session {
  static String token = '';
  static int userId = 0;
  static String identifier = '';

  static bool get loggedIn => token.isNotEmpty;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    token = p.getString('access_token') ?? '';
    userId = p.getInt('user_id') ?? 0;
    identifier = p.getString('identifier') ?? '';
  }

  static Future<void> save(String t, int id, String ident) async {
    token = t;
    userId = id;
    identifier = ident;
    final p = await SharedPreferences.getInstance();
    await p.setString('access_token', t);
    await p.setInt('user_id', id);
    await p.setString('identifier', ident);
  }

  static Future<void> clear() async {
    token = '';
    userId = 0;
    identifier = '';
    final p = await SharedPreferences.getInstance();
    for (final k in ['access_token', 'user_id', 'identifier']) {
      await p.remove(k);
    }
  }
}

class Api {
  static Map<String, String> _headers([bool json = true]) {
    final h = <String, String>{'X-App-Version': appVersion};
    if (json) h['Content-Type'] = 'application/json';
    if (Session.token.isNotEmpty) h['Authorization'] = 'Bearer ${Session.token}';
    return h;
  }

  static Map<String, dynamic> _parse(http.Response r) {
    Map<String, dynamic> data = {};
    try {
      final d = jsonDecode(utf8.decode(r.bodyBytes));
      if (d is Map<String, dynamic>) data = d;
    } catch (_) {}
    if (r.statusCode >= 200 && r.statusCode < 300) return data;
    if (r.statusCode == 426) UpdateState.required.value = (data['latest'] ?? 'new').toString();
    final detail = data['detail'];
    final msg = detail is String ? detail : 'সার্ভার উত্তর দেয়নি (${r.statusCode})।';
    throw ApiException(msg, r.statusCode);
  }

  static Future<Map<String, dynamic>> _run(Future<http.Response> req, {int seconds = 20}) async {
    try {
      final r = await req.timeout(Duration(seconds: seconds));
      return _parse(r);
    } on SocketException {
      throw ApiException('সার্ভারের সাথে সংযোগ করা যাচ্ছে না। ইন্টারনেট পরীক্ষা করো।');
    } on TimeoutException {
      throw ApiException('সার্ভার থেকে উত্তর আসতে দেরি হচ্ছে।');
    } on http.ClientException {
      throw ApiException('সার্ভারের সাথে সংযোগ করা যাচ্ছে না।');
    }
  }

  static Uri _uri(String path) => Uri.parse('$apiBaseUrl$path');

  static Future<Map<String, dynamic>> get(String path) =>
      _run(http.get(_uri(path), headers: _headers(false)));

  static Future<Map<String, dynamic>> post(String path, [Map<String, dynamic>? body]) =>
      _run(http.post(_uri(path), headers: _headers(), body: jsonEncode(body ?? {})));

  static Future<Map<String, dynamic>> patch(String path, Map<String, dynamic> body) =>
      _run(http.patch(_uri(path), headers: _headers(), body: jsonEncode(body)));

  static Future<Map<String, dynamic>> delete(String path, [Map<String, dynamic>? body]) =>
      _run(http.delete(_uri(path), headers: _headers(), body: jsonEncode(body ?? {})));

  /// ফাইল আপলোড (ছবি / ভয়েস)। [path] যেমন /api/chat/image
  static Future<Map<String, dynamic>> upload(String path, String filePath, {String? filename}) async {
    final req = http.MultipartRequest('POST', _uri(path));
    if (Session.token.isNotEmpty) req.headers['Authorization'] = 'Bearer ${Session.token}';
    req.files.add(await http.MultipartFile.fromPath('file', filePath, filename: filename));
    try {
      final streamed = await req.send().timeout(const Duration(seconds: 90));
      final r = await http.Response.fromStream(streamed);
      return _parse(r);
    } on SocketException {
      throw ApiException('আপলোড হয়নি। ইন্টারনেট পরীক্ষা করো।');
    } on TimeoutException {
      throw ApiException('আপলোডে অনেক সময় লাগছে। আবার চেষ্টা করো।');
    }
  }

  static Future<Uint8List?> getBytes(String path) async {
    try {
      final r = await http.get(_uri(path), headers: _headers(false)).timeout(const Duration(seconds: 60));
      if (r.statusCode == 200) return r.bodyBytes;
    } catch (_) {}
    return null;
  }

  static Future<bool> putBytes(String path, Uint8List bytes) async {
    try {
      final h = _headers(false);
      h['Content-Type'] = 'application/octet-stream';
      final r = await http.put(_uri(path), headers: h, body: bytes).timeout(const Duration(seconds: 90));
      return r.statusCode >= 200 && r.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  static String mediaUrl(String u) => u.startsWith('http') ? u : '$apiBaseUrl$u';
}
