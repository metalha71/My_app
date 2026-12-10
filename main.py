import os, sqlite3, secrets, hashlib, hmac, time, re, json
from pathlib import Path
from typing import Optional
from fastapi import FastAPI, HTTPException, Header, UploadFile, File, Form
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

ROOT = Path(__file__).parent
STATIC = ROOT / "static"
DOWNLOADS = ROOT / "downloads"
MEDIA = ROOT / "media"
DATA = Path(os.environ.get("DATA_DIR", str(ROOT / "data")))
DB = DATA / "firey_tail.db"
DOWNLOADS.mkdir(parents=True, exist_ok=True)
MEDIA.mkdir(parents=True, exist_ok=True)
DATA.mkdir(parents=True, exist_ok=True)
STATIC.mkdir(parents=True, exist_ok=True)
APP_NAME = "FAIRY TAIL"
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "")
SESSION_SECONDS = 60 * 60 * 24 * 14
MAX_APK_BYTES = 150 * 1024 * 1024
MAX_VOICE_BYTES = 15 * 1024 * 1024

app = FastAPI(title="FAIRY TAIL API", version="2.1.0")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_credentials=False,
                   allow_methods=["GET", "POST", "PATCH", "DELETE"], allow_headers=["*"])
app.mount("/static", StaticFiles(directory=STATIC), name="static")
app.mount("/media", StaticFiles(directory=MEDIA), name="media")

def db():
    con = sqlite3.connect(DB)
    con.row_factory = sqlite3.Row
    return con

def init_db():
    with db() as con:
        con.execute("""CREATE TABLE IF NOT EXISTS users(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            identifier TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            banned INTEGER NOT NULL DEFAULT 0
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS sessions(
            token_hash TEXT PRIMARY KEY, user_id INTEGER, is_admin INTEGER NOT NULL,
            expires_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS settings(
            key TEXT PRIMARY KEY, value TEXT NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS device_tokens(
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id INTEGER NOT NULL,
            token TEXT NOT NULL UNIQUE,
            platform TEXT NOT NULL DEFAULT 'android',
            updated_at INTEGER NOT NULL
        )""")
        con.execute("CREATE INDEX IF NOT EXISTS idx_device_tokens_user ON device_tokens(user_id)")

        con.execute("""CREATE TABLE IF NOT EXISTS profiles(
            user_id INTEGER PRIMARY KEY, display_name TEXT NOT NULL DEFAULT '',
            bio TEXT NOT NULL DEFAULT '', avatar_url TEXT NOT NULL DEFAULT '',
            cover_url TEXT NOT NULL DEFAULT ''
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS messages(
            id INTEGER PRIMARY KEY AUTOINCREMENT, sender_id INTEGER NOT NULL,
            receiver_id INTEGER, room TEXT NOT NULL, body TEXT NOT NULL DEFAULT '',
            media_url TEXT NOT NULL DEFAULT '', media_type TEXT NOT NULL DEFAULT 'text',
            created_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS chat_groups(
            id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL,
            owner_id INTEGER NOT NULL, created_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS chat_group_members(
            group_id INTEGER NOT NULL, user_id INTEGER NOT NULL,
            role TEXT NOT NULL DEFAULT 'member', joined_at INTEGER NOT NULL,
            PRIMARY KEY(group_id,user_id)
        )""")
        con.execute("CREATE INDEX IF NOT EXISTS idx_group_members_user ON chat_group_members(user_id)")
        con.execute("""CREATE TABLE IF NOT EXISTS posts(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            body TEXT NOT NULL, media_url TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS stories(
            id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL,
            media_url TEXT NOT NULL DEFAULT '', caption TEXT NOT NULL DEFAULT '', created_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS calls(
            id TEXT PRIMARY KEY, caller_id INTEGER NOT NULL, callee_id INTEGER NOT NULL,
            status TEXT NOT NULL DEFAULT 'ringing', created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        )""")
        con.execute("""CREATE TABLE IF NOT EXISTS call_events(
            id INTEGER PRIMARY KEY AUTOINCREMENT, call_id TEXT NOT NULL,
            sender_id INTEGER NOT NULL, event_type TEXT NOT NULL,
            payload TEXT NOT NULL DEFAULT '{}', created_at INTEGER NOT NULL
        )""")
        defaults = {"app_name": APP_NAME, "version": "1.0.0",
                    "release_notes": "প্রথম সংস্করণ", "download_filename": ""}
        for k,v in defaults.items():
            con.execute("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)",(k,v))
        # Migrate the legacy name while preserving any custom app name.
        con.execute(
            "UPDATE settings SET value=? WHERE key='app_name' AND value='Firey Tail'",
            (APP_NAME,)
        )
init_db()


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


