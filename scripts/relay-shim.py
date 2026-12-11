#!/usr/bin/env python3
"""Relay shim v4: reliable byte-stream tunnel over Supabase Realtime broadcast.

Differences from v3 (stability under many parallel sessions):
- ALL outbound realtime frames (data, acks, heartbeats, retransmits) go
  through one queue drained by a single writer task: network stalls can
  never deadlock sender/receiver loops behind a lock.
- Receivers never await local delivery in the recv loop: chunks are
  acked, ordered, and handed to a per-session delivery queue drained by
  that session's own writer task (head-of-line isolation per session).
- Cumulative ACKs (ack(seq) acknowledges all chunks <= seq).
- Sender flow window: feed() backpressures when >512 KB is unacked.
- Coalescing: flush every 100 ms, chunks up to 32 KB.

--role browser : ws server for local GOST client (listen port), per conn = session
--role device  : per session, ws client to local GOST server (--gost-url)
Only the sandbox side (browser) listens; the device side (Termux/runner)
only makes outbound connections.
"""
import argparse, asyncio, base64, json, uuid
from websockets.asyncio.client import connect as ws_connect
from websockets.asyncio.server import serve as ws_serve

CHUNK = 32768
FLUSH_S = 0.1
RESEND_S = 0.7
WINDOW = 512 * 1024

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
MYDIR = args.role

class Realtime:
    def __init__(self):
        self.ws = None
        self.ref = 0
        self.outq = asyncio.Queue()

    async def connect(self):
        self.ws = await ws_connect(RT_URL, max_size=None, ping_interval=10, ping_timeout=10)
        ws = self.ws
        self.ref += 1
        myref = str(self.ref)
        join = {
            "topic": f"realtime:{TOPIC}",
            "event": "phx_join",
            "payload": {"config": {"broadcast": {"ack": False, "self": False},
                                   "presence": {"key": ""}, "postgres_changes": []},
                        "access_token": args.apikey},
            "ref": myref,
            "join_ref": myref,
        }
        await ws.send(json.dumps(join))
        while True:
            msg = json.loads(await ws.recv())
            if msg.get("event") == "phx_reply" and msg.get("ref") == myref:
                status = msg.get("payload", {}).get("status")
                print(f"[rt] join reply status={status}", flush=True)
                if status != "ok":
                    raise RuntimeError(f"join failed: {msg}")
                break
            print(f"[rt] pre-join msg: {str(msg)[:200]}", flush=True)
        asyncio.create_task(self._writer(ws))
        asyncio.create_task(self._heartbeat(ws))
        print("[rt] connected + joined", TOPIC, flush=True)

    async def _writer(self, ws):
        while self.ws is ws:
            frame = await self.outq.get()
            try:
                await asyncio.wait_for(ws.send(json.dumps(frame)), timeout=5)
            except Exception:
                try: await ws.close()
                except Exception: pass
                return

    async def _heartbeat(self, ws):
        while self.ws is ws:
            await asyncio.sleep(15)
            self.ref += 1
            self.outq.put_nowait({"topic": "phoenix", "event": "heartbeat",
                                  "payload": {}, "ref": str(self.ref)})

    async def broadcast(self, payload):
        # non-blocking enqueue; the single writer task serialises sends.
        # Frames survive a reconnect: on reconnect a new writer drains the
        # same queue, and per-session ARQ retransmits anything unacked.
        self.ref += 1
        frame = {"topic": f"realtime:{TOPIC}", "event": "broadcast",
                 "payload": {"type": "broadcast", "event": "relay-data", "payload": payload},
                 "ref": str(self.ref), "join_ref": "1"}
        self.outq.put_nowait(frame)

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

class Sender:
    """Coalesce -> sequence -> broadcast; retransmit until cumulative-acked."""
    def __init__(self, session):
        self.session = session
        self.buf = bytearray()
        self.next_seq = 0
        self.unacked = {}  # seq -> [payload, data_len, last_send_ts]
        self.unacked_bytes = 0
        self.fin_sent = False
        self.done = asyncio.Event()
        self.tasks = [asyncio.create_task(self._flush_loop()),
                      asyncio.create_task(self._resend_loop())]

    async def _emit(self, data: bytes, fin=False):
        seq = self.next_seq
        self.next_seq += 1
        p = {"session": self.session, "dir": MYDIR, "seq": seq}
        if fin:
            p["fin"] = True
        else:
            p["data"] = base64.b64encode(data).decode()
        import time
        self.unacked[seq] = [p, 0 if fin else len(data), time.monotonic()]
        self.unacked_bytes += 0 if fin else len(data)
        await RT.broadcast(p)
        if fin:
            self.fin_sent = True

    async def _wait_window(self):
        while self.unacked_bytes > WINDOW and not self.done.is_set():
            await asyncio.sleep(0.05)

    async def feed(self, data: bytes):
        self.buf.extend(data)
        while len(self.buf) >= CHUNK:
            await self._wait_window()
            await self._emit(bytes(self.buf[:CHUNK]))
            del self.buf[:CHUNK]

    async def _flush_loop(self):
        while not self.done.is_set():
            await asyncio.sleep(FLUSH_S)
            if self.buf:
                await self._wait_window()
                chunk = bytes(self.buf)
                self.buf.clear()
                for i in range(0, len(chunk), CHUNK):
                    await self._emit(chunk[i:i + CHUNK])

    async def _resend_loop(self):
        import time
        while not self.done.is_set():
            await asyncio.sleep(RESEND_S)
            now = time.monotonic()
            for seq, (p, _len, ts) in list(self.unacked.items()):
                if now - ts >= RESEND_S:
                    self.unacked[seq][2] = now
                    await RT.broadcast(p)

    def ack(self, seq):
        # cumulative: ack(seq) covers all chunks <= seq
        for s in [k for k in self.unacked if k <= seq]:
            self.unacked_bytes -= self.unacked.pop(s)[1]
        if self.fin_sent and not self.unacked:
            self.done.set()
            for t in self.tasks:
                t.cancel()

    async def close(self):
        # no window wait here: closing must not hang on a dead peer;
        # remaining chunks are emitted and rely on retransmission/reap timeout
        if self.buf:
            chunk = bytes(self.buf)
            self.buf.clear()
            for i in range(0, len(chunk), CHUNK):
                await self._emit(chunk[i:i + CHUNK])
        if not self.fin_sent:
            await self._emit(b"", fin=True)

