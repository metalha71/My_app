import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'api.dart';
import 'glass.dart';
import 'home.dart';
import 'push.dart';
import 'util.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }
  await Session.load();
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
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.transparent,
        canvasColor: Colors.transparent,
        colorScheme: ColorScheme.fromSeed(seedColor: AppColors.mint, brightness: Brightness.dark),
      ),
      // One shared animated background for every screen.
      builder: (context, child) => Stack(children: [
        const Positioned.fill(child: LiquidBackground()),
        if (child != null) Positioned.fill(child: child),
      ]),
      home: Session.loggedIn ? const HomePage() : const AuthPage(),
    );
  }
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
  bool inviteRequired = false;
  final identifier = TextEditingController();
  final password = TextEditingController();
  final confirm = TextEditingController();
  final displayName = TextEditingController();
  final invite = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadInfo();
  }

  Future<void> _loadInfo() async {
    try {
      final info = await Api.get('/api/app-info');
      if (mounted) setState(() => inviteRequired = info['invite_required'] == true);
    } catch (_) {}
  }

  @override
  void dispose() {
    identifier.dispose();
    password.dispose();
    confirm.dispose();
    displayName.dispose();
    invite.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    final id = identifier.text.trim();
    final pass = password.text;
    if (id.isEmpty || pass.isEmpty || (isRegister && confirm.text.isEmpty)) {
      toast(context, 'সব ঘর পূরণ করো।');
      return;
    }
    if (isRegister && pass != confirm.text) {
      toast(context, 'দুইটি পাসওয়ার্ড এক হয়নি।');
      return;
    }
    if (pass.length < 8) {
      toast(context, 'পাসওয়ার্ড কমপক্ষে ৮ অক্ষরের দাও।');
      return;
    }
    setState(() => busy = true);
    try {
      final body = <String, dynamic>{'identifier': id, 'password': pass};
      if (isRegister) {
        body['display_name'] = displayName.text.trim();
        body['invite_code'] = invite.text.trim();
      }
      final result = await Api.post(isRegister ? '/api/register' : '/api/login', body);
      final token = result['access_token']?.toString() ?? '';
      if (token.isEmpty) throw ApiException('সার্ভার Login Token দেয়নি।');
      await Session.save(token, asInt(result['user_id']), result['identifier']?.toString() ?? id);
      if (!mounted) return;
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const HomePage()), (_) => false);
    } catch (e) {
      if (mounted) toast(context, e is ApiException ? e.message : 'Login ব্যর্থ হয়েছে।');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Column(children: [
                const AppMark(size: 96),
                const SizedBox(height: 18),
                const Text('FAIRY TAIL',
                    style: TextStyle(fontSize: 31, fontWeight: FontWeight.w900, letterSpacing: 4, color: Colors.white)),
                const SizedBox(height: 6),
                Text(isRegister ? 'গিল্ডে যোগ দাও' : 'গিল্ডে ফিরে এসো',
                    style: const TextStyle(color: AppColors.muted, fontSize: 14)),
                const SizedBox(height: 28),
                Glass(
                  radius: 32,
                  blur: 26,
                  padding: const EdgeInsets.all(22),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(isRegister ? 'CREATE ACCOUNT' : 'WELCOME BACK',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            fontSize: 12, letterSpacing: 3, fontWeight: FontWeight.w800, color: AppColors.mint)),
                    const SizedBox(height: 20),
                    if (isRegister) ...[
                      GlassField(controller: displayName, hint: 'তোমার নাম (গিল্ডে যে নামে চেনো)', icon: Icons.badge_outlined),
                      const SizedBox(height: 12),
                    ],
                    GlassField(controller: identifier, hint: 'Username or Email', icon: Icons.person_outline_rounded),
                    const SizedBox(height: 12),
                    GlassField(
                      controller: password,
                      hint: 'Password',
                      icon: Icons.lock_outline_rounded,
                      obscure: hidePassword,
                      suffix: IconButton(
                        onPressed: () => setState(() => hidePassword = !hidePassword),
                        icon: Icon(hidePassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                            color: Colors.white54, size: 20),
                      ),
                    ),
                    if (isRegister) ...[
                      const SizedBox(height: 12),
                      GlassField(controller: confirm, hint: 'Confirm password', icon: Icons.verified_user_outlined, obscure: true),
                      if (inviteRequired) ...[
                        const SizedBox(height: 12),
                        GlassField(controller: invite, hint: 'গিল্ডের Invite Code', icon: Icons.key_rounded),
                      ],
                    ],
                    const SizedBox(height: 22),
                    GlassButton(label: isRegister ? 'CREATE ACCOUNT' : 'LOGIN', onPressed: submit, busy: busy),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: busy ? null : () => setState(() => isRegister = !isRegister),
                      child: Text(isRegister ? 'আগে থেকেই অ্যাকাউন্ট আছে? Login' : 'নতুন এখানে? Create Account',
                          style: const TextStyle(color: AppColors.muted)),
                    ),
                  ]),
                ),
                const SizedBox(height: 18),
                const Text('PRIVATE GUILD • FRIENDS ONLY',
                    style: TextStyle(fontSize: 10, letterSpacing: 2, color: Colors.white38)),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