def send_push_to_users(user_ids, title, body, data=None):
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
            android=messaging.AndroidConfig(priority="high"),
        )
        try:
            response = messaging.send_each_for_multicast(msg)
            sent += response.success_count
            failed += response.failure_count
            invalid = []
            for row, result in zip(batch, response.responses):
                if not result.success and result.exception and getattr(result.exception, "code", "") in (
                    "messaging/registration-token-not-registered", "messaging/invalid-registration-token"
                ):
                    invalid.append(row["id"])
            if invalid:
                with db() as con:
                    con.executemany("DELETE FROM device_tokens WHERE id=?", [(x,) for x in invalid])
        except Exception as exc:
            failed += len(batch)
            print(f"Firebase send failed: {exc}", flush=True)
    return {"sent": sent, "failed": failed}

def setting(key, default=""):
    with db() as con:
        row=con.execute("SELECT value FROM settings WHERE key=?",(key,)).fetchone()
        return row["value"] if row else default

def set_setting(key, value):
    with db() as con:
        con.execute("INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",(key,str(value)))

def pw_hash(password: str) -> str:
    salt=secrets.token_bytes(16)
    digest=hashlib.scrypt(password.encode(), salt=salt, n=2**14, r=8, p=1)
    return salt.hex()+":"+digest.hex()

def pw_verify(password, stored):
    try:
        salt_hex, digest_hex=stored.split(":",1)
        actual=hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt_hex), n=2**14, r=8, p=1)
        return hmac.compare_digest(actual.hex(), digest_hex)
    except Exception:
        return False

def create_session(user_id=None, is_admin=False):
    token=secrets.token_urlsafe(36)
    token_hash=hashlib.sha256(token.encode()).hexdigest()
    with db() as con:
        con.execute("INSERT INTO sessions(token_hash,user_id,is_admin,expires_at) VALUES(?,?,?,?)",
                    (token_hash,user_id,1 if is_admin else 0,int(time.time())+SESSION_SECONDS))
    return token

def session_from_header(authorization: Optional[str], admin=False):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401,"আবার লগইন করো।")
    token=authorization[7:].strip()
    token_hash=hashlib.sha256(token.encode()).hexdigest()
    with db() as con:
        row=con.execute("SELECT * FROM sessions WHERE token_hash=? AND expires_at>?",(token_hash,int(time.time()))).fetchone()
    if not row or (admin and not row["is_admin"]):
        raise HTTPException(401,"সেশন সঠিক নয় বা মেয়াদ শেষ।")
    if row["user_id"]:
        with db() as con:
            u=con.execute("SELECT banned FROM users WHERE id=?",(row["user_id"],)).fetchone()
        if not u or u["banned"]:
            raise HTTPException(403,"এই অ্যাকাউন্টটি বন্ধ করা হয়েছে।")
    return row

class AuthBody(BaseModel):
    identifier: str
    password: str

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

@app.get("/", response_class=HTMLResponse)
def home():
    return (STATIC/"index.html").read_text(encoding="utf-8")

@app.get("/admin", response_class=HTMLResponse)
def admin_page():
    return (STATIC/"admin.html").read_text(encoding="utf-8")

@app.get("/api/health")
def health():
    with db() as con:
        con.execute("SELECT 1").fetchone()
    return {"status":"ok","app":APP_NAME,"stage":"auth-api-v2.2-push",
            "firebase_ready": firebase_ready()}

@app.get("/api/app-info")
def app_info():
    filename=setting("download_filename")
    apk=DOWNLOADS/filename if filename else None
    available=bool(apk and apk.is_file())
    return {"name":setting("app_name",APP_NAME),"version":setting("version","1.0.0"),
            "platform":"Android","download_available":available,
            "download_path":"/download" if available else None,
            "message":setting("release_notes","")}

@app.get("/download")
def download_apk():
    filename=setting("download_filename")
    apk=DOWNLOADS/filename if filename else None
    if not apk or not apk.is_file():
        raise HTTPException(404,"এখনো APK প্রকাশ করা হয়নি।")
    return FileResponse(apk,media_type="application/vnd.android.package-archive",
                        filename=f"FAIRY-TAIL-{setting('version','1.0.0')}.apk")

@app.post("/api/register")
def register(body: AuthBody):
    ident=body.identifier.strip()
    if len(ident)<3 or len(ident)>120 or not re.fullmatch(r"[A-Za-z0-9_.@+-]+",ident):
        raise HTTPException(400,"Username অথবা Email Address সঠিকভাবে দাও।")
    if len(body.password)<8 or len(body.password)>256:
        raise HTTPException(400,"পাসওয়ার্ড কমপক্ষে ৮ অক্ষরের হতে হবে।")
    try:
        with db() as con:
            cur=con.execute("INSERT INTO users(identifier,password_hash,created_at) VALUES(?,?,?)",
                            (ident,pw_hash(body.password),int(time.time())))
            uid=cur.lastrowid
    except sqlite3.IntegrityError:
        raise HTTPException(409,"এই Username/Email দিয়ে আগে অ্যাকাউন্ট খোলা হয়েছে।")
    token=create_session(uid)
    return {"status":"ok","approved":True,"identifier":ident,"access_token":token,"token_type":"bearer"}

