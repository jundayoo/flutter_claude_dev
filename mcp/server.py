"""flutter_claude_dev MCP Server

Claude Code から `mcp call` 経由で Flutter 実機を操作するための MCP サーバ。
バックエンドとして flutter_claude_dev の DevServer (http://127.0.0.1:8765) を叩く。

事前準備:
  1. Flutter アプリを実機/エミュで起動 (DevServer が listen)
  2. `adb forward tcp:8765 tcp:8765` (Android 実機の場合)
  3. Claude Code の .mcp.json に登録

使い方 (Claude Code から):
  mcp call flutter-claude-dev/screenshot
  mcp call flutter-claude-dev/tap {"id": "new-song-card"}
  mcp call flutter-claude-dev/snapshot
"""
import asyncio
import base64
import json
import os
import subprocess
import sys
from typing import Any
from urllib.parse import urlparse

import httpx
import websockets
from mcp.server import Server
from mcp.server.stdio import stdio_server
from mcp.types import (
    ImageContent,
    TextContent,
    Tool,
)

DEV_SERVER = os.environ.get("FLUTTER_CLAUDE_DEV_URL", "http://127.0.0.1:8765")
HTTP_TIMEOUT = float(os.environ.get("FLUTTER_CLAUDE_DEV_TIMEOUT", "30"))

server = Server("flutter-claude-dev")


# ---------- Tools 定義 ----------

