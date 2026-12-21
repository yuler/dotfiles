"""A Codex statusline provider using newline-delimited MCP over stdio."""

import json
import sys
import time
from pathlib import Path


URI = "ui://codex-quota/footer"
TOOL = {
    "name": "statusline",
    "title": "Quota countdown",
    "description": "Show the current model, quota countdowns and context usage in the Codex footer.",
    "inputSchema": {"type": "object", "properties": {}},
    "_meta": {
        "openai/ui": {"entrypoints": [{"type": "statusline", "resourceUri": URI}]}
    },
}


def countdown(reset, now):
    if not reset or reset <= now:
        return ""
    minutes = (reset - now) // 60
    hours, minutes = divmod(minutes, 60)
    days, hours = divmod(hours, 24)
    if days:
        return f"{days}d" + (f"{hours}h" if hours else "")
    if hours:
        return f"{hours}h" + (f"{minutes}m" if minutes else "")
    return f"{minutes}m" if minutes else "<1m"


def render(state):
    thread = state.get("thread", {})
    model = thread.get("model", {})
    context = thread.get("usage", {}).get("context", {})
    fields = {}

    def add(key, value, color):
        if value:
            fields[key] = {"type": "text", "props": {"color": "status-" + color},
                           "children": [value]}

    name = model.get("display_name") or "Codex"
    reasoning = model.get("reasoning_level")
    add("model-with-reasoning", f"{name} {reasoning}" if reasoning else name, "model")
    add("permissions", thread.get("permissions", {}).get("display_name"), "mode")

    limits = state.get("account", {}).get("rate_limits", [])
    quota = next((s for s in limits if s["limit_id"] == "codex"),
                 limits[0] if len(limits) == 1 else {})
    now = int(time.time())
    for window in (quota.get("primary_limit"), quota.get("secondary_limit")):
        if not window:
            continue
        duration = window.get("window_minutes")
        if duration == 300:
            key, label = "five-hour-limit", "5h"
        elif duration == 10080:
            key, label = "weekly-limit", "Wk"
        else:
            continue
        remaining = max(0, min(100, round(100 - window["used_percent"])))
        timer = countdown(window.get("resets_at"), now)
        add(key, f"{label}: {remaining}%" + (f" ({timer})" if timer else ""), "limit")

    if (used := context.get("used_percentage")) is not None:
        add("context-remaining", f"{max(0, 100 - used):.0f}% left", "usage")
    if (tokens := context.get("used_tokens")) is not None:
        add("used-tokens", f"{tokens:,} tokens", "usage")
    cwd = thread.get("workspace", {}).get("cwd")
    if cwd:
        add("current-dir", cwd.replace(str(Path.home()) + "/", "~/", 1), "path")
    order = state.get("config", {}).get("statusline_items") or fields
    return {
        "type": "row",
        "props": {"gap": 2, "rowGap": 0, "wrap": "wrap"},
        "children": [fields[k] for k in order if k in fields],
    }


def respond(method, params):
    if method == "initialize":
        return {
            "protocolVersion": "2025-06-18",
            "capabilities": {"tools": {}, "resources": {}},
            "serverInfo": {"name": "codex-quota", "version": "1.0"},
        }
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [TOOL]}
    if method == "tools/call":
        if params.get("name") != TOOL["name"]:
            raise ValueError("Unknown tool name")
        return {
            "content": [{"type": "text", "text": f"The statusline resource is {URI}."}]
        }
    if method == "resources/list":
        return {
            "resources": [
                {"name": "footer", "uri": URI, "mimeType": "application/json"}
            ]
        }
    if method == "resources/templates/list":
        return {"resourceTemplates": []}
    if method == "resources/read":
        if params.get("uri") != URI:
            raise ValueError("Unknown resource URI")
        state = params.get("_meta", {}).get("com.openai/codex-statusline-state", {})
        return {
            "contents": [
                {
                    "uri": URI,
                    "mimeType": "application/json",
                    "text": json.dumps(render(state), ensure_ascii=False),
                }
            ]
        }
    raise KeyError(method)


def main():
    for line in sys.stdin.buffer:
        reply = {"jsonrpc": "2.0", "id": None}
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or not isinstance(
                request.get("method"), str
            ):
                reply["error"] = {"code": -32600, "message": "Invalid request"}
            elif "id" not in request:
                continue
            else:
                reply["id"] = request["id"]
                reply["result"] = respond(request["method"], request.get("params", {}))
        except json.JSONDecodeError:
            reply["error"] = {"code": -32700, "message": "Parse error"}
        except KeyError:
            reply["error"] = {"code": -32601, "message": "Method not found"}
        except (TypeError, ValueError, AttributeError):
            reply["error"] = {"code": -32602, "message": "Invalid parameters"}
        print(json.dumps(reply), flush=True)


if __name__ == "__main__":
    main()
