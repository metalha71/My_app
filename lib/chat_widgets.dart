import 'dart:async';
import 'dart:math' as math;
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'api.dart';
import 'glass.dart';
import 'util.dart';

Future<void> openLink(BuildContext context, String url) async {
  try {
    final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    if (!ok && context.mounted) toast(context, 'লিংক খোলা যায়নি।');
  } catch (_) {
    if (context.mounted) toast(context, 'লিংক খোলা যায়নি।');
  }
}

/// Text with tappable links.
class LinkText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final Color linkColor;
  const LinkText({super.key, required this.text, required this.style, required this.linkColor});
  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  final List<TapGestureRecognizer> _rec = [];

  void _clear() {
    for (final r in _rec) {
      r.dispose();
    }
    _rec.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clear();
    final re = RegExp(r'(https?://[^\s]+)');
    final spans = <InlineSpan>[];
    int last = 0;
    for (final m in re.allMatches(widget.text)) {
      if (m.start > last) spans.add(TextSpan(text: widget.text.substring(last, m.start)));
      final url = m.group(0)!;
      final rec = TapGestureRecognizer()..onTap = () => openLink(context, url);
      _rec.add(rec);
      spans.add(TextSpan(text: url, style: TextStyle(color: widget.linkColor, decoration: TextDecoration.underline), recognizer: rec));
      last = m.end;
    }
    if (last < widget.text.length) spans.add(TextSpan(text: widget.text.substring(last)));
    return Text.rich(TextSpan(style: widget.style, children: spans));
  }
}

class WavePainter extends CustomPainter {
  final List<double> levels;
  final double progress;
  final Color active;
  final Color idle;
  WavePainter(this.levels, this.progress, this.active, this.idle);

  @override
  void paint(Canvas canvas, Size size) {
    if (levels.isEmpty) return;
    const w = 3.0;
    const gap = 3.0;
    final n = math.min(levels.length, ((size.width + gap) / (w + gap)).floor());
    final start = levels.length - n;
    for (int i = 0; i < n; i++) {
      final lv = levels[start + i].clamp(0.0, 1.0);
      final h = 4 + lv * (size.height - 4);
      final x = i * (w + gap);
      final played = progress > 0 && (i / n) <= progress;
      final paint = Paint()
        ..color = played ? active : idle
        ..strokeCap = StrokeCap.round
        ..strokeWidth = w;
      canvas.drawLine(Offset(x + w / 2, (size.height - h) / 2), Offset(x + w / 2, (size.height + h) / 2), paint);
    }
  }

  @override
  bool shouldRepaint(covariant WavePainter old) => old.progress != progress || old.levels.length != levels.length || old.active != active;
}

final ValueNotifier<String?> _nowPlaying = ValueNotifier<String?>(null);

class VoiceBubble extends StatefulWidget {
  final String url;
  final int seconds;
  final Color fg;
  final Color accent;
  const VoiceBubble({super.key, required this.url, required this.seconds, required this.fg, required this.accent});
  @override
  State<VoiceBubble> createState() => _VoiceBubbleState();
}

class _VoiceBubbleState extends State<VoiceBubble> {
  AudioPlayer? player;
  bool playing = false;
  Duration pos = Duration.zero;
  Duration? dur;
  double rate = 1.0;
  final List<StreamSubscription> subs = [];
  late final List<double> bars;

  @override
  void initState() {
    super.initState();
    final seed = widget.url.hashCode.toDouble();
    bars = List<double>.generate(34, (i) {
      final v = math.sin(i * 12.9898 + seed) * 43758.5453;
      return .18 + (v - v.floorToDouble()) * .82;
    });
    _nowPlaying.addListener(_onOtherPlay);
  }

  void _onOtherPlay() {
    if (_nowPlaying.value != widget.url && playing) {
      player?.pause();
      if (mounted) setState(() => playing = false);
    }
  }

  AudioPlayer _ensure() {
    var p = player;
    if (p != null) return p;
    p = AudioPlayer();
    player = p;
    subs.add(p.onPlayerStateChanged.listen((s) {
      if (!mounted) return;
      setState(() {
        playing = s == PlayerState.playing;
        if (s == PlayerState.completed) pos = Duration.zero;
      });
    }));
    subs.add(p.onDurationChanged.listen((d) {
      if (mounted) setState(() => dur = d);
    }));
    subs.add(p.onPositionChanged.listen((d) {
      if (mounted) setState(() => pos = d);
    }));
    return p;
  }

  Future<void> toggle() async {
    try {
      final p = _ensure();
      if (playing) {
        await p.pause();
      } else {
        _nowPlaying.value = widget.url;
        if (p.state == PlayerState.paused) {
          await p.resume();
        } else {
          await p.play(UrlSource(widget.url));
        }
        await p.setPlaybackRate(rate);
      }
    } catch (_) {
      if (mounted) toast(context, 'ভয়েস মেসেজ চালানো যায়নি।');
    }
  }