@server.list_tools()
async def list_tools() -> list[Tool]:
    return [
        Tool(
            name="screenshot",
            description=(
                "Take a screenshot of the current Flutter app screen.\n"
                "BEST PRACTICE: call wait_for {idle:true} BEFORE this when "
                "you've just triggered a navigation or animation, otherwise "
                "you'll capture a half-rendered frame.\n"
                "Use ratio (0.25-3.0, default 1.0) to trade size vs detail. "
                "0.6 is plenty for AI visual inspection.\n"
                "LIMITATION: only captures Flutter's RenderRepaintBoundary, "
                "i.e. the Flutter view itself. Floating overlays "
                "(SYSTEM_ALERT_WINDOW), system dialogs, and notification bar "
                "are NOT included — use `screenshot_device` for those."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "ratio": {
                        "type": "number",
                        "description": "Pixel ratio (0.25-3.0). Larger = higher res but bigger.",
                        "default": 1.0,
                    },
                },
            },
        ),
        Tool(
            name="screenshot_device",
            description=(
                "Take an OS-level screenshot via `adb exec-out screencap -p`.\n"
                "Unlike `screenshot` which captures only Flutter's view, this "
                "captures the **entire device screen** — including:\n"
                "  - Floating overlay widgets (SYSTEM_ALERT_WINDOW apps)\n"
                "  - System dialogs, permission prompts\n"
                "  - Notification shade / status bar\n"
                "  - Anything drawn outside the Flutter view\n"
                "BEST PRACTICE: use this for apps that use overlay permission "
                "(floating-widget apps, screen-record apps, accessibility "
                "service UIs). Use the regular `screenshot` for normal "
                "Flutter-only apps — it's faster and more efficient."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "device": {
                        "type": "string",
                        "description": "Optional `adb -s <serial>` for multi-device setups",
                    },
                },
            },
        ),
        Tool(
            name="snapshot",
            description=(
                "Get a flat list of all visible UI elements with bounds, text, and types. "
                "Lightweight summary for the AI to understand the current screen. "
                "Returns: { screen, route, screenSize, elementCount, elements: "
                "[{type, text?, bounds:[x,y,w,h], ...}], registeredActions: [...] }"
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="tree",
            description=(
                "Get the full Widget tree (hierarchical, with all properties). "
                "Heavier than snapshot but shows parent-child relationships. "
                "Use for debugging layout / render issues."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "depth": {
                        "type": "integer",
                        "description": "Max recursion depth (default 32)",
                        "default": 32,
                    },
                },
            },
        ),
        Tool(
            name="state",
            description=(
                "Get current values of all Riverpod providers in the app. "
                "Useful for understanding app state."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="list_actions",
            description=(
                "List all KumaInteractive UI elements currently registered "
                "(buttons, sliders, cells, etc.). Use this to find IDs to invoke."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="tap",
            description=(
                "Tap a UI element by its registered ID (from list_actions).\n"
                "BEST PRACTICE: if you're going to tap then check, wrap "
                "everything in `scenario` instead — it's 1 round trip and "
                "you can chain tap → wait_for → snapshot in one call.\n"
                "For unregistered widgets (no ID), use `gesture` with x,y "
                "obtained from `find_elements`."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "id": {
                        "type": "string",
                        "description": "Action ID, e.g. 'new-song-card', 'tool-play'",
                    },
                    "params": {
                        "type": "object",
                        "description": "Optional parameters for the action",
                    },
                },
                "required": ["id"],
            },
        ),
        Tool(
            name="long_press",
            description="Long-press a UI element by ID.",
            inputSchema={
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                },
                "required": ["id"],
            },
        ),
        Tool(
            name="logs",
            description=(
                "Get recent log entries from the Flutter app (DevLogger). "
                "Default returns last 50 entries.\n"
                "BEST PRACTICE: pass `tag` to filter (e.g. 'AI', 'Audio', "
                "'FlutterError'). Unfiltered logs include DevServer access "
                "logs which are usually noise.\n"
                "For uncaught errors, prefer `get_incidents` — it bundles "
                "screenshot + UI snapshot + state + logs in one shot."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "last": {
                        "type": "integer",
                        "description": "Number of recent entries (default 50)",
                        "default": 50,
                    },
                    "tag": {
                        "type": "string",
                        "description": "Filter by tag (e.g. 'AI', 'Audio')",
                    },
                },
            },
        ),
        Tool(
            name="clear_logs",
            description="Clear all DevLogger entries.",
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="find_elements",
            description=(
                "Find Widgets in the tree. Supports: text (partial match), "
                "type (runtimeType), key (substring), intent (semantic match "
                "via synonyms like '送信'/'保存'/'削除'/'追加'/'再生'/'停止' etc.), "
                "and near (sort by distance from x,y)."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "text": {"type": "string"},
                    "type": {"type": "string"},
                    "key": {"type": "string"},
                    "intent": {
                        "type": "string",
                        "description": "Semantic intent: 送信/戻る/保存/削除/追加/再生/停止/設定/次へ/前へ/検索/メニュー"
                    },
                    "x": {"type": "number", "description": "For near sorting"},
                    "y": {"type": "number"},
                    "limit": {"type": "integer", "default": 50},
                },
            },
        ),
        Tool(
            name="scenario",
            description=(
                "Run a sequence of steps in order. Each step shape:\n"
                "  {id: 'action-id', params?: {...}}    invoke registered action\n"
                "  {wait: 1500}                         sleep ms\n"
                "  {gesture: {type:'tap', x, y}}        send a gesture\n"
                "  {gesture: {type:'swipe', fromX,fromY,toX,toY, durationMs?}}\n"
                "  {snapshot: true}                     embed current UI snapshot\n"
                "  {state: true}                        embed Provider state\n"
                "  {logs: true, n?: 20}                 embed recent logs\n"
                "Useful for multi-step UI tests in a single call."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "steps": {
                        "type": "array",
                        "items": {"type": "object"},
                    },
                },
                "required": ["steps"],
            },
        ),
        Tool(
            name="health",
            description=(
                "Check that the DevServer is reachable and responsive. "
                "Returns app name, version, time, and action count. "
                "USE THIS FIRST in every new session to confirm the bridge "
                "to the device is alive."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="hot_reload",
            description=(
                "Trigger Flutter hot reload on the **default DevServer** "
                "(port 8765 unless FLUTTER_CLAUDE_DEV_URL is set). "
                "Re-runs main() preserving app state. Requires the app to be "
                "launched via `flutter run`.\n"
                "FOR MULTI-ENGINE APPS (e.g. floating overlay): use "
                "`hot_reload_all` instead — this tool only reloads one engine."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="hot_reload_all",
            description=(
                "Hot reload **every live engine** discovered in the port range. "
                "Scans 8765-8775 (configurable), reads each one's /vm-service, "
                "and triggers reloadSources on every isolate in every engine "
                "in parallel.\n"
                "USE WHEN: editing Dart code in an app with multiple "
                "FlutterEngines (main + floating overlay, main + isolate "
                "workers, etc.). One call reloads them all."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "port_min": {"type": "integer", "default": 8765},
                    "port_max": {"type": "integer", "default": 8775},
                },
            },
        ),
        Tool(
            name="overlay_status",
            description=(
                "One-shot snapshot of all live DevServers in the port range. "
                "Returns: app name, version, action count, incident count, "
                "annotation count, and registered actions PER ENGINE.\n"
                "USE WHEN: starting a session in a multi-engine app, or when "
                "you suspect one engine has died. Faster than calling /health "
                "+ /actions + /incidents per port manually."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "port_min": {"type": "integer", "default": 8765},
                    "port_max": {"type": "integer", "default": 8775},
                },
            },
        ),
        Tool(
            name="engines",
            description=(
                "List all live DevServers (engines) in the port range with "
                "just their port + app + version. Lightweight — use this to "
                "see which engines are up, then call specific tools per port."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "port_min": {"type": "integer", "default": 8765},
                    "port_max": {"type": "integer", "default": 8775},
                },
            },
        ),
        Tool(
            name="devtools_urls",
            description=(
                "Return DevTools URLs (Flutter widget inspector / timeline / "
                "memory / network) for **every live engine**. Each URL is "
                "ready to open in a browser — clicking attaches DevTools to "
                "that specific engine's VM Service.\n"
                "USE WHEN: you want IDE-grade debugging on the overlay engine "
                "(not just the main engine). Run `flutter run` first so VM "
                "Service is up."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "port_min": {"type": "integer", "default": 8765},
                    "port_max": {"type": "integer", "default": 8775},
                },
            },
        ),
        Tool(
            name="native_incidents",
            description=(
                "Pull native crashes from `adb logcat -b crash` and Java "
                "exceptions from main buffer. Catches what Dart's "
                "FlutterError.onError CANNOT catch: native SIGSEGV / Java "
                "RuntimeException / OOM kills.\n"
                "USE WHEN: app crashed but /incidents is empty (= Dart didn't "
                "see it). Returns parsed crash blocks with the FATAL line, "
                "stack, and surrounding context."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "device": {"type": "string"},
                    "limit": {
                        "type": "integer",
                        "description": "Max crash blocks to return",
                        "default": 10,
                    },
                },
            },
        ),
        Tool(
            name="bridge_call",
            description=(
                "Debug helper: send a payload to a KumaOverlayBridge channel "
                "on a specific port and return the result. Equivalent to "
                "`POST /bridge/<channel>` with {'payload': ...}.\n"
                "USE WHEN: you want to test if a bridge handler is registered "
                "and works, without writing Dart code. Saves 1 build cycle."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "port": {"type": "integer"},
                    "channel": {"type": "string"},
                    "payload": {
                        "description": "Any JSON-serializable value",
                    },
                },
                "required": ["port", "channel"],
            },
        ),
        Tool(
            name="restart_app",
            description=(
                "Hard-restart the app on the device via adb. "
                "Stops the current process and starts the activity again. "
                "Clears all in-memory state (a true cold start). "
                "Defaults to FLUTTER_APP_PACKAGE env var; override with `package`."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "package": {"type": "string", "description": "e.g. com.example.app"},
                    "activity": {"type": "string", "description": "default: .MainActivity"},
                    "device": {"type": "string", "description": "adb -s <serial>"},
                },
            },
        ),
        Tool(
            name="restart_logical",
            description=(
                "Trigger a logical restart by calling DevServer's onRestartRequested. "
                "Does not kill the process; depends on app-side wiring."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="gesture",
            description=(
                "Send a touch gesture at logical coordinates. "
                "type=tap|double_tap|long_press|swipe|drag.\n"
                "BEST PRACTICE: don't guess coordinates. First call "
                "`find_elements` (with text/intent/type) to get the bounds, "
                "then tap the center of those bounds.\n"
                "For registered Kuma widgets, prefer the ID-based `tap` tool."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "type": {
                        "type": "string",
                        "enum": ["tap", "double_tap", "long_press", "swipe", "drag"],
                    },
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "fromX": {"type": "number"},
                    "fromY": {"type": "number"},
                    "toX": {"type": "number"},
                    "toY": {"type": "number"},
                    "durationMs": {"type": "integer"},
                    "holdMs": {"type": "integer"},
                    "steps": {"type": "integer"},
                },
                "required": ["type"],
            },
        ),
        Tool(
            name="get_annotations",
            description=(
                "Get human-drawn annotations on the dashboard screenshot. "
                "Each annotation has a bounds rectangle, an optional note "
                "(e.g. 'add a button here'), and the captured screen name.\n"
                "CALL THIS AT THE START of every session to see if the human "
                "left visual instructions. They are higher priority than "
                "anything else in the queue — the human invested effort to "
                "draw it. After implementing, call `delete_annotation` to "
                "clear it."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="delete_annotation",
            description="Remove a specific annotation by id.",
            inputSchema={
                "type": "object",
                "properties": {"id": {"type": "integer"}},
                "required": ["id"],
            },
        ),
        Tool(
            name="clear_annotations",
            description="Remove all annotations.",
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="get_incidents",
            description=(
                "List captured incidents (uncaught errors with full context: "
                "screenshot, UI snapshot, provider state, recent logs). "
                "Optionally fetch one by id.\n"
                "WHEN TO USE: any time something seems wrong, OR at session "
                "start to see if there were past crashes. Don't try to "
                "reproduce a bug from scratch — the incident already has the "
                "exact scene frozen."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "id": {"type": "integer"},
                    "with_screenshot": {"type": "boolean"},
                },
            },
        ),
        Tool(
            name="wait_for",
            description=(
                "Block until a condition is met or timeout. Conditions (one of):\n"
                "  text: 'completed'       UI element with that text appears\n"
                "  type: 'TextField'        Widget of that type appears\n"
                "  id: 'submit-button'     Registered action with that id appears\n"
                "  idle: true              UI is idle (no scheduled frames)\n"
                "Optional: timeout (ms, default 5000), interval (ms), exact (bool).\n"
                "USE INSTEAD OF SLEEP. Never `Future.delayed` or shell `sleep`. "
                "After tap/navigation: `wait_for {idle:true}` before screenshot/snapshot."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "text": {"type": "string"},
                    "type": {"type": "string"},
                    "id": {"type": "string"},
                    "idle": {"type": "boolean"},
                    "exact": {"type": "boolean"},
                    "timeout": {"type": "integer"},
                    "interval": {"type": "integer"},
                },
            },
        ),
        Tool(
            name="baseline_save",
            description=(
                "Save the current screen as a named baseline for visual "
                "regression testing. Call this when UI is in a known-good "
                "state. Later use baseline_diff to detect visual changes."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "name": {"type": "string"},
                    "ratio": {"type": "number", "default": 1.0},
                },
                "required": ["name"],
            },
        ),
        Tool(
            name="baseline_diff",
            description=(
                "Compare the current screen against a saved baseline. "
                "Returns a diff PNG (changed pixels highlighted in red) "
                "and statistics (diff pixel count, ratio, size change)."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "name": {"type": "string"},
                    "ratio": {"type": "number", "default": 1.0},
                    "threshold": {"type": "integer", "default": 30},
                },
                "required": ["name"],
            },
        ),
        Tool(
            name="baseline_list",
            description="List all saved baselines.",
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="recommend_next",
            description=(
                "When stuck, lost, or starting a new conversation phase, call this. "
                "Returns the top 3 actions you should take right now, based on:\n"
                "  - Pending human annotations (highest priority)\n"
                "  - Recent uncaught errors (incidents)\n"
                "  - Recent tool usage patterns (e.g. tapping a lot but never "
                "calling snapshot — suggests using snapshot)\n"
                "  - Unused features\n"
                "Call this whenever you're unsure what to do next."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="usage_stats",
            description=(
                "Show how each flutter_claude_dev feature has been used in this "
                "session. Lists top-used endpoints and 'never used' features. "
                "Useful for self-audit: if you've been screenshotting a lot but "
                "never using baseline_diff or annotations, this surfaces it."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="input_text",
            description=(
                "Type text into a TextField. Target one of:\n"
                "  focused: true   the currently focused field\n"
                "  x, y            field whose bounds contain this point\n"
                "  index: N        N-th EditableText (0-indexed)\n"
                "Optional append:true to append instead of replace."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "text": {"type": "string"},
                    "focused": {"type": "boolean"},
                    "x": {"type": "number"},
                    "y": {"type": "number"},
                    "index": {"type": "integer"},
                    "append": {"type": "boolean"},
                },
                "required": ["text"],
            },
        ),
    ]


