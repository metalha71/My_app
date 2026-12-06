import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:record/record.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:path_provider/path_provider.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

const String apiBaseUrl = 'https://fairytail.apps.bot-hosting.cloud';

final FlutterLocalNotificationsPlugin localNotifications = FlutterLocalNotificationsPlugin();
bool pushInitialized = false;

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }
  runApp(const FairyTailApp());
}

class FairyTailApp extends StatelessWidget {
  const FairyTailApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FAIRY TAIL',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF090817),
        fontFamily: 'Roboto',
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF9B7CFF),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const WelcomeGate(),
    );
  }
}

class ApiService {
  static Future<Map<String, dynamic>> send(String path, Map<String, dynamic> body) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (token != null && token.isNotEmpty) headers['Authorization'] = 'Bearer $token';
    final response = await http
        .post(
          Uri.parse('$apiBaseUrl$path'),
          headers: headers,
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 15));
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    throw ApiException(
      data['detail']?.toString() ??
      (response.statusCode == 404
        ? 'সার্ভারে Login/Registration API এখনো যুক্ত করা হয়নি।'
        : 'সার্ভার উত্তর দেয়নি (${response.statusCode})।'),
    );
  }
  static Future<Map<String, dynamic>> delete(String path, Map<String, dynamic> body) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    final headers = <String, String>{'Content-Type': 'application/json'};
    if (token != null && token.isNotEmpty) headers['Authorization'] = 'Bearer $token';
    final response = await http.delete(Uri.parse('$apiBaseUrl$path'), headers: headers, body: jsonEncode(body))
        .timeout(const Duration(seconds: 15));
    Map<String, dynamic> data = {};
    try { final decoded = jsonDecode(response.body); if (decoded is Map<String, dynamic>) data = decoded; } catch (_) {}
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    throw ApiException(data['detail']?.toString() ?? 'সার্ভার উত্তর দেয়নি (${response.statusCode})।');
  }

  static Future<Map<String, dynamic>> get(String path) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    final headers = <String, String>{};
    if (token != null && token.isNotEmpty) headers['Authorization'] = 'Bearer $token';
    final response = await http.get(Uri.parse('$apiBaseUrl$path'), headers: headers)
        .timeout(const Duration(seconds: 15));
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    throw ApiException(data['detail']?.toString() ?? 'সার্ভার উত্তর দেয়নি (${response.statusCode})।');
  }

  static Future<Map<String, dynamic>> uploadVoice(String filePath) async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('access_token');
    final request = http.MultipartRequest('POST', Uri.parse('$apiBaseUrl/api/chat/voice'));
    if (token != null && token.isNotEmpty) {
      request.headers['Authorization'] = 'Bearer $token';
    }
    request.files.add(await http.MultipartFile.fromPath('file', filePath, filename: 'voice-message.m4a'));
    final streamed = await request.send().timeout(const Duration(seconds: 45));
    final response = await http.Response.fromStream(streamed);
    Map<String, dynamic> data = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) data = decoded;
    } catch (_) {}
    if (response.statusCode >= 200 && response.statusCode < 300) return data;
    throw ApiException(data['detail']?.toString() ?? 'ভয়েস আপলোড হয়নি (\${response.statusCode})।');
  }

}

Future<void> setupPushNotifications() async {
  if (pushInitialized) return;
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const initSettings = InitializationSettings(android: androidInit);
    await localNotifications.initialize(initSettings);
    const channel = AndroidNotificationChannel(
      'fairy_tail_messages', 'FAIRY TAIL Notifications',
      description: 'Chat messages and incoming voice calls', importance: Importance.max);
    await localNotifications.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);
    await FirebaseMessaging.instance.requestPermission(alert: true, badge: true, sound: true);
    final token = await FirebaseMessaging.instance.getToken();
    if (token != null && token.isNotEmpty) {
      await ApiService.send('/api/notifications/register', {'token': token, 'platform': 'android'});
    }
    FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
      try { await ApiService.send('/api/notifications/register', {'token': newToken, 'platform': 'android'}); }
      catch (e) { debugPrint('FCM token refresh registration failed: $e'); }
    });
    FirebaseMessaging.onMessage.listen((RemoteMessage message) async {
      final title = message.notification?.title ?? 'FAIRY TAIL';
      final body = message.notification?.body ?? 'তোমার নতুন নোটিফিকেশন এসেছে।';
      await localNotifications.show(
        message.hashCode, title, body,
        const NotificationDetails(android: AndroidNotificationDetails(
          'fairy_tail_messages', 'FAIRY TAIL Notifications',
          channelDescription: 'Chat messages and incoming voice calls',
          importance: Importance.max, priority: Priority.high, icon: '@mipmap/ic_launcher')),
        payload: jsonEncode(message.data),
      );
    });
    pushInitialized = true;
  } catch (e) {
    debugPrint('Push notification setup failed: $e');
  }
}