  Future<void> _cycleRate() async {
    rate = rate == 1.0 ? 1.5 : (rate == 1.5 ? 2.0 : 1.0);
    setState(() {});
    try {
      await player?.setPlaybackRate(rate);
    } catch (_) {}
  }

  @override
  void dispose() {
    _nowPlaying.removeListener(_onOtherPlay);
    for (final s in subs) {
      s.cancel();
    }
    player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = (dur?.inMilliseconds ?? widget.seconds * 1000).toDouble();
    final progress = total <= 0 ? 0.0 : (pos.inMilliseconds / total).clamp(0.0, 1.0);
    final shown = playing || pos > Duration.zero ? pos.inSeconds : (dur?.inSeconds ?? widget.seconds);
    return SizedBox(
      width: 232,
      child: Row(children: [
        Pressable(
          onTap: toggle,
          minSize: 44,
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(shape: BoxShape.circle, color: alpha(widget.fg, .16)),
            child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 26, color: widget.fg),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) async {
                final box = context.findRenderObject() as RenderBox?;
                if (box == null || total <= 0) return;
                // the wave occupies the right part of the row; use the tap position relative to it
                final local = d.localPosition.dx;
                final ratio = (local / 120).clamp(0.0, 1.0);
                try {
                  await _ensure().seek(Duration(milliseconds: (ratio * total).round()));
                } catch (_) {}
              },
              child: SizedBox(height: 30, width: double.infinity, child: CustomPaint(painter: WavePainter(bars, progress, widget.fg, alpha(widget.fg, .38)))),
            ),
            const SizedBox(height: 2),
            Row(children: [
              Text(durText(shown), style: TextStyle(fontSize: 11, color: alpha(widget.fg, .75))),
              const Spacer(),
              Pressable(
                onTap: _cycleRate,
                minSize: 28,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(borderRadius: BorderRadius.circular(9), color: alpha(widget.fg, .16)),
                  child: Text(rate == 1.0 ? '1x' : (rate == 1.5 ? '1.5x' : '2x'), style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: widget.fg)),
                ),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

class ImageViewer extends StatelessWidget {
  final String url;
  const ImageViewer({super.key, required this.url});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xF2000000),
      body: Stack(children: [
        Positioned.fill(child: InteractiveViewer(minScale: 1, maxScale: 5, child: Center(child: Image.network(url, fit: BoxFit.contain)))),
        SafeArea(child: Padding(padding: const EdgeInsets.all(10), child: IconBtn(icon: Icons.close_rounded, color: Colors.white, tint: Colors.white, onTap: () => Navigator.pop(context)))),
      ]),
    );
  }
}

class MessageRow extends StatefulWidget {
  final Map<String, dynamic> m;
  final bool mine;
  final bool group;
  final bool seen;
  final bool firstInRun;
  final bool lastInRun;
  final VoidCallback onLongPress;
  final VoidCallback onReply;
  final VoidCallback onOpenProfile;
  final void Function(String emoji) onReact;
  final void Function(String kind) onCallBack;
  const MessageRow({
    super.key,
    required this.m,
    required this.mine,
    required this.group,
    required this.seen,
    required this.firstInRun,
    required this.lastInRun,
    required this.onLongPress,
    required this.onReply,
    required this.onOpenProfile,
    required this.onReact,
    required this.onCallBack,
  });