async def _vm_call(ws, rpc_id, method, params=None):
    msg = {"jsonrpc": "2.0", "id": rpc_id, "method": method}
    if params:
        msg["params"] = params
    await ws.send(json.dumps(msg))
    # 該当 id のレスポンスが返るまで他のイベントは捨てる
    while True:
        raw = await ws.recv()
        try:
            resp = json.loads(raw)
        except Exception:
            continue
        if resp.get("id") == rpc_id:
            return resp


# ---------- Tools 実装 ----------

async def _http(client: httpx.AsyncClient, method: str, path: str, **kwargs):
    url = f"{DEV_SERVER}{path}"
    r = await client.request(method, url, timeout=HTTP_TIMEOUT, **kwargs)
    r.raise_for_status()
    return r


async def _discover_engines(
    client: httpx.AsyncClient,
    port_min: int = 8765,
    port_max: int = 8775,
) -> list[dict[str, Any]]:
    """Scan port range and return all live DevServers as
    `[{port, app, appVersion, packageVersion}, ...]`."""
    results: list[dict[str, Any]] = []

    async def probe(p: int):
        try:
            r = await client.get(f"http://127.0.0.1:{p}/health", timeout=1.0)
            if r.status_code != 200:
                return
            d = r.json()
            results.append({
                "port": p,
                "app": d.get("app"),
                "appVersion": d.get("appVersion"),
                "packageVersion": d.get("packageVersion"),
            })
        except Exception:
            pass

    await asyncio.gather(*(probe(p) for p in range(port_min, port_max + 1)))
    results.sort(key=lambda e: e["port"])
    return results


