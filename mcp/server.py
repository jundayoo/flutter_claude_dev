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
                "Take a screenshot of the current Flutter app screen. "
                "Returns PNG image. Optionally specify pixelRatio (default 1.0)."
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
                "Tap a UI element by its registered ID (from list_actions)."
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
                "Default returns last 50 entries."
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
                "Find Widgets in the tree by text, type, or key. "
                "Useful for locating elements that aren't registered as KumaInteractive."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "text": {"type": "string", "description": "Exact or partial Text widget content"},
                    "type": {"type": "string", "description": "Widget runtime type name"},
                    "key": {"type": "string", "description": "Substring match against Widget key"},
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
            description="Check that the DevServer is reachable and responsive.",
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="hot_reload",
            description=(
                "Trigger Flutter hot reload via the Dart VM Service. "
                "Re-runs main() preserving app state. Useful after editing "
                "Dart source files. Requires the app to be running in debug mode."
            ),
            inputSchema={"type": "object", "properties": {}},
        ),
        Tool(
            name="gesture",
            description=(
                "Send a touch gesture at logical coordinates. "
                "type=tap|double_tap|long_press|swipe|drag."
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
                q = []
                for k in ("text", "type", "key"):
                    v = arguments.get(k)
                    if v:
                        q.append(f"{k}={httpx.QueryParams({k:v})[k]}")
                qs = "&".join(q)
                r = await _http(client, "GET", f"/find?{qs}" if qs else "/find")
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