class ApiException implements Exception {
  final String message;
  ApiException(this.message);
  @override
  String toString() => message;
}

class WelcomeGate extends StatefulWidget {
  const WelcomeGate({super.key});
  @override
  State<WelcomeGate> createState() => _WelcomeGateState();
}

class _WelcomeGateState extends State<WelcomeGate> {
  @override
  void initState() {
    super.initState();
    _checkSession();
  }

  Future<void> _checkSession() async {
    final prefs = await SharedPreferences.getInstance();
    final identifier = prefs.getString('identifier');
    final token = prefs.getString('access_token');
    if (!mounted) return;
    if (identifier != null && token != null && token.isNotEmpty) {
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomePage(identifier: identifier)));
    } else {
      await prefs.clear();
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const AuthPage()));
    }
  }

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Center(child: CircularProgressIndicator(color: Color(0xFFB8A3FF))),
  );
}

class AuthPage extends StatefulWidget {
  const AuthPage({super.key});
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  bool isRegister = false;
  bool busy = false;
  bool hidePassword = true;
  final identifier = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();

  @override
  void dispose() {
    identifier.dispose();
    password.dispose();
    confirm.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final id = identifier.text.trim();
    final pass = password.text;
    if (id.isEmpty || pass.isEmpty || (isRegister && confirm.text.isEmpty)) {
      showMessage(context, 'সব ঘর পূরণ করো।');
      return;
    }
    if (isRegister && pass != confirm.text) {
      showMessage(context, 'দুইটি পাসওয়ার্ড এক হয়নি।');
      return;
    }
    if (pass.length < 8) {
      showMessage(context, 'পাসওয়ার্ড কমপক্ষে ৮ অক্ষরের দাও।');
      return;
    }
    setState(() => busy = true);
    try {
      final result = await ApiService.send(
        isRegister ? '/api/register' : '/api/login',
        {'identifier': id, 'password': pass},
      );
      if (!mounted) return;
      final token = result['access_token']?.toString();
      if (token == null || token.isEmpty) {
        throw ApiException('সার্ভার নিরাপদ Login Token দেয়নি। Backend আপডেট প্রয়োজন।');
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('identifier', id);
      await prefs.setString('access_token', token);
      if (!mounted) return;
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomePage(identifier: id)));
    } on SocketException {
      if (mounted) showMessage(context, 'সার্ভারের সাথে সংযোগ করা যাচ্ছে না। ইন্টারনেট ও সার্ভার ঠিকানা পরীক্ষা করো।');
    } on TimeoutException {
      if (mounted) showMessage(context, 'সার্ভার থেকে উত্তর আসতে দেরি হচ্ছে। কিছুক্ষণ পর আবার চেষ্টা করো।');
    } catch (e) {
      if (mounted) showMessage(context, e is ApiException ? e.message : 'Login ব্যর্থ হয়েছে। সার্ভারের API চালু আছে কি না পরীক্ষা করো।');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(children: [
        const GlowBackground(),
        SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(22),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 430),
                child: Column(
                  children: [
                    const SizedBox(height: 24),
                    const AppMark(size: 92),
                    const SizedBox(height: 18),
                    const Text('FAIRY TAIL', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: 3)),
                    const SizedBox(height: 7),
                    Text(isRegister ? 'নতুন অ্যাকাউন্ট তৈরি করো' : 'তোমার কমিউনিটিতে ফিরে এসো',
                      style: const TextStyle(color: Color(0xFFB7B2D0), fontSize: 14)),
                    const SizedBox(height: 30),
                    GlassPanel(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(isRegister ? 'CREATE ACCOUNT' : 'WELCOME BACK',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 13, letterSpacing: 2, fontWeight: FontWeight.bold, color: Color(0xFFD5C8FF))),
                          const SizedBox(height: 22),
                          GlassField(controller: identifier, hint: 'Username or Email Address', icon: Icons.person_outline),
                          const SizedBox(height: 13),
                          GlassField(controller: password, hint: isRegister ? 'Enter your password' : 'Password', icon: Icons.lock_outline, obscure: hidePassword,
                            suffix: IconButton(onPressed: () => setState(() => hidePassword = !hidePassword),
                              icon: Icon(hidePassword ? Icons.visibility_off : Icons.visibility, color: Colors.white54))),
                          if (isRegister) ...[
                            const SizedBox(height: 13),
                            GlassField(controller: confirm, hint: 'Confirm your password', icon: Icons.verified_user_outlined, obscure: true),
                          ],
                          const SizedBox(height: 22),
                          FilledButton(
                            onPressed: busy ? null : submit,
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF8667E8),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                            ),
                            child: busy
                              ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                              : Text(isRegister ? 'CREATE ACCOUNT' : 'LOGIN', style: const TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: busy ? null : () => setState(() => isRegister = !isRegister),
                            child: Text(isRegister ? 'আগে থেকেই অ্যাকাউন্ট আছে? Login' : 'নতুন এখানে? Create Account',
                              style: const TextStyle(color: Color(0xFFD0C3FF))),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Text('PRIVATE COMMUNITY • CONNECT WITH FRIENDS',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 10, letterSpacing: 1.2, color: Colors.white38)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class HomePage extends StatefulWidget {
  final String identifier;
  const HomePage({super.key, required this.identifier});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int tab = 0;
  Map<String, dynamic>? profile;
  List<dynamic> feed = [];
  bool loading = true;

  @override
  void initState() {
    super.initState();
    loadHome();
    setupPushNotifications();
  }

  Future<void> loadHome() async {
    try {
      final results = await Future.wait([
        ApiService.get('/api/profile'),
        ApiService.get('/api/feed'),
      ]);
      if (!mounted) return;
      profile = results[0]['profile'] as Map<String, dynamic>?;
      feed = (results[1]['posts'] as List?) ?? [];
    } catch (_) {
      // The home UI remains available while the backend is being deployed.
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> logout() async {
    try {
      final fcm = await FirebaseMessaging.instance.getToken();
      if (fcm != null && fcm.isNotEmpty) {
        await ApiService.delete('/api/notifications/unregister', {'token': fcm, 'platform': 'android'});
      }
    } catch (_) {}
    try { await ApiService.send('/api/logout', {}); } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.clear();
    if (!mounted) return;
    Navigator.pushAndRemoveUntil(context,
      MaterialPageRoute(builder: (_) => const AuthPage()), (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _homeTab(),
      const ChatsTab(),
      const NotificationsTab(),
      _profileTab(),
    ];
    return Scaffold(
      extendBody: true,
      body: Stack(children: [
        const GlowBackground(),
        SafeArea(child: IndexedStack(index: tab, children: pages)),
      ]),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(14, 0, 14, 10),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(26),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 7),
              decoration: BoxDecoration(
                color: const Color(0xCC17172D),
                borderRadius: BorderRadius.circular(26),
                border: Border.all(color: Colors.white.withOpacity(.17)),
                boxShadow: [BoxShadow(color: const Color(0xFF8265E8).withOpacity(.22), blurRadius: 25)],
              ),
              child: Row(children: [
                _navItem(0, Icons.home_rounded, 'Home'),
                _navItem(1, Icons.forum_rounded, 'Chats'),
                _navItem(2, Icons.notifications_rounded, 'Alerts'),
                _navItem(3, Icons.person_rounded, 'Profile'),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _navItem(int index, IconData icon, String label) {
    final selected = tab == index;
    return Expanded(child: InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => setState(() => tab = index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF8064D7).withOpacity(.28) : Colors.transparent,
          borderRadius: BorderRadius.circular(18),
          border: selected ? Border.all(color: Colors.white.withOpacity(.12)) : null,
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: selected ? const Color(0xFFE1D6FF) : Colors.white60, size: 22),
          const SizedBox(height: 3),
          Text(label, style: TextStyle(fontSize: 10, fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? Colors.white : Colors.white60)),
        ]),
      ),
    ));
  }

  Widget _homeTab() => RefreshIndicator(
    onRefresh: loadHome,
    color: const Color(0xFFBDAAFF),
    child: ListView(padding: const EdgeInsets.fromLTRB(18, 12, 18, 110), children: [
      Row(children: [
        const AppMark(size: 46),
        const SizedBox(width: 12),
        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('FAIRY TAIL', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w900, letterSpacing: 2)),
          Text('YOUR COMMUNITY, YOUR WORLD', style: TextStyle(fontSize: 9, color: Colors.white54, letterSpacing: 1.1)),
        ])),
        IconButton(onPressed: loadHome, icon: const Icon(Icons.refresh_rounded, color: Colors.white70)),
      ]),
      const SizedBox(height: 25),
      Text('Welcome back, ${profile?['display_name']?.toString().isNotEmpty == true ? profile!['display_name'] : widget.identifier}',
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
      const SizedBox(height: 5),
      const Text('তোমার কমিউনিটির নতুন আপডেট দেখো।', style: TextStyle(color: Color(0xFFB8B3D0))),
      const SizedBox(height: 22),
      Row(children: [
        const Expanded(child: Text('Stories', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        TextButton(onPressed: () => setState(() => tab = 1), child: const Text('Chats')),
      ]),
      SizedBox(height: 105, child: ListView(scrollDirection: Axis.horizontal, children: [
        _storyTile('Your Story', Icons.add_rounded, true),
        _storyTile('Community', Icons.auto_awesome_rounded, false),
        _storyTile('Friends', Icons.people_alt_rounded, false),
      ])),
      const SizedBox(height: 20),
      GlassPanel(child: Row(children: [
        const CircleAvatar(radius: 21, backgroundColor: Color(0xFF6753A8), child: Icon(Icons.edit_rounded, color: Colors.white)),
        const SizedBox(width: 12),
        const Expanded(child: Text('তোমার মনের কথা শেয়ার করো...', style: TextStyle(color: Colors.white70))),
        IconButton(onPressed: _createPost, icon: const Icon(Icons.add_circle, color: Color(0xFFC7B5FF), size: 29)),
      ])),
      const SizedBox(height: 20),
      Row(children: [
        const Expanded(child: Text('News Feed', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold))),
        IconButton(onPressed: loadHome, icon: const Icon(Icons.refresh, size: 19)),
      ]),
      if (loading) const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator()))
      else if (feed.isEmpty)
        const GlassPanel(child: Text('এখনো কোনো পোস্ট নেই। প্রথম পোস্টটি তুমি করতে পারো!', style: TextStyle(color: Colors.white70)))
      else
        ...feed.map((post) => Padding(padding: const EdgeInsets.only(bottom: 12), child: GlassPanel(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text((post['display_name']?.toString().isNotEmpty == true) ? post['display_name'].toString() : post['identifier'].toString(),
              style: const TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            Text(post['body']?.toString() ?? '', style: const TextStyle(height: 1.5)),
            if ((post['media_url']?.toString() ?? '').isNotEmpty) const Padding(
              padding: EdgeInsets.only(top: 8), child: Text('Media attachment', style: TextStyle(color: Colors.white54))),
          ]),
        ))),
      const SizedBox(height: 10),
      const Center(child: Text('FAIRY TAIL • COMMUNITY', style: TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.3))),
    ]),
  );

  Widget _storyTile(String title, IconData icon, bool own) => Container(
    width: 82, margin: const EdgeInsets.only(right: 12), padding: const EdgeInsets.all(9),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(20),
      color: Colors.white.withOpacity(.07),
      border: Border.all(color: Colors.white.withOpacity(.14)),
    ),
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      CircleAvatar(radius: 25, backgroundColor: const Color(0xFF6F58B7),
        child: Icon(icon, color: Colors.white, size: 23)),
      const SizedBox(height: 7),
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10)),
    ]),
  );

  Future<void> _createPost() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(context: context, builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF211B3B),
      title: const Text('Create Post'),
      content: TextField(controller: controller, maxLines: 4, decoration: const InputDecoration(hintText: 'কী শেয়ার করতে চাও?')),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, controller.text.trim()), child: const Text('Post')),
      ],
    ));
    if (text == null || text.isEmpty) return;
    try {
      await ApiService.send('/api/feed', {'body': text});
      await loadHome();
      if (mounted) showMessage(context, 'পোস্ট করা হয়েছে।');
    } catch (e) { if (mounted) showMessage(context, e.toString()); }
  }

  Widget _profileTab() => FutureBuilder<Map<String, dynamic>>(
    future: ApiService.get('/api/profile'),
    builder: (context, snapshot) {
      final p = snapshot.data?['profile'] as Map<String, dynamic>?;
      final display = p?['display_name']?.toString();
      return ListView(padding: const EdgeInsets.fromLTRB(20, 25, 20, 110), children: [
        const Text('Your Profile', style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
        const SizedBox(height: 24),
        GlassPanel(child: Column(children: [
          const CircleAvatar(radius: 43, backgroundColor: Color(0xFF6753A8), child: Icon(Icons.person, size: 45)),
          const SizedBox(height: 13),
          Text(display?.isNotEmpty == true ? display! : widget.identifier,
            style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
          Text(widget.identifier, style: const TextStyle(color: Colors.white54)),
          const SizedBox(height: 18),
          const Text('Profile editing and photo uploads will be enabled with the media upload service.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white60, height: 1.5)),
        ])),
        const SizedBox(height: 14),
        GlassPanel(child: Column(children: [
          const ListTile(leading: Icon(Icons.settings_rounded), title: Text('Settings'), subtitle: Text('Account and app preferences')),
          const Divider(color: Colors.white12),
          ListTile(leading: const Icon(Icons.logout_rounded, color: Colors.redAccent),
            title: const Text('Logout'), onTap: logout),
        ])),
      ]);
    },
  );
}

class ChatsTab extends StatefulWidget {
  const ChatsTab({super.key});
  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<ChatsTab> {
  List<dynamic> users = [];
  bool busy = true;
  @override
  void initState() { super.initState(); load(); }
  Future<void> load() async {
    try {
      final result = await ApiService.get('/api/users');
      users = (result['users'] as List?) ?? [];
    } catch (_) {}
    if (mounted) setState(() => busy = false);
  }
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.fromLTRB(18, 20, 18, 110), children: [
    const Text('Chats', style: TextStyle(fontSize: 27, fontWeight: FontWeight.w900)),
    const SizedBox(height: 5),
    const Text('তোমার বন্ধুদের সাথে কথা বলো', style: TextStyle(color: Colors.white60)),
    const SizedBox(height: 22),
    _chatEntry(context, 'Public Community', 'সবার সাথে কথা বলো', Icons.public_rounded,
      () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ChatRoomPage(publicRoom: true)))),
    const SizedBox(height: 10),
    const Text('PERSONAL MESSAGES', style: TextStyle(fontSize: 10, letterSpacing: 1.5, color: Colors.white54)),
    const SizedBox(height: 10),
    if (busy) const Center(child: CircularProgressIndicator())
    else if (users.isEmpty) const GlassPanel(child: Text('এখনো অন্য কোনো ইউজার নেই।', style: TextStyle(color: Colors.white70)))
    else ...users.map((u) => Padding(padding: const EdgeInsets.only(bottom: 9), child: _chatEntry(
      context,
      (u['display_name']?.toString().isNotEmpty == true) ? u['display_name'].toString() : u['identifier'].toString(),
      'Tap to start a private chat',
      Icons.person_rounded,
      () => Navigator.push(context, MaterialPageRoute(builder: (_) => ChatRoomPage(
        publicRoom: false, peerId: int.parse(u['id'].toString()),
        peerName: u['display_name']?.toString().isNotEmpty == true ? u['display_name'].toString() : u['identifier'].toString(),
      ))),
    ))),
  ]);
}

