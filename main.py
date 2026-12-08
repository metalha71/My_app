import os, sqlite3, secrets, hashlib, hmac, time, re, json
from contextlib import contextmanager
from pathlib import Path
from typing import Optional
from fastapi import FastAPI, HTTPException, Header, UploadFile, File, Form, BackgroundTasks, Request
from fastapi.responses import FileResponse, HTMLResponse
from fastapi.staticfiles import StaticFiles
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel

try:
    import firebase_admin
    from firebase_admin import credentials, messaging
except Exception:
    firebase_admin = None
    credentials = None
    messaging = None
import uvicorn

# ------------------------------------------------------------------ config
ROOT = Path(__file__).parent
STATIC = ROOT / "static"
DOWNLOADS = ROOT / "downloads"
MEDIA = ROOT / "media"
DATA = Path(os.environ.get("DATA_DIR", str(ROOT / "data")))
DB = DATA / "firey_tail.db"
for _d in (DOWNLOADS, MEDIA, DATA, STATIC):
    _d.mkdir(parents=True, exist_ok=True)

APP_NAME = "FAIRY TAIL"
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "")
GUILD_CODE = os.environ.get("GUILD_CODE", "").strip()          # optional invite code for registration
PUBLIC_TTL_HOURS = int(os.environ.get("PUBLIC_TTL_HOURS", "24"))  # guild group messages
DM_TTL_DAYS = int(os.environ.get("DM_TTL_DAYS", "30"))            # private messages
SESSION_SECONDS = 60 * 60 * 24 * 14
MAX_APK_BYTES = 150 * 1024 * 1024
MAX_VOICE_BYTES = 15 * 1024 * 1024
MAX_IMAGE_BYTES = 10 * 1024 * 1024
ONLINE_WINDOW = 35  # seconds

app = FastAPI(title="FAIRY TAIL API", version="2.1.0")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_credentials=False,
                   allow_methods=["GET", "POST", "PATCH", "DELETE"], allow_headers=["*"])
app.mount("/static", StaticFiles(directory=STATIC), name="static")
app.mount("/media", StaticFiles(directory=MEDIA), name="media")


# ------------------------------------------------------------------ database
@contextmanager
def db():
    con = sqlite3.connect(DB, timeout=15)
    con.row_factory = sqlite3.Row
    try:
        yield con
        con.commit()
    except Exception:
        con.rollback()
        raise
    finally:
        con.close()


def add_column(con, table, column, ddl):
    cols = [r["name"] for r in con.execute(f"PRAGMA table_info({table})").fetchall()]
    if column not in cols:
        con.execute(f"ALTER TABLE {table} ADD COLUMN {column} {ddl}")