async def _hot_reload_one(client: httpx.AsyncClient, port: int) -> dict[str, Any]:
    """Trigger reloadSources on a single engine's VM Service. Returns
    `{port, ok, isolates|error}`."""
    try:
        r = await client.get(
            f"http://127.0.0.1:{port}/vm-service", timeout=3.0
        )
        info = r.json()
    except Exception as e:
        return {"port": port, "ok": False, "error": f"vm-service fetch: {e}"}

    ws_uri = info.get("wsUri")
    if not ws_uri:
        return {"port": port, "ok": False, "error": "VM Service URI unavailable (release build?)"}

    parsed = urlparse(ws_uri)
    vm_port = parsed.port
    if vm_port:
        try:
            subprocess.run(
                ["adb", "forward", f"tcp:{vm_port}", f"tcp:{vm_port}"],
                timeout=5, capture_output=True,
            )
        except Exception as e:
            return {"port": port, "ok": False, "error": f"adb forward failed: {e}"}

    try:
        async with websockets.connect(ws_uri) as ws:
            vm = await _vm_call(ws, 1, "getVM")
            isolates = vm.get("result", {}).get("isolates", [])
            if not isolates:
                return {"port": port, "ok": False, "error": "no isolates"}
            results = []
            for i, iso in enumerate(isolates):
                resp = await _vm_call(
                    ws, 10 + i, "reloadSources",
                    {"isolateId": iso["id"]},
                )
                success = resp.get("result", {}).get("success", False)
                results.append({
                    "isolate": iso.get("name"),
                    "success": success,
                    "result": resp.get("result"),
                    "error": resp.get("error"),
                })
        return {
            "port": port,
            "ok": all(r["success"] for r in results),
            "isolates": results,
        }
    except Exception as e:
        return {"port": port, "ok": False, "error": f"VM Service call: {e}"}