Widget _chatEntry(BuildContext context, String title, String subtitle, IconData icon, VoidCallback onTap) =>
  Material(color: Colors.transparent, child: InkWell(
    borderRadius: BorderRadius.circular(22), onTap: onTap,
    child: Container(padding: const EdgeInsets.all(15), decoration: BoxDecoration(
      color: Colors.white.withOpacity(.07), borderRadius: BorderRadius.circular(22),
      border: Border.all(color: Colors.white.withOpacity(.13))),
      child: Row(children: [
        CircleAvatar(radius: 25, backgroundColor: const Color(0xFF6550A8), child: Icon(icon, color: Colors.white)),
        const SizedBox(width: 13),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4), Text(subtitle, style: const TextStyle(fontSize: 12, color: Colors.white54)),
        ])),
        const Icon(Icons.chevron_right_rounded, color: Colors.white54),
      ]),
    ),
  ));

class ChatRoomPage extends StatefulWidget {
  final bool publicRoom;
  final int? peerId;
  final String? peerName;
  const ChatRoomPage({super.key, required this.publicRoom, this.peerId, this.peerName});
  @override
  State<ChatRoomPage> createState() => _ChatRoomPageState();
}

class _ChatRoomPageState extends State<ChatRoomPage> {
  final input = TextEditingController();
  List<dynamic> messages = [];
  bool sending = false;
  bool loading = true;
  bool recording = false;
  bool voiceBusy = false;
  final AudioRecorder recorder = AudioRecorder();
  final AudioPlayer audioPlayer = AudioPlayer();
  String currentUserId = '';
  String get endpoint => widget.publicRoom ? '/api/chat/public' : '/api/chat/dm/${widget.peerId}';
  @override
  void initState() { super.initState(); refresh(); loadCurrentUser(); }
  Future<void> loadCurrentUser() async {
    try {
      final result = await ApiService.get('/api/me');
      final user = result['user'] as Map<String, dynamic>?;
      if (mounted && user != null) setState(() => currentUserId = user['id'].toString());
    } catch (_) {}
  }
  @override
  void dispose() {
    input.dispose();
    recorder.dispose();
    audioPlayer.dispose();
    super.dispose();
  }

