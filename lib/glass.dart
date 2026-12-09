import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'api.dart';
import 'theme.dart';

export 'theme.dart';

/// Slowly drifting colour fields that the glass refracts. Colours follow the chosen theme.
class LiquidBackground extends StatefulWidget {
  const LiquidBackground({super.key});
  @override
  State<LiquidBackground> createState() => _LiquidBackgroundState();
}

class _LiquidBackgroundState extends State<LiquidBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 40))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _orb(double size, Color color, double x, double y, double o) {
    return Positioned(
      left: x - size / 2,
      top: y - size / 2,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [alpha(color, o), alpha(color, o * .35), alpha(color, 0)], stops: const [0, .55, 1]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = box.maxHeight;
      return RepaintBoundary(
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, _) {
            final t = _c.value * 2 * math.pi;
            final o = p.orbStrength;
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [p.bgTop, p.bgBottom]),
              ),
              child: Stack(children: [
                _orb(w * 1.05, p.pack.orbA, w * (.18 + .10 * math.sin(t)), h * (.10 + .05 * math.cos(t)), o),
                _orb(w * 1.15, p.pack.orbB, w * (.90 + .08 * math.cos(t)), h * (.42 + .06 * math.sin(t)), o),
                _orb(w * 1.00, p.pack.orbC, w * (.12 + .08 * math.sin(t + 2)), h * (.86 + .04 * math.cos(t + 1)), o * .9),
              ]),
            );
          },
        ),
      );
    });
  }
}

class _EdgePainter extends CustomPainter {
  final double radius;
  final bool dark;
  _EdgePainter(this.radius, this.dark);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rr = RRect.fromRectAndRadius(rect.deflate(.6), Radius.circular(radius));
    // specular rim: bright where light hits (top-left), faint opposite, soft return bottom-right
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: dark
            ? [alpha(Colors.white, .75), alpha(Colors.white, .08), alpha(Colors.white, .05), alpha(Colors.white, .34)]
            : [alpha(Colors.white, 1), alpha(Colors.white, .55), alpha(Colors.white, .5), alpha(Colors.white, .95)],
        stops: const [0, .35, .65, 1],
      ).createShader(rect);
    canvas.drawRRect(rr, rim);
    if (!dark) {
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .7
        ..color = alpha(const Color(0xFF1B2A4A), .10);
      canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(.2), Radius.circular(radius)), edge);
    }
    // inner top glow
    final inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.center,
        colors: [alpha(Colors.white, dark ? .22 : .7), alpha(Colors.white, 0)],
      ).createShader(rect);
    canvas.drawRRect(RRect.fromRectAndRadius(rect.deflate(2), Radius.circular(math.max(0, radius - 2))), inner);
  }

  @override
  bool shouldRepaint(covariant _EdgePainter old) => old.radius != radius || old.dark != dark;
}

/// Tap target with iOS-style press feedback. Always hit-testable over its whole area.
class Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;
  final double minSize;
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress, this.scale = .965, this.minSize = 0});

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool down = false;

  @override
  Widget build(BuildContext context) {
    Widget c = widget.child;
    if (widget.minSize > 0) {
      c = ConstrainedBox(constraints: BoxConstraints(minWidth: widget.minSize, minHeight: widget.minSize), child: Center(child: c));
    }
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => setState(() => down = true) : null,
      onTapUp: enabled ? (_) => setState(() => down = false) : null,
      onTapCancel: enabled ? () => setState(() => down = false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(scale: down ? widget.scale : 1, duration: const Duration(milliseconds: 90), child: c),
    );
  }
}

/// Liquid-glass surface: blur, very light fill, specular edge.
class Glass extends StatelessWidget {
  final Widget? child;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? tint;
  final double strength;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool shadow;

