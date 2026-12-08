import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'api.dart';
import 'sound_service.dart';

Color alpha(Color c, double o) => c.withAlpha((o.clamp(0.0, 1.0) * 255).round());

class AppColors {
  static const bgTop = Color(0xFF060A1C);
  static const bgBottom = Color(0xFF0A1432);
  static const mint = Color(0xFF34E0A1);
  static const blue = Color(0xFF5B8CFF);
  static const violet = Color(0xFF9B6BFF);
  static const pink = Color(0xFFFF6FB5);
  static const muted = Color(0xFFB4BCDA);
  static const danger = Color(0xFFFF5C7A);
}

/// Animated "liquid" colour blobs that sit behind the whole app.
class LiquidBackground extends StatefulWidget {
  const LiquidBackground({super.key});
  @override
  State<LiquidBackground> createState() => _LiquidBackgroundState();
}

class _LiquidBackgroundState extends State<LiquidBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(seconds: 24))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _orb(double size, Color color, double x, double y) {
    return Positioned(
      left: x - size / 2,
      top: y - size / 2,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [alpha(color, .55), alpha(color, .18), alpha(color, 0)], stops: const [0, .55, 1]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = box.maxHeight;
      return RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = _c.value * 2 * math.pi;
            return DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [AppColors.bgTop, AppColors.bgBottom]),
              ),
              child: Stack(children: [
                _orb(w * 1.0, AppColors.violet, w * (.25 + .12 * math.sin(t)), h * (.12 + .05 * math.cos(t))),
                _orb(w * 1.1, AppColors.blue, w * (.85 + .10 * math.cos(t * 1.0)), h * (.45 + .07 * math.sin(t))),
                _orb(w * .95, AppColors.mint, w * (.15 + .10 * math.sin(t + 2)), h * (.82 + .05 * math.cos(t + 1))),
                _orb(w * .7, AppColors.pink, w * (.9 + .06 * math.sin(t + 4)), h * (.95 + .03 * math.cos(t))),
              ]),
            );
          },
        ),
      );
    });
  }
}

/// The core liquid-glass surface: blur + translucent gradient + bright edge.
class Glass extends StatelessWidget {
  final Widget? child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? tint;
  final double strength;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const Glass({
    super.key,
    this.child,
    this.radius = 24,
    this.padding,
    this.blur = 22,
    this.tint,
    this.strength = 1,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final base = tint ?? Colors.white;
    Widget surface = ClipRRect(
      borderRadius: r,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: r,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [alpha(base, .20 * strength), alpha(base, .06 * strength), alpha(base, .10 * strength)],
              stops: const [0, .55, 1],
            ),
            border: Border.all(color: alpha(Colors.white, .22), width: 1),
            boxShadow: [BoxShadow(color: alpha(Colors.black, .18), blurRadius: 24, offset: const Offset(0, 10))],
          ),
          child: child,
        ),
      ),
    );
    if (onTap != null || onLongPress != null) {
      surface = GestureDetector(behavior: HitTestBehavior.opaque, onTap: onTap == null ? null : () { SoundService.playClick(); onTap!(); }, onLongPress: onLongPress, child: surface);
    }
    return surface;
  }
}

class GlassIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final Color? color;
  final Color? tint;
  final String? tooltip;
  const GlassIconButton({super.key, required this.icon, this.onTap, this.size = 44, this.color, this.tint, this.tooltip});

  @override
  Widget build(BuildContext context) {
    final w = SizedBox(
      width: size,
      height: size,
      child: Glass(
        radius: size / 2,
        blur: 16,
        tint: tint,
        onTap: onTap,
        child: Center(child: Icon(icon, size: size * .5, color: color ?? Colors.white)),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

/// Primary glossy button.
class GlassButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;
  const GlassButton({super.key, required this.label, this.onPressed, this.busy = false, this.icon});

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null && !busy;
    return GestureDetector(
      onTap: enabled ? () { SoundService.playClick(); onPressed!(); } : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: enabled ? 1 : .6,
        child: Container(
          height: 54,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(colors: [AppColors.mint, AppColors.blue]),
            boxShadow: [BoxShadow(color: alpha(AppColors.mint, .35), blurRadius: 24, offset: const Offset(0, 8))],
            border: Border.all(color: alpha(Colors.white, .45), width: 1),
          ),
          child: Stack(children: [
            // gloss highlight on the upper half
            Positioned(
              left: 2,
              right: 2,
              top: 2,
              height: 24,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [alpha(Colors.white, .38), alpha(Colors.white, 0)]),
                ),
              ),
            ),
            Center(
              child: busy
                  ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white))
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      if (icon != null) ...[Icon(icon, color: const Color(0xFF05122B), size: 20), const SizedBox(width: 8)],
                      Text(label,
                          style: const TextStyle(
                              color: Color(0xFF05122B), fontWeight: FontWeight.w800, fontSize: 15, letterSpacing: .6)),
                    ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class GlassField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final IconData? icon;
  final bool obscure;
  final Widget? suffix;
  final TextInputType? keyboard;
  final int maxLines;
  const GlassField({
    super.key,
    required this.controller,
    required this.hint,
    this.icon,
    this.obscure = false,
    this.suffix,
    this.keyboard,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    return Glass(
      radius: 18,
      blur: 14,
      strength: .8,
      child: TextField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboard,
        maxLines: obscure ? 1 : maxLines,
        style: const TextStyle(color: Colors.white, fontSize: 15),
        cursorColor: AppColors.mint,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: alpha(Colors.white, .5), fontSize: 14),
          prefixIcon: icon == null ? null : Icon(icon, color: AppColors.mint, size: 20),
          suffixIcon: suffix,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
        ),
      ),
    );
  }
}

class Avatar extends StatelessWidget {
  final String url;
  final String name;
  final double radius;
  final bool online;
  final bool group;
  const Avatar({super.key, this.url = '', this.name = '', this.radius = 26, this.online = false, this.group = false});

  @override
  Widget build(BuildContext context) {
    final initial = name.trim().isEmpty ? '?' : String.fromCharCode(name.trim().runes.first).toUpperCase();
    Widget inner;
    if (url.isNotEmpty) {
      inner = ClipOval(
        child: Image.network(
          Api.mediaUrl(url),
          width: radius * 2,
          height: radius * 2,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => _fallback(initial),
        ),
      );
    } else {
      inner = _fallback(initial);
    }
    return SizedBox(
      width: radius * 2,
      height: radius * 2,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: alpha(Colors.white, .35), width: 1.2)),
          child: inner,
        ),
        if (online)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: radius * .56,
              height: radius * .56,
              decoration: BoxDecoration(
                color: AppColors.mint,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.bgBottom, width: 2),
              ),
            ),
          ),
      ]),
    );
  }

  Widget _fallback(String initial) => Container(
        width: radius * 2,
        height: radius * 2,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: group ? [AppColors.mint, AppColors.blue] : [AppColors.violet, AppColors.blue]),
        ),
        child: Center(
          child: group
              ? Icon(Icons.groups_rounded, color: Colors.white, size: radius * 1.1)
              : Text(initial, style: TextStyle(fontSize: radius * .85, fontWeight: FontWeight.w800, color: Colors.white)),
        ),
      );
}

class AppMark extends StatelessWidget {
  final double size;
  const AppMark({super.key, required this.size});
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(size * .3),
          gradient: const LinearGradient(
              begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [AppColors.mint, AppColors.blue, AppColors.violet]),
          border: Border.all(color: alpha(Colors.white, .5)),
          boxShadow: [BoxShadow(color: alpha(AppColors.blue, .45), blurRadius: 30)],
        ),
        child: Center(
          child: Text('F',
              style: TextStyle(fontSize: size * .62, fontWeight: FontWeight.w900, color: Colors.white, height: 1)),
        ),
      );
}

class UnreadBadge extends StatelessWidget {
  final int count;
  const UnreadBadge(this.count, {super.key});
  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: AppColors.mint,
        borderRadius: BorderRadius.circular(11),
        boxShadow: [BoxShadow(color: alpha(AppColors.mint, .5), blurRadius: 10)],
      ),
      child: Center(
        child: Text(count > 99 ? '99+' : '$count',
            style: const TextStyle(color: Color(0xFF05122B), fontSize: 11, fontWeight: FontWeight.w800)),
      ),
    );
  }
}