def init_db():
    with db() as con:
        con.execute("PRAGMA journal_mode=WAL")
        con.execute("""CREATE TABLE IF NOT EXISTS users(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            identifier TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            banned INTEGER NOT NULL DEFAULT 0)""")
        con.execute("""CREATE TABLE IF NOT EXISTS sessions(
            token_hash TEXT PRIMARY KEY, user_id INTEGER, is_admin INTEGER NOT NULL,
            expires_at INTEGER NOT NULL)""")
        con.execute("CREATE TABLE IF NOT EXISTS settings(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        con.execute("""CREATE TABLE IF NOT EXISTS device_tokens(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            token TEXT NOT NULL UNIQUE, platform TEXT NOT NULL DEFAULT 'android',
            updated_at INTEGER NOT NULL)""")
        con.execute("CREATE INDEX IF NOT EXISTS idx_device_tokens_user ON device_tokens(user_id)")
        con.execute("""CREATE TABLE IF NOT EXISTS notifications(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            title TEXT NOT NULL, body TEXT NOT NULL, link TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL,
            read_at INTEGER NOT NULL DEFAULT 0)""")
        con.execute("CREATE INDEX IF NOT EXISTS idx_notifications_user ON notifications(user_id,id)")
        notification_columns = {row["name"] for row in con.execute("PRAGMA table_info(notifications)").fetchall()}
        if "link" not in notification_columns:
            con.execute("ALTER TABLE notifications ADD COLUMN link TEXT NOT NULL DEFAULT ''")
        con.execute("""CREATE TABLE IF NOT EXISTS profiles(
            user_id INTEGER PRIMARY KEY, display_name TEXT NOT NULL DEFAULT '',
            bio TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '',
            cover_url TEXT NOT NULL DEFAULT '')""")
        con.execute("""CREATE TABLE IF NOT EXISTS messages(
            id INTEGER PRIMARY KEY AUTOINCREMENT, sender_id INTEGER NOT NULL,
            receiver_id INTEGER, room TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
            media_url TEXT NOT NULL DEFAULT '', media_type TEXT NOT NULL DEFAULT 'text',
            created_at INTEGER NOT NULL)""")
        con.execute("""CREATE TABLE IF NOT EXISTS posts(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            body TEXT NOT NULL, media_url TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL)""")
        con.execute("""CREATE TABLE IF NOT EXISTS stories(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            media_url TEXT NOT NULL DEFAULT '', caption TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL)""")
        con.execute("""CREATE TABLE IF NOT EXISTS calls(
            id TEXT PRIMARY KEY, caller_id INTEGER NOT NULL, callee_id INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'ringing', created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL)""")
        con.execute("""CREATE TABLE IF NOT EXISTS call_events(
            id INTEGER PRIMARY KEY AUTOINCREMENT, call_id TEXT NOT NULL,
            sender_id INTEGER NOT NULL, event_type TEXT NOT NULL,
            payload TEXT NOT NULL DEFAULT '{}', created_at INTEGER NOT NULL)""")
        con.execute("""CREATE TABLE IF NOT EXISTS message_hidden(
            user_id INTEGER NOT NULL, message_id INTEGER NOT NULL,
            PRIMARY KEY(user_id, message_id))""")
        con.execute("""CREATE TABLE IF NOT EXISTS chat_reads(
            user_id INTEGER NOT NULL, room_key TEXT NOT NULL, last_id INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(user_id, room_key))""")
        # migrations (safe on the old database)
        add_column(con, "messages", "reply_to", "INTEGER")
        add_column(con, "messages", "deleted", "INTEGER NOT NULL DEFAULT 0")
        add_column(con, "users", "last_seen", "INTEGER NOT NULL DEFAULT 0")
        add_column(con, "calls", "accepted_at", "INTEGER NOT NULL DEFAULT 0")
        con.execute("CREATE INDEX IF NOT EXISTS idx_messages_room ON messages(room, id)")
        con.execute("CREATE INDEX IF NOT EXISTS idx_messages_dm ON messages(sender_id, receiver_id)")
        defaults = {"app_name": APP_NAME, "version": "2.1.0",
                    "release_notes": "প্রথম সংস্করণ", "download_filename": ""}
        for k, v in defaults.items():
            con.execute("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)", (k, v))
        con.execute("UPDATE settings SET value=? WHERE key='app_name' AND value='Firey Tail'", (APP_NAME,))
        con.execute("UPDATE settings SET value='2.1.0' WHERE key='version' AND value IN ('1.0.0','2.0.0')")


init_db()


# ------------------------------------------------------------------ push (Firebase)
def firebase_ready():
    if firebase_admin is None:
        return False
    try:
        if not firebase_admin._apps:
            credential_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS", "").strip()
            if not credential_path or not Path(credential_path).is_file():
                return False
            firebase_admin.initialize_app(credentials.Certificate(credential_path))
        return True
    except Exception as exc:
        print(f"Firebase initialization failed: {exc}", flush=True)
        return False


def send_push_to_users(user_ids, title, body, data=None, sound="fairy_notification"):
    if not firebase_ready():
        return {"sent": 0, "failed": 0, "reason": "firebase_not_ready"}
    ids = sorted({int(x) for x in user_ids if x})
    if not ids:
        return {"sent": 0, "failed": 0}
    with db() as con:
        placeholders = ",".join("?" for _ in ids)
        rows = con.execute(f"SELECT id,token FROM device_tokens WHERE user_id IN ({placeholders})", ids).fetchall()
    if not rows:
        return {"sent": 0, "failed": 0, "reason": "no_registered_devices"}
    sent = failed = 0
    payload = {str(k): str(v)[:500] for k, v in (data or {}).items()}
    for offset in range(0, len(rows), 500):
        batch = rows[offset:offset + 500]
        msg = messaging.MulticastMessage(
            notification=messaging.Notification(title=str(title)[:120], body=str(body)[:500]),
            data=payload,
            tokens=[r["token"] for r in batch],
            android=messaging.AndroidConfig(
                priority="high",
                notification=messaging.AndroidNotification(
                    sound=sound,
                    channel_id="fairy_tail_calls_v21" if sound == "fairy_ring" else "fairy_tail_notifications_v21",
                ),
            ),
        )
        try:
            response = messaging.send_each_for_multicast(msg)
            sent += response.success_count
            failed += response.failure_count
            invalid = []
            for row, result in zip(batch, response.responses):
                if not result.success and result.exception and getattr(result.exception, "code", "") in (
                        "messaging/registration-token-not-registered", "messaging/invalid-registration-token"):
                    invalid.append(row["id"])
            if invalid:
                with db() as con:
                    con.executemany("DELETE FROM device_tokens WHERE id=?", [(x,) for x in invalid])
        except Exception as exc:
            failed += len(batch)
            print(f"Firebase send failed: {exc}", flush=True)
    return {"sent": sent, "failed": failed}


# ------------------------------------------------------------------ helpers / auth
def setting(key, default=""):
    with db() as con:
        row = con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return row["value"] if row else default


def set_setting(key, value):
    with db() as con:
        con.execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    (key, str(value)))


def pw_hash(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.scrypt(password.encode(), salt=salt, n=2 ** 14, r=8, p=1)
    return salt.hex() + ":" + digest.hex()


def pw_verify(password, stored):
    try:
        salt_hex, digest_hex = stored.split(":", 1)
        actual = hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt_hex), n=2 ** 14, r=8, p=1)
        return hmac.compare_digest(actual.hex(), digest_hex)
    except Exception:
        return False


def create_session(user_id=None, is_admin=False):
    token = secrets.token_urlsafe(36)
    token_hash = hashlib.sha256(token.encode()).hexdigest()
    with db() as con:
        con.execute("INSERT INTO sessions(token_hash,user_id,is_admin,expires_at) VALUES(?,?,?,?)",
                    (token_hash, user_id, 1 if is_admin else 0, int(time.time()) + SESSION_SECONDS))
    return token


def session_from_header(authorization: Optional[str], admin=False):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "আবার লগইন করো।")
    token = authorization[7:].strip()
    token_hash = hashlib.sha256(token.encode()).hexdigest()
    with db() as con:
        row = con.execute("SELECT * FROM sessions WHERE token_hash=? AND expires_at>?",
                          (token_hash, int(time.time()))).fetchone()
    if not row or (admin and not row["is_admin"]):
        raise HTTPException(401, "সেশন সঠিক নয় বা মেয়াদ শেষ।")
    if row["user_id"]:
        with db() as con:
            u = con.execute("SELECT banned FROM users WHERE id=?", (row["user_id"],)).fetchone()
        if not u or u["banned"]:
            raise HTTPException(403, "এই অ্যাকাউন্টটি বন্ধ করা হয়েছে।")
    return row


_LAST_TOUCH = {}


def current_user_id(authorization):
    row = session_from_header(authorization)
    if not row["user_id"]:
        raise HTTPException(401, "ইউজার সেশন প্রয়োজন।")
    uid = int(row["user_id"])
    now = time.time()
    if now - _LAST_TOUCH.get(uid, 0) > 8:   # presence heartbeat, throttled
        _LAST_TOUCH[uid] = now
        with db() as con:
            con.execute("UPDATE users SET last_seen=? WHERE id=?", (int(now), uid))
    return uid


def is_online(last_seen):
    return bool(last_seen) and (time.time() - int(last_seen)) <= ONLINE_WINDOW


def user_name(row):
    return (row["display_name"] or row["identifier"]) if row else "Member"


# ------------------------------------------------------------------ models
class AuthBody(BaseModel):
    identifier: str
    password: str


class RegisterBody(BaseModel):
    identifier: str
    password: str
    display_name: str = ""
    invite_code: str = ""


class AdminLogin(BaseModel):
    password: str


class UserUpdate(BaseModel):
    banned: bool


class DeviceTokenBody(BaseModel):
    token: str
    platform: str = "android"


class AdminPushBody(BaseModel):
    user_id: int
    title: str
    body: str
    data: dict = {}


class AdminBroadcastBody(BaseModel):
    title: str
    body: str
    link: str = ""


class ChatMessage(BaseModel):
    body: str = ""
    receiver_id: Optional[int] = None
    media_url: str = ""
    media_type: str = "text"
    reply_to: Optional[int] = None


class TypingBody(BaseModel):
    room: str = "public"


class CallEventBody(BaseModel):
    event_type: str
    payload: dict = {}


class CallStatusBody(BaseModel):
    status: str


class ProfileUpdate(BaseModel):
    display_name: Optional[str] = None
    bio: Optional[str] = None
    avatar_url: Optional[str] = None
    cover_url: Optional[str] = None


class PostCreate(BaseModel):
    body: str
    media_url: str = ""


class StoryCreate(BaseModel):
    media_url: str = ""
    caption: str = ""


# ------------------------------------------------------------------ pages / app info

ADMIN_PROGRESS_JS = r"""
(function () {
  var TARGET = '/api/admin/settings';
  var box = null, els = {};
  function fmt(b) {
    if (b >= 1048576) return (b / 1048576).toFixed(1) + ' MB';
    if (b >= 1024) return (b / 1024).toFixed(0) + ' KB';
    return b + ' B';
  }
  function fmtTime(s) {
    s = Math.max(0, Math.round(s));
    var m = Math.floor(s / 60), r = s % 60;
    return m > 0 ? m + ' মিনিট ' + r + ' সেকেন্ড' : r + ' সেকেন্ড';
  }
  function ui() {
    if (box) return box;
    box = document.createElement('div');
    box.style.cssText = 'position:fixed;inset:0;z-index:99999;display:none;align-items:center;justify-content:center;background:rgba(5,10,30,.75);-webkit-backdrop-filter:blur(8px);backdrop-filter:blur(8px);font-family:system-ui,sans-serif;color:#fff';
    box.innerHTML =
      '<div style="width:min(92vw,420px);padding:24px;border-radius:26px;background:rgba(255,255,255,.12);border:1px solid rgba(255,255,255,.28);box-shadow:0 20px 60px rgba(0,0,0,.45)">' +
      '<div id="ftp-title" style="font-weight:800;font-size:17px;margin-bottom:4px">অ্যাপ আপলোড হচ্ছে...</div>' +
      '<div id="ftp-pct" style="font-size:44px;font-weight:900;color:#34E0A1;margin:6px 0">0%</div>' +
      '<div style="height:12px;border-radius:8px;background:rgba(255,255,255,.15);overflow:hidden"><div id="ftp-bar" style="height:100%;width:0%;border-radius:8px;background:linear-gradient(90deg,#34E0A1,#5B8CFF);transition:width .2s"></div></div>' +
      '<div id="ftp-info" style="margin-top:12px;font-size:13px;color:#B4BCDA;line-height:1.6"></div>' +
      '<button id="ftp-close" style="display:none;margin-top:14px;padding:10px 18px;border:0;border-radius:14px;background:rgba(255,255,255,.2);color:#fff;font-weight:700">বন্ধ করো</button>' +
      '</div>';
    document.body.appendChild(box);
    els.title = box.querySelector('#ftp-title');
    els.pct = box.querySelector('#ftp-pct');
    els.bar = box.querySelector('#ftp-bar');
    els.info = box.querySelector('#ftp-info');
    els.close = box.querySelector('#ftp-close');
    els.close.onclick = function () { box.style.display = 'none'; };
    return box;
  }
  function hasFile(fd) {
    try {
      var it = fd.entries(), n = it.next();
      while (!n.done) {
        var v = n.value[1];
        if (v instanceof File && v.size > 0) return true;
        n = it.next();
      }
    } catch (e) {}
    return false;
  }
  function track(x) {
    var b = ui();
    var t0 = Date.now(), done = false;
    b.style.display = 'flex';
    els.close.style.display = 'none';
    els.title.textContent = 'অ্যাপ আপলোড হচ্ছে...';
    els.pct.textContent = '0%';
    els.bar.style.width = '0%';
    els.info.textContent = 'শুরু হচ্ছে...';
    x.upload.addEventListener('progress', function (e) {
      if (!e.lengthComputable) { els.info.textContent = fmt(e.loaded) + ' আপলোড হয়েছে'; return; }
      var pct = Math.min(100, Math.floor(e.loaded * 100 / e.total));
      var sec = (Date.now() - t0) / 1000;
      var speed = sec > 0 ? e.loaded / sec : 0;
      var left = speed > 0 ? (e.total - e.loaded) / speed : 0;
      els.pct.textContent = pct + '%';
      els.bar.style.width = pct + '%';
      els.info.innerHTML = fmt(e.loaded) + ' / ' + fmt(e.total) + '<br>স্পিড: ' + fmt(speed) + '/s • বাকি: ' + fmtTime(left);
    });
    x.upload.addEventListener('load', function () {
      els.title.textContent = 'সার্ভারে সেভ ও পাবলিশ হচ্ছে...';
      els.pct.textContent = '100%';
      els.bar.style.width = '100%';
      els.info.textContent = 'আপলোড শেষ। একটু অপেক্ষা করো, পেজ বন্ধ করো না।';
    });
    x.addEventListener('loadend', function () {
      if (done) return;
      done = true;
      if (x.status >= 200 && x.status < 300) {
        els.title.textContent = 'সম্পূর্ণ হয়েছে ✅';
        els.info.textContent = 'অ্যাপ সফলভাবে পাবলিশ হয়েছে।';
        setTimeout(function () { b.style.display = 'none'; }, 1800);
      } else {
        els.title.textContent = 'আপলোড ব্যর্থ হয়েছে ❌';
        var msg = 'কোড: ' + x.status;
        try { var j = JSON.parse(x.responseText); if (j.detail) msg = j.detail; } catch (e) {}
        els.info.textContent = msg;
        els.close.style.display = 'inline-block';
      }
    });
  }
  var oOpen = XMLHttpRequest.prototype.open, oSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) { this.__u = String(u || ''); return oOpen.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function (body) {
    if (this.__u.indexOf(TARGET) > -1 && body instanceof FormData && hasFile(body)) track(this);
    return oSend.apply(this, arguments);
  };
  var oFetch = window.fetch;
  window.fetch = function (input, init) {
    var url = typeof input === 'string' ? input : ((input && input.url) || '');
    if (url.indexOf(TARGET) > -1 && init && init.body instanceof FormData && hasFile(init.body)) {
      return new Promise(function (resolve, reject) {
        var x = new XMLHttpRequest();
        x.open(init.method || 'POST', url);
        var h = init.headers || {};
        if (typeof Headers !== 'undefined' && h instanceof Headers) { h.forEach(function (v, k) { x.setRequestHeader(k, v); }); }
        else { for (var k in h) { if (Object.prototype.hasOwnProperty.call(h, k)) x.setRequestHeader(k, h[k]); } }
        x.onload = function () {
          resolve(new Response(x.responseText, { status: x.status, statusText: x.statusText,
            headers: { 'Content-Type': x.getResponseHeader('Content-Type') || 'application/json' } }));
        };
        x.onerror = function () { reject(new TypeError('Network error')); };
        x.ontimeout = x.onerror;
        x.send(init.body);
      });
    }
    return oFetch.apply(this, arguments);
  };
})();
"""

ADMIN_BROADCAST_JS = r"""
(function () {
  function start() {
    if (document.getElementById('ft-broadcast-launcher')) return;
    var launcher = document.createElement('button');
    launcher.id = 'ft-broadcast-launcher';
    launcher.type = 'button';
    launcher.title = 'Everyone Message — টেনে সরাও, চাপলে খুলবে';
    launcher.setAttribute('aria-label', 'Everyone Message খুলুন');
    launcher.textContent = '✉';
    launcher.style.cssText = 'position:fixed;right:18px;bottom:22px;z-index:99990;width:58px;height:58px;border-radius:50%;padding:0;border:1px solid rgba(255,255,255,.55);background:linear-gradient(135deg,#27dca5,#568dff);color:#07152d;font-size:25px;font-weight:900;box-shadow:0 10px 30px rgba(0,0,0,.38),0 0 22px rgba(39,220,165,.28);cursor:grab;touch-action:none;user-select:none';
    var panel = document.createElement('section');
    panel.id = 'ft-broadcast-panel';
    panel.hidden = true;
    panel.style.cssText = 'position:fixed;z-index:99989;display:none;box-sizing:border-box;width:min(92vw,370px);max-height:min(78vh,620px);overflow:auto;padding:16px;border-radius:22px;background:rgba(10,18,48,.97);border:1px solid rgba(120,245,210,.45);box-shadow:0 16px 55px rgba(0,0,0,.48);color:#fff;font:14px system-ui,sans-serif;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px)';
    panel.innerHTML =
      '<div style="display:flex;align-items:center;justify-content:space-between;gap:10px;margin-bottom:5px">' +
        '<div style="font-weight:800;font-size:17px">Everyone Message</div>' +
        '<button type="button" id="ft-bclose" aria-label="বন্ধ করো" style="width:34px;height:34px;padding:0;border-radius:50%;background:#ffffff18;color:#fff;font-size:19px">×</button>' +
      '</div>' +
      '<div style="color:#aebbdc;font-size:12px;margin-bottom:12px">সব অ্যাপ ব্যবহারকারীর ফোনে নোটিফিকেশন পাঠাও</div>' +
      '<input id="ft-bpass" type="password" autocomplete="current-password" placeholder="Admin password" style="box-sizing:border-box;width:100%;padding:11px;border-radius:11px;border:1px solid #52618c;background:#111c40;color:white;margin-bottom:8px">' +
      '<input id="ft-btitle" maxlength="120" placeholder="নোটিফিকেশন Title" value="FAIRY TAIL" style="box-sizing:border-box;width:100%;padding:11px;border-radius:11px;border:1px solid #52618c;background:#111c40;color:white;margin-bottom:8px">' +
      '<textarea id="ft-bbody" maxlength="500" rows="3" placeholder="সবার জন্য মেসেজ লিখো..." style="box-sizing:border-box;width:100%;padding:11px;border-radius:11px;border:1px solid #52618c;background:#111c40;color:white;resize:vertical;margin-bottom:8px"></textarea>' +
      '<input id="ft-blink" type="url" maxlength="2048" placeholder="Check Here লিংক (ঐচ্ছিক)" style="box-sizing:border-box;width:100%;padding:11px;border-radius:11px;border:1px solid #52618c;background:#111c40;color:white;margin-bottom:10px">' +
      '<button id="ft-bsend" type="button" style="width:100%;padding:12px;border:0;border-radius:12px;background:linear-gradient(90deg,#27dca5,#568dff);color:#06152b;font-weight:900">সবাইকে পাঠাও</button>' +
      '<div id="ft-bstatus" aria-live="polite" style="font-size:12px;color:#b7c4e6;margin-top:9px"></div>' +
      '<div style="font-size:11px;color:#8796bd;margin-top:8px">গোল বাটনটি ধরে টেনে Admin Panel-এর যেকোনো জায়গায় সরাতে পারবে।</div>';
    document.body.appendChild(launcher);
    document.body.appendChild(panel);
    var $ = function(id) { return panel.querySelector('#ft-b' + id); };
    var moved = false, pointer = null, sx = 0, sy = 0, ox = 0, oy = 0;
    function clampPosition(left, top) {
      var margin = 8, maxX = Math.max(margin, window.innerWidth - launcher.offsetWidth - margin);
      var maxY = Math.max(margin, window.innerHeight - launcher.offsetHeight - margin);
      launcher.style.left = Math.max(margin, Math.min(maxX, left)) + 'px';
      launcher.style.top = Math.max(margin, Math.min(maxY, top)) + 'px';
      launcher.style.right = 'auto'; launcher.style.bottom = 'auto';
    }
    try {
      var saved = JSON.parse(localStorage.getItem('ft_broadcast_launcher_pos') || 'null');
      if (saved && Number.isFinite(saved.x) && Number.isFinite(saved.y)) clampPosition(saved.x, saved.y);
    } catch (e) {}
    function placePanel() {
      var r = launcher.getBoundingClientRect();
      var w = Math.min(370, window.innerWidth - 16);
      var h = Math.min(panel.scrollHeight || 440, window.innerHeight * .78);
      var left = Math.max(8, Math.min(window.innerWidth - w - 8, r.left + r.width - w));
      var top = r.top - h - 12;
      if (top < 8) top = Math.min(window.innerHeight - h - 8, r.bottom + 12);
      panel.style.width = 'min(92vw,370px)';
      panel.style.left = left + 'px'; panel.style.top = Math.max(8, top) + 'px';
    }
    function openPanel() { panel.hidden = false; panel.style.display = 'block'; placePanel(); launcher.setAttribute('aria-label','Everyone Message বন্ধ করুন'); }
    function closePanel() { panel.style.display = 'none'; panel.hidden = true; launcher.setAttribute('aria-label','Everyone Message খুলুন'); }
    launcher.addEventListener('pointerdown', function(e) {
      if (e.button !== undefined && e.button !== 0) return;
      pointer = e.pointerId; moved = false; sx = e.clientX; sy = e.clientY;
      var r = launcher.getBoundingClientRect(); ox = r.left; oy = r.top;
      launcher.style.cursor = 'grabbing';
      try { launcher.setPointerCapture(pointer); } catch (_) {}
    });
    launcher.addEventListener('pointermove', function(e) {
      if (pointer === null || e.pointerId !== pointer) return;
      var dx = e.clientX - sx, dy = e.clientY - sy;
      if (Math.abs(dx) + Math.abs(dy) > 6) moved = true;
      if (moved) { clampPosition(ox + dx, oy + dy); if (!panel.hidden) placePanel(); }
    });
    function endDrag(e) {
      if (pointer === null || (e && e.pointerId !== pointer)) return;
      if (moved) {
        var r = launcher.getBoundingClientRect();
        try { localStorage.setItem('ft_broadcast_launcher_pos', JSON.stringify({x:r.left,y:r.top})); } catch (_) {}
      }
      pointer = null; launcher.style.cursor = 'grab';
    }
    launcher.addEventListener('pointerup', endDrag);
    launcher.addEventListener('pointercancel', endDrag);
    launcher.addEventListener('click', function() {
      if (moved) { moved = false; return; }
      if (panel.hidden) openPanel(); else closePanel();
    });
    $('close').addEventListener('click', closePanel);
    window.addEventListener('resize', function() {
      var r = launcher.getBoundingClientRect();
      clampPosition(r.left, r.top);
      if (!panel.hidden) placePanel();
    });
    $('send').addEventListener('click', async function() {
      var pass = $('pass').value, title = $('title').value.trim(), body = $('body').value.trim(), link = $('link').value.trim();
      if (!pass || !title || !body) { $('status').textContent = 'Password, Title ও Message পূরণ করো।'; return; }
      $('send').disabled = true; $('send').textContent = 'পাঠানো হচ্ছে...';
      try {
        var login = await fetch('/api/admin/login', {method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({password:pass})});
        var lj = await login.json();
        if (!login.ok) throw new Error(lj.detail || 'Admin login failed');
        var response = await fetch('/api/admin/notifications/broadcast', {method:'POST',headers:{'Content-Type':'application/json','Authorization':'Bearer '+lj.access_token},body:JSON.stringify({title:title,body:body,link:link})});
        var result = await response.json();
        if (!response.ok) throw new Error(result.detail || 'মেসেজ পাঠানো যায়নি');
        $('status').textContent = 'সেভ: ' + result.stored + ' জন • Push সফল: ' + result.sent + ' • ব্যর্থ: ' + result.failed + (result.push_ready ? '' : ' • Firebase সেটআপ নেই');
        $('body').value = ''; $('link').value = '';
      } catch (e) { $('status').textContent = 'সমস্যা: ' + e.message; }
      finally { $('send').disabled = false; $('send').textContent = 'সবাইকে পাঠাও'; }
    });
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start); else start();
})();
"""

@app.get("/", response_class=HTMLResponse)
def home():
    page = STATIC / "index.html"
    html = page.read_text(encoding="utf-8") if page.is_file() else "<h2>FAIRY TAIL server is running ✅</h2>"
    # no-cache so a new index.html (e.g. the intro animation) shows up right after an update
    return HTMLResponse(html, headers={"Cache-Control": "no-cache, must-revalidate"})


@app.get("/admin", response_class=HTMLResponse)
def admin_page():
    page = STATIC / "admin.html"
    if not page.is_file():
        raise HTTPException(404, "admin.html পাওয়া যায়নি।")
    html = page.read_text(encoding="utf-8")
    tag = "<script>" + ADMIN_PROGRESS_JS + "</script><script>" + ADMIN_BROADCAST_JS + "</script>"
    # APK upload progress bar (percent, speed, time left) is added to the existing admin page.
    if "</body>" in html:
        return html.replace("</body>", tag + "</body>", 1)
    return html + tag


@app.get("/api/health")
def health():
    with db() as con:
        con.execute("SELECT 1").fetchone()
    return {"status": "ok", "app": APP_NAME, "stage": "chat-calls-v3.3", "firebase_ready": firebase_ready()}


@app.get("/api/app-info")
def app_info():
    filename = setting("download_filename")
    apk = DOWNLOADS / filename if filename else None
    available = bool(apk and apk.is_file())
    return {"name": setting("app_name", APP_NAME), "version": setting("version", "2.1.0"),
            "platform": "Android", "download_available": available,
            "download_path": "/download" if available else None,
            "message": setting("release_notes", ""),
            "invite_required": bool(GUILD_CODE)}


@app.get("/download")
def download_apk():
    filename = setting("download_filename")
    apk = DOWNLOADS / filename if filename else None
    if not apk or not apk.is_file():
        raise HTTPException(404, "এখনো APK প্রকাশ করা হয়নি।")
    return FileResponse(apk, media_type="application/vnd.android.package-archive",
                        filename=f"FAIRY-TAIL-{setting('version', '1.0.0')}.apk")


# ------------------------------------------------------------------ auth
@app.post("/api/register")
def register(body: RegisterBody):
    if GUILD_CODE and not hmac.compare_digest(body.invite_code.strip(), GUILD_CODE):
        raise HTTPException(403, "গিল্ডের Invite Code ভুল।")
    ident = body.identifier.strip()
    if len(ident) < 3 or len(ident) > 120 or not re.fullmatch(r"[A-Za-z0-9_.@+-]+", ident):
        raise HTTPException(400, "Username অথবা Email Address সঠিকভাবে দাও।")
    if len(body.password) < 8 or len(body.password) > 256:
        raise HTTPException(400, "পাসওয়ার্ড কমপক্ষে ৮ অক্ষরের হতে হবে।")
    name = body.display_name.strip()[:60]
    try:
        with db() as con:
            cur = con.execute("INSERT INTO users(identifier,password_hash,created_at) VALUES(?,?,?)",
                              (ident, pw_hash(body.password), int(time.time())))
            uid = cur.lastrowid
            if name:
                con.execute("INSERT OR IGNORE INTO profiles(user_id,display_name) VALUES(?,?)", (uid, name))
    except sqlite3.IntegrityError:
        raise HTTPException(409, "এই Username/Email দিয়ে আগে অ্যাকাউন্ট খোলা হয়েছে।")
    token = create_session(uid)
    return {"status": "ok", "approved": True, "user_id": uid, "identifier": ident,
            "access_token": token, "token_type": "bearer"}


@app.post("/api/login")
def login(body: AuthBody):
    ident = body.identifier.strip()
    with db() as con:
        user = con.execute("SELECT * FROM users WHERE identifier=? COLLATE NOCASE", (ident,)).fetchone()
    if not user or not pw_verify(body.password, user["password_hash"]):
        raise HTTPException(401, "Username/Email অথবা Password ভুল।")
    if user["banned"]:
        raise HTTPException(403, "এই অ্যাকাউন্টটি বন্ধ করা হয়েছে।")
    token = create_session(user["id"])
    return {"status": "ok", "approved": True, "user_id": user["id"], "identifier": user["identifier"],
            "access_token": token, "token_type": "bearer"}


@app.post("/api/logout")
def logout(authorization: Optional[str] = Header(default=None)):
    if not authorization or not authorization.startswith("Bearer "):
        return {"status": "ok"}
    token_hash = hashlib.sha256(authorization[7:].strip().encode()).hexdigest()
    with db() as con:
        con.execute("DELETE FROM sessions WHERE token_hash=?", (token_hash,))
    return {"status": "ok"}


@app.get("/api/me")
def me(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        user = con.execute("SELECT id,identifier,created_at FROM users WHERE id=?", (uid,)).fetchone()
    return {"status": "ok", "user": dict(user)}


# ------------------------------------------------------------------ notifications
@app.post("/api/notifications/register")
def register_device(body: DeviceTokenBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    token = body.token.strip()
    if len(token) < 30 or len(token) > 4096:
        raise HTTPException(400, "FCM Token সঠিক নয়।")
    platform = body.platform.strip().lower()[:20] or "android"
    with db() as con:
        con.execute("""INSERT INTO device_tokens(user_id,token,platform,updated_at)
            VALUES(?,?,?,?) ON CONFLICT(token) DO UPDATE SET
            user_id=excluded.user_id, platform=excluded.platform, updated_at=excluded.updated_at""",
                    (uid, token, platform, int(time.time())))
    return {"status": "ok"}


@app.delete("/api/notifications/unregister")
def unregister_device(body: DeviceTokenBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        con.execute("DELETE FROM device_tokens WHERE user_id=? AND token=?", (uid, body.token.strip()))
    return {"status": "ok"}


@app.get("/api/notifications")
def get_notifications(limit: int = 100, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    limit = max(1, min(limit, 100))
    with db() as con:
        rows = con.execute("""SELECT id,title,body,link,created_at,read_at FROM notifications
            WHERE user_id=? ORDER BY id DESC LIMIT ?""", (uid, limit)).fetchall()
        unread = con.execute("SELECT COUNT(*) n FROM notifications WHERE user_id=? AND read_at=0", (uid,)).fetchone()["n"]
    return {"notifications": [dict(r) for r in rows], "unread_count": unread}


@app.patch("/api/notifications/{notification_id}/read")
def mark_notification_read(notification_id: int, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        con.execute("UPDATE notifications SET read_at=? WHERE id=? AND user_id=? AND read_at=0",
                    (int(time.time()), notification_id, uid))
    return {"status": "ok"}


@app.post("/api/notifications/read-all")
def mark_all_notifications_read(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        con.execute("UPDATE notifications SET read_at=? WHERE user_id=? AND read_at=0", (int(time.time()), uid))
    return {"status": "ok"}


@app.post("/api/notifications/test")
def test_notification(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    result = send_push_to_users([uid], "FAIRY TAIL", "নোটিফিকেশন ঠিকভাবে কাজ করছে!", {"type": "test"})
    if result.get("reason") == "firebase_not_ready":
        raise HTTPException(503, "Firebase সেটআপ সম্পূর্ণ হয়নি।")
    return {"status": "ok", **result}


# ------------------------------------------------------------------ admin
@app.post("/api/admin/notifications/send")
def admin_send_notification(body: AdminPushBody, authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    if not body.title.strip() or not body.body.strip():
        raise HTTPException(400, "Title এবং message দিতে হবে।")
    with db() as con:
        user = con.execute("SELECT id FROM users WHERE id=? AND banned=0", (body.user_id,)).fetchone()
    if not user:
        raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
    result = send_push_to_users([body.user_id], body.title, body.body, body.data)
    if result.get("reason") == "firebase_not_ready":
        raise HTTPException(503, "Firebase সেটআপ সম্পূর্ণ হয়নি।")
    return {"status": "ok", **result}


@app.post("/api/admin/notifications/broadcast")
def admin_broadcast_notification(body: AdminBroadcastBody, authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    title, message = body.title.strip()[:120], body.body.strip()[:500]
    link = body.link.strip()[:2048]
    if not title or not message:
        raise HTTPException(400, "Title এবং message দিতে হবে।")
    if link and not re.match(r"^https?://", link, re.IGNORECASE):
        raise HTTPException(400, "Link অবশ্যই http:// অথবা https:// দিয়ে শুরু হতে হবে।")
    with db() as con:
        users = [r["id"] for r in con.execute("SELECT id FROM users WHERE banned=0").fetchall()]
        now = int(time.time())
        con.executemany("INSERT INTO notifications(user_id,title,body,link,created_at) VALUES(?,?,?,?,?)",
                        [(uid, title, message, link, now) for uid in users])
    result = send_push_to_users(users, title, message, {"type": "admin_broadcast", "link": link}, "fairy_notification")
    return {"status": "ok", "recipients": len(users), "stored": len(users),
            "push_ready": result.get("reason") != "firebase_not_ready",
            "push_reason": result.get("reason", ""), **result}


@app.post("/api/admin/login")
def admin_login(body: AdminLogin):
    if not ADMIN_PASSWORD:
        raise HTTPException(503, "Hosting Environment Variables-এ ADMIN_PASSWORD সেট করা হয়নি।")
    if not hmac.compare_digest(body.password, ADMIN_PASSWORD):
        raise HTTPException(401, "Admin Password ভুল।")
    return {"status": "ok", "access_token": create_session(is_admin=True), "token_type": "bearer"}


@app.get("/api/admin/summary")
def admin_summary(authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    with db() as con:
        total = con.execute("SELECT COUNT(*) n FROM users").fetchone()["n"]
        banned = con.execute("SELECT COUNT(*) n FROM users WHERE banned=1").fetchone()["n"]
    return {"total_users": total, "banned_users": banned, "app_name": setting("app_name", APP_NAME),
            "version": setting("version", "2.1.0"), "release_notes": setting("release_notes", "")}


@app.get("/api/admin/users")
def admin_users(authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    with db() as con:
        rows = con.execute("SELECT id,identifier,created_at,banned FROM users ORDER BY id DESC LIMIT 500").fetchall()
    return {"users": [dict(r) for r in rows]}


@app.patch("/api/admin/users/{user_id}")
def admin_update_user(user_id: int, body: UserUpdate, authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    with db() as con:
        cur = con.execute("UPDATE users SET banned=? WHERE id=?", (1 if body.banned else 0, user_id))
        if cur.rowcount == 0:
            raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
        if body.banned:
            con.execute("DELETE FROM sessions WHERE user_id=?", (user_id,))
    return {"status": "ok"}


async def _receive_upload(upload, dest: Path, limit: int):
    """Stream an uploaded file to disk in 1 MB chunks (never holds it all in RAM)."""
    total = 0
    with open(dest, "wb") as out:
        while True:
            chunk = await upload.read(1024 * 1024)
            if not chunk:
                break
            total += len(chunk)
            if total > limit:
                raise HTTPException(413, "ফাইল ১৫০ MB-এর বেশি হতে পারবে না। --split-per-abi দিয়ে ছোট APK বানাও।")
            out.write(chunk)
    return total


def _normalize_version(raw: str, current: str) -> str:
    raw = (raw or "").strip()
    if not raw:
        return current or "1.0.0"
    m = re.search(r"\d+(?:\.\d+){0,2}", raw)
    if not m:
        raise HTTPException(400, f"Version '{raw}' বোঝা যায়নি। 2.0.0-এর মতো লেখো।")
    parts = m.group(0).split(".")
    while len(parts) < 3:
        parts.append("0")
    return ".".join(str(int(p)) for p in parts)


def _extract_apk(src: Path, dest: Path):
    """Accept a real .apk, or a .zip that contains one (e.g. the GitHub Actions artifact)."""
    import zipfile
    if not zipfile.is_zipfile(src):
        raise HTTPException(400, "এটা APK বা ZIP ফাইল নয়। ফাইলটা ঠিকমতো সিলেক্ট করেছ কি না দেখো।")
    with zipfile.ZipFile(src) as zf:
        names = zf.namelist()
        if "AndroidManifest.xml" in names:          # already an APK
            os.replace(src, dest)
            return "apk"
        apks = [n for n in names if n.lower().endswith(".apk") and not n.endswith("/")]
        if not apks:
            raise HTTPException(400, "এই ZIP-এর ভেতরে কোনো .apk ফাইল পাওয়া যায়নি।")
        apks.sort(key=lambda n: zf.getinfo(n).file_size, reverse=True)
        total = 0
        with zf.open(apks[0]) as inner, open(dest, "wb") as out:
            while True:
                chunk = inner.read(1024 * 1024)
                if not chunk:
                    break
                total += len(chunk)
                if total > MAX_APK_BYTES:
                    raise HTTPException(413, "APK ১৫০ MB-এর বেশি হতে পারবে না।")
                out.write(chunk)
    return "zip"


@app.post("/api/admin/settings")
async def admin_settings(request: Request, authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    form = await request.form()
    version = _normalize_version(str(form.get("version") or ""), setting("version", "1.0.0"))
    notes = str(form.get("release_notes") or "")[:2000]

    upload = None
    for _key, val in form.multi_items():
        if hasattr(val, "filename") and getattr(val, "filename", ""):
            upload = val
            break

    # app name is fixed, so whatever the page sends is ignored instead of rejected
    set_setting("app_name", APP_NAME)
    set_setting("version", version)
    set_setting("release_notes", notes)

    if upload is not None:
        filename = "fairy-tail-release.apk"
        raw_tmp = DOWNLOADS / "upload.part"
        apk_tmp = DOWNLOADS / "release.part"
        try:
            size = await _receive_upload(upload, raw_tmp, MAX_APK_BYTES + 5 * 1024 * 1024)
            if size == 0:
                raise HTTPException(400, "আপলোড করা ফাইল খালি। আবার সিলেক্ট করো।")
            _extract_apk(raw_tmp, apk_tmp)
            os.replace(apk_tmp, DOWNLOADS / filename)
            set_setting("download_filename", filename)
        finally:
            for t in (raw_tmp, apk_tmp):
                try:
                    if t.exists():
                        t.unlink()
                except Exception:
                    pass
    return {"status": "ok", "version": version}


# ------------------------------------------------------------------ users & profile
@app.get("/api/users")
def list_users(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT u.id,u.identifier,u.last_seen,
            COALESCE(p.display_name,'') display_name, COALESCE(p.avatar_url,'') avatar_url,
            COALESCE(p.bio,'') bio
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0 ORDER BY u.identifier COLLATE NOCASE LIMIT 300""", (uid,)).fetchall()
    out = []
    for r in rows:
        d = dict(r)
        d["online"] = is_online(d["last_seen"])
        out.append(d)
    return {"users": out}


