#!/usr/bin/env python3
"""A stand-in for keroseen's API on this Mac, for the example app and the
end-to-end UI test. It speaks the Release 1 contract (docs/ios-sdk.md in the
keroseen repo):

  GET  /api/app/config       -> 200 AppRemoteConfig, or 401 for a wrong key or bundle ID
  POST /api/app/reports      -> multipart: data, screenshot?, video?, audio?, attachments*
                                201 AppReportCreated; a repeat Idempotency-Key -> the same 201,
                                with Idempotency-Replayed: true
  POST /api/app/diagnostics  -> KeroseenDiagnostics' items (keroseen's contracts/diagnostics.ts):
                                202 { accepted, dropped }, 400 invalid_diagnostic, 401, 413
  GET  /api/mock/diagnostics -> what the mock took and dropped, for the UI test to wait on

Validation is strict, as the API's zod schemas are: an unknown key anywhere
in data, or a field over its cap, is a 400 invalid_report with issues. The
config lists the optional fields it stores in `accepts` (device_profile, and
a binding's framework); with --no-accepts it acts as an API from before them:
no `accepts` (and no `voice_transcription`), and a report with either is
refused. `voice_transcription` is false, as keroseen's production says (its
voice notes aren't sent to the speech model), unless --voice-transcription.

Each report it accepts is checked the way the API will check it and saved
under --out/<Idempotency-Key>/ (data.json, the files, and check.json with
what was found). Each diagnostic item it takes is saved as
--diagnostics-out/<client_id>.json, with check.json beside it (the headers).
The config's `diagnostics` switches are --diagnostics' (all off by default,
as for a project with crash reports off). It never talks to anything else.

  python3 scripts/mock-api.py --port 8799 --out /tmp/keroseen-mock
  python3 scripts/mock-api.py --report-status 402   # try the SDK against other answers
"""
import argparse
import datetime
import json
import os
import re
import sys
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# KeroseenDiagnostics' contract (APP_DIAGNOSTICS_LIMITS, AppDiagnosticItem).
DIAG_SWITCHES = ["crashes", "hangs", "handled_errors", "crash_rate", "logs", "exception_messages"]
DIAG_KINDS = {"crash": "crashes", "hang": "hangs", "handled": "handled_errors"}
DIAG_ITEM_KEYS = {"client_id", "kind", "app_context", "occurred_at", "images", "app_images", "threads", "exception",
                  "hang_duration_ms", "error", "screen"}
DIAG_CONTEXT = {"app_name": 200, "app_version": 64, "app_build": 64, "channel": None, "device_model": 100, "os_name": 32,
                "os_version": 64, "sdk_version": 32}
DIAG_EXCEPTION = {"type", "code", "signal", "name", "class_name", "format_string", "composed_message", "termination_reason", "vm_region_info"}
HEX_UUID = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", re.I)
RFC_UUID = re.compile(r"^([0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}|00000000-0000-0000-0000-000000000000|ffffffff-ffff-ffff-ffff-ffffffffffff)$", re.I)
ISO_OFFSET = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$")
SAFE_INT = 2 ** 53 - 1


