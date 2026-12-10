import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'glass.dart';
import 'util.dart';

/// Asks the server for the newest version; older builds are blocked by [UpdateOverlay].
class UpdateChecker {
  static Future<void> check() async {
    try {
      final info = await Api.get('/api/app-info');
      final latest = (info['version'] ?? '').toString();
      final available = info['download_available'] == true;
      // Always reconcile the overlay with the server response. This clears stale
      // update walls after the installed build reaches the published version.
      if (available && latest.isNotEmpty && compareVersions(appVersion, latest) < 0) {
        UpdateState.required.value = latest;
      } else {
        UpdateState.required.value = null;
      }
    } catch (_) {}
  }
}

/// Full-screen "update available" wall shown over everything.
class UpdateOverlay extends StatelessWidget {
  const UpdateOverlay({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: UpdateState.required,
      builder: (context, latest, _) {
        if (latest == null) return const SizedBox.shrink();
        final p = Pal.of(context);
        return Positioned.fill(
          child: Material(
            color: alpha(p.bgBottom, .92),
            child: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Glass(
                    radius: 30,
                    blur: 30,
                    padding: const EdgeInsets.all(26),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const AppMark(size: 72),
                      const SizedBox(height: 18),
                      Text('আপডেট এভেইলেবল', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: p.text)),
                      const SizedBox(height: 10),
                      Text(
                        'অ্যাপের নতুন ভার্সন ${latest == 'new' ? '' : '($latest) '}এসেছে।\nএই ভার্সন আর কাজ করবে না, নতুনটা ডাউনলোড করে ইনস্টল করো।\nতোমার চ্যাট হিস্টোরি নতুন অ্যাপে ফিরে আসবে।',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: p.muted, height: 1.5, fontSize: 14.5),
                      ),
                      const SizedBox(height: 22),
                      PrimaryButton(
                        label: 'নতুন ভার্সন ডাউনলোড করো',
                        icon: Icons.download_rounded,
                        onPressed: () async {
                          try {
                            await launchUrl(Uri.parse('$apiBaseUrl/download'), mode: LaunchMode.externalApplication);
                          } catch (_) {}
                        },
                      ),
                      const SizedBox(height: 6),
                      Pressable(
                        minSize: 44,
                        onTap: () async {
                          UpdateState.required.value = null;
                          await UpdateChecker.check();
                        },
                        child: Text('আবার চেক করো', style: TextStyle(color: p.accent, fontWeight: FontWeight.w600)),
                      ),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
