import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'api.dart';
import 'call_page.dart';
import 'glass.dart';
import 'home.dart';
import 'local_store.dart';
import 'native.dart';
import 'push.dart';
import 'splash.dart';
import 'update_gate.dart';
import 'util.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  try {
    await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }
  await Session.load();
  final controller = await ThemeController.load();
  Native.init();
  runApp(ThemeScope(controller: controller, child: const FairyTailApp()));
}

class FairyTailApp extends StatefulWidget {
  const FairyTailApp({super.key});
  @override
  State<FairyTailApp> createState() => _FairyTailAppState();
}

class _FairyTailAppState extends State<FairyTailApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    ThemeController.instance?.refresh();
  }

  bool _callScreenWasOpen = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _callScreenWasOpen = CallSession.I.fullscreenOpen;
      LocalStore.flush();
      LocalStore.backupNow();
    } else if (state == AppLifecycleState.resumed) {
      UpdateChecker.check();
      // coming back (e.g. from the call notification) while a call is running: show the call screen again
      if (_callScreenWasOpen && CallSession.I.active && !CallSession.I.fullscreenOpen) openCallScreen();
      _callScreenWasOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final ctrl = ThemeScope.of(context);
    final brightness = p.dark ? Brightness.dark : Brightness.light;
    return MaterialApp(
      title: 'FAIRY TAIL',
      navigatorKey: appNavKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: brightness,
        useMaterial3: true,
        scaffoldBackgroundColor: Colors.transparent,
        canvasColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        colorScheme: ColorScheme.fromSeed(seedColor: p.accent, brightness: brightness),
        // no system click sounds from stock widgets
        listTileTheme: const ListTileThemeData(enableFeedback: false),
        iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(enableFeedback: false)),
        textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(enableFeedback: false)),
        elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(enableFeedback: false)),
        textSelectionTheme: TextSelectionThemeData(cursorColor: p.accent, selectionHandleColor: p.accent),
      ),
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: TextScaler.linear(ctrl.textScale)),
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
              statusBarIconBrightness: p.dark ? Brightness.light : Brightness.dark,
              systemNavigationBarIconBrightness: p.dark ? Brightness.light : Brightness.dark,
            ),
            child: DefaultTextStyle.merge(
              style: TextStyle(color: p.text),
              child: Stack(children: [
                const Positioned.fill(child: LiquidBackground()),
                if (child != null) Positioned.fill(child: child),
                const MiniCallOverlay(),
                const UpdateOverlay(),
              ]),
            ),
          ),
        );
      },
      home: const SplashPage(),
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
      // fresh install: bring the old chats back from the saved copy
      LocalStore.reset();
      final restored = await LocalStore.restoreIfEmpty();
      if (!mounted) return;
      if (restored > 0) toast(context, 'আগের চ্যাট হিস্টোরি ফিরে এসেছে।');
      Navigator.pushAndRemoveUntil(context, MaterialPageRoute(builder: (_) => const HomePage()), (_) => false);
    } catch (e) {
      if (mounted) toast(context, e is ApiException ? e.message : 'Login ব্যর্থ হয়েছে।');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(22),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(children: [
                const AppMark(size: 84),
                const SizedBox(height: 18),
                Text('FAIRY TAIL', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: 4, color: p.text)),
                const SizedBox(height: 6),
                Text(isRegister ? 'নতুন অ্যাকাউন্ট খোলো' : 'আবার স্বাগতম', style: TextStyle(color: p.muted, fontSize: 14.5)),
                const SizedBox(height: 26),
                Glass(
                  radius: 28,
                  blur: 28,
                  padding: const EdgeInsets.all(20),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    if (isRegister) ...[
                      GlassField(controller: displayName, hint: 'তোমার নাম', icon: Icons.badge_outlined),
                      const SizedBox(height: 12),
                    ],
                    GlassField(controller: identifier, hint: 'Username বা Email', icon: Icons.person_outline_rounded),
                    const SizedBox(height: 12),
                    GlassField(
                      controller: password,
                      hint: 'Password',
                      icon: Icons.lock_outline_rounded,
                      obscure: hidePassword,
                      suffix: IconBtn(
                        icon: hidePassword ? Icons.visibility_off_rounded : Icons.visibility_rounded,
                        plain: true,
                        size: 40,
                        color: p.muted,
                        onTap: () => setState(() => hidePassword = !hidePassword),
                      ),
                    ),
                    if (isRegister) ...[
                      const SizedBox(height: 12),
                      GlassField(controller: confirm, hint: 'Password আবার দাও', icon: Icons.verified_user_outlined, obscure: true),
                      if (inviteRequired) ...[
                        const SizedBox(height: 12),
                        GlassField(controller: invite, hint: 'Invite Code', icon: Icons.key_rounded),
                      ],
                    ],
                    const SizedBox(height: 20),
                    PrimaryButton(label: isRegister ? 'অ্যাকাউন্ট খোলো' : 'Login', onPressed: submit, busy: busy),
                    const SizedBox(height: 6),
                    Pressable(
                      onTap: busy ? null : () => setState(() => isRegister = !isRegister),
                      minSize: 44,
                      child: Text(isRegister ? 'আগে থেকেই অ্যাকাউন্ট আছে? Login' : 'নতুন এখানে? অ্যাকাউন্ট খোলো', style: TextStyle(color: p.accent, fontWeight: FontWeight.w600)),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