  const Glass({
    super.key,
    this.child,
    this.radius = 22,
    this.padding,
    this.blur = 22,
    this.tint,
    this.strength = 1,
    this.onTap,
    this.onLongPress,
    this.shadow = true,
  });

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final r = BorderRadius.circular(radius);
    final a = tint != null ? alpha(tint!, p.dark ? .22 * strength : .30 * strength) : alpha(p.glassA, (p.glassA.a * strength).clamp(0.0, 1.0));
    final b = tint != null ? alpha(tint!, p.dark ? .08 * strength : .12 * strength) : alpha(p.glassB, (p.glassB.a * strength).clamp(0.0, 1.0));
    Widget surface = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: r,
        boxShadow: shadow
            ? [BoxShadow(color: p.dark ? const Color(0x4D000000) : const Color(0x1A1E2A44), blurRadius: 26, offset: const Offset(0, 10))]
            : null,
      ),
      child: ClipRRect(
        borderRadius: r,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
          child: CustomPaint(
            foregroundPainter: _EdgePainter(radius, p.dark),
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                borderRadius: r,
                gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [a, b]),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
    if (onTap != null || onLongPress != null) {
      surface = Pressable(onTap: onTap, onLongPress: onLongPress, scale: .985, child: surface);
    }
    return surface;
  }
}

/// Circular glass button, 48dp minimum hit area.
class IconBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final double size;
  final Color? color;
  final Color? tint;
  final bool plain;
  const IconBtn({super.key, required this.icon, this.onTap, this.size = 42, this.color, this.tint, this.plain = false});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final ic = Icon(icon, size: size * .5, color: color ?? p.text);
    return Pressable(
      onTap: onTap,
      minSize: 48,
      child: plain
          ? SizedBox(width: size, height: size, child: Center(child: ic))
          : SizedBox(
              width: size,
              height: size,
              child: Glass(radius: size / 2, blur: 16, tint: tint, shadow: false, child: Center(child: ic)),
            ),
    );
  }
}

class PrimaryButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final IconData? icon;
  final bool danger;
  final bool compact;
  const PrimaryButton({super.key, required this.label, this.onPressed, this.busy = false, this.icon, this.danger = false, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final enabled = onPressed != null && !busy;
    final c1 = danger ? p.danger : p.accent;
    final c2 = danger ? const Color(0xFFD7263D) : p.accent2;
    return Pressable(
      onTap: enabled ? onPressed : null,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 160),
        opacity: enabled || busy ? 1 : .55,
        child: Container(
          height: compact ? 40 : 52,
          padding: EdgeInsets.symmetric(horizontal: compact ? 18 : 24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(compact ? 20 : 18),
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [c1, c2]),
            border: Border.all(color: alpha(Colors.white, .35), width: 1),
            boxShadow: [BoxShadow(color: alpha(c1, .35), blurRadius: 18, offset: const Offset(0, 6))],
          ),
          child: Center(
            child: busy
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    if (icon != null) ...[Icon(icon, color: Colors.white, size: 19), const SizedBox(width: 8)],
                    Text(label, style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: compact ? 13.5 : 15.5)),
                  ]),
          ),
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
  final ValueChanged<String>? onChanged;
  const GlassField({super.key, required this.controller, required this.hint, this.icon, this.obscure = false, this.suffix, this.keyboard, this.maxLines = 1, this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Glass(
      radius: 16,
      blur: 16,
      strength: p.dark ? .9 : 1,
      shadow: false,
      child: TextField(
        controller: controller,
        obscureText: obscure,
        keyboardType: keyboard,
        maxLines: obscure ? 1 : maxLines,
        onChanged: onChanged,
        style: TextStyle(color: p.text, fontSize: 15.5),
        cursorColor: p.accent,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: p.faint, fontSize: 15),
          prefixIcon: icon == null ? null : Icon(icon, color: p.muted, size: 20),
          suffixIcon: suffix,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 15, horizontal: 16),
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
    final p = Pal.of(context);
    final initial = name.trim().isEmpty ? '?' : String.fromCharCode(name.trim().runes.first).toUpperCase();
    Widget inner;
    if (url.isNotEmpty) {
      inner = ClipOval(
        child: Image.network(Api.mediaUrl(url), width: radius * 2, height: radius * 2, fit: BoxFit.cover, errorBuilder: (_, __, ___) => _fallback(p, initial)),
      );
    } else {
      inner = _fallback(p, initial);
    }
    return SizedBox(
      width: radius * 2,
      height: radius * 2,
      child: Stack(clipBehavior: Clip.none, children: [
        Container(
          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: alpha(Colors.white, p.dark ? .30 : .9), width: 1.2)),
          child: inner,
        ),
        if (online)
          Positioned(
            right: -1,
            bottom: -1,
            child: Container(
              width: radius * .55,
              height: radius * .55,
              decoration: BoxDecoration(color: p.success, shape: BoxShape.circle, border: Border.all(color: p.bgBottom, width: 2)),
            ),
          ),
      ]),
    );
  }

  Widget _fallback(Pal p, String initial) {
    return Container(
      width: radius * 2,
      height: radius * 2,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: group ? [p.accent, p.accent2] : [p.accent2, p.accent]),
      ),
      child: Center(
        child: group
            ? Icon(Icons.groups_rounded, color: Colors.white, size: radius * 1.1)
            : Text(initial, style: TextStyle(fontSize: radius * .85, fontWeight: FontWeight.w700, color: Colors.white)),
      ),
    );
  }
}