  Future<void> toggleVoiceRecording() async {
    if (voiceBusy) return;
    if (!recording) {
      try {
        if (!await recorder.hasPermission()) {
          if (mounted) showMessage(context, 'ভয়েস মেসেজ পাঠাতে Microphone permission দিতে হবে।');
          return;
        }
        final dir = await getTemporaryDirectory();
        final path = '\${dir.path}/fairy_voice_\${DateTime.now().millisecondsSinceEpoch}.m4a';
        await recorder.start(
          const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100),
          path: path,
        );
        if (mounted) setState(() => recording = true);
      } catch (e) {
        if (mounted) showMessage(context, 'রেকর্ডিং শুরু হয়নি: $e');
      }
      return;
    }
    setState(() { recording = false; voiceBusy = true; });
    try {
      final path = await recorder.stop();
      if (path == null) throw ApiException('রেকর্ডিং পাওয়া যায়নি।');
      final uploaded = await ApiService.uploadVoice(path);
      await ApiService.send(endpoint, {
        'body': '',
        'media_url': uploaded['media_url']?.toString() ?? '',
        'media_type': 'voice',
      });
      await refresh();
      if (mounted) showMessage(context, 'ভয়েস মেসেজ পাঠানো হয়েছে।');
    } catch (e) {
      if (mounted) showMessage(context, e.toString());
    } finally {
      if (mounted) setState(() => voiceBusy = false);
    }
  }

  Future<void> playVoice(String mediaUrl) async {
    try {
      final url = mediaUrl.startsWith('http') ? mediaUrl : '$apiBaseUrl$mediaUrl';
      await audioPlayer.stop();
      await audioPlayer.play(UrlSource(url));
    } catch (e) {
      if (mounted) showMessage(context, 'ভয়েস মেসেজ চালানো যায়নি: $e');
    }
  }
  Future<void> refresh() async {
    try {
      final result = await ApiService.get(endpoint);
      messages = (result['messages'] as List?) ?? [];
    } catch (e) {
      if (mounted) showMessage(context, e.toString());
    }
    if (mounted) setState(() => loading = false);
  }
  Future<void> send() async {
    final text = input.text.trim();
    if (text.isEmpty || sending) return;
    setState(() => sending = true);
    try {
      await ApiService.send(endpoint, {'body': text, 'media_type': 'text'});
      input.clear();
      await refresh();
    } catch (e) { if (mounted) showMessage(context, e.toString()); }
    if (mounted) setState(() => sending = false);
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    resizeToAvoidBottomInset: true,
    body: Stack(children: [
      const GlowBackground(),
      SafeArea(child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(8, 8, 18, 12), child: Row(children: [
          IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.arrow_back_ios_new_rounded)),
          CircleAvatar(backgroundColor: const Color(0xFF6650A8),
            child: Icon(widget.publicRoom ? Icons.public : Icons.person, color: Colors.white)),
          const SizedBox(width: 11),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.publicRoom ? 'Public Community' : (widget.peerName ?? 'Personal Chat'),
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            Text(widget.publicRoom ? 'Messages expire after 24 hours' : 'Private conversation',
              style: const TextStyle(fontSize: 10, color: Colors.white54)),
          ])),
          IconButton(onPressed: refresh, icon: const Icon(Icons.refresh_rounded)),
        ])),
        Expanded(child: loading ? const Center(child: CircularProgressIndicator()) :
          messages.isEmpty ? const Center(child: Text('কথা শুরু করো 👋', style: TextStyle(color: Colors.white60))) :
          ListView.builder(reverse: false, padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
            itemCount: messages.length, itemBuilder: (context, index) {
              final m = messages[index] as Map<String, dynamic>;
              final mine = m['sender_id']?.toString() == currentUserId;
              final body = m['body']?.toString() ?? '';
              return Align(alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * .78),
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
                  decoration: BoxDecoration(
                    gradient: mine ? const LinearGradient(colors: [Color(0xFF775ACB), Color(0xFF3B72A5)]) : null,
                    color: mine ? null : const Color(0xAA28243F),
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(19), topRight: const Radius.circular(19),
                      bottomLeft: Radius.circular(mine ? 19 : 5), bottomRight: Radius.circular(mine ? 5 : 19)),
                    border: Border.all(color: Colors.white.withOpacity(.12)),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (widget.publicRoom && !mine) Text(m['display_name']?.toString().isNotEmpty == true
                      ? m['display_name'].toString() : (m['identifier']?.toString() ?? 'Member'),
                      style: const TextStyle(fontSize: 10, color: Color(0xFFD5C5FF), fontWeight: FontWeight.bold)),
                    if (m['media_type']?.toString() == 'voice' &&
                        (m['media_url']?.toString() ?? '').isNotEmpty)
                      Row(mainAxisSize: MainAxisSize.min, children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          onPressed: () => playVoice(m['media_url'].toString()),
                          icon: const Icon(Icons.play_circle_fill_rounded, color: Color(0xFFD6C7FF), size: 30),
                        ),
                        const Text('Voice message', style: TextStyle(color: Colors.white, height: 1.35)),
                      ])
                    else
                      Text(body, style: const TextStyle(color: Colors.white, height: 1.35)),
                  ]),
                ),
              );
            })),
        Padding(padding: const EdgeInsets.fromLTRB(12, 7, 12, 12), child: ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: BackdropFilter(filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: Container(padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(color: const Color(0xCC25213B),
                border: Border.all(color: Colors.white.withOpacity(.15)), borderRadius: BorderRadius.circular(25)),
              child: Row(children: [
                IconButton(
                  onPressed: voiceBusy ? null : toggleVoiceRecording,
                  icon: voiceBusy
                    ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(recording ? Icons.stop_circle_rounded : Icons.mic_rounded,
                        color: recording ? Colors.redAccent : const Color(0xFFC7B5FF)),
                  tooltip: recording ? 'রেকর্ডিং বন্ধ করে পাঠাও' : 'ভয়েস মেসেজ রেকর্ড করো',
                ),
                Expanded(child: TextField(controller: input, minLines: 1, maxLines: 4,
                  decoration: const InputDecoration(hintText: 'Message...', border: InputBorder.none),
                  onSubmitted: (_) => send())),
                IconButton(onPressed: sending ? null : send,
                  icon: sending ? const SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send_rounded, color: Color(0xFFD6C7FF))),
              ]),
            ),
          ),
        )),
      ])),
    ]),
  );
}