  @override
  State<MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<MessageRow> {
  double dx = 0;

  @override
  Widget build(BuildContext context) {
    final p = Pal.of(context);
    final m = widget.m;
    final type = (m['media_type'] ?? 'text').toString();
    if (type == 'call') return _callCapsule(p, m);

    final mine = widget.mine;
    final maxW = MediaQuery.of(context).size.width * (widget.group && !mine ? .70 : .76);
    final fg = mine ? Colors.white : p.bubbleOtherText;
    final sub = mine ? alpha(Colors.white, .78) : p.muted;

    const big = Radius.circular(20);
    const small = Radius.circular(6);
    final radius = BorderRadius.only(
      topLeft: (!mine && !widget.firstInRun) ? small : big,
      topRight: (mine && !widget.firstInRun) ? small : big,
      bottomLeft: (!mine && widget.lastInRun) ? small : big,
      bottomRight: (mine && widget.lastInRun) ? small : big,
    );

    Widget bubble;
    if (type == 'sticker') {
      bubble = Column(crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
        if (widget.group && !mine && widget.firstInRun) _senderName(m),
        Text((m['body'] ?? '').toString(), style: const TextStyle(fontSize: 74, height: 1.15)),
        _meta(sub, m, type),
      ]);
    } else {
      bubble = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: Container(
          padding: type == 'image' ? const EdgeInsets.all(3) : const EdgeInsets.fromLTRB(12, 8, 11, 6),
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: mine ? [alpha(p.accent, .96), alpha(p.accent2, .92)] : [p.bubbleOtherA, p.bubbleOtherB],
            ),
            border: Border.all(color: mine ? alpha(Colors.white, .28) : alpha(p.text, p.dark ? .14 : .08)),
            boxShadow: [BoxShadow(color: alpha(Colors.black, p.dark ? .22 : .07), blurRadius: 8, offset: const Offset(0, 3))],
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            if (widget.group && !mine && widget.firstInRun)
              Padding(padding: EdgeInsets.only(left: type == 'image' ? 8 : 0, top: type == 'image' ? 4 : 0), child: _senderName(m)),
            if (m['reply'] is Map) _replyPreview(p, Map<String, dynamic>.from(m['reply'] as Map), mine),
            _body(p, m, type, fg, sub),
          ]),
        ),
      );
    }

    final reactions = (m['reactions'] as List?) ?? [];
    final bubbleWithReactions = Column(
      crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        bubble,
        if (reactions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Wrap(spacing: 4, children: [
              for (final r in reactions)
                Pressable(
                  onTap: () => widget.onReact((r as Map)['emoji'].toString()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      color: p.dark ? const Color(0xFF1E2842) : Colors.white,
                      border: Border.all(color: (m['my_reaction'] ?? '') == (r as Map)['emoji'] ? p.accent : p.hairline),
                    ),
                    child: Text('${r['emoji']} ${asInt(r['count']) > 1 ? asInt(r['count']) : ''}'.trim(), style: TextStyle(fontSize: 12.5, color: p.text)),
                  ),
                ),
            ]),
          ),
      ],
    );

    final avatarSlot = widget.group && !mine
        ? Padding(
            padding: const EdgeInsets.only(right: 6),
            child: widget.lastInRun
                ? Pressable(onTap: widget.onOpenProfile, child: Avatar(url: (m['avatar_url'] ?? '').toString(), name: nameOf(m), radius: 14))
                : const SizedBox(width: 28),
          )
        : const SizedBox.shrink();

    return GestureDetector(
      onLongPress: widget.onLongPress,
      onHorizontalDragUpdate: (d) => setState(() => dx = (dx + d.delta.dx).clamp(0.0, 70.0)),
      onHorizontalDragEnd: (_) {
        if (dx > 50) widget.onReply();
        setState(() => dx = 0);
      },
      onHorizontalDragCancel: () => setState(() => dx = 0),
      child: Padding(
        padding: EdgeInsets.only(top: widget.firstInRun ? 7 : 2, bottom: 1),
        child: Transform.translate(
          offset: Offset(dx, 0),
          child: Row(
            mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [avatarSlot, Flexible(child: bubbleWithReactions)],
          ),
        ),
      ),
    );
  }

  Widget _senderName(Map<String, dynamic> m) => Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Pressable(onTap: widget.onOpenProfile, child: Text(nameOf(m), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: nameColor(asInt(m['sender_id']))))),
      );

  Widget _meta(Color c, Map<String, dynamic> m, String type) {
    final edited = m['edited'] == true;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (edited) Text('সম্পাদিত  ', style: TextStyle(fontSize: 10, color: c)),
      Text(clock(asInt(m['created_at'])), style: TextStyle(fontSize: 10.5, color: c)),
      if (widget.mine && type != 'deleted') ...[
        const SizedBox(width: 3),
        Icon((!widget.group && widget.seen) ? Icons.done_all_rounded : Icons.done_rounded, size: 14, color: (!widget.group && widget.seen) ? const Color(0xFF7DD3FC) : c),
      ],
    ]);
  }

  Widget _replyPreview(Pal p, Map<String, dynamic> r, bool mine) {
    final text = previewOf({'media_type': r['media_type'], 'body': r['body']});
    final bar = mine ? Colors.white : p.accent;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(9, 5, 9, 5),
      decoration: BoxDecoration(
        color: alpha(Colors.black, mine ? .20 : (p.dark ? .22 : .06)),
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: bar, width: 3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text((r['sender'] ?? '').toString(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: bar)),
        Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: mine ? alpha(Colors.white, .88) : p.muted)),
      ]),
    );
  }

  Widget _body(Pal p, Map<String, dynamic> m, String type, Color fg, Color sub) {
    switch (type) {
      case 'deleted':
        return Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.block_rounded, size: 15, color: sub),
          const SizedBox(width: 6),
          Text('এই মেসেজ মুছে ফেলা হয়েছে', style: TextStyle(fontStyle: FontStyle.italic, color: sub, fontSize: 14)),
        ]);
      case 'image':
        final url = Api.mediaUrl((m['media_url'] ?? '').toString());
        return Pressable(
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ImageViewer(url: url))),
          scale: .99,
          child: Stack(children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(17),
              child: Image.network(
                url,
                width: 236,
                fit: BoxFit.cover,
                loadingBuilder: (c, child, pr) => pr == null ? child : Container(width: 236, height: 180, color: alpha(fg, .08), child: const Center(child: CircularProgressIndicator(strokeWidth: 2))),
                errorBuilder: (_, __, ___) => Container(width: 236, height: 120, color: alpha(fg, .08), child: Icon(Icons.broken_image_rounded, color: sub)),
              ),
            ),
            Positioned(
              right: 8,
              bottom: 8,
              child: Container(padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3), decoration: BoxDecoration(color: alpha(Colors.black, .45), borderRadius: BorderRadius.circular(10)), child: _meta(Colors.white, m, 'image')),
            ),
          ]),
        );
      case 'voice':
        return Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          VoiceBubble(url: Api.mediaUrl((m['media_url'] ?? '').toString()), seconds: asInt(m['body']), fg: fg, accent: p.accent),
          _meta(sub, m, 'voice'),
        ]);
      case 'file':
        final info = jsonMap(m['body']);
        final url = Api.mediaUrl((m['media_url'] ?? '').toString());
        return Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
          Pressable(
            onTap: () => openLink(context, url),
            child: SizedBox(
              width: 220,
              child: Row(children: [
                Container(width: 42, height: 46, decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: alpha(fg, .14)), child: Icon(Icons.insert_drive_file_rounded, color: fg, size: 24)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text((info['name'] ?? 'ফাইল').toString(), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 14)),
                    Text('${sizeText(asInt(info['size']))} • ট্যাপ করে খোলো', style: TextStyle(color: sub, fontSize: 11.5)),
                  ]),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 4),
          _meta(sub, m, 'file'),
        ]);
      default:
        return Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.end,
          spacing: 10,
          children: [
            LinkText(text: (m['body'] ?? '').toString(), style: TextStyle(color: fg, fontSize: 15.5, height: 1.32), linkColor: widget.mine ? Colors.white : p.accent),
            Padding(padding: const EdgeInsets.only(top: 3), child: _meta(sub, m, type)),
          ],
        );
    }
  }

  Widget _callCapsule(Pal p, Map<String, dynamic> m) {
    final j = jsonMap(m['body']);
    final time = clock(asInt(m['created_at']));
    final isGroup = j['kind'] == 'group';
    final video = j['kind'] == 'video';
    final outgoing = widget.mine;
    IconData icon;
    Color color;
    String text;
    if (isGroup) {
      icon = Icons.groups_rounded;
      color = p.accent;
      text = j['event'] == 'started' ? 'কমিউনিটি কল শুরু হয়েছে • ${j['by'] ?? ''}' : 'কমিউনিটি কল শেষ • ${durText(asInt(j['duration']))}';
    } else {
      final label = video ? 'ভিডিও কল' : 'ভয়েস কল';
      switch (j['outcome']) {
        case 'connected':
          icon = outgoing ? Icons.call_made_rounded : Icons.call_received_rounded;
          color = p.success;
          text = '$label • ${durText(asInt(j['duration']))}';
          break;
        case 'declined':
          icon = outgoing ? Icons.call_made_rounded : Icons.call_received_rounded;
          color = p.danger;
          text = outgoing ? '$label • রিজেক্ট করেছে' : '$label • তুমি রিজেক্ট করেছ';
          break;
        default:
          icon = outgoing ? Icons.call_made_rounded : Icons.call_missed_rounded;
          color = outgoing ? p.muted : p.danger;
          text = outgoing ? '$label • উত্তর দেয়নি' : 'মিসড $label';
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: Pressable(
          onTap: isGroup ? null : () => widget.onCallBack(video ? 'video' : 'audio'),
          child: Glass(
            radius: 20,
            blur: 16,
            shadow: false,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(isGroup ? icon : (video ? Icons.videocam_rounded : Icons.call_rounded), size: 17, color: color),
              const SizedBox(width: 8),
              Icon(isGroup ? null : icon, size: 14, color: color),
              if (!isGroup) const SizedBox(width: 6),
              Flexible(child: Text(text, style: TextStyle(fontSize: 13.5, color: p.text, fontWeight: FontWeight.w600))),
              const SizedBox(width: 10),
              Text(time, style: TextStyle(fontSize: 11, color: p.muted)),
            ]),
          ),
        ),
      ),
    );
  }
}