def diagnostic_issues(item):
    """What the API's AppDiagnosticItem (zod, strict) says is wrong with one item."""
    issues = []
    def bad(path, message): issues.append({"path": path, "message": message})
    def text(value, path, max_len, min_len=0, nullable=False):
        if value is None and nullable: return
        if not isinstance(value, str) or not (min_len <= len(value.encode("utf-16-le")) // 2 <= max_len):
            bad(path, f"a string of {min_len} to {max_len}")
    def integer(value, path, lo, hi):
        if isinstance(value, bool) or not isinstance(value, int) or not (lo <= value <= hi): bad(path, f"an integer {lo} to {hi}")
    if not isinstance(item, dict): return [{"path": "(root)", "message": "not an object"}]
    for k in set(item) - DIAG_ITEM_KEYS: bad(k, "unknown key")
    if not (isinstance(item.get("client_id"), str) and RFC_UUID.match(item["client_id"])): bad("client_id", "not a UUID")
    kind = item.get("kind")
    if kind not in DIAG_KINDS: bad("kind", "crash, hang or handled")
    ctx = item.get("app_context")
    if not isinstance(ctx, dict): bad("app_context", "required")
    else:
        for k in set(ctx) - set(DIAG_CONTEXT): bad(f"app_context.{k}", "unknown key")
        for k, cap in DIAG_CONTEXT.items():
            if k == "channel":
                if ctx.get(k) not in CHANNELS: bad("app_context.channel", "an iOS channel")
            elif k == "app_name":
                if k in ctx: text(ctx[k], "app_context.app_name", cap, nullable=True)
            else:
                text(ctx.get(k), f"app_context.{k}", cap, 1 if k in ("app_version", "app_build") else 0)
    if item.get("occurred_at") is not None and not (isinstance(item["occurred_at"], str) and ISO_OFFSET.match(item["occurred_at"])):
        bad("occurred_at", "ISO 8601 with an offset")
    images = item.get("images")
    if not isinstance(images, dict) or not (1 <= len(images) <= 64): bad("images", "1 to 64 binaries")
    else:
        for k, v in images.items():
            if not HEX_UUID.match(k): bad(f"images.{k}", "Must be a binary UUID")
            text(v, f"images.{k}", 255, 1)
    app_images = item.get("app_images")
    if not isinstance(app_images, list) or not (1 <= len(app_images) <= 64): bad("app_images", "1 to 64 names")
    else:
        for i, n in enumerate(app_images): text(n, f"app_images.{i}", 255, 1)
    threads = item.get("threads")
    names = {k.lower(): v for k, v in images.items()} if isinstance(images, dict) else {}
    if not isinstance(threads, list) or not (1 <= len(threads) <= 8): bad("threads", "1 to 8 threads")
    else:
        for ti, t in enumerate(threads):
            if not isinstance(t, dict) or set(t) - {"attributed", "frames"} or not isinstance(t.get("attributed"), bool):
                bad(f"threads.{ti}", "{ attributed, frames } only"); continue
            frames = t.get("frames")
            if not isinstance(frames, list) or not (1 <= len(frames) <= 128): bad(f"threads.{ti}.frames", "1 to 128 frames"); continue
            for fi, f in enumerate(frames):
                where = f"threads.{ti}.frames.{fi}"
                if not isinstance(f, dict) or set(f) - {"image", "offset", "address", "samples"}: bad(where, "unknown key"); continue
                if not (isinstance(f.get("image"), str) and HEX_UUID.match(f["image"])): bad(f"{where}.image", "Must be a binary UUID")
                elif f["image"].lower() not in names: bad(f"{where}.image", "Not one of the item's images")
                integer(f.get("offset"), f"{where}.offset", 0, SAFE_INT)
                integer(f.get("address"), f"{where}.address", 0, SAFE_INT)
                if "samples" in f: integer(f["samples"], f"{where}.samples", 1, 1_000_000)
            first, last = names.get(str(frames[0].get("image", "")).lower()), names.get(str(frames[-1].get("image", "")).lower())
            in_app = isinstance(app_images, list) and any(names.get(str(f.get("image", "")).lower()) in app_images for f in frames[1:])
            if first in ("dyld", "libdyld.dylib") and last not in ("dyld", "libdyld.dylib", "libsystem_pthread.dylib") and in_app:
                bad(f"threads.{ti}.frames", "Frames go innermost first")
    has = lambda k: item.get(k) is not None
    if kind == "handled":
        error = item.get("error")
        if not isinstance(error, dict): bad("error", "Required for a handled error")
        else:
            for k in set(error) - {"domain", "code", "description", "context"}: bad(f"error.{k}", "unknown key")
            text(error.get("domain"), "error.domain", 200, 1)
            integer(error.get("code"), "error.code", -SAFE_INT, SAFE_INT)
            text(error.get("description"), "error.description", 1000, nullable=True)
            text(error.get("context"), "error.context", 200, nullable=True)
        if has("screen"): text(item["screen"], "screen", 200)
    elif has("error") or has("screen"):
        bad("error" if has("error") else "screen", "Only for a handled error")
    if kind != "crash" and has("exception"): bad("exception", "Only for a crash")
    if kind == "crash" and has("exception"):
        e = item["exception"]
        if not isinstance(e, dict) or set(e) - DIAG_EXCEPTION: bad("exception", "unknown key")
    if kind != "hang" and has("hang_duration_ms"): bad("hang_duration_ms", "Only for a hang")
    return issues[:20]

REPORT_KEYS = {"comment", "severity", "screen_name", "screen_title", "author_name", "author_email", "guest_token",
               "app_context", "screen_trail", "network_log", "app_logs", "recording_seconds", "voice_seconds"}
REQUIRED_REPORT_KEYS = {"comment", "screen_name", "app_context"}
CONTEXT_KEYS = {"bundle_id", "app_name", "app_version", "app_build", "channel", "device_model", "os_name", "os_version",
                "locale", "screen_width", "screen_height", "screen_scale", "orientation", "network_type", "battery_level",
                "low_power_mode", "memory_free_mb", "disk_free_mb", "sdk_version", "device_profile", "framework"}
NEWER_CONTEXT = {"device_profile", "framework"}  # sent only when the config's accepts lists them
SAMPLE_KEYS = {"seconds_ago", "memory_free_mb", "thermal_level"}
CHANNELS = {"debug", "testflight", "app_store", "unknown"}
FRAMEWORKS = {"capacitor", "cordova", "react_native", "flutter"}  # APP_FRAMEWORKS
STEP_KEYS = {"type", "description", "target", "url", "timestamp"}
CALL_KEYS = {"url", "method", "status", "duration_ms", "ok", "error_message", "timestamp", "request_body", "response_body"}
LOG_KEYS = {"level", "message", "timestamp"}
NULLABLE_CONTEXT = {"app_name", "locale", "orientation", "network_type", "battery_level", "low_power_mode", "memory_free_mb", "disk_free_mb"} | NEWER_CONTEXT
LIMITS = {"screenshot": 5 << 20, "video": 50 << 20, "audio": 10 << 20, "attachments": 10 << 20}
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")


def parse_multipart(body: bytes, content_type: str):
    match = re.search(r'boundary="?([^";]+)"?', content_type or "")
    if not match:
        raise ValueError("no boundary")
    delimiter = b"--" + match.group(1).encode()
    parts = []
    for chunk in body.split(delimiter)[1:]:
        if chunk.startswith(b"--"):
            break
        chunk = chunk[2:] if chunk.startswith(b"\r\n") else chunk
        chunk = chunk[:-2] if chunk.endswith(b"\r\n") else chunk
        head, _, content = chunk.partition(b"\r\n\r\n")
        headers = {}
        for line in head.decode("utf-8", "replace").split("\r\n"):
            key, _, value = line.partition(":")
            headers[key.strip().lower()] = value.strip()
        disposition = headers.get("content-disposition", "")
        name = re.search(r'\bname="([^"]*)"', disposition)
        filename = re.search(r'\bfilename="([^"]*)"', disposition)
        parts.append({
            "name": name.group(1) if name else "",
            "filename": filename.group(1) if filename else None,
            "type": headers.get("content-type"),
            "body": content,
        })
    return parts


class State:
    def __init__(self, args):
        self.args = args
        self.reports = {}
        self.number = 0
        self.receipts = set()       # client_ids taken: a retry adds nothing
        self.dropped = []           # each dropped item's reason
        self.configs = 0


def make_handler(state: State):
    args = state.args

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt, *a):
            sys.stderr.write("mock-api: " + fmt % a + "\n")

        def reply(self, status, payload, headers=None):
            body = json.dumps(payload).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            for k, v in (headers or {}).items():
                self.send_header(k, v)
            self.end_headers()
            self.wfile.write(body)

        def refused(self):
            if self.headers.get("X-Keroseen-Key") != args.key:
                return {"error": "Unknown project key", "code": "app_key_invalid"}
            if self.headers.get("X-Keroseen-Bundle-Id") not in args.bundle:
                return {"error": "This app isn't allowed", "code": "bundle_not_allowed"}
            if not (self.headers.get("X-Keroseen-SDK") or "").startswith("ios/"):
                return {"error": "Missing X-Keroseen-SDK", "code": "app_key_invalid"}
            return None

        def do_GET(self):
            path = self.path.split("?")[0]
            if path == "/api/health" or path.startswith("/api/example/"):
                return self.reply(200, {"ok": True})
            if path == "/api/mock/diagnostics":
                return self.reply(200, {"accepted": len(state.receipts), "dropped": state.dropped, "configs": state.configs})
            if path != "/api/app/config":
                return self.reply(404, {"error": "Not found"})
            refusal = self.refused()
            if refusal:
                return self.reply(401, refusal)
            state.configs += 1
            on = set(args.diagnostics) if not args.disabled else set()  # paused: every switch off, as the API says
            config = {
                "enabled": not args.disabled,
                "project_name": args.project_name,
                "config": {"shake": True, "floating_button": args.floating_button, "screenshot_trigger": True,
                           "voice_notes": True, "screen_recording": True, "mask_text_inputs": True, "network_bodies": args.network_bodies,
                           "paused": args.disabled, "diagnostics_crashes": True, "diagnostics_hangs": True,
                           "diagnostics_handled_errors": True, "diagnostics_exception_messages": False},
                "button": {"color": args.button_color, "size": args.button_size, "icon": args.button_icon, "icon_png": None,
                           "preset_icon": args.button_icon},
                "keroiq_enabled": True,
                "max_recording_seconds": 180,
                "max_upload_bytes": 65 << 20,
            }
            if not args.no_accepts:
                config["accepts"] = sorted(NEWER_CONTEXT)
                config["voice_transcription"] = args.voice_transcription
            config["diagnostics"] = {k: k in on for k in DIAG_SWITCHES}
            self.reply(200, config)

        def diagnostics(self, body):
            """POST /api/app/diagnostics, as keroseen's routes/diagnostics.ts answers it."""
            if not args.diagnostics_route:
                return self.reply(404, {"error": "Not found"})
            refusal = self.refused()
            if refusal:
                return self.reply(401, refusal)
            if args.diagnostics_status:
                status = args.diagnostics_status
                codes = {400: "invalid_diagnostic", 401: "app_key_invalid", 413: "upload_too_large", 429: "rate_limited"}
                headers = {"Retry-After": "60"} if status in (429, 503) else None
                return self.reply(status, {"error": f"mock {status}", "code": codes.get(status, "mock"), "issues": []}, headers)
            if len(body) > 256 * 1024:
                return self.reply(413, {"error": "The diagnostics are larger than 256 KB.", "code": "upload_too_large"})
            try:
                post = json.loads(body)
            except ValueError:
                return self.reply(400, {"error": "The diagnostics are not valid.", "code": "invalid_diagnostic", "issues": [{"path": "(body)", "message": "Not valid JSON"}]})
            if not isinstance(post, dict) or set(post) != {"items"} or not isinstance(post["items"], list) or not (1 <= len(post["items"]) <= 10):
                return self.reply(400, {"error": "The diagnostics are not valid.", "code": "invalid_diagnostic", "issues": [{"path": "items", "message": "1 to 10 items, and nothing else"}]})
            def cid(v): return v.get("client_id").lower() if isinstance(v, dict) and isinstance(v.get("client_id"), str) and HEX_UUID.match(v["client_id"]) else None
            if args.disabled or not args.diagnostics:
                reason = "paused" if args.disabled else "off"
                state.dropped += [reason] * len(post["items"])
                return self.reply(202, {"accepted": [], "dropped": [{"index": i, "client_id": cid(v), "reason": reason} for i, v in enumerate(post["items"])]})
            accepted, dropped = [], []
            for index, item in enumerate(post["items"]):
                issues = diagnostic_issues(item)
                if issues:
                    dropped.append({"index": index, "client_id": cid(item), "reason": "invalid", "issues": issues})
                    continue
                if DIAG_KINDS[item["kind"]] not in args.diagnostics:
                    dropped.append({"index": index, "client_id": cid(item), "reason": "off"})
                    continue
                key = item["client_id"].lower()
                accepted.append(key)
                if key in state.receipts:
                    continue
                state.receipts.add(key)
                os.makedirs(args.diagnostics_out, exist_ok=True)
                with open(os.path.join(args.diagnostics_out, f"{key}.json"), "w") as f:
                    json.dump(item, f, indent=2, ensure_ascii=False)
                with open(os.path.join(args.diagnostics_out, f"{key}.check.json"), "w") as f:
                    json.dump({"headers": {h: self.headers.get(h) for h in ("X-Keroseen-Key", "X-Keroseen-Bundle-Id", "X-Keroseen-SDK", "Content-Type")}}, f, indent=2)
            state.dropped += [d["reason"] + ("".join(f" ({i['path']}: {i['message']})" for i in d.get("issues", [])[:3])) for d in dropped]
            self.reply(202, {"accepted": accepted, "dropped": dropped})

        def do_POST(self):
            path = self.path.split("?")[0]
            length = int(self.headers.get("Content-Length") or 0)
            body = self.rfile.read(length)
            if path.startswith("/api/example/"):
                return self.reply(401, {"error": "Wrong email or password"})
            if path == "/api/app/diagnostics":
                return self.diagnostics(body)
            if path != "/api/app/reports":
                return self.reply(404, {"error": "Not found"})
            refusal = self.refused()
            if refusal:
                return self.reply(401, refusal)
            if args.report_status:
                status = args.report_status
                headers = {"Retry-After": "30"} if status == 429 else None
                codes = {400: "invalid_report", 401: "app_key_invalid", 402: "feedback_limit", 413: "upload_too_large",
                         415: "unsupported_media_type", 429: "rate_limited"}
                payload = {"error": f"mock {status}", "code": codes.get(status, "mock")}
                if status == 400: payload["issues"] = [{"path": "comment", "message": "mock"}]
                return self.reply(status, payload, headers)

            key = (self.headers.get("Idempotency-Key") or "").lower()
            problems = []
            if not UUID_RE.match(key):
                problems.append("Idempotency-Key is not a UUID")
            if key in state.reports:
                return self.reply(201, state.reports[key], {"Idempotency-Replayed": "true"})
            try:
                parts = parse_multipart(body, self.headers.get("Content-Type"))
            except ValueError as e:
                return self.reply(400, {"error": str(e), "code": "invalid_report"})

            names = [p["name"] for p in parts]
            data_parts = [p for p in parts if p["name"] == "data"]
            shots = [p for p in parts if p["name"] == "screenshot"]
            try:
                data = json.loads(data_parts[0]["body"]) if data_parts else None
            except json.JSONDecodeError:
                data = None
            if data is None or len(data_parts[0]["body"]) > (1 << 20):
                problems.append("data is missing, not JSON, or over 1 MB")
            else:
                def strict(obj, allowed, where, required=()):
                    extra = set(obj) - set(allowed)
                    missing = set(required) - set(obj)
                    if extra: problems.append(f"{where}: unknown keys {sorted(extra)}")
                    if missing: problems.append(f"{where}: missing keys {sorted(missing)}")
                strict(data, REPORT_KEYS, "data", REQUIRED_REPORT_KEYS)
                ctx = data.get("app_context") or {}
                context_keys = CONTEXT_KEYS - NEWER_CONTEXT if args.no_accepts else CONTEXT_KEYS
                strict(ctx, context_keys, "app_context", CONTEXT_KEYS - NULLABLE_CONTEXT)
                if ctx.get("channel") not in CHANNELS: problems.append("bad channel")
                for i, sample in enumerate(ctx.get("device_profile") or []):
                    strict(sample, SAMPLE_KEYS, f"device_profile[{i}]", {"seconds_ago"})
                if len(ctx.get("device_profile") or []) > 20: problems.append("device_profile too long")
                framework = ctx.get("framework")
                if framework is not None:
                    if not isinstance(framework, dict):
                        problems.append("app_context.framework is not an object")
                    else:
                        strict(framework, {"name", "version"}, "app_context.framework", {"name"})
                        if framework.get("name") not in FRAMEWORKS: problems.append(f"app_context.framework.name {framework.get('name')!r}")
                        version = framework.get("version")
                        if version is not None and (not isinstance(version, str) or len(version) > 32):
                            problems.append("app_context.framework.version is not a string of at most 32")
                for i, step in enumerate(data.get("screen_trail") or []):
                    strict(step, STEP_KEYS, f"screen_trail[{i}]", STEP_KEYS - {"target"})
                    if len(step.get("description", "")) > 500 or len(step.get("url", "")) > 2000: problems.append(f"screen_trail[{i}] too long")
                for i, call in enumerate(data.get("network_log") or []):
                    strict(call, CALL_KEYS, f"network_log[{i}]", CALL_KEYS - {"status", "error_message", "request_body", "response_body"})
                    if len(call.get("url", "")) > 2000: problems.append(f"network_log[{i}].url too long")
                    for body in ("request_body", "response_body"):
                        if len(call.get(body) or "") > 4096: problems.append(f"network_log[{i}].{body} over 4096")
                for i, line in enumerate(data.get("app_logs") or []):
                    strict(line, LOG_KEYS, f"app_logs[{i}]", LOG_KEYS)
                    if len(line.get("message", "")) > 2000: problems.append(f"app_logs[{i}].message too long")
                if len(data.get("screen_trail") or []) > 100: problems.append("screen_trail over 100")
                if len(data.get("network_log") or []) > 200: problems.append("network_log over 200")
                if len(data.get("app_logs") or []) > 200: problems.append("app_logs over 200")
                comment = data.get("comment")
                if not isinstance(comment, str) or len(comment) > 2000: problems.append("comment over 2000")
                elif comment == "" and "audio" not in names: problems.append("comment is empty without a voice note")
                name = (data.get("screen_name") or "").strip()
                if not (1 <= len(name) <= 200): problems.append("screen_name must be 1-200")
                email = data.get("author_email")
                if email is not None and not re.match(r"^(?:[A-Za-z0-9_'+\-]+\.)*[A-Za-z0-9_'+\-]*[A-Za-z0-9_+-]@(?:[A-Za-z0-9][A-Za-z0-9\-]*\.)+[A-Za-z]{2,}$", email):
                    problems.append("author_email is not an email")
                if (data.get("recording_seconds") or 0) > 190: problems.append("recording_seconds over 190")
                if (data.get("voice_seconds") or 0) > 600: problems.append("voice_seconds over 600")
            if len(shots) > 1:
                problems.append("more than one screenshot")
            elif len(shots) == 1 and shots[0]["filename"] is None:
                problems.append("screenshot is a text part, not a file")
            elif len(shots) == 1 and not (shots[0]["body"].startswith(b"\xff\xd8\xff") or shots[0]["body"].startswith(b"\x89PNG")):
                return self.reply(415, {"error": "The screenshot isn't a PNG or JPEG", "code": "unsupported_media_type"})
            for p in parts:
                limit = LIMITS.get(p["name"])
                if limit and len(p["body"]) > limit:
                    return self.reply(413, {"error": f"{p['name']} too large", "code": "upload_too_large"})
                if p["name"] in ("video", "audio") and p["body"][4:8] != b"ftyp":
                    return self.reply(415, {"error": f"{p['name']} is not an MP4/M4A", "code": "unsupported_media_type"})
            if names.count("attachments") > 5: problems.append("more than 5 attachments")
            if problems:
                return self.reply(400, {"error": "Invalid report", "code": "invalid_report",
                                        "issues": [{"path": "data", "message": p} for p in problems]})

            state.number += 1
            created = {"id": str(uuid.uuid4()), "public_number": state.number,
                       "created_at": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")}
            state.reports[key] = created
            folder = os.path.join(args.out, key)
            os.makedirs(folder, exist_ok=True)
            for i, p in enumerate(parts):
                ext = {"data": "json", "screenshot": "jpg", "video": "mp4", "audio": "m4a"}.get(p["name"], "bin")
                filename = f"{p['name']}.{ext}" if p["name"] != "attachments" else f"attachment-{i}-{p['filename']}"
                with open(os.path.join(folder, filename), "wb") as f:
                    f.write(p["body"])
            with open(os.path.join(folder, "check.json"), "w") as f:
                json.dump({"parts": [{"name": p["name"], "filename": p["filename"], "type": p["type"], "bytes": len(p["body"])} for p in parts],
                           "headers": {h: self.headers.get(h) for h in ("X-Keroseen-Key", "X-Keroseen-Bundle-Id", "X-Keroseen-SDK", "Idempotency-Key")},
                           "created": created}, f, indent=2)
            self.reply(201, created)

    return Handler


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--port", type=int, default=8799)
    parser.add_argument("--out", default="mock-reports")
    parser.add_argument("--key", default="kp_example_local")
    parser.add_argument("--bundle", action="append", default=None, help="allowed bundle IDs")
    parser.add_argument("--project-name", default="Meridian Health")
    parser.add_argument("--floating-button", action="store_true", default=True)
    parser.add_argument("--disabled", action="store_true", help="answer enabled: false")
    parser.add_argument("--network-bodies", action="store_true", help="turn network_bodies on")
    parser.add_argument("--button-color", default="#3b82f6", help="the floating button's colour (Settings › Branding)")
    parser.add_argument("--button-size", choices=["default", "small"], default="default")
    parser.add_argument("--button-icon", choices=["bug", "pin", "chat", "star", "logo"], default="bug")
    parser.add_argument("--no-accepts", action="store_true", help="act as an API from before device_profile and framework: no accepts, and refuse them")
    parser.add_argument("--voice-transcription", action="store_true",
                        help="say voice notes are transcribed (voice_transcription: true, as staging); false by default, as production")
    parser.add_argument("--report-status", type=int, help="answer every report with this status")
    parser.add_argument("--diagnostics", default="", help="the diagnostics switches that are on, comma-separated "
                        "(crashes, hangs, handled_errors, exception_messages); none by default")
    parser.add_argument("--diagnostics-out", default=None, help="where taken diagnostic items go (default: --out with -diagnostics)")
    parser.add_argument("--no-diagnostics-route", dest="diagnostics_route", action="store_false",
                        help="act as an API with crash reports off (FEATURE_CRASH_REPORTS): 404")
    parser.add_argument("--diagnostics-status", type=int, help="answer every diagnostics post with this status")
    args = parser.parse_args()
    args.bundle = args.bundle or ["io.keroseen.example"]
    args.diagnostics = [s for s in args.diagnostics.split(",") if s]
    unknown = set(args.diagnostics) - set(DIAG_SWITCHES)
    if unknown:
        parser.error(f"--diagnostics: unknown switches {sorted(unknown)}")
    args.diagnostics_out = args.diagnostics_out or args.out.rstrip("/") + "-diagnostics"
    os.makedirs(args.out, exist_ok=True)
    server = ThreadingHTTPServer(("127.0.0.1", args.port), make_handler(State(args)))
    sys.stderr.write(f"mock-api: listening on http://127.0.0.1:{args.port}, saving reports to {args.out}\n")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