class NotificationsTab extends StatelessWidget {
  const NotificationsTab({super.key});
  @override
  Widget build(BuildContext context) => ListView(padding: const EdgeInsets.fromLTRB(20, 25, 20, 110), children: [
    const Text('Notifications', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800)),
    const SizedBox(height: 20),
    const GlassPanel(child: Column(children: [
      Icon(Icons.notifications_none_rounded, size: 42, color: Color(0xFFC7B5FF)),
      SizedBox(height: 12),
      Text('তোমার নোটিফিকেশন এখানে দেখা যাবে।', textAlign: TextAlign.center,
        style: TextStyle(color: Colors.white70)),
    ])),
  ]);
}

class GlassField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final IconData icon;
  final bool obscure;
  final Widget? suffix;
  const GlassField({super.key, required this.controller, required this.hint, required this.icon, this.obscure = false, this.suffix});
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    obscureText: obscure,
    style: const TextStyle(color: Colors.white, fontSize: 14),
    decoration: InputDecoration(
      hintText: hint,
      hintStyle: const TextStyle(color: Colors.white54, fontSize: 13),
      prefixIcon: Icon(icon, color: const Color(0xFFC2B0FF), size: 20),
      suffixIcon: suffix,
      filled: true,
      fillColor: Colors.white.withOpacity(.055),
      contentPadding: const EdgeInsets.symmetric(vertical: 17, horizontal: 14),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: BorderSide(color: Colors.white.withOpacity(.10))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: Color(0xFF9B83F0))),
    ),
  );
}

class GlassPanel extends StatelessWidget {
  final Widget child;
  const GlassPanel({super.key, required this.child});
  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      color: const Color(0xFF211B3B).withOpacity(.72),
      borderRadius: BorderRadius.circular(25),
      border: Border.all(color: Colors.white.withOpacity(.13)),
      boxShadow: [BoxShadow(color: const Color(0xFF8667E8).withOpacity(.12), blurRadius: 30, spreadRadius: 1)],
    ),
    child: child,
  );
}

class GlowBackground extends StatelessWidget {
  const GlowBackground({super.key});
  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: DecoratedBox(decoration: const BoxDecoration(
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xFF17112F), Color(0xFF090817), Color(0xFF101B31)]),
    ), child: Stack(children: [
      Positioned(top: -80, right: -50, child: _orb(220, const Color(0xFF744DCC))),
      Positioned(bottom: -90, left: -65, child: _orb(240, const Color(0xFF176D9C))),
    ])),
  );
  static Widget _orb(double size, Color color) => Container(
    width: size, height: size,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color.withOpacity(.13),
      boxShadow: [BoxShadow(color: color.withOpacity(.22), blurRadius: 85, spreadRadius: 30)]),
  );
}

class AppMark extends StatelessWidget {
  final double size;
  const AppMark({super.key, required this.size});
  @override
  Widget build(BuildContext context) => Container(
    width: size, height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size * .28),
      gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
        colors: [Color(0xFFB9A4FF), Color(0xFF7252D4), Color(0xFF1E9BC4)]),
      border: Border.all(color: Colors.white.withOpacity(.35)),
      boxShadow: [BoxShadow(color: const Color(0xFF8A6AE8).withOpacity(.35), blurRadius: 24, spreadRadius: 1)],
    ),
    child: Center(child: Text('F', style: TextStyle(fontSize: size * .65, fontWeight: FontWeight.w900, color: Colors.white, height: 1))),
  );
}

void showMessage(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message), behavior: SnackBarBehavior.floating));
}
