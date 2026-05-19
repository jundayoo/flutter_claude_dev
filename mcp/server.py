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
import sys
from typing import Any

import httpx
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
                "Lightweight summary for the AI to understand the current screen."
            ),
            inputSchema={"type": "object", "properties": {}},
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
                "Run a sequence of actions in order. "
                "Each step is either {id, params?} or {wait: <milliseconds>}. "
                "Returns the result of each step."
            ),
            inputSchema={
                "type": "object",
                "properties": {
                    "steps": {
                        "type": "array",
                        "items": {"type": "object"},
                        "description": "Array of {id,params?} or {wait:ms}",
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
    ]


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