@app.get("/api/profile")
def get_profile(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        row = con.execute("""SELECT u.id,u.identifier,u.created_at,
            COALESCE(p.display_name,'') display_name, COALESCE(p.bio,'') bio,
            COALESCE(p.avatar_url,'') avatar_url, COALESCE(p.cover_url,'') cover_url
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""", (uid,)).fetchone()
    return {"profile": dict(row)}


@app.patch("/api/profile")
def update_profile(body: ProfileUpdate, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    values = body.model_dump(exclude_unset=True)
    allowed = {"display_name", "bio", "avatar_url", "cover_url"}
    if not values or set(values) - allowed:
        raise HTTPException(400, "প্রোফাইলের তথ্য দাও।")
    with db() as con:
        con.execute("INSERT OR IGNORE INTO profiles(user_id) VALUES(?)", (uid,))
        for key, value in values.items():
            value = (value or "").strip()
            if len(value) > 2000:
                raise HTTPException(400, "প্রোফাইলের লেখা অনেক বড়।")
            if key in ("avatar_url", "cover_url") and value and not value.startswith("/media/"):
                raise HTTPException(400, "ছবির ঠিকানা সঠিক নয়।")
            con.execute(f"UPDATE profiles SET {key}=? WHERE user_id=?", (value, uid))
    return {"status": "ok"}


# legacy feed/stories endpoints are kept so older clients keep working
@app.get("/api/feed")
def get_feed(authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT p.id,p.user_id,p.body,p.media_url,p.created_at,u.identifier,
            COALESCE(pr.display_name,'') display_name,COALESCE(pr.avatar_url,'') avatar_url
            FROM posts p JOIN users u ON u.id=p.user_id
            LEFT JOIN profiles pr ON pr.user_id=p.user_id
            WHERE u.banned=0 ORDER BY p.id DESC LIMIT 100""").fetchall()
    return {"posts": [dict(x) for x in rows]}


@app.post("/api/feed")
def create_post(body: PostCreate, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    text = body.body.strip()
    if not text and not body.media_url:
        raise HTTPException(400, "পোস্টে লেখা বা মিডিয়া যোগ করো।")
    if len(text) > 5000:
        raise HTTPException(400, "পোস্ট ৫০০০ অক্ষরের মধ্যে রাখো।")
    with db() as con:
        cur = con.execute("INSERT INTO posts(user_id,body,media_url,created_at) VALUES(?,?,?,?)",
                          (uid, text, body.media_url[:2000], int(time.time())))
    return {"status": "ok", "post_id": cur.lastrowid}


@app.get("/api/stories")
def get_stories(authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    cleanup_expired_content()
    with db() as con:
        rows = con.execute("""SELECT s.id,s.user_id,s.media_url,s.caption,s.created_at,u.identifier
            FROM stories s JOIN users u ON u.id=s.user_id
            WHERE u.banned=0 ORDER BY s.id DESC LIMIT 100""").fetchall()
    return {"stories": [dict(x) for x in rows]}


@app.post("/api/stories")
def create_story(body: StoryCreate, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if not body.media_url and not body.caption.strip():
        raise HTTPException(400, "Story-তে কিছু যোগ করো।")
    with db() as con:
        cur = con.execute("INSERT INTO stories(user_id,media_url,caption,created_at) VALUES(?,?,?,?)",
                          (uid, body.media_url[:2000], body.caption[:1000], int(time.time())))
    return {"status": "ok", "story_id": cur.lastrowid, "expires_in": 86400}


# ------------------------------------------------------------------ message cleanup
_LAST_CLEANUP = {"t": 0}


def _delete_media_file(url):
    try:
        if url and url.startswith("/media/"):
            f = MEDIA / url[7:]
            if f.parent == MEDIA and f.is_file():
                f.unlink()
    except Exception:
        pass


def cleanup_expired_content(force=False):
    now = int(time.time())
    if not force and now - _LAST_CLEANUP["t"] < 60:
        return
    _LAST_CLEANUP["t"] = now
    pub_cut = now - PUBLIC_TTL_HOURS * 3600
    dm_cut = now - DM_TTL_DAYS * 86400
    with db() as con:
        old = con.execute("""SELECT id,media_url FROM messages
            WHERE (room='public' AND created_at<?) OR (room='dm' AND created_at<?)""", (pub_cut, dm_cut)).fetchall()
        for r in old:
            _delete_media_file(r["media_url"])
        if old:
            ids = [(r["id"],) for r in old]
            con.executemany("DELETE FROM messages WHERE id=?", ids)
            con.executemany("DELETE FROM message_hidden WHERE message_id=?", ids)
        con.execute("DELETE FROM stories WHERE created_at<?", (now - 86400,))
        con.execute("DELETE FROM sessions WHERE expires_at<?", (now,))
        con.execute("DELETE FROM call_events WHERE created_at<?", (now - 86400,))


# ------------------------------------------------------------------ chat core
MSG_SELECT = """SELECT m.id,m.sender_id,m.receiver_id,m.created_at,m.reply_to,m.deleted,
    CASE WHEN m.deleted=1 THEN '' ELSE m.body END body,
    CASE WHEN m.deleted=1 THEN '' ELSE m.media_url END media_url,
    CASE WHEN m.deleted=1 THEN 'deleted' ELSE m.media_type END media_type,
    u.identifier, COALESCE(p.display_name,'') display_name, COALESCE(p.avatar_url,'') avatar_url,
    r.body reply_body, r.media_type reply_type, r.deleted reply_deleted, r.sender_id reply_sender_id,
    COALESCE(rp.display_name,'') reply_display, ru.identifier reply_identifier
    FROM messages m JOIN users u ON u.id=m.sender_id
    LEFT JOIN profiles p ON p.user_id=m.sender_id
    LEFT JOIN messages r ON r.id=m.reply_to
    LEFT JOIN users ru ON ru.id=r.sender_id
    LEFT JOIN profiles rp ON rp.user_id=r.sender_id """

HIDDEN_FILTER = " AND m.id NOT IN (SELECT message_id FROM message_hidden WHERE user_id=?) "


def shape_message(row):
    d = dict(row)
    reply = None
    if d.get("reply_to") and d.get("reply_sender_id") is not None:
        gone = bool(d.get("reply_deleted"))
        reply = {"id": d["reply_to"],
                 "sender": d.get("reply_display") or d.get("reply_identifier") or "",
                 "media_type": "deleted" if gone else (d.get("reply_type") or "text"),
                 "body": "" if gone else (d.get("reply_body") or "")[:120]}
    for k in ("reply_body", "reply_type", "reply_deleted", "reply_sender_id", "reply_display", "reply_identifier"):
        d.pop(k, None)
    d["reply"] = reply
    d["deleted"] = bool(d["deleted"])
    return d


def mark_read(con, uid, room_key, last_id):
    if last_id <= 0:
        return
    con.execute("""INSERT INTO chat_reads(user_id,room_key,last_id) VALUES(?,?,?)
        ON CONFLICT(user_id,room_key) DO UPDATE SET last_id=MAX(last_id,excluded.last_id)""",
                (uid, room_key, last_id))


def dm_key(a, b):
    return f"dm:{min(a, b)}:{max(a, b)}"


TYPING = {}


def typing_users(key, exclude_uid):
    now = time.time()
    return [u for (k, u), t in list(TYPING.items()) if k == key and u != exclude_uid and now - t < 5]


def validate_message(body: ChatMessage):
    mtype = (body.media_type or "text").strip().lower()
    if mtype not in ("text", "image", "voice", "sticker"):
        raise HTTPException(400, "মেসেজের ধরন সঠিক নয়।")
    text = (body.body or "").strip()
    url = (body.media_url or "").strip()
    if mtype == "text":
        if not text:
            raise HTTPException(400, "খালি মেসেজ পাঠানো যাবে না।")
        if len(text) > 5000:
            raise HTTPException(400, "মেসেজ ৫০০০ অক্ষরের মধ্যে রাখো।")
        url = ""
    elif mtype == "sticker":
        if not text or len(text) > 40:
            raise HTTPException(400, "স্টিকার সঠিক নয়।")
        url = ""
    else:
        if not url.startswith("/media/") or len(url) > 300 or ".." in url:
            raise HTTPException(400, "মিডিয়া ঠিকানা সঠিক নয়।")
        text = text[:500]
    return mtype, text, url


def check_reply_target(con, reply_to, room, uid, peer_id=None):
    if not reply_to:
        return None
    if room == "public":
        ok = con.execute("SELECT id FROM messages WHERE id=? AND room='public'", (reply_to,)).fetchone()
    else:
        ok = con.execute("""SELECT id FROM messages WHERE id=? AND room='dm' AND
            ((sender_id=? AND receiver_id=?) OR (sender_id=? AND receiver_id=?))""",
                         (reply_to, uid, peer_id, peer_id, uid)).fetchone()
    return reply_to if ok else None


def preview_text(mtype, text):
    if mtype == "image":
        return "📷 ছবি"
    if mtype == "voice":
        return "🎤 ভয়েস মেসেজ"
    if mtype == "sticker":
        return f"{text} স্টিকার"
    return text[:120]


def push_group_message(sender_id, sender_name, mtype, text):
    with db() as con:
        ids = [r["id"] for r in con.execute("SELECT id FROM users WHERE banned=0 AND id!=?", (sender_id,)).fetchall()]
    send_push_to_users(ids, "FAIRY TAIL গিল্ড", f"{sender_name}: {preview_text(mtype, text)}",
                       {"type": "group"})


def push_dm(peer_id, sender_id, sender_name, mtype, text):
    send_push_to_users([peer_id], sender_name, preview_text(mtype, text), {"type": "dm", "peer_id": sender_id})


# ------------------------------------------------------------------ chat list
@app.get("/api/chats")
def chat_list(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    cleanup_expired_content()
    with db() as con:
        users = con.execute("""SELECT u.id,u.identifier,u.last_seen,
            COALESCE(p.display_name,'') display_name, COALESCE(p.avatar_url,'') avatar_url
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0""", (uid,)).fetchall()

        last_rows = con.execute("""SELECT MAX(id) mid FROM (
            SELECT m.id, CASE WHEN m.sender_id=? THEN m.receiver_id ELSE m.sender_id END peer
            FROM messages m WHERE m.room='dm' AND (m.sender_id=? OR m.receiver_id=?)
            AND m.id NOT IN (SELECT message_id FROM message_hidden WHERE user_id=?)) GROUP BY peer""",
                                (uid, uid, uid, uid)).fetchall()
        last_by_peer = {}
        ids = [r["mid"] for r in last_rows if r["mid"]]
        if ids:
            ph = ",".join("?" for _ in ids)
            for m in con.execute(f"""SELECT id,sender_id,receiver_id,
                CASE WHEN deleted=1 THEN '' ELSE body END body,
                CASE WHEN deleted=1 THEN 'deleted' ELSE media_type END media_type, created_at
                FROM messages WHERE id IN ({ph})""", ids).fetchall():
                peer = m["receiver_id"] if m["sender_id"] == uid else m["sender_id"]
                last_by_peer[peer] = dict(m)

        unread_rows = con.execute("""SELECT m.sender_id peer, COUNT(*) n FROM messages m
            WHERE m.room='dm' AND m.receiver_id=? AND m.deleted=0
            AND m.id > COALESCE((SELECT last_id FROM chat_reads r WHERE r.user_id=? AND r.room_key='dm:'||m.sender_id),0)
            AND m.id NOT IN (SELECT message_id FROM message_hidden WHERE user_id=?)
            GROUP BY m.sender_id""", (uid, uid, uid)).fetchall()
        unread = {r["peer"]: r["n"] for r in unread_rows}

        g = con.execute("""SELECT m.id,m.sender_id,
            CASE WHEN m.deleted=1 THEN '' ELSE m.body END body,
            CASE WHEN m.deleted=1 THEN 'deleted' ELSE m.media_type END media_type, m.created_at,
            COALESCE(p.display_name,'') display_name, u.identifier
            FROM messages m JOIN users u ON u.id=m.sender_id LEFT JOIN profiles p ON p.user_id=m.sender_id
            WHERE m.room='public' AND m.id NOT IN (SELECT message_id FROM message_hidden WHERE user_id=?)
            ORDER BY m.id DESC LIMIT 1""", (uid,)).fetchone()
        g_unread = con.execute("""SELECT COUNT(*) n FROM messages m WHERE m.room='public' AND m.sender_id!=? AND m.deleted=0
            AND m.id > COALESCE((SELECT last_id FROM chat_reads WHERE user_id=? AND room_key='public'),0)""",
                               (uid, uid)).fetchone()["n"]
        member_count = con.execute("SELECT COUNT(*) n FROM users WHERE banned=0").fetchone()["n"]

    chats = []
    for u in users:
        d = dict(u)
        d["online"] = is_online(d["last_seen"])
        d["last_message"] = last_by_peer.get(d["id"])
        d["unread"] = unread.get(d["id"], 0)
        chats.append(d)
    chats.sort(key=lambda c: (c["last_message"] is None,
                              -(c["last_message"]["created_at"] if c["last_message"] else 0),
                              (c["display_name"] or c["identifier"]).lower()))
    group = {"last_message": dict(g) if g else None, "unread": g_unread, "members": member_count,
             "title": "FAIRY TAIL গিল্ড"}
    return {"group": group, "chats": chats,
            "retention": {"group_hours": PUBLIC_TTL_HOURS, "dm_days": DM_TTL_DAYS}}


# ------------------------------------------------------------------ group chat
@app.get("/api/chat/public")
def public_messages(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    cleanup_expired_content()
    with db() as con:
        rows = con.execute(MSG_SELECT + " WHERE m.room='public' " + HIDDEN_FILTER +
                           " ORDER BY m.id DESC LIMIT 120", (uid,)).fetchall()
        msgs = [shape_message(r) for r in reversed(rows)]
        if msgs:
            mark_read(con, uid, "public", max(m["id"] for m in msgs))
        names = []
        for tu in typing_users("public", uid):
            row = con.execute("""SELECT u.identifier, COALESCE(p.display_name,'') display_name FROM users u
                LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""", (tu,)).fetchone()
            if row:
                names.append(user_name(row))
        online = con.execute("SELECT COUNT(*) n FROM users WHERE banned=0 AND last_seen>?",
                             (int(time.time()) - ONLINE_WINDOW,)).fetchone()["n"]
    return {"messages": msgs, "typing": names, "online_count": online,
            "retention_hours": PUBLIC_TTL_HOURS}


@app.post("/api/chat/public")
def send_public_message(body: ChatMessage, background: BackgroundTasks,
                        authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    mtype, text, url = validate_message(body)
    with db() as con:
        reply = check_reply_target(con, body.reply_to, "public", uid)
        cur = con.execute("""INSERT INTO messages(sender_id,room,body,media_url,media_type,created_at,reply_to)
            VALUES(?,'public',?,?,?,?,?)""", (uid, text, url, mtype, int(time.time()), reply))
        me_row = con.execute("""SELECT u.identifier, COALESCE(p.display_name,'') display_name FROM users u
            LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""", (uid,)).fetchone()
        mark_read(con, uid, "public", cur.lastrowid)
    TYPING.pop(("public", uid), None)
    background.add_task(push_group_message, uid, user_name(me_row), mtype, text)
    return {"status": "ok", "message_id": cur.lastrowid}


# ------------------------------------------------------------------ private chat
@app.get("/api/chat/dm/{peer_id}")
def dm_messages(peer_id: int, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if peer_id == uid:
        raise HTTPException(400, "নিজের সাথে DM করা যাবে না।")
    cleanup_expired_content()
    with db() as con:
        peer = con.execute("""SELECT u.id,u.identifier,u.last_seen,COALESCE(p.display_name,'') display_name,
            COALESCE(p.avatar_url,'') avatar_url FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id=? AND u.banned=0""", (peer_id,)).fetchone()
        if not peer:
            raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
        rows = con.execute(MSG_SELECT + """ WHERE m.room='dm' AND
            ((m.sender_id=? AND m.receiver_id=?) OR (m.sender_id=? AND m.receiver_id=?))""" + HIDDEN_FILTER +
                           " ORDER BY m.id DESC LIMIT 120", (uid, peer_id, peer_id, uid, uid)).fetchall()
        msgs = [shape_message(r) for r in reversed(rows)]
        incoming = [m["id"] for m in msgs if m["sender_id"] == peer_id]
        if incoming:
            mark_read(con, uid, f"dm:{peer_id}", max(incoming))
        pr = con.execute("SELECT last_id FROM chat_reads WHERE user_id=? AND room_key=?",
                         (peer_id, f"dm:{uid}")).fetchone()
        peer_read = pr["last_id"] if pr else 0
    p = dict(peer)
    return {"messages": msgs, "peer_read_id": peer_read,
            "typing": bool(typing_users(dm_key(uid, peer_id), uid)),
            "peer": {"id": p["id"], "identifier": p["identifier"], "display_name": p["display_name"],
                     "avatar_url": p["avatar_url"], "last_seen": p["last_seen"],
                     "online": is_online(p["last_seen"])},
            "retention_days": DM_TTL_DAYS}


@app.post("/api/chat/dm/{peer_id}")
def send_dm(peer_id: int, body: ChatMessage, background: BackgroundTasks,
            authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if peer_id == uid:
        raise HTTPException(400, "নিজের সাথে DM করা যাবে না।")
    mtype, text, url = validate_message(body)
    with db() as con:
        peer = con.execute("SELECT id FROM users WHERE id=? AND banned=0", (peer_id,)).fetchone()
        if not peer:
            raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
        reply = check_reply_target(con, body.reply_to, "dm", uid, peer_id)
        cur = con.execute("""INSERT INTO messages(sender_id,receiver_id,room,body,media_url,media_type,created_at,reply_to)
            VALUES(?,?,'dm',?,?,?,?,?)""", (uid, peer_id, text, url, mtype, int(time.time()), reply))
        me_row = con.execute("""SELECT u.identifier, COALESCE(p.display_name,'') display_name FROM users u
            LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""", (uid,)).fetchone()
        mark_read(con, uid, f"dm:{peer_id}", 0)
    TYPING.pop((dm_key(uid, peer_id), uid), None)
    background.add_task(push_dm, peer_id, uid, user_name(me_row), mtype, text)
    return {"status": "ok", "message_id": cur.lastrowid, "expires_in": DM_TTL_DAYS * 86400}


@app.post("/api/chat/typing")
def chat_typing(body: TypingBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    room = body.room.strip()
    if room == "public":
        TYPING[("public", uid)] = time.time()
    elif room.startswith("dm:") and room[3:].isdigit():
        TYPING[(dm_key(uid, int(room[3:])), uid)] = time.time()
    else:
        raise HTTPException(400, "রুম সঠিক নয়।")
    if len(TYPING) > 2000:
        cut = time.time() - 30
        for k in [k for k, t in TYPING.items() if t < cut]:
            TYPING.pop(k, None)
    return {"status": "ok"}


@app.delete("/api/chat/message/{message_id}")
def delete_message(message_id: int, scope: str = "everyone",
                   authorization: Optional[str] = Header(default=None)):
    """scope=everyone: only the sender can unsend. scope=me: hide it just for the caller."""
    uid = current_user_id(authorization)
    with db() as con:
        m = con.execute("SELECT * FROM messages WHERE id=?", (message_id,)).fetchone()
        if not m:
            raise HTTPException(404, "মেসেজ পাওয়া যায়নি।")
        if scope == "me":
            if m["room"] == "dm" and uid not in (m["sender_id"], m["receiver_id"]):
                raise HTTPException(403, "অনুমতি নেই।")
            con.execute("INSERT OR IGNORE INTO message_hidden(user_id,message_id) VALUES(?,?)", (uid, message_id))
            return {"status": "ok", "scope": "me"}
        if m["sender_id"] != uid:
            raise HTTPException(403, "শুধু নিজের মেসেজ সবার জন্য মুছতে পারবে।")
        _delete_media_file(m["media_url"])
        con.execute("UPDATE messages SET deleted=1, body='', media_url='' WHERE id=?", (message_id,))
    return {"status": "ok", "scope": "everyone"}


# ------------------------------------------------------------------ media uploads
VOICE_MIME_EXT = {
    "audio/mp4": ".m4a", "audio/m4a": ".m4a", "audio/x-m4a": ".m4a", "audio/mp4a-latm": ".m4a",
    "audio/aac": ".aac", "audio/mpeg": ".mp3", "audio/ogg": ".ogg", "audio/opus": ".opus",
    "audio/webm": ".webm", "audio/wav": ".wav", "audio/x-wav": ".wav", "audio/3gpp": ".3gp",
}
VOICE_EXTS = {".m4a", ".aac", ".mp3", ".ogg", ".opus", ".webm", ".wav", ".3gp"}


@app.post("/api/chat/voice")
async def upload_voice_message(file: UploadFile = File(...), authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    mime = (file.content_type or "").split(";")[0].strip().lower()
    ext = VOICE_MIME_EXT.get(mime)
    if not ext:
        guess = Path(file.filename or "").suffix.lower()
        if guess in VOICE_EXTS:
            ext = guess
    if not ext:
        raise HTTPException(415, "সমর্থিত অডিও ফরম্যাটে ভয়েস মেসেজ পাঠাও।")
    data = await file.read(MAX_VOICE_BYTES + 1)
    if not data:
        raise HTTPException(400, "অডিও ফাইল খালি।")
    if len(data) > MAX_VOICE_BYTES:
        raise HTTPException(413, "ভয়েস মেসেজ সর্বোচ্চ ১৫ MB হতে পারবে।")
    filename = secrets.token_urlsafe(24) + ext
    (MEDIA / filename).write_bytes(data)
    return {"status": "ok", "media_url": f"/media/{filename}", "media_type": "voice", "size": len(data)}


def sniff_image(data: bytes):
    if data.startswith(b"\xff\xd8\xff"):
        return ".jpg"
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return ".png"
    if data[:4] == b"GIF8":
        return ".gif"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return ".webp"
    return None


@app.post("/api/chat/image")
async def upload_image(file: UploadFile = File(...), authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    data = await file.read(MAX_IMAGE_BYTES + 1)
    if not data:
        raise HTTPException(400, "ছবির ফাইল খালি।")
    if len(data) > MAX_IMAGE_BYTES:
        raise HTTPException(413, "ছবি সর্বোচ্চ ১০ MB হতে পারবে।")
    ext = sniff_image(data)
    if not ext:
        raise HTTPException(415, "শুধু JPG, PNG, WEBP বা GIF ছবি পাঠানো যাবে।")
    filename = secrets.token_urlsafe(24) + ext
    (MEDIA / filename).write_bytes(data)
    return {"status": "ok", "media_url": f"/media/{filename}", "media_type": "image", "size": len(data)}


# ------------------------------------------------------------------ voice calls (WebRTC signaling)
def ice_servers():
    servers = [{"urls": ["stun:stun.l.google.com:19302", "stun:stun1.l.google.com:19302"]}]
    turn = os.environ.get("TURN_URL", "").strip()
    if turn:
        servers.append({"urls": [u.strip() for u in turn.split(",") if u.strip()],
                        "username": os.environ.get("TURN_USERNAME", ""),
                        "credential": os.environ.get("TURN_CREDENTIAL", "")})
    return servers


def expire_calls(con, now):
    con.execute("UPDATE calls SET status='missed',updated_at=? WHERE status='ringing' AND created_at<?",
                (now, now - 60))
    con.execute("UPDATE calls SET status='ended',updated_at=? WHERE status='accepted' AND updated_at<?",
                (now, now - 60))


@app.get("/api/calls/config")
def call_config(authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    return {"ice_servers": ice_servers()}


@app.post("/api/calls/{peer_id}")
def start_voice_call(peer_id: int, background: BackgroundTasks,
                     authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if peer_id == uid:
        raise HTTPException(400, "নিজেকে কল করা যাবে না।")
    now = int(time.time())
    with db() as con:
        peer = con.execute("SELECT id,last_seen FROM users WHERE id=? AND banned=0", (peer_id,)).fetchone()
        if not peer:
            raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
        peer_online = is_online(peer["last_seen"])
        expire_calls(con, now)
        busy = con.execute("""SELECT id FROM calls WHERE status IN ('ringing','accepted')
            AND (caller_id=? OR callee_id=?) LIMIT 1""", (peer_id, peer_id)).fetchone()
        if busy:
            raise HTTPException(409, "এই ব্যবহারকারী এখন অন্য কলে ব্যস্ত আছে।")
        # starting a new call ends any stale call of the caller
        con.execute("""UPDATE calls SET status='ended',updated_at=? WHERE status IN ('ringing','accepted')
            AND (caller_id=? OR callee_id=?)""", (now, uid, uid))
        call_id = secrets.token_urlsafe(18)
        con.execute("""INSERT INTO calls(id,caller_id,callee_id,status,created_at,updated_at)
            VALUES(?,?,?,'ringing',?,?)""", (call_id, uid, peer_id, now, now))
        me_row = con.execute("""SELECT u.identifier, COALESCE(p.display_name,'') display_name FROM users u
            LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""", (uid,)).fetchone()
    background.add_task(send_push_to_users, [peer_id], "ইনকামিং ভয়েস কল",
                        f"{user_name(me_row)} তোমাকে কল করছে।",
                        {"type": "incoming_call", "call_id": call_id, "caller_id": uid}, "fairy_ring")
    return {"status": "ok", "call_id": call_id, "call_status": "ringing", "peer_online": peer_online}


@app.get("/api/calls/incoming")
def incoming_voice_calls(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    now = int(time.time())
    with db() as con:
        expire_calls(con, now)
        rows = con.execute("""SELECT c.id call_id,c.caller_id,c.created_at,u.identifier,
            COALESCE(p.display_name,'') display_name,COALESCE(p.avatar_url,'') avatar_url
            FROM calls c JOIN users u ON u.id=c.caller_id
            LEFT JOIN profiles p ON p.user_id=u.id
            WHERE c.callee_id=? AND c.status='ringing' ORDER BY c.created_at DESC LIMIT 5""", (uid,)).fetchall()
    return {"calls": [dict(r) for r in rows]}


@app.get("/api/calls/history")
def call_history(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    now = int(time.time())
    with db() as con:
        expire_calls(con, now)
        rows = con.execute("""SELECT c.id call_id,c.caller_id,c.callee_id,c.status,c.created_at,c.accepted_at,c.updated_at,
            u.id peer_id,u.identifier,COALESCE(p.display_name,'') display_name,COALESCE(p.avatar_url,'') avatar_url
            FROM calls c JOIN users u ON u.id = CASE WHEN c.caller_id=? THEN c.callee_id ELSE c.caller_id END
            LEFT JOIN profiles p ON p.user_id=u.id
            WHERE c.caller_id=? OR c.callee_id=? ORDER BY c.created_at DESC LIMIT 60""", (uid, uid, uid)).fetchall()
    out = []
    for r in rows:
        d = dict(r)
        outgoing = d["caller_id"] == uid
        connected = d["accepted_at"] > 0
        if connected:
            outcome = "connected"
        elif d["status"] in ("ringing", "accepted"):
            outcome = "ongoing"
        elif outgoing:
            outcome = "rejected" if d["status"] == "rejected" else "no_answer"
        else:
            outcome = "declined" if d["status"] == "rejected" else "missed"
        out.append({"call_id": d["call_id"], "peer_id": d["peer_id"], "identifier": d["identifier"],
                    "display_name": d["display_name"], "avatar_url": d["avatar_url"],
                    "direction": "outgoing" if outgoing else "incoming", "outcome": outcome,
                    "duration": max(0, d["updated_at"] - d["accepted_at"]) if connected else 0,
                    "created_at": d["created_at"]})
    return {"calls": out}


@app.get("/api/calls/{call_id}/events")
def get_call_events(call_id: str, after_id: int = 0, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    now = int(time.time())
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        if call["status"] == "ringing" and call["created_at"] < now - 60:
            con.execute("UPDATE calls SET status='missed',updated_at=? WHERE id=?", (now, call_id))
            call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if call["status"] == "accepted":   # heartbeat while someone is polling
            con.execute("UPDATE calls SET updated_at=? WHERE id=?", (now, call_id))
        rows = con.execute("""SELECT id,sender_id,event_type,payload,created_at
            FROM call_events WHERE call_id=? AND sender_id!=? AND id>?
            ORDER BY id ASC LIMIT 100""", (call_id, uid, max(0, after_id))).fetchall()
    result = []
    for row in rows:
        item = dict(row)
        try:
            item["payload"] = json.loads(item["payload"])
        except Exception:
            item["payload"] = {}
        result.append(item)
    return {"events": result, "call_status": call["status"]}


@app.post("/api/calls/{call_id}/events")
def send_call_event(call_id: str, body: CallEventBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if body.event_type not in ("offer", "answer", "ice", "renegotiate"):
        raise HTTPException(400, "কল ইভেন্ট সঠিক নয়।")
    payload = json.dumps(body.payload, separators=(",", ":"))
    if len(payload) > 20000:
        raise HTTPException(413, "কল ডেটা অনেক বড়।")
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        if call["status"] not in ("ringing", "accepted"):
            raise HTTPException(409, "কলটি আর সক্রিয় নেই।")
        cur = con.execute("""INSERT INTO call_events(call_id,sender_id,event_type,payload,created_at)
            VALUES(?,?,?,?,?)""", (call_id, uid, body.event_type, payload, int(time.time())))
        con.execute("UPDATE calls SET updated_at=? WHERE id=?", (int(time.time()), call_id))
    return {"status": "ok", "event_id": cur.lastrowid}


@app.patch("/api/calls/{call_id}")
def update_call_status(call_id: str, body: CallStatusBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if body.status not in ("accepted", "rejected", "ended"):
        raise HTTPException(400, "কলের অবস্থা সঠিক নয়।")
    now = int(time.time())
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        if body.status == "accepted":
            if uid != call["callee_id"] or call["status"] != "ringing":
                raise HTTPException(409, "এই কল গ্রহণ করা যাচ্ছে না।")
            con.execute("UPDATE calls SET status='accepted',accepted_at=?,updated_at=? WHERE id=?",
                        (now, now, call_id))
        elif body.status == "rejected":
            if uid != call["callee_id"] or call["status"] != "ringing":
                raise HTTPException(409, "এই কল প্রত্যাখ্যান করা যাচ্ছে না।")
            con.execute("UPDATE calls SET status='rejected',updated_at=? WHERE id=?", (now, call_id))
        else:
            if call["status"] not in ("ringing", "accepted"):
                return {"status": "ok", "call_status": call["status"]}   # already finished: not an error
            con.execute("UPDATE calls SET status='ended',updated_at=? WHERE id=?", (now, call_id))
    return {"status": "ok", "call_status": body.status}


if __name__ == "__main__":
    port_value = (os.environ.get("PORT") or os.environ.get("SERVER_PORT")
                  or os.environ.get("APP_PORT") or "26121")
    port = int(port_value)
    print(f"Starting FAIRY TAIL API on 0.0.0.0:{port}", flush=True)
    uvicorn.run(app, host="0.0.0.0", port=port)