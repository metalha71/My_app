import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'api.dart';

/// Chat history kept on the phone (like WhatsApp). The server only relays and expires messages;
/// everything the phone has seen stays here, and a compressed copy is saved to the server so a
/// reinstall can bring the old chats back after login.
class LocalStore {
  static final Map<String, _Room> _rooms = {};
  static Directory? _dir;
  static Timer? _backupTimer;
  static bool _dirty = false;

  static Future<Directory> _root() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/chats_u${Session.userId}');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  /// "public" or "dm_<peerId>"
  static String roomKey({required bool group, int? peerId, int? groupId}) => groupId != null ? 'group_$groupId' : (group ? 'public' : 'dm_$peerId');

  static Future<_Room> _room(String key) async {
    final existing = _rooms[key];
    if (existing != null) return existing;
    final r = _Room(key);
    try {
      final f = File('${(await _root()).path}/$key.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map) {
          for (final m in (j['msgs'] as List? ?? [])) {
            if (m is Map) r.msgs[(m['id'] as num).toInt()] = Map<String, dynamic>.from(m);
          }
          for (final h in (j['hidden'] as List? ?? [])) {
            r.hidden.add((h as num).toInt());
          }
        }
      }
    } catch (_) {}
    _rooms[key] = r;
    return r;
  }

  static List<Map<String, dynamic>> _sorted(_Room r) {
    final list = r.msgs.values.where((m) => !r.hidden.contains((m['id'] as num).toInt())).toList();
    list.sort((a, b) => (a['id'] as num).compareTo(b['id'] as num));
    return list;
  }

  /// Messages already on the phone (shown instantly, even offline).
  static Future<List<Map<String, dynamic>>> load(String key) async => _sorted(await _room(key));

  /// Adds what the server just returned and gives back the full local history.
  static Future<List<Map<String, dynamic>>> merge(String key, List<Map<String, dynamic>> fromServer) async {
    final r = await _room(key);
    var changed = false;
    for (final m in fromServer) {
      final id = (m['id'] as num).toInt();
      if (r.hidden.contains(id)) continue;
      final old = r.msgs[id];
      if (old == null || jsonEncode(old) != jsonEncode(m)) {
        r.msgs[id] = Map<String, dynamic>.from(m);
        changed = true;
      }
    }
    if (changed) _touch(r);
    return _sorted(r);
  }

  static Future<void> hide(String key, int id) async {
    final r = await _room(key);
    r.hidden.add(id);
    r.msgs.remove(id);
    _touch(r);
  }

  static Future<void> clearRoom(String key) async {
    final r = await _room(key);
    r.hidden.addAll(r.msgs.keys);
    r.msgs.clear();
    _touch(r);
  }

  static void _touch(_Room r) {
    r.dirty = true;
    _dirty = true;
    r.saveTimer?.cancel();
    r.saveTimer = Timer(const Duration(seconds: 2), () => _save(r));
    _backupTimer ??= Timer(const Duration(minutes: 10), () {
      _backupTimer = null;
      backupNow();
    });
  }

  static Future<void> _save(_Room r) async {
    if (!r.dirty) return;
    r.dirty = false;
    try {
      // keep the newest 4000 messages per chat
      if (r.msgs.length > 4000) {
        final ids = r.msgs.keys.toList()..sort();
        for (final id in ids.take(r.msgs.length - 4000)) {
          r.msgs.remove(id);
        }
      }
      final f = File('${(await _root()).path}/${r.key}.json');
      await f.writeAsString(jsonEncode({'msgs': r.msgs.values.toList(), 'hidden': r.hidden.toList()}));
    } catch (e) {
      debugPrint('LocalStore save failed: $e');
    }
  }

  static Future<void> flush() async {
    for (final r in _rooms.values) {
      r.saveTimer?.cancel();
      await _save(r);
    }
  }

  // ---------------------------------------------------------------- server copy
  static Future<Uint8List> _packAll() async {
    await flush();
    final out = <String, dynamic>{};
    final dir = await _root();
    await for (final e in dir.list()) {
      if (e is File && e.path.endsWith('.json')) {
        final name = e.uri.pathSegments.last.replaceAll('.json', '');
        try {
          out[name] = jsonDecode(await e.readAsString());
        } catch (_) {}
      }
    }
    return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode({'v': 1, 'rooms': out}))));
  }

  /// Saves a compressed copy of all chats to the server (best effort).
  static Future<void> backupNow() async {
    if (!_dirty || Session.userId == 0) return;
    try {
      final bytes = await _packAll();
      if (bytes.length > 11 * 1024 * 1024) return;
      if (await Api.putBytes('/api/backup', bytes)) _dirty = false;
    } catch (_) {}
  }

  /// After login on a fresh install: bring the old chats back if this phone has none.
  static Future<int> restoreIfEmpty() async {
    try {
      final dir = await _root();
      final has = await dir.list().any((e) => e is File && e.path.endsWith('.json'));
      if (has) return 0;
      final bytes = await Api.getBytes('/api/backup');
      if (bytes == null) return 0;
      final j = jsonDecode(utf8.decode(gzip.decode(bytes)));
      var count = 0;
      final rooms = (j is Map ? j['rooms'] : null);
      if (rooms is Map) {
        for (final entry in rooms.entries) {
          final f = File('${dir.path}/${entry.key}.json');
          await f.writeAsString(jsonEncode(entry.value));
          count++;
        }
      }
      _rooms.clear();
      return count;
    } catch (_) {
      return 0;
    }
  }

  static void reset() {
    _rooms.clear();
    _dir = null;
    _dirty = false;
  }
}

class _Room {
  final String key;
  final Map<int, Map<String, dynamic>> msgs = {};
  final Set<int> hidden = {};
  bool dirty = false;
  Timer? saveTimer;
  _Room(this.key);
}
