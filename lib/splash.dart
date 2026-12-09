import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'glass.dart';
import 'home.dart';
import 'main.dart';

/// Opening animation: a paper plane sweeps across, then the logo appears.
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});
  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 2700));

  @override
  void initState() {
    super.initState();
    _c.forward().whenComplete(_next);
  }

  bool _navigating = false;

  int _compareVersions(String a, String b) {
    List<int> parts(String value) => value
        .split('+')
        .first
        .split('-')
        .first
        .split('.')
        .map((part) => int.tryParse(part) ?? 0)
        .toList();
    final left = parts(a);
    final right = parts(b);
    final length = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final x = i < left.length ? left[i] : 0;
      final y = i < right.length ? right[i] : 0;
      if (x != y) return x.compareTo(y);
    }
    return 0;
  }

  Future<void> _next() async {
    if (!mounted || _navigating) return;
    _navigating = true;
    await _showUpdateIfNeeded();
    if (!mounted) return;
    final Widget target = Session.loggedIn ? const HomePage() : const AuthPage();
    Navigator.of(context).pushReplacement(PageRouteBuilder(
      transitionDuration: const Duration(milliseconds: 450),
      pageBuilder: (_, __, ___) => target,
      transitionsBuilder: (_, anim, __, child) => FadeTransition(opacity: anim, child: child),
    ));
  }

  Future<void> _showUpdateIfNeeded() async {
    try {
      final info = await Api.get('/api/app-info');
      if (info['download_available'] != true) return;
      final latest = (info['version'] ?? '').toString().trim();
      if (latest.isEmpty) return;
      final installed = (await PackageInfo.fromPlatform()).version;
      if (_compareVersions(latest, installed) <= 0 || !mounted) return;

      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (dialogContext) {
          final p = Pal.of(context);
          return AlertDialog(
            backgroundColor: p.sheet,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: alpha(p.accent, .45)),
            ),
            title: Text(
              'NEW VERSION AVAILABLE',
              textAlign: TextAlign.center,
              style: TextStyle(color: p.text, fontWeight: FontWeight.w800, fontSize: 19),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.system_update_rounded, size: 48, color: p.accent),
                const SizedBox(height: 12),
                Text(
                  'নতুন ভার্সন $latest পাওয়া গেছে।',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.text, fontWeight: FontWeight.w600),
                ),
                if ((info['message'] ?? '').toString().trim().isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    info['message'].toString(),
                    textAlign: TextAlign.center,
                    style: TextStyle(color: p.muted, fontSize: 13),
                  ),
                ],
              ],
            ),
            actionsAlignment: MainAxisAlignment.center,
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('পরে করব', style: TextStyle(color: p.muted)),
              ),
              FilledButton.icon(
                onPressed: () async {
                  final uri = Uri.parse(apiBaseUrl);
                  final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
                  if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                  if (!opened && mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('ওয়েবসাইট খোলা যায়নি। আবার চেষ্টা করো।')),
                    );
                  }
                },
                icon: const Icon(Icons.download_rounded),
                label: const Text('DOWNLOAD UPDATE'),
              ),
            ],
          );
        },
      );
    } catch (e) {
      debugPrint('App update check failed: $e');
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Scaffold(
      body: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          final logoT = Curves.easeOutBack.transform(((t - .42) / .38).clamp(0.0, 1.0));
          final textT = Curves.easeOut.transform(((t - .62) / .3).clamp(0.0, 1.0));
          return Stack(children: [
            Positioned.fill(child: CustomPaint(painter: _PlanePainter(t, p.accent, p.accent2, p.dark))),
            Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Opacity(
                  opacity: logoT.clamp(0.0, 1.0),
                  child: Transform.scale(scale: .6 + .4 * logoT, child: const AppMark(size: 104)),
                ),
                const SizedBox(height: 22),
                Opacity(
                  opacity: textT,
                  child: Transform.translate(
                    offset: Offset(0, 10 * (1 - textT)),
                    child: Column(children: [
                      Text('FAIRY TAIL', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, letterSpacing: 5, color: p.text)),
                      const SizedBox(height: 6),
                      Text('Private guild messenger', style: TextStyle(fontSize: 13, letterSpacing: 1.2, color: p.muted)),
                    ]),
                  ),
                ),
              ]),
            ),
          ]);
        },
      ),
    );
  }
}

class _PlanePainter extends CustomPainter {
  final double t;
  final Color c1;
  final Color c2;
  final bool dark;
  _PlanePainter(this.t, this.c1, this.c2, this.dark);

  Offset _pt(Size s, double u) {
    // cubic bezier from bottom-left, looping up and across to the top-right
    final p0 = Offset(-s.width * .12, s.height * .72);
    final p1 = Offset(s.width * .30, s.height * .98);
    final p2 = Offset(s.width * .55, s.height * .05);
    final p3 = Offset(s.width * 1.15, s.height * .22);
    final v = 1 - u;
    return p0 * (v * v * v) + p1 * (3 * v * v * u) + p2 * (3 * v * u * u) + p3 * (u * u * u);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final head = (t / .62).clamp(0.0, 1.0);
    final eased = Curves.easeInOutCubic.transform(head);
    if (head <= 0 || head >= 1) {
      if (head >= 1) return;
    }
    // trail
    const steps = 46;
    final trailLen = .30;
    Offset? prev;
    for (int i = 0; i <= steps; i++) {
      final u = (eased - trailLen * (1 - i / steps)).clamp(0.0, 1.0);
      final pt = _pt(size, u);
      if (prev != null) {
        final f = i / steps;
        final paint = Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 1 + 3.2 * f
          ..color = alpha(Color.lerp(c2, c1, f)!, .55 * f * (1 - math.pow(head, 6).toDouble()));
        canvas.drawLine(prev, pt, paint);
      }
      prev = pt;
    }
    // plane
    final pos = _pt(size, eased);
    final ahead = _pt(size, (eased + .01).clamp(0.0, 1.0));
    final angle = math.atan2(ahead.dy - pos.dy, ahead.dx - pos.dx);
    final fade = (1 - math.pow(head, 8).toDouble()).clamp(0.0, 1.0);
    canvas.save();
    canvas.translate(pos.dx, pos.dy);
    canvas.rotate(angle);
    final s = 22.0;
    final body = Path()
      ..moveTo(s * 1.1, 0)
      ..lineTo(-s * .9, -s * .62)
      ..lineTo(-s * .45, 0)
      ..lineTo(-s * .9, s * .62)
      ..close();
    canvas.drawShadow(body, alpha(Colors.black, .5), 6, false);
    canvas.drawPath(body, Paint()..color = alpha(dark ? Colors.white : c1, .96 * fade));
    final fold = Path()
      ..moveTo(s * 1.1, 0)
      ..lineTo(-s * .45, 0)
      ..lineTo(-s * .9, s * .62)
      ..close();
    canvas.drawPath(fold, Paint()..color = alpha(c1, .55 * fade));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PlanePainter old) => old.t != t || old.c1 != c1 || old.dark != dark;
}