class AppMark extends StatelessWidget {
  final double size;
  const AppMark({super.key, required this.size});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * .24),
        boxShadow: [BoxShadow(color: alpha(Pal.of(context).accent, .4), blurRadius: size * .35, offset: Offset(0, size * .1))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * .24),
        child: Image.asset('assets/app_icon.png', fit: BoxFit.cover, errorBuilder: (_, __, ___) => Container(color: Pal.of(context).accent)),
      ),
    );
  }
}

class UnreadBadge extends StatelessWidget {
  final int count;
  const UnreadBadge(this.count, {super.key});

  @override
  Widget build(BuildContext context) {
    if (count <= 0) return const SizedBox.shrink();
    final p = Pal.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 21, minHeight: 21),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(11)),
      child: Center(child: Text(count > 99 ? '99+' : '$count', style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700))),
    );
  }
}

/// Bottom-sheet / dialog container with strong glass.
class SheetGlass extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const SheetGlass({super.key, required this.child, this.padding = const EdgeInsets.symmetric(vertical: 8)});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Padding(
      padding: const EdgeInsets.all(12),
      child: Glass(radius: 28, blur: 34, tint: p.sheet, strength: p.dark ? 3.2 : 3.0, padding: padding, child: child),
    );
  }
}

class SheetItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  const SheetItem({super.key, required this.icon, required this.label, required this.onTap, this.color});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Pressable(
      onTap: onTap,
      scale: .98,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(children: [
          Icon(icon, color: color ?? p.accent, size: 22),
          const SizedBox(width: 16),
          Expanded(child: Text(label, style: TextStyle(fontSize: 16, color: color ?? p.text, fontWeight: FontWeight.w500))),
        ]),
      ),
    );
  }
}

/// Floating glass title bar used by sub-screens.
class ScreenBar extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final bool back;
  const ScreenBar({super.key, required this.title, this.subtitle, this.actions = const [], this.back = true});

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
      child: Glass(
        radius: 26,
        blur: 26,
        padding: const EdgeInsets.fromLTRB(4, 4, 6, 4),
        child: Row(children: [
          if (back) IconBtn(icon: Icons.arrow_back_ios_new_rounded, size: 40, plain: true, onTap: () => Navigator.maybePop(context)) else const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700, color: p.text)),
              if (subtitle != null) Text(subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: p.muted)),
            ]),
          ),
          ...actions,
        ]),
      ),
    );
  }
}