@app.post("/api/login")
def login(body: AuthBody):
    ident=body.identifier.strip()
    with db() as con:
        user=con.execute("SELECT * FROM users WHERE identifier=? COLLATE NOCASE",(ident,)).fetchone()
    if not user or not pw_verify(body.password,user["password_hash"]):
        raise HTTPException(401,"Username/Email অথবা Password ভুল।")
    if user["banned"]:
        raise HTTPException(403,"এই অ্যাকাউন্টটি বন্ধ করা হয়েছে।")
    token=create_session(user["id"])
    return {"status":"ok","approved":True,"identifier":user["identifier"],"access_token":token,"token_type":"bearer"}

@app.post("/api/logout")
def logout(authorization: Optional[str]=Header(default=None)):
    if not authorization or not authorization.startswith("Bearer "):
        return {"status":"ok"}
    token_hash=hashlib.sha256(authorization[7:].strip().encode()).hexdigest()
    with db() as con: con.execute("DELETE FROM sessions WHERE token_hash=?",(token_hash,))
    return {"status":"ok"}

@app.get("/api/me")
def me(authorization: Optional[str]=Header(default=None)):
    row=session_from_header(authorization)
    with db() as con: user=con.execute("SELECT id,identifier,created_at FROM users WHERE id=?",(row["user_id"],)).fetchone()
    return {"status":"ok","user":dict(user)}

