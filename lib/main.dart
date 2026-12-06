import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const String apiBaseUrl = 'https://ayangloryhub.apps.bot-hosting.cloud';

void main() => runApp(const FairyTailApp());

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
    final response = await http
        .post(
          Uri.parse('$apiBaseUrl$path'),
          headers: {'Content-Type': 'application/json'},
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
    final pending = prefs.getBool('pending_approval') ?? false;
    final identifier = prefs.getString('identifier');
    if (!mounted) return;
    if (pending) {
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const PendingPage()));
    } else if (identifier != null) {
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomePage(identifier: identifier)));
    } else {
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
      if (isRegister) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('pending_approval', true);
        await prefs.setString('identifier', id);
        if (!mounted) return;
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const PendingPage()));
      } else {
        if (result['status'] == 'pending' || result['approved'] == false) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('pending_approval', true);
          await prefs.setString('identifier', id);
          if (!mounted) return;
          Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const PendingPage()));
        } else {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('identifier', id);
          await prefs.setBool('pending_approval', false);
          if (!mounted) return;
          Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomePage(identifier: id)));
        }
      }
    } catch (e) {
      if (mounted) showMessage(context, e is ApiException ? e.message : 'ইন্টারনেট সংযোগ পরীক্ষা করো।');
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

class PendingPage extends StatelessWidget {
  const PendingPage({super.key});
  Future<void> contactAdmin() async {
    // Admin WhatsApp number will be configured after it is provided.
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(children: [
      const GlowBackground(),
      SafeArea(child: Center(child: Padding(
        padding: const EdgeInsets.all(24),
        child: GlassPanel(child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.hourglass_top_rounded, size: 58, color: Color(0xFFC5B3FF)),
          const SizedBox(height: 20),
          const Text('WAIT FOR ADMIN APPROVAL', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900, letterSpacing: 1)),
          const SizedBox(height: 12),
          const Text('তোমার অ্যাকাউন্ট তৈরি হয়েছে। Admin অনুমোদন দিলে তুমি Login করতে পারবে।',
            textAlign: TextAlign.center, style: TextStyle(color: Color(0xFFC4C0D8), height: 1.6)),
          const SizedBox(height: 22),
          OutlinedButton.icon(
            onPressed: () => showMessage(context, 'Admin-এর WhatsApp নম্বর সেট করা হলে এই বাটন চালু হবে।'),
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('CONTACT ADMIN'),
            style: OutlinedButton.styleFrom(foregroundColor: Colors.white, side: const BorderSide(color: Color(0xFF9A83E8)),
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14)),
          ),
          const SizedBox(height: 10),
          TextButton(onPressed: () async {
            final prefs = await SharedPreferences.getInstance();
            await prefs.remove('pending_approval');
            await prefs.remove('identifier');
            if (context.mounted) Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AuthPage()), (_) => false);
          }, child: const Text('Back to Login')),
        ])),
      ))),
    ]),
  );
}

class HomePage extends StatelessWidget {
  final String identifier;
  const HomePage({super.key, required this.identifier});
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(children: [
      const GlowBackground(),
      SafeArea(child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const AppMark(size: 48),
            const SizedBox(width: 12),
            const Expanded(child: Text('FAIRY TAIL', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 2))),
            IconButton(onPressed: () async {
              final prefs = await SharedPreferences.getInstance();
              await prefs.clear();
              if (context.mounted) Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const AuthPage()), (_) => false);
            }, icon: const Icon(Icons.logout_rounded)),
          ]),
          const SizedBox(height: 28),
          Text('Welcome, $identifier', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('তোমার কমিউনিটি স্পেস প্রস্তুত হচ্ছে।', style: TextStyle(color: Color(0xFFB8B3D0))),
          const SizedBox(height: 24),
          GlassPanel(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
            Icon(Icons.forum_outlined, size: 32, color: Color(0xFFC5B3FF)),
            SizedBox(height: 12),
            Text('Chats', style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
            SizedBox(height: 6),
            Text('Public Chat ও Personal Chat পরের ধাপে সার্ভারের সাথে যুক্ত হবে।',
              style: TextStyle(color: Color(0xFFB8B3D0), height: 1.5)),
          ])),
          const SizedBox(height: 14),
          GlassPanel(child: Row(children: const [
            Icon(Icons.notifications_none_rounded, color: Color(0xFFC5B3FF), size: 28),
            SizedBox(width: 12),
            Expanded(child: Text('Notifications', style: TextStyle(fontWeight: FontWeight.bold))),
            Text('Coming soon', style: TextStyle(color: Colors.white38, fontSize: 12)),
          ])),
          const Spacer(),
          const Center(child: Text('FAIRY TAIL • USER APP v1.0', style: TextStyle(color: Colors.white30, fontSize: 10, letterSpacing: 1.2))),
        ]),
      )),
    ]),
  );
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