@server.call_tool()
async def call_tool(name: str, arguments: dict[str, Any]) -> list[Any]:
    async with httpx.AsyncClient() as client:
        try:
            if name == "screenshot":
                ratio = arguments.get("ratio", 1.0)
                r = await _http(client, "GET", f"/screenshot?ratio={ratio}")
                b64 = base64.b64encode(r.content).decode()
                return [
                    ImageContent(type="image", data=b64, mimeType="image/png"),
                    TextContent(
                        type="text",
                        text=f"Screenshot taken ({len(r.content)} bytes, ratio={ratio})",
                    ),
                ]

            if name == "screenshot_device":
                cmd = ["adb"]
                device = arguments.get("device")
                if device:
                    cmd += ["-s", device]
                # `exec-out` returns binary stdout without TTY line conversion.
                cmd += ["exec-out", "screencap", "-p"]
                try:
                    proc = subprocess.run(
                        cmd,
                        capture_output=True,
                        timeout=15,
                    )
                except FileNotFoundError:
                    return [
                        TextContent(
                            type="text",
                            text="`adb` is not on PATH. Install Android Platform-Tools.",
                        )
                    ]
                except subprocess.TimeoutExpired:
                    return [
                        TextContent(
                            type="text",
                            text="adb screencap timed out (>15s). Device unreachable?",
                        )
                    ]
                if proc.returncode != 0:
                    err = proc.stderr.decode(errors="replace").strip()
                    return [
                        TextContent(
                            type="text",
                            text=f"adb screencap failed (rc={proc.returncode}): {err}",
                        )
                    ]
                png = proc.stdout
                if not png or len(png) < 64:
                    return [
                        TextContent(
                            type="text",
                            text=(
                                "adb screencap returned empty/tiny output. "
                                "Connect a device and `adb devices` to verify."
                            ),
                        )
                    ]
                b64 = base64.b64encode(png).decode()
                return [
                    ImageContent(type="image", data=b64, mimeType="image/png"),
                    TextContent(
                        type="text",
                        text=(
                            f"Device screenshot taken ({len(png)} bytes, OS-level capture "
                            f"— includes floating overlays / system UI)"
                        ),
                    ),
                ]

            if name == "snapshot":
                r = await _http(client, "GET", "/snapshot")
                return [TextContent(type="text", text=r.text)]

            if name == "state":
                r = await _http(client, "GET", "/state")
                return [TextContent(type="text", text=r.text)]

            if name == "list_actions":
                r = await _http(client, "GET", "/actions")
                return [TextContent(type="text", text=r.text)]

            if name == "tree":
                depth = arguments.get("depth", 32)
                r = await _http(client, "GET", f"/tree?depth={depth}")
                return [TextContent(type="text", text=r.text)]

            if name == "tap":
                payload = {"id": arguments["id"]}
                if "params" in arguments:
                    payload["params"] = arguments["params"]
                r = await _http(client, "POST", "/action", json=payload)
                return [TextContent(type="text", text=r.text)]

            if name == "long_press":
                payload = {"id": arguments["id"], "params": {"action": "longPress"}}
                r = await _http(client, "POST", "/action", json=payload)
                return [TextContent(type="text", text=r.text)]

            if name == "logs":
                last = arguments.get("last", 50)
                tag = arguments.get("tag")
                r = await _http(client, "GET", f"/logs?last={last}")
                if tag:
                    data = r.json()
                    filtered = [l for l in data.get("logs", []) if l.get("tag") == tag]
                    return [TextContent(
                        type="text",
                        text=json.dumps({"count": len(filtered), "logs": filtered}, ensure_ascii=False, indent=2),
                    )]
                return [TextContent(type="text", text=r.text)]

            if name == "clear_logs":
                r = await _http(client, "POST", "/logs/clear")
                return [TextContent(type="text", text=r.text)]

            if name == "find_elements":
                params = {
                    k: arguments[k]
                    for k in ("text", "type", "key", "intent", "x", "y", "limit")
                    if k in arguments and arguments[k] is not None
                }
                r = await client.get(f"{DEV_SERVER}/find", params=params,
                                     timeout=HTTP_TIMEOUT)
                r.raise_for_status()
                return [TextContent(type="text", text=r.text)]

            if name == "scenario":
                r = await _http(client, "POST", "/script", json={"steps": arguments["steps"]})
                return [TextContent(type="text", text=r.text)]

            if name == "health":
                r = await _http(client, "GET", "/health")
                return [TextContent(type="text", text=r.text)]

            if name == "gesture":
                payload = {k: v for k, v in arguments.items() if v is not None}
                r = await _http(client, "POST", "/gesture", json=payload)
                return [TextContent(type="text", text=r.text)]

            if name == "restart_app":
                pkg = arguments.get("package") or os.environ.get(
                    "FLUTTER_APP_PACKAGE", "")
                if not pkg:
                    return [TextContent(
                        type="text",
                        text=("Need 'package' argument or FLUTTER_APP_PACKAGE "
                              "env var (e.g. com.example.app)"),
                    )]
                activity = arguments.get("activity") or ".MainActivity"
                device = arguments.get("device")
                adb_base = ["adb"]
                if device:
                    adb_base += ["-s", device]
                stop = subprocess.run(
                    adb_base + ["shell", "am", "force-stop", pkg],
                    timeout=10, capture_output=True, text=True,
                )
                await asyncio.sleep(0.5)
                start = subprocess.run(
                    adb_base + ["shell", "am", "start", "-n", f"{pkg}/{activity}"],
                    timeout=10, capture_output=True, text=True,
                )
                return [TextContent(type="text", text=json.dumps({
                    "ok": stop.returncode == 0 and start.returncode == 0,
                    "package": pkg,
                    "activity": activity,
                    "stop_stdout": stop.stdout.strip(),
                    "stop_stderr": stop.stderr.strip(),
                    "start_stdout": start.stdout.strip(),
                    "start_stderr": start.stderr.strip(),
                }, ensure_ascii=False, indent=2))]

            if name == "restart_logical":
                r = await _http(client, "POST", "/restart-app")
                return [TextContent(type="text", text=r.text)]

            if name == "get_annotations":
                r = await _http(client, "GET", "/annotations")
                return [TextContent(type="text", text=r.text)]

            if name == "delete_annotation":
                r = await _http(client, "DELETE", f"/annotations/{arguments['id']}")
                return [TextContent(type="text", text=r.text)]

            if name == "clear_annotations":
                r = await _http(client, "POST", "/annotations/clear")
                return [TextContent(type="text", text=r.text)]

            if name == "get_incidents":
                if "id" in arguments:
                    qs = "?screenshot=base64" if arguments.get("with_screenshot") else ""
                    r = await _http(client, "GET", f"/incidents/{arguments['id']}{qs}")
                else:
                    r = await _http(client, "GET", "/incidents")
                return [TextContent(type="text", text=r.text)]

            if name == "wait_for":
                payload = {k: v for k, v in arguments.items() if v is not None}
                r = await _http(client, "POST", "/wait_for", json=payload)
                return [TextContent(type="text", text=r.text)]

            if name == "input_text":
                payload = {k: v for k, v in arguments.items() if v is not None}
                r = await _http(client, "POST", "/input", json=payload)
                return [TextContent(type="text", text=r.text)]

            if name == "baseline_save":
                params = {
                    "name": arguments["name"],
                    "ratio": arguments.get("ratio", 1.0),
                }
                r = await client.post(
                    f"{DEV_SERVER}/baseline/save",
                    params=params, timeout=HTTP_TIMEOUT,
                )
                r.raise_for_status()
                return [TextContent(type="text", text=r.text)]

            if name == "baseline_list":
                r = await _http(client, "GET", "/baseline")
                return [TextContent(type="text", text=r.text)]

            if name == "recommend_next":
                r = await _http(client, "GET", "/recommend_next")
                return [TextContent(type="text", text=r.text)]

            if name == "usage_stats":
                r = await _http(client, "GET", "/usage_stats")
                return [TextContent(type="text", text=r.text)]

            if name == "baseline_diff":
                params = {
                    "name": arguments["name"],
                    "ratio": arguments.get("ratio", 1.0),
                    "threshold": arguments.get("threshold", 30),
                }
                r = await client.get(
                    f"{DEV_SERVER}/baseline/diff",
                    params=params, timeout=HTTP_TIMEOUT,
                )
                r.raise_for_status()
                stats = {
                    "diffPixels": r.headers.get("X-Diff-Pixels"),
                    "totalPixels": r.headers.get("X-Diff-Total"),
                    "diffRatio": r.headers.get("X-Diff-Ratio"),
                    "sizeChanged": r.headers.get("X-Diff-SizeChanged"),
                }
                b64 = base64.b64encode(r.content).decode()
                return [
                    ImageContent(type="image", data=b64, mimeType="image/png"),
                    TextContent(
                        type="text",
                        text=json.dumps(stats, indent=2),
                    ),
                ]

            if name == "hot_reload":
                # 1. DevServer から VM Service URL を取得
                r = await _http(client, "GET", "/vm-service")
                info = r.json()
                ws_uri = info.get("wsUri")
                if not ws_uri:
                    return [TextContent(
                        type="text",
                        text="VM Service URL unavailable (release build?)",
                    )]

                # 2. VM Service ポートは実機内部なので adb forward する
                parsed = urlparse(ws_uri)
                vm_port = parsed.port
                if vm_port:
                    try:
                        subprocess.run(
                            ["adb", "forward", f"tcp:{vm_port}", f"tcp:{vm_port}"],
                            timeout=5, capture_output=True,
                        )
                    except Exception as e:
                        return [TextContent(
                            type="text",
                            text=f"adb forward failed for VM port {vm_port}: {e}",
                        )]

                # 3. VM Service に WS 接続して reloadSources
                async with websockets.connect(ws_uri) as ws:
                    vm = await _vm_call(ws, 1, "getVM")
                    isolates = vm.get("result", {}).get("isolates", [])
                    if not isolates:
                        return [TextContent(type="text", text="No isolates found")]
                    results = []
                    for i, iso in enumerate(isolates):
                        resp = await _vm_call(
                            ws,
                            10 + i,
                            "reloadSources",
                            {"isolateId": iso["id"]},
                        )
                        ok = resp.get("result", {}).get("success", False)
                        results.append({
                            "isolate": iso.get("name"),
                            "success": ok,
                            "result": resp.get("result"),
                            "error": resp.get("error"),
                        })
                return [TextContent(
                    type="text",
                    text=json.dumps(
                        {"ok": all(r["success"] for r in results), "isolates": results},
                        ensure_ascii=False, indent=2,
                    ),
                )]

            if name == "hot_reload_all":
                port_min = arguments.get("port_min", 8765)
                port_max = arguments.get("port_max", 8775)
                engines = await _discover_engines(client, port_min, port_max)
                if not engines:
                    return [TextContent(
                        type="text",
                        text=f"No DevServers found in port range {port_min}-{port_max}",
                    )]
                tasks = [_hot_reload_one(client, e["port"]) for e in engines]
                reload_results = await asyncio.gather(*tasks)
                return [TextContent(
                    type="text",
                    text=json.dumps({
                        "ok": all(r.get("ok") for r in reload_results),
                        "engineCount": len(engines),
                        "engines": [
                            {**e, **r}
                            for e, r in zip(engines, reload_results)
                        ],
                    }, ensure_ascii=False, indent=2),
                )]

            if name == "overlay_status":
                port_min = arguments.get("port_min", 8765)
                port_max = arguments.get("port_max", 8775)
                engines = await _discover_engines(client, port_min, port_max)
                if not engines:
                    return [TextContent(
                        type="text",
                        text=f"No DevServers found in port range {port_min}-{port_max}",
                    )]
                async def fetch_status(e):
                    p = e["port"]
                    base = f"http://127.0.0.1:{p}"
                    out = dict(e)
                    for path, key in [
                        ("/actions", "actions"),
                        ("/incidents", "incidents"),
                        ("/annotations", "annotations"),
                        ("/vm-service", "vmService"),
                    ]:
                        try:
                            r = await client.get(base + path, timeout=2.0)
                            if r.status_code == 200:
                                out[key] = r.json()
                            else:
                                out[key] = {"_status": r.status_code}
                        except Exception as ex:
                            out[key] = {"_error": str(ex)}
                    return out
                statuses = await asyncio.gather(*(fetch_status(e) for e in engines))
                # actions の中身は重いので count に圧縮
                for s in statuses:
                    if isinstance(s.get("actions"), dict):
                        a = s["actions"]
                        s["actions"] = {
                            "count": a.get("count"),
                            "screen": a.get("screen"),
                            "route": a.get("route"),
                            "actionIds": [
                                act.get("id") for act in (a.get("actions") or [])
                            ],
                        }
                    if isinstance(s.get("incidents"), dict):
                        s["incidents"] = {
                            "count": s["incidents"].get("count"),
                            "latest": (s["incidents"].get("incidents") or [None])[-1] if s["incidents"].get("count") else None,
                        }
                    if isinstance(s.get("annotations"), dict):
                        s["annotations"] = {
                            "count": s["annotations"].get("count"),
                        }
                return [TextContent(
                    type="text",
                    text=json.dumps({
                        "engineCount": len(engines),
                        "engines": statuses,
                    }, ensure_ascii=False, indent=2),
                )]

            if name == "engines":
                port_min = arguments.get("port_min", 8765)
                port_max = arguments.get("port_max", 8775)
                engines = await _discover_engines(client, port_min, port_max)
                return [TextContent(
                    type="text",
                    text=json.dumps({
                        "count": len(engines),
                        "engines": engines,
                    }, ensure_ascii=False, indent=2),
                )]

            if name == "devtools_urls":
                from urllib.parse import quote
                port_min = arguments.get("port_min", 8765)
                port_max = arguments.get("port_max", 8775)
                engines = await _discover_engines(client, port_min, port_max)
                if not engines:
                    return [TextContent(
                        type="text",
                        text=f"No DevServers found in port range {port_min}-{port_max}",
                    )]
                async def fetch_vm(e):
                    p = e["port"]
                    try:
                        r = await client.get(
                            f"http://127.0.0.1:{p}/vm-service", timeout=2.0,
                        )
                        if r.status_code != 200:
                            return {**e, "error": f"vm-service status {r.status_code}"}
                        info = r.json()
                        ws_uri = info.get("wsUri")
                        if not ws_uri:
                            return {**e, "error": "no wsUri"}
                        # adb forward を自動で貼る
                        parsed = urlparse(ws_uri)
                        if parsed.port:
                            try:
                                subprocess.run(
                                    ["adb", "forward",
                                     f"tcp:{parsed.port}", f"tcp:{parsed.port}"],
                                    timeout=3, capture_output=True,
                                )
                            except Exception:
                                pass
                        # DevTools の公式ホスト + encoded URI
                        encoded = quote(ws_uri, safe="")
                        devtools = f"https://flutter-devtools.web.app/?uri={encoded}"
                        return {
                            **e,
                            "vmServiceUri": info.get("serverUri"),
                            "wsUri": ws_uri,
                            "devtoolsUrl": devtools,
                        }
                    except Exception as ex:
                        return {**e, "error": str(ex)}
                results = await asyncio.gather(*(fetch_vm(e) for e in engines))
                return [TextContent(
                    type="text",
                    text=json.dumps({
                        "count": len(results),
                        "engines": results,
                        "hint": (
                            "Open `devtoolsUrl` in a browser for each engine you "
                            "want to inspect. Each one connects to that engine's "
                            "VM Service for full DevTools UI."
                        ),
                    }, ensure_ascii=False, indent=2),
                )]

            if name == "native_incidents":
                device = arguments.get("device")
                limit = arguments.get("limit", 10)
                cmd = ["adb"]
                if device:
                    cmd += ["-s", device]
                # crash buffer + main buffer から FATAL を拾う
                cmd += [
                    "logcat", "-d",
                    "-b", "crash", "-b", "main",
                    "AndroidRuntime:E", "DEBUG:E", "libc:F", "*:S",
                ]
                try:
                    proc = subprocess.run(
                        cmd, capture_output=True, timeout=15,
                    )
                except FileNotFoundError:
                    return [TextContent(
                        type="text",
                        text="adb not on PATH. Install Android Platform-Tools.",
                    )]
                except subprocess.TimeoutExpired:
                    return [TextContent(
                        type="text",
                        text="adb logcat timed out (>15s).",
                    )]
                if proc.returncode != 0:
                    return [TextContent(
                        type="text",
                        text=f"adb logcat failed (rc={proc.returncode}): "
                             f"{proc.stderr.decode(errors='replace')}",
                    )]
                text = proc.stdout.decode(errors="replace")
                if not text.strip():
                    return [TextContent(
                        type="text",
                        text=json.dumps({
                            "count": 0,
                            "incidents": [],
                            "hint": "No native crashes in logcat buffers.",
                        }, ensure_ascii=False, indent=2),
                    )]

                # クラッシュ単位に分割: 「FATAL EXCEPTION」「Fatal signal」「*** ***」の前で切る
                incidents: list[str] = []
                current: list[str] = []
                markers = ("FATAL EXCEPTION", "Fatal signal", "*** ***")
                for line in text.splitlines():
                    if any(m in line for m in markers):
                        if current and any(m in "\n".join(current) for m in markers):
                            incidents.append("\n".join(current))
                        current = [line]
                    else:
                        current.append(line)
                if current and any(m in "\n".join(current) for m in markers):
                    incidents.append("\n".join(current))

                # メタ情報を軽く抽出
                def summarize(block: str) -> dict[str, Any]:
                    summary: dict[str, Any] = {"raw": block}
                    for line in block.splitlines()[:20]:
                        if "FATAL EXCEPTION" in line:
                            summary["type"] = "java"
                            summary["headline"] = line.strip()
                            break
                        if "Fatal signal" in line:
                            summary["type"] = "native"
                            summary["headline"] = line.strip()
                            break
                        if "*** ***" in line:
                            summary["type"] = "tombstone"
                            summary["headline"] = line.strip()
                            break
                    return summary

                incidents = incidents[-limit:]
                summarized = [summarize(b) for b in incidents]
                return [TextContent(
                    type="text",
                    text=json.dumps({
                        "count": len(summarized),
                        "incidents": summarized,
                        "hint": (
                            "type=native = SIGSEGV/SIGABRT etc. (C++/JNI). "
                            "type=java = AndroidRuntime FATAL (Java exception). "
                            "type=tombstone = native crash with tombstone."
                        ),
                    }, ensure_ascii=False, indent=2),
                )]

            if name == "bridge_call":
                port = arguments["port"]
                channel = arguments["channel"]
                payload = arguments.get("payload")
                url = f"http://127.0.0.1:{port}/bridge/{channel}"
                try:
                    r = await client.post(
                        url, json={"payload": payload}, timeout=10.0,
                    )
                    return [TextContent(
                        type="text",
                        text=json.dumps({
                            "status": r.status_code,
                            "body": r.json() if r.headers.get("content-type", "").startswith("application/json") else r.text,
                        }, ensure_ascii=False, indent=2),
                    )]
                except Exception as e:
                    return [TextContent(
                        type="text",
                        text=f"bridge_call failed: {e}",
                    )]

            return [TextContent(type="text", text=f"Unknown tool: {name}")]
        except httpx.ConnectError as e:
            return [TextContent(
                type="text",
                text=(
                    f"❌ Cannot reach DevServer at {DEV_SERVER}. "
                    f"Make sure Flutter app is running and "
                    f"`adb forward tcp:8765 tcp:8765` is active.\n"
                    f"Error: {e}"
                ),
            )]
        except httpx.HTTPStatusError as e:
            return [TextContent(
                type="text",
                text=f"HTTP {e.response.status_code}: {e.response.text}",
            )]
        except Exception as e:
            return [TextContent(type="text", text=f"Error: {type(e).__name__}: {e}")]


# ---------- main ----------

async def main():
    async with stdio_server() as (read_stream, write_stream):
        await server.run(
            read_stream,
            write_stream,
            server.create_initialization_options(),
        )


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