@app.post("/api/notifications/register")
def register_device(body: DeviceTokenBody, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    token = body.token.strip()
    if len(token) < 30 or len(token) > 4096:
        raise HTTPException(400, "FCM Token সঠিক নয়।")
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

@app.post("/api/notifications/test")
def test_notification(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    result = send_push_to_users([uid], "FAIRY TAIL", "নোটিফিকেশন ঠিকভাবে কাজ করছে!", {"type": "test"})
    if result.get("reason") == "firebase_not_ready":
        raise HTTPException(503, "Firebase সেটআপ সম্পূর্ণ হয়নি।")
    return {"status": "ok", **result}

@app.post("/api/admin/notifications/send")
def admin_send_notification(body: AdminPushBody, authorization: Optional[str] = Header(default=None)):
    session_from_header(authorization, admin=True)
    if not body.title.strip() or not body.body.strip():
        raise HTTPException(400, "Title এবং message দিতে হবে।")
    with db() as con:
        user = con.execute("SELECT id FROM users WHERE id=? AND banned=0", (body.user_id,)).fetchone()
    if not user:
        raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
    result = send_push_to_users([body.user_id], body.title, body.body, body.data)
    if result.get("reason") == "firebase_not_ready":
        raise HTTPException(503, "Firebase সেটআপ সম্পূর্ণ হয়নি।")
    return {"status": "ok", **result}

@app.post("/api/admin/login")
def admin_login(body: AdminLogin):
    if not ADMIN_PASSWORD:
        raise HTTPException(503,"Hosting Environment Variables-এ ADMIN_PASSWORD সেট করা হয়নি।")
    if not hmac.compare_digest(body.password,ADMIN_PASSWORD):
        raise HTTPException(401,"Admin Password ভুল।")
    return {"status":"ok","access_token":create_session(is_admin=True),"token_type":"bearer"}

@app.get("/api/admin/summary")
def admin_summary(authorization: Optional[str]=Header(default=None)):
    session_from_header(authorization,admin=True)
    with db() as con:
        total=con.execute("SELECT COUNT(*) n FROM users").fetchone()["n"]
        banned=con.execute("SELECT COUNT(*) n FROM users WHERE banned=1").fetchone()["n"]
    return {"total_users":total,"banned_users":banned,"app_name":setting("app_name",APP_NAME),
            "version":setting("version","1.0.0"),"release_notes":setting("release_notes","")}

@app.get("/api/admin/users")
def admin_users(authorization: Optional[str]=Header(default=None)):
    session_from_header(authorization,admin=True)
    with db() as con:
        rows=con.execute("SELECT id,identifier,created_at,banned FROM users ORDER BY id DESC LIMIT 500").fetchall()
    return {"users":[dict(r) for r in rows]}

@app.patch("/api/admin/users/{user_id}")
def admin_update_user(user_id:int, body:UserUpdate, authorization: Optional[str]=Header(default=None)):
    session_from_header(authorization,admin=True)
    with db() as con:
        cur=con.execute("UPDATE users SET banned=? WHERE id=?",(1 if body.banned else 0,user_id))
        if cur.rowcount==0: raise HTTPException(404,"ইউজার পাওয়া যায়নি।")
        if body.banned: con.execute("DELETE FROM sessions WHERE user_id=?",(user_id,))
    return {"status":"ok"}

@app.post("/api/admin/settings")
def admin_settings(app_name:str=Form("FAIRY TAIL"), version:str=Form("1.0.0"),
                   release_notes:str=Form(""), apk:Optional[UploadFile]=File(default=None),
                   authorization: Optional[str]=Header(default=None)):
    session_from_header(authorization,admin=True)
    if app_name.strip().upper()!="FAIRY TAIL":
        raise HTTPException(400,"অ্যাপের নাম FAIRY TAIL রাখা হয়েছে।")
    if not re.fullmatch(r"\d+\.\d+\.\d+",version.strip()):
        raise HTTPException(400,"Version format 1.0.0-এর মতো হতে হবে।")
    set_setting("app_name",APP_NAME)
    set_setting("version",version.strip())
    set_setting("release_notes",release_notes[:2000])
    if apk and apk.filename:
        if not apk.filename.lower().endswith(".apk"):
            raise HTTPException(400,"শুধু APK ফাইল আপলোড করা যাবে।")
        content=await_read(apk)
        if len(content)>MAX_APK_BYTES: raise HTTPException(413,"APK 150 MB-এর বেশি হতে পারবে না।")
        filename="fairy-tail-release.apk"
        (DOWNLOADS/filename).write_bytes(content)
        set_setting("download_filename",filename)
    return {"status":"ok","version":version}

def await_read(upload):
    # UploadFile.file is a SpooledTemporaryFile; bounded read prevents unbounded memory use.
    return upload.file.read(MAX_APK_BYTES+1)


class ChatMessage(BaseModel):
    body: str = ""
    receiver_id: Optional[int] = None
    media_url: str = ""
    media_type: str = "text"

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

def current_user_id(authorization):
    row = session_from_header(authorization)
    if not row["user_id"]:
        raise HTTPException(401, "ইউজার সেশন প্রয়োজন।")
    return int(row["user_id"])

def cleanup_expired_content():
    now = int(time.time())
    with db() as con:
        con.execute("DELETE FROM messages WHERE (room='public' AND created_at<?) OR (room='dm' AND created_at<?)",
                    (now - 86400, now - 30 * 86400))
        con.execute("DELETE FROM stories WHERE created_at<?", (now - 86400,))


class CreateGroupBody(BaseModel):
    name: str
    member_ids: list[int] = []

@app.get("/api/users/search")
def search_users(q: str = "", authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    term = q.strip()[:80]
    if len(term) < 1:
        return {"users": []}
    like = "%" + term.replace("%", "\\%").replace("_", "\\_") + "%"
    with db() as con:
        rows = con.execute("""SELECT u.id,u.identifier,
            COALESCE(p.display_name,'') display_name, COALESCE(p.avatar_url,'') avatar_url
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0 AND
            (u.identifier LIKE ? ESCAPE '\\' COLLATE NOCASE OR p.display_name LIKE ? ESCAPE '\\' COLLATE NOCASE)
            ORDER BY u.identifier COLLATE NOCASE LIMIT 50""", (uid,like,like)).fetchall()
    return {"users":[dict(x) for x in rows]}

@app.get("/api/groups")
def list_chat_groups(authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT g.id,g.name,g.owner_id,g.created_at,gm.role,
            (SELECT COUNT(*) FROM chat_group_members m WHERE m.group_id=g.id) member_count,
            (SELECT m.body FROM messages m WHERE m.room='group:'||g.id ORDER BY m.id DESC LIMIT 1) last_body,
            (SELECT m.media_type FROM messages m WHERE m.room='group:'||g.id ORDER BY m.id DESC LIMIT 1) last_media_type,
            (SELECT m.created_at FROM messages m WHERE m.room='group:'||g.id ORDER BY m.id DESC LIMIT 1) last_created_at,
            (SELECT m.sender_id FROM messages m WHERE m.room='group:'||g.id ORDER BY m.id DESC LIMIT 1) last_sender_id
            FROM chat_groups g JOIN chat_group_members gm ON gm.group_id=g.id
            WHERE gm.user_id=? ORDER BY COALESCE(last_created_at,g.created_at) DESC""", (uid,)).fetchall()
    return {"groups":[dict(x) for x in rows]}

@app.post("/api/groups")
def create_chat_group(body: CreateGroupBody, authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    name = body.name.strip()
    if len(name) < 2 or len(name) > 60:
        raise HTTPException(400, "গ্রুপের নাম ২ থেকে ৬০ অক্ষরের মধ্যে দাও।")
    members = sorted({int(x) for x in body.member_ids if int(x) > 0 and int(x) != uid})
    if len(members) > 49:
        raise HTTPException(400, "একটি গ্রুপে সর্বোচ্চ ৫০ জন রাখা যাবে।")
    with db() as con:
        if members:
            marks = ",".join("?" for _ in members)
            valid = {int(x["id"]) for x in con.execute(
                f"SELECT id FROM users WHERE banned=0 AND id IN ({marks})", members).fetchall()}
            if valid != set(members):
                raise HTTPException(400, "নির্বাচিত কোনো মেম্বার পাওয়া যায়নি।")
        cur = con.execute("INSERT INTO chat_groups(name,owner_id,created_at) VALUES(?,?,?)",
                          (name,uid,int(time.time())))
        gid = int(cur.lastrowid)
        now = int(time.time())
        con.execute("INSERT INTO chat_group_members(group_id,user_id,role,joined_at) VALUES(?,?,?,?)",
                    (gid,uid,"admin",now))
        con.executemany("INSERT INTO chat_group_members(group_id,user_id,role,joined_at) VALUES(?,?,?,?)",
                        [(gid,mid,"member",now) for mid in members])
    return {"status":"ok","group":{"id":gid,"name":name,"owner_id":uid,"member_count":len(members)+1}}

def require_group_member(con, group_id, uid):
    row = con.execute("""SELECT g.id,g.name,g.owner_id,gm.role FROM chat_groups g
        JOIN chat_group_members gm ON gm.group_id=g.id
        WHERE g.id=? AND gm.user_id=?""", (group_id,uid)).fetchone()
    if not row:
        raise HTTPException(404, "গ্রুপ পাওয়া যায়নি অথবা তুমি এই গ্রুপের মেম্বার নও।")
    return row

@app.get("/api/groups/{group_id}/messages")
def get_group_messages(group_id: int, authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        group = require_group_member(con,group_id,uid)
        rows = con.execute("""SELECT m.id,m.sender_id,m.body,m.media_url,m.media_type,m.created_at,
            u.identifier,COALESCE(p.display_name,'') display_name
            FROM messages m JOIN users u ON u.id=m.sender_id
            LEFT JOIN profiles p ON p.user_id=m.sender_id
            WHERE m.room=? ORDER BY m.id DESC LIMIT 100""", (f"group:{group_id}",)).fetchall()
    return {"group":dict(group),"messages":[dict(x) for x in reversed(rows)]}

@app.post("/api/groups/{group_id}/messages")
def send_group_message(group_id: int, body: ChatMessage, authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    text = body.body.strip()
    if not text and not body.media_url:
        raise HTTPException(400,"খালি মেসেজ পাঠানো যাবে না।")
    if len(text)>5000:
        raise HTTPException(400,"মেসেজ ৫০০০ অক্ষরের মধ্যে রাখো।")
    with db() as con:
        require_group_member(con,group_id,uid)
        cur=con.execute("""INSERT INTO messages(sender_id,room,body,media_url,media_type,created_at)
            VALUES(?,?,?,?,?,?)""",(uid,f"group:{group_id}",text,body.media_url[:2000],body.media_type[:20],int(time.time())))
        member_rows=con.execute("SELECT user_id FROM chat_group_members WHERE group_id=? AND user_id!=?",(group_id,uid)).fetchall()
        group_name=con.execute("SELECT name FROM chat_groups WHERE id=?",(group_id,)).fetchone()["name"]
    send_push_to_users([x["user_id"] for x in member_rows],group_name,text or "নতুন মিডিয়া মেসেজ",{"type":"group","group_id":group_id})
    return {"status":"ok","message_id":cur.lastrowid}

@app.get("/api/chats")
def list_chats(authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT u.id,u.identifier,
            COALESCE(p.display_name,'') display_name,COALESCE(p.avatar_url,'') avatar_url,
            (SELECT m.body FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_body,
            (SELECT m.media_type FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_media_type,
            (SELECT m.created_at FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_created_at,
            (SELECT m.sender_id FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_sender_id
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0 AND EXISTS(
                SELECT 1 FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?)))
            ORDER BY COALESCE(last_created_at,0) DESC LIMIT 200""",
            (uid,uid,uid,uid,uid,uid,uid,uid,uid,uid,uid)).fetchall()
    chats = []
    for row in rows:
        item = dict(row)
        if item.get("last_body") is not None:
            item["last_message"] = {"body":item["last_body"],"media_type":item["last_media_type"],
                "created_at":item["last_created_at"],"sender_id":item["last_sender_id"]}
        else:
            item["last_message"] = None
        chats.append(item)
    return {"chats":chats,"group":None,"retention":{"group_hours":24,"dm_days":30}}

@app.get("/api/chats")
def list_chats(authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT u.id,u.identifier,
            COALESCE(p.display_name,'') display_name,COALESCE(p.avatar_url,'') avatar_url,
            (SELECT m.body FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_body,
            (SELECT m.media_type FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_media_type,
            (SELECT m.created_at FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_created_at,
            (SELECT m.sender_id FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?))
                ORDER BY m.id DESC LIMIT 1) last_sender_id
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0 AND EXISTS(
                SELECT 1 FROM messages m WHERE m.room='dm' AND
                ((m.sender_id=? AND m.receiver_id=u.id) OR (m.sender_id=u.id AND m.receiver_id=?)))
            ORDER BY COALESCE(last_created_at,0) DESC LIMIT 200""",
            (uid,uid,uid,uid,uid,uid,uid,uid,uid,uid,uid)).fetchall()
    chats = []
    for row in rows:
        item = dict(row)
        item["last_message"] = None if item["last_body"] is None else {
            "body":item["last_body"],"media_type":item["last_media_type"],
            "created_at":item["last_created_at"],"sender_id":item["last_sender_id"]}
        chats.append(item)
    return {"chats":chats,"group":None,"retention":{"group_hours":24,"dm_days":30}}

@app.get("/api/users")
def list_users(authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        rows = con.execute("""SELECT u.id,u.identifier,
            COALESCE(p.display_name,'') display_name, COALESCE(p.avatar_url,'') avatar_url
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id
            WHERE u.id!=? AND u.banned=0 ORDER BY u.identifier COLLATE NOCASE LIMIT 200""",(uid,)).fetchall()
    return {"users":[dict(x) for x in rows]}

@app.get("/api/profile")
def get_profile(authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        row = con.execute("""SELECT u.id,u.identifier,u.created_at,
            COALESCE(p.display_name,'') display_name, COALESCE(p.bio,'') bio,
            COALESCE(p.avatar_url,'') avatar_url, COALESCE(p.cover_url,'') cover_url
            FROM users u LEFT JOIN profiles p ON p.user_id=u.id WHERE u.id=?""",(uid,)).fetchone()
    return {"profile":dict(row)}

@app.patch("/api/profile")
def update_profile(body: ProfileUpdate, authorization: Optional[str]=Header(default=None)):
    uid = current_user_id(authorization)
    values = body.model_dump(exclude_unset=True)
    allowed = {"display_name","bio","avatar_url","cover_url"}
    if not values or set(values)-allowed:
        raise HTTPException(400,"প্রোফাইলের তথ্য দাও।")
    with db() as con:
        con.execute("INSERT OR IGNORE INTO profiles(user_id) VALUES(?)",(uid,))
        for key,value in values.items():
            value = (value or "").strip()
            if len(value)>2000: raise HTTPException(400,"প্রোফাইলের লেখা অনেক বড়।")
            con.execute(f"UPDATE profiles SET {key}=? WHERE user_id=?",(value,uid))
    return {"status":"ok"}

@app.get("/api/feed")
def get_feed(authorization: Optional[str]=Header(default=None)):
    current_user_id(authorization)
    with db() as con:
        rows=con.execute("""SELECT p.id,p.user_id,p.body,p.media_url,p.created_at,u.identifier,
            COALESCE(pr.display_name,'') display_name,COALESCE(pr.avatar_url,'') avatar_url
            FROM posts p JOIN users u ON u.id=p.user_id
            LEFT JOIN profiles pr ON pr.user_id=p.user_id
            WHERE u.banned=0 ORDER BY p.id DESC LIMIT 100""").fetchall()
    return {"posts":[dict(x) for x in rows]}

@app.post("/api/feed")
def create_post(body: PostCreate, authorization: Optional[str]=Header(default=None)):
    uid=current_user_id(authorization)
    text=body.body.strip()
    if not text and not body.media_url: raise HTTPException(400,"পোস্টে লেখা বা মিডিয়া যোগ করো।")
    if len(text)>5000: raise HTTPException(400,"পোস্ট ৫০০০ অক্ষরের মধ্যে রাখো।")
    with db() as con:
        cur=con.execute("INSERT INTO posts(user_id,body,media_url,created_at) VALUES(?,?,?,?)",
                        (uid,text,body.media_url[:2000],int(time.time())))
    return {"status":"ok","post_id":cur.lastrowid}

@app.get("/api/stories")
def get_stories(authorization: Optional[str]=Header(default=None)):
    current_user_id(authorization)
    cleanup_expired_content()
    with db() as con:
        rows=con.execute("""SELECT s.id,s.user_id,s.media_url,s.caption,s.created_at,u.identifier
            FROM stories s JOIN users u ON u.id=s.user_id
            WHERE u.banned=0 ORDER BY s.id DESC LIMIT 100""").fetchall()
    return {"stories":[dict(x) for x in rows]}

@app.post("/api/stories")
def create_story(body: StoryCreate, authorization: Optional[str]=Header(default=None)):
    uid=current_user_id(authorization)
    if not body.media_url and not body.caption.strip(): raise HTTPException(400,"Story-তে কিছু যোগ করো।")
    with db() as con:
        cur=con.execute("INSERT INTO stories(user_id,media_url,caption,created_at) VALUES(?,?,?,?)",
                        (uid,body.media_url[:2000],body.caption[:1000],int(time.time())))
    return {"status":"ok","story_id":cur.lastrowid,"expires_in":86400}

@app.get("/api/chat/public")
def public_messages(authorization: Optional[str]=Header(default=None)):
    current_user_id(authorization)
    cleanup_expired_content()
    with db() as con:
        rows=con.execute("""SELECT m.id,m.sender_id,m.body,m.media_url,m.media_type,m.created_at,u.identifier,
            COALESCE(p.display_name,'') display_name
            FROM messages m JOIN users u ON u.id=m.sender_id
            LEFT JOIN profiles p ON p.user_id=m.sender_id
            WHERE m.room='public' ORDER BY m.id DESC LIMIT 100""").fetchall()
    return {"messages":[dict(x) for x in reversed(rows)]}

@app.post("/api/chat/public")
def send_public_message(body: ChatMessage, authorization: Optional[str]=Header(default=None)):
    uid=current_user_id(authorization)
    text=body.body.strip()
    if not text and not body.media_url: raise HTTPException(400,"খালি মেসেজ পাঠানো যাবে না।")
    if len(text)>5000: raise HTTPException(400,"মেসেজ ৫০০০ অক্ষরের মধ্যে রাখো।")
    with db() as con:
        cur=con.execute("""INSERT INTO messages(sender_id,room,body,media_url,media_type,created_at)
            VALUES(?,'public',?,?,?,?)""",(uid,text,body.media_url[:2000],body.media_type[:20],int(time.time())))
    return {"status":"ok","message_id":cur.lastrowid}

@app.get("/api/chat/dm/{peer_id}")
def dm_messages(peer_id:int, authorization: Optional[str]=Header(default=None)):
    uid=current_user_id(authorization)
    if peer_id==uid: raise HTTPException(400,"নিজের সাথে DM করা যাবে না।")
    with db() as con:
        peer=con.execute("SELECT id FROM users WHERE id=? AND banned=0",(peer_id,)).fetchone()
        if not peer: raise HTTPException(404,"ইউজার পাওয়া যায়নি।")
        rows=con.execute("""SELECT id,sender_id,receiver_id,body,media_url,media_type,created_at
            FROM messages WHERE room='dm' AND
            ((sender_id=? AND receiver_id=?) OR (sender_id=? AND receiver_id=?))
            ORDER BY id DESC LIMIT 100""",(uid,peer_id,peer_id,uid)).fetchall()
    return {"messages":[dict(x) for x in reversed(rows)]}

@app.post("/api/chat/dm/{peer_id}")
def send_dm(peer_id:int, body:ChatMessage, authorization: Optional[str]=Header(default=None)):
    uid=current_user_id(authorization)
    if peer_id==uid: raise HTTPException(400,"নিজের সাথে DM করা যাবে না।")
    text=body.body.strip()
    if not text and not body.media_url: raise HTTPException(400,"খালি মেসেজ পাঠানো যাবে না।")
    if len(text)>5000: raise HTTPException(400,"মেসেজ ৫০০০ অক্ষরের মধ্যে রাখো।")
    with db() as con:
        peer=con.execute("SELECT id FROM users WHERE id=? AND banned=0",(peer_id,)).fetchone()
        if not peer: raise HTTPException(404,"ইউজার পাওয়া যায়নি।")
        cur=con.execute("""INSERT INTO messages(sender_id,receiver_id,room,body,media_url,media_type,created_at)
            VALUES(?,?,'dm',?,?,?,?)""",(uid,peer_id,text,body.media_url[:2000],body.media_type[:20],int(time.time())))
    send_push_to_users([peer_id], "নতুন মেসেজ", text or "তোমাকে একটি মিডিয়া মেসেজ পাঠানো হয়েছে।",
                       {"type": "dm", "peer_id": uid})
    return {"status":"ok","message_id":cur.lastrowid,"expires_in":30*86400}


# Voice messages: upload audio and use the returned media_url in the existing chat API.
VOICE_MIME_EXT = {
    "audio/mp4": ".m4a", "audio/aac": ".aac", "audio/mpeg": ".mp3",
    "audio/ogg": ".ogg", "audio/opus": ".opus", "audio/webm": ".webm",
    "audio/wav": ".wav", "audio/x-wav": ".wav", "audio/3gpp": ".3gp"
}

@app.post("/api/chat/voice")
async def upload_voice_message(file: UploadFile = File(...),
                               authorization: Optional[str] = Header(default=None)):
    current_user_id(authorization)
    mime = (file.content_type or "").split(";")[0].strip().lower()
    ext = VOICE_MIME_EXT.get(mime)
    if not ext:
        raise HTTPException(415, "সমর্থিত অডিও ফরম্যাটে ভয়েস মেসেজ পাঠাও।")
    data = await file.read(MAX_VOICE_BYTES + 1)
    if not data:
        raise HTTPException(400, "অডিও ফাইল খালি।")
    if len(data) > MAX_VOICE_BYTES:
        raise HTTPException(413, "ভয়েস মেসেজ সর্বোচ্চ ১৫ MB হতে পারবে।")
    filename = secrets.token_urlsafe(24) + ext
    (MEDIA / filename).write_bytes(data)
    return {"status": "ok", "media_url": f"/media/{filename}",
            "media_type": "voice", "size": len(data)}

# Call signaling API. The mobile app must exchange WebRTC offer/answer/ICE
# through these endpoints; this API alone does not implement the audio engine.
@app.post("/api/calls/{peer_id}")
def start_voice_call(peer_id: int, authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if peer_id == uid:
        raise HTTPException(400, "নিজেকে কল করা যাবে না।")
    now = int(time.time())
    with db() as con:
        peer = con.execute("SELECT id FROM users WHERE id=? AND banned=0", (peer_id,)).fetchone()
        if not peer:
            raise HTTPException(404, "ইউজার পাওয়া যায়নি।")
        con.execute("UPDATE calls SET status='missed',updated_at=? WHERE status='ringing' AND created_at<?",
                    (now, now - 90))
        active = con.execute("""SELECT id FROM calls WHERE status IN ('ringing','accepted')
            AND ((caller_id=? AND callee_id=?) OR (caller_id=? AND callee_id=?)) LIMIT 1""",
            (uid, peer_id, peer_id, uid)).fetchone()
        if active:
            raise HTTPException(409, "এই ব্যবহারকারীর সঙ্গে একটি কল ইতিমধ্যে চলছে।")
        call_id = secrets.token_urlsafe(18)
        con.execute("""INSERT INTO calls(id,caller_id,callee_id,status,created_at,updated_at)
            VALUES(?,?,?,'ringing',?,?)""", (call_id, uid, peer_id, now, now))
    send_push_to_users([peer_id], "ইনকামিং ভয়েস কল", "তোমাকে FAIRY TAIL-এ কল করা হচ্ছে।",
                       {"type": "incoming_call", "call_id": call_id, "caller_id": uid})
    return {"status": "ok", "call_id": call_id, "call_status": "ringing"}

@app.get("/api/calls/incoming")
def incoming_voice_calls(authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    now = int(time.time())
    with db() as con:
        con.execute("UPDATE calls SET status='missed',updated_at=? WHERE status='ringing' AND created_at<?",
                    (now, now - 90))
        rows = con.execute("""SELECT c.id call_id,c.caller_id,c.created_at,u.identifier,
            COALESCE(p.display_name,'') display_name,COALESCE(p.avatar_url,'') avatar_url
            FROM calls c JOIN users u ON u.id=c.caller_id
            LEFT JOIN profiles p ON p.user_id=u.id
            WHERE c.callee_id=? AND c.status='ringing' ORDER BY c.created_at DESC LIMIT 20""",
            (uid,)).fetchall()
    return {"calls": [dict(r) for r in rows]}

@app.get("/api/calls/{call_id}/events")
def get_call_events(call_id: str, after_id: int = 0,
                    authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        rows = con.execute("""SELECT id,sender_id,event_type,payload,created_at
            FROM call_events WHERE call_id=? AND sender_id!=? AND id>?
            ORDER BY id ASC LIMIT 100""", (call_id, uid, max(0, after_id))).fetchall()
    result = []
    for row in rows:
        item = dict(row)
        try:
            item["payload"] = __import__("json").loads(item["payload"])
        except Exception:
            item["payload"] = {}
        result.append(item)
    return {"events": result, "call_status": call["status"]}

@app.post("/api/calls/{call_id}/events")
def send_call_event(call_id: str, body: CallEventBody,
                    authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if body.event_type not in ("offer", "answer", "ice", "renegotiate"):
        raise HTTPException(400, "কল ইভেন্ট সঠিক নয়।")
    import json
    payload = json.dumps(body.payload, separators=(",", ":"))
    if len(payload) > 20000:
        raise HTTPException(413, "কল ডেটা অনেক বড়।")
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        if call["status"] not in ("ringing", "accepted"):
            raise HTTPException(409, "কলটি আর সক্রিয় নেই।")
        cur = con.execute("""INSERT INTO call_events(call_id,sender_id,event_type,payload,created_at)
            VALUES(?,?,?,?,?)""", (call_id, uid, body.event_type, payload, int(time.time())))
        con.execute("UPDATE calls SET updated_at=? WHERE id=?", (int(time.time()), call_id))
    return {"status": "ok", "event_id": cur.lastrowid}

@app.patch("/api/calls/{call_id}")
def update_call_status(call_id: str, body: CallStatusBody,
                       authorization: Optional[str] = Header(default=None)):
    uid = current_user_id(authorization)
    if body.status not in ("accepted", "rejected", "ended"):
        raise HTTPException(400, "কলের অবস্থা সঠিক নয়।")
    now = int(time.time())
    with db() as con:
        call = con.execute("SELECT * FROM calls WHERE id=?", (call_id,)).fetchone()
        if not call or uid not in (call["caller_id"], call["callee_id"]):
            raise HTTPException(404, "কল পাওয়া যায়নি।")
        if body.status == "accepted" and (uid != call["callee_id"] or call["status"] != "ringing"):
            raise HTTPException(409, "এই কল গ্রহণ করা যাচ্ছে না।")
        if body.status == "rejected" and (uid != call["callee_id"] or call["status"] != "ringing"):
            raise HTTPException(409, "এই কল প্রত্যাখ্যান করা যাচ্ছে না।")
        if body.status == "ended" and call["status"] not in ("ringing", "accepted"):
            raise HTTPException(409, "কলটি ইতিমধ্যে শেষ হয়েছে।")
        con.execute("UPDATE calls SET status=?,updated_at=? WHERE id=?",
                    (body.status, now, call_id))
    return {"status": "ok", "call_status": body.status}


if __name__ == "__main__":
    # Bot-Hosting-এর assigned port ব্যবহার করবে।
    # PORT / SERVER_PORT / APP_PORT না থাকলে screenshot-এ দেখা 26121 fallback।
    port_value = (
        os.environ.get("PORT")
        or os.environ.get("SERVER_PORT")
        or os.environ.get("APP_PORT")
        or "26121"
    )
    port = int(port_value)
    print(f"Starting FAIRY TAIL API on 0.0.0.0:{port}", flush=True)
    uvicorn.run(app, host="0.0.0.0", port=port)