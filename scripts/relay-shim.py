#!/usr/bin/env python3
"""Relay shim: byte-stream tunnel over Supabase Realtime broadcast (see README 6.4).

One persistent Realtime channel per room. Both sides connect outbound to
<ref>.supabase.co/realtime/v1/websocket with the anon/publishable key and
exchange tagged chunks: {"session": id, "dir": "browser|device",
"data": "<base64>"} or {"session": id, "dir": ..., "end": true}.

--role browser : ws server for local GOST client (listen port), per conn = session
--role device  : per session, ws client to local GOST server (--gost-url)

Only the sandbox-side (browser) needs a listen port; the device side
(Termux) only makes outbound connections.
"""
import argparse, asyncio, base64, json, uuid
from websockets.asyncio.client import connect as ws_connect
from websockets.asyncio.server import serve as ws_serve

CHUNK = 8192

ap = argparse.ArgumentParser()
ap.add_argument("--role", choices=["browser", "device"], required=True)
ap.add_argument("--ref", required=True, help="Supabase project ref (<ref>.supabase.co)")
ap.add_argument("--apikey", required=True)
ap.add_argument("--room", required=True)
ap.add_argument("--port", type=int, default=18091, help="browser role: listen port")
ap.add_argument("--gost-url", default="ws://127.0.0.1:8080/ws", help="device role: local GOST ws URL")
args = ap.parse_args()

TOPIC = f"relay-{args.room}"
RT_URL = f"wss://{args.ref}.supabase.co/realtime/v1/websocket?apikey={args.apikey}&vsn=1.0.0"

class Realtime:
    def __init__(self):
        self.ws = None
        self.ref = 0
        self.send_lock = asyncio.Lock()

    async def connect(self):
        self.ws = await ws_connect(RT_URL, max_size=None)
        self.ref += 1
        join = {
            "topic": f"realtime:{TOPIC}",
            "event": "phx_join",
            "payload": {"config": {"broadcast": {"ack": False, "self": False},
                                   "presence": {"key": ""}, "postgres_changes": []},
                        "access_token": args.apikey},
            "ref": str(self.ref),
            "join_ref": str(self.ref),
        }
        await self.ws.send(json.dumps(join))
        # wait for join reply
        while True:
            msg = json.loads(await self.ws.recv())
            if msg.get("event") == "phx_reply" and msg.get("ref") == str(self.ref):
                status = msg.get("payload", {}).get("status")
                print(f"[rt] join reply status={status} full={msg.get('payload')}", flush=True)
                if status != "ok":
                    raise RuntimeError(f"join failed: {msg}")
                break
            print(f"[rt] pre-join msg: {str(msg)[:200]}", flush=True)
        asyncio.create_task(self._heartbeat())
        print("[rt] connected + joined", TOPIC, flush=True)

    async def _heartbeat(self):
        while self.ws is not None:
            await asyncio.sleep(15)
            try:
                self.ref += 1
                await self.ws.send(json.dumps(
                    {"topic": "phoenix", "event": "heartbeat", "payload": {}, "ref": str(self.ref)}))
            except Exception:
                return

    async def broadcast(self, payload):
        if self.ws is None:
            return
        self.ref += 1
        frame = {"topic": f"realtime:{TOPIC}", "event": "broadcast",
                 "payload": {"type": "broadcast", "event": "relay-data", "payload": payload},
                 "ref": str(self.ref), "join_ref": "1"}
        async with self.send_lock:
            await self.ws.send(json.dumps(frame))

    async def recv_loop(self, on_payload):
        async for raw in self.ws:
            try:
                msg = json.loads(raw)
            except Exception:
                continue
            if msg.get("event") == "broadcast":
                p = msg.get("payload", {}).get("payload", {})
                if isinstance(p, dict) and "session" in p:
                    await on_payload(p)

RT = Realtime()
MYDIR = args.role  # "browser" or "device"; we send with our dir, peer sends the other

async def send_chunks(session, data: bytes):
    for i in range(0, len(data), CHUNK):
        chunk = data[i:i + CHUNK]
        await RT.broadcast({"session": session, "dir": MYDIR,
                            "data": base64.b64encode(chunk).decode()})

async def send_end(session):
    await RT.broadcast({"session": session, "dir": MYDIR, "end": True})

# ---------- browser role ----------
browser_sessions = {}  # session -> local ws (to GOST client)

async def handle_gost_client(local_ws):
    session = uuid.uuid4().hex
    browser_sessions[session] = local_ws
    print(f"[browser] gost client connected session={session[:8]}", flush=True)
    try:
        async for msg in local_ws:
            if isinstance(msg, str):
                msg = msg.encode()
            await send_chunks(session, msg)
    except Exception as e:
        print(f"[browser] session {session[:8]} local error: {e}", flush=True)
    finally:
        browser_sessions.pop(session, None)
        await send_end(session)
        print(f"[browser] session {session[:8]} ended", flush=True)

async def on_payload_browser(p):
    if p.get("dir") != "device":
        return
    ws = browser_sessions.get(p["session"])
    if p.get("end"):
        if ws is not None:
            try: await ws.close()
            except Exception: pass
        return
    if ws is not None and p.get("data"):
        try: await ws.send(base64.b64decode(p["data"]))
        except Exception: pass

# ---------- device role ----------
device_sessions = {}  # session -> {"ws": gost ws, "queue": asyncio.Queue, "task": Task}

async def device_writer(session, st):
    try:
        while True:
            item = await st["queue"].get()
            if item is None:
                break
            await st["ws"].send(item)
    except Exception as e:
        print(f"[device] writer error session={session[:8]}: {e}", flush=True)

async def device_reader(session, gost_ws):
    try:
        async for msg in gost_ws:
            if isinstance(msg, str):
                msg = msg.encode()
            await send_chunks(session, msg)
    except Exception:
        pass
    finally:
        await send_end(session)
        device_sessions.pop(session, None)

async def ensure_device_session(session):
    if session in device_sessions:
        return device_sessions[session]
    gost_ws = await ws_connect(args.gost_url, max_size=None)
    st = {"ws": gost_ws, "queue": asyncio.Queue()}
    device_sessions[session] = st
    st["task"] = asyncio.create_task(device_writer(session, st))
    asyncio.create_task(device_reader(session, gost_ws))
    print(f"[device] session {session[:8]} gost connected", flush=True)
    return st

async def on_payload_device(p):
    if p.get("dir") != "browser":
        return
    session = p["session"]
    if p.get("end"):
        st = device_sessions.pop(session, None)
        if st:
            await st["queue"].put(None)
            try: await st["ws"].close()
            except Exception: pass
        return
    if not p.get("data"):
        return
    st = await ensure_device_session(session)
    await st["queue"].put(base64.b64decode(p["data"]))

async def main():
    handler = on_payload_browser if args.role == "browser" else on_payload_device
    if args.role == "browser":
        async with ws_serve(handle_gost_client, "127.0.0.1", args.port, max_size=None):
            print(f"[browser] ws listen 127.0.0.1:{args.port}", flush=True)
            while True:
                try:
                    await RT.connect()
                    await RT.recv_loop(handler)
                except Exception as e:
                    print(f"[rt] disconnected ({e}), retry in 3s", flush=True)
                    RT.ws = None
                    await asyncio.sleep(3)
    else:
        while True:
            try:
                await RT.connect()
                await RT.recv_loop(handler)
            except Exception as e:
                print(f"[rt] disconnected ({e}), retry in 3s", flush=True)
                RT.ws = None
                await asyncio.sleep(3)

asyncio.run(main())