class Receiver:
    """Order chunks, ack on arrival (cumulative), hand bytes to a
    per-session delivery queue without blocking the recv loop."""
    def __init__(self, session, out_queue: asyncio.Queue):
        self.session = session
        self.outq = out_queue
        self.expect = 0
        self.pending = {}
        self.ended = False

    async def on_chunk(self, p):
        seq = p.get("seq")
        if seq is None:
            return
        await RT.broadcast({"session": self.session, "ack": seq})
        if seq < self.expect or seq in self.pending:
            return
        fin = bool(p.get("fin"))
        data = b"" if fin else base64.b64decode(p.get("data", ""))
        self.pending[seq] = (data, fin)
        while self.expect in self.pending:
            d, f = self.pending.pop(self.expect)
            self.expect += 1
            if d:
                self.outq.put_nowait(d)
            if f and not self.ended:
                self.ended = True
                self.outq.put_nowait(None)  # end sentinel for writer task

class Session:
    def __init__(self, sid, local_send, local_close):
        self.sid = sid
        self.sender = Sender(sid)
        self.outq = asyncio.Queue()
        self._local_send = local_send
        self._local_close = local_close
        self.receiver = Receiver(sid, self.outq)
        self.writer_task = asyncio.create_task(self._writer_loop())

    async def _writer_loop(self):
        try:
            while True:
                item = await self.outq.get()
                if item is None:
                    break
                await self._local_send(item)
        except Exception:
            pass
        finally:
            try: await self._local_close()
            except Exception: pass

    async def reap(self):
        try:
            await asyncio.wait_for(self.sender.done.wait(), timeout=20)
        except asyncio.TimeoutError:
            pass
        self.sender.done.set()
        for t in self.sender.tasks:
            t.cancel()
        self.writer_task.cancel()

# ---------- browser role ----------
browser_sessions = {}

async def handle_gost_client(local_ws):
    sid = uuid.uuid4().hex
    sess = Session(sid, local_ws.send, local_ws.close)
    browser_sessions[sid] = sess
    print(f"[browser] gost client connected session={sid[:8]}", flush=True)
    try:
        async for msg in local_ws:
            if isinstance(msg, str):
                msg = msg.encode()
            await sess.sender.feed(msg)
    except Exception as e:
        print(f"[browser] session {sid[:8]} local error: {e}", flush=True)
    finally:
        await sess.sender.close()
        asyncio.create_task(_reap(browser_sessions, sid, sess))

async def _reap(registry, sid, sess):
    await sess.reap()
    registry.pop(sid, None)

async def on_payload_browser(p):
    sid = p["session"]
    if "ack" in p:
        sess = browser_sessions.get(sid)
        if sess:
            sess.sender.ack(p["ack"])
        return
    if p.get("dir") != "device":
        return
    sess = browser_sessions.get(sid)
    if sess:
        await sess.receiver.on_chunk(p)

# ---------- device role ----------
device_sessions = {}

async def ensure_device_session(sid):
    if sid in device_sessions:
        return device_sessions[sid]
    gost_ws = await ws_connect(args.gost_url, max_size=None)
    async def _close():
        try: await gost_ws.close()
        except Exception: pass
    sess = Session(sid, gost_ws.send, _close)
    device_sessions[sid] = sess
    print(f"[device] session {sid[:8]} gost connected", flush=True)

    async def reader():
        try:
            async for msg in gost_ws:
                if isinstance(msg, str):
                    msg = msg.encode()
                await sess.sender.feed(msg)
        except Exception:
            pass
        finally:
            await sess.sender.close()
            asyncio.create_task(_reap(device_sessions, sid, sess))
    asyncio.create_task(reader())
    return sess

async def on_payload_device(p):
    sid = p["session"]
    if "ack" in p:
        sess = device_sessions.get(sid)
        if sess:
            sess.sender.ack(p["ack"])
        return
    if p.get("dir") != "browser":
        return
    sess = await ensure_device_session(sid)
    await sess.receiver.on_chunk(p)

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
