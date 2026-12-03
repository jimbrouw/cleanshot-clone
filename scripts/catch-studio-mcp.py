#!/usr/bin/env python3
"""Local MCP stdio adapter for the opt-in Catch Studio Unix socket."""
import json
import os
import socket
import sys

MAX_MESSAGE = 1_048_576
CAPTURE_KEY = os.environ.get("CATCH_CAPTURE_KEY", "")
SOCKET_PATH = f"/tmp/catch-studio-{os.getuid()}/bridge.sock"

# Non-destructive editing & inspection tools available whenever opt-in MCP access is enabled in Catch Settings.
# Live capture tools (load_script, screenshot, start, pause, resume, stop, status) still require CATCH_CAPTURE_KEY.
EDITING_TOOLS = {
    "list_takes",
    "selected_take",
    "init_edit_project",
    "import_edited_take",
    "open_review",
    "transcribe_take",
    "cut_by_transcript",
    "tighten_pauses",
    "set_layout_and_framing",
    "add_zoom",
    "add_callout",
    "set_captions",
    "add_motion_graphics",
    "render_take",
    "qa_take",
}

LONG_RUNNING_TOOLS = {"transcribe_take", "render_take", "qa_take", "tighten_pauses"}

TOOLS = [
    # --- Capture-key-gated Studio control tools ---
    ("load_script", "Load the teleprompter script and separate edit notes; does not start playback or recording.", {
        "script": {"type": "string"},
        "edit_notes": {"type": "string"},
    }, ["script"]),
    ("screenshot", "Capture the current display and return the saved screenshot path.", {}, []),
    ("start", "Start Studio recording.", {}, []),
    ("pause", "Pause Studio recording.", {}, []),
    ("resume", "Resume Studio recording.", {}, []),
    ("stop", "Stop the current recording and return the finalized MP4 path.", {}, []),
    ("status", "Get the Studio state and any recording error.", {}, []),

    # --- Round-trip orchestration tools ---
    ("list_takes", "List known Catch video takes with multi-stream paths, handoff info, project state, and edited versions.", {
        "limit": {"type": "integer", "minimum": 1, "maximum": 200},
        "include_versions": {"type": "boolean"},
    }, []),
    ("selected_take", "Get the explicitly selected finished take, multi-stream paths, timing/geometry, script, edit notes, and edit project state.", {}, []),
    ("init_edit_project", "Create or load a non-destructive versioned HyperFrames + editor.py sidecar project for a take.", {
        "take_path": {"type": "string"},
        "lane": {"type": "string"},
        "fps": {"type": "number"},
        "width": {"type": "integer"},
        "height": {"type": "integer"},
        "name": {"type": "string"},
    }, []),
    ("import_edited_take", "Register a rendered MP4 + QA summary + review URL into Catch History and take metadata as a non-destructive version linked to the source take.", {
        "take_path": {"type": "string"},
        "rendered_mp4_path": {"type": "string"},
        "version": {"type": "string"},
        "qa_verdict": {"type": "string"},
        "qa_report_path": {"type": "string"},
        "review_url": {"type": "string"},
        "notes": {"type": "string"},
    }, ["rendered_mp4_path"]),
    ("open_review", "Open Review Take in Catch, launch a local review canvas via serve-review.py, or prepare a here.now review directory.", {
        "take_path": {"type": "string"},
        "mode": {"type": "string", "enum": ["review_take", "local_canvas", "here_now"]},
        "version": {"type": "string"},
        "port": {"type": "integer", "minimum": 0, "maximum": 65535},
        "start_server": {"type": "boolean"},
    }, []),

    # --- Tella-style granular declarative editing tools ---
    ("transcribe_take", "Generate word-level source timestamps via HyperFrames/Whisper (or Catch captions sidecar) and remap through the active EDL.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "engine": {"type": "string", "enum": ["auto", "hyperframes", "whisper", "captions_sidecar"]},
        "language": {"type": "string"},
        "force": {"type": "boolean"},
    }, []),
    ("cut_by_transcript", "Remove source time ranges, phrases, or word indices via cumulative EDL and remap transcript + timeline events with edl-tighten.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "remove_ranges": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "start": {"type": "number"},
                    "end": {"type": "number"},
                    "reason": {"type": "string"},
                },
                "required": ["start", "end"],
            },
        },
        "remove_phrases": {"type": "array", "items": {"type": "string"}},
        "remove_word_indices": {"type": "array", "items": {"type": "integer"}},
        "fps": {"type": "number"},
    }, []),
    ("tighten_pauses", "Detect and cut long silences and optional filler words with frame-quantized onset protection and synced EDL remap.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "max_pause_seconds": {"type": "number"},
        "keep_pause_seconds": {"type": "number"},
        "noise_db": {"type": "number"},
        "remove_fillers": {"type": "boolean"},
        "filler_words": {"type": "array", "items": {"type": "string"}},
        "fps": {"type": "number"},
    }, []),
    ("set_layout_and_framing", "Configure Tella-style background, padding, rounded corners, aspect ratio, and timed screen/camera layout switches using separate streams.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "background": {
            "type": "object",
            "properties": {
                "type": {"type": "string"},
                "value": {"type": "string"},
                "gradient": {"type": "array", "items": {"type": "string"}},
            },
        },
        "padding": {"type": "number"},
        "corner_radius": {"type": "number"},
        "shadow": {"type": "boolean"},
        "aspect_ratio": {"type": "string", "enum": ["16:9", "9:16", "1:1", "4:5"]},
        "default_layout": {"type": "string", "enum": ["screen_with_pip", "screen_only", "camera_only", "split_horizontal", "split_vertical"]},
        "segments": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {
                    "id": {"type": "string"},
                    "start": {"type": "number"},
                    "end": {"type": "number"},
                    "layout": {"type": "string"},
                    "camera_position": {"type": "string"},
                    "camera_scale": {"type": "number"},
                    "screen_scale": {"type": "number"},
                    "transition": {"type": "string"},
                },
                "required": ["start", "end", "layout"],
            },
        },
    }, []),
    ("add_zoom", "Add a timed normalized region zoom keyframe to the HyperFrames composition.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "id": {"type": "string"},
        "start": {"type": "number"},
        "end": {"type": "number"},
        "target_x": {"type": "number"},
        "target_y": {"type": "number"},
        "scale": {"type": "number"},
        "easing": {"type": "string"},
    }, ["start", "end", "target_x", "target_y", "scale"]),
    ("add_callout", "Add a timed callout overlay with stable ID to the HyperFrames composition and storyboard.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "id": {"type": "string"},
        "start": {"type": "number"},
        "end": {"type": "number"},
        "text": {"type": "string"},
        "style": {"type": "string", "enum": ["pill", "card", "arrow", "highlight", "lower_third"]},
        "x": {"type": "number"},
        "y": {"type": "number"},
        "accent_color": {"type": "string"},
    }, ["start", "end", "text"]),
    ("set_captions", "Configure word-synced karaoke or styled captions in the HyperFrames composition.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "enabled": {"type": "boolean"},
        "style": {"type": "string", "enum": ["karaoke", "clean_bottom", "bold_pop", "minimal"]},
        "position": {"type": "string", "enum": ["bottom", "center", "top"]},
        "font_family": {"type": "string"},
        "font_size": {"type": "number"},
        "highlight_color": {"type": "string"},
        "max_words_per_line": {"type": "integer"},
    }, ["enabled"]),
    ("add_motion_graphics", "Add a HyperFrames motion-graphics scene or full-frame takeover with stable ID.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "id": {"type": "string"},
        "start": {"type": "number"},
        "end": {"type": "number"},
        "template": {"type": "string", "enum": ["title_card", "chapter_card", "stat_card", "cta_endcard", "custom_html"]},
        "title": {"type": "string"},
        "subtitle": {"type": "string"},
        "html": {"type": "string"},
        "takeover": {"type": "boolean"},
    }, ["start", "end", "template"]),
    ("render_take", "Render the HyperFrames composition deterministically to a new immutable versioned MP4.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "version": {"type": "string"},
        "quality": {"type": "string", "enum": ["draft", "standard", "high"]},
        "dry_run": {"type": "boolean"},
    }, []),
    ("qa_take", "Run the 4-layer tools/video-qa check on a rendered MP4 and return structured verdict, issues, and evidence paths.", {
        "take_path": {"type": "string"},
        "project_dir": {"type": "string"},
        "version": {"type": "string"},
        "video_path": {"type": "string"},
        "skip_semantic": {"type": "boolean"},
        "skip_frames": {"type": "boolean"},
        "require_layers": {"type": "array", "items": {"type": "string"}},
    }, []),
]

TOOLS_BY_NAME = {entry[0]: entry for entry in TOOLS}


def call_bridge(name, arguments):
    request = {"action": name, **arguments}
    if name not in EDITING_TOOLS:
        request["capture_key"] = CAPTURE_KEY
    body = json.dumps(request, ensure_ascii=False).encode() + b"\n"
    if len(body) > MAX_MESSAGE:
        raise ValueError("Request exceeds the bridge size limit.")
    timeout = 330 if name in LONG_RUNNING_TOOLS else 65
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
        connection.settimeout(timeout)
        connection.connect(SOCKET_PATH)
        connection.sendall(body)
        with connection.makefile("rb") as response:
            line = response.readline(MAX_MESSAGE + 1)
    if not line.endswith(b"\n") or len(line) > MAX_MESSAGE:
        raise ValueError("Invalid bridge response.")
    result = json.loads(line)
    if not isinstance(result, dict):
        raise ValueError("Invalid bridge response.")
    return result


def handle(message):
    method = message.get("method")
    available = [tool for tool in TOOLS if CAPTURE_KEY or tool[0] in EDITING_TOOLS]
    if method == "initialize":
        params = message.get("params")
        requested = params.get("protocolVersion") if isinstance(params, dict) else None
        version = requested if requested in ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25") else "2025-11-25"
        return {"protocolVersion": version, "capabilities": {"tools": {}}, "serverInfo": {"name": "catch-studio", "version": "0.2.0"}}
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": [{"name": name, "description": desc, "inputSchema": {"type": "object", "properties": props, "required": required, "additionalProperties": False}} for name, desc, props, required in available]}
    if method == "tools/call":
        params = message.get("params")
        if not isinstance(params, dict):
            raise ValueError("Tool params must be an object.")
        name = params.get("name")
        args = params.get("arguments", {})
        if not isinstance(name, str) or name not in {tool[0] for tool in available} or not isinstance(args, dict):
            raise ValueError("Unknown tool or invalid arguments.")
        _, _, props, required = TOOLS_BY_NAME[name]
        allowed = set(props)
        if set(args) - allowed:
            raise ValueError("Unexpected arguments.")
        missing = [field for field in required if field not in args]
        if missing:
            raise ValueError(f"Missing required argument(s): {', '.join(missing)}")
        if name == "load_script" and (not isinstance(args.get("script"), str) or not isinstance(args.get("edit_notes", ""), str)):
            raise ValueError("script and edit_notes must be strings.")
        try:
            result = call_bridge(name, args)
        except (OSError, ValueError) as error:
            result = {"error": f"Catch bridge unavailable or disabled: {error}"}
        return {"content": [{"type": "text", "text": json.dumps(result, ensure_ascii=False)}], "isError": "error" in result}
    raise ValueError("Method not found")


def main():
    while True:
        line = sys.stdin.buffer.readline(MAX_MESSAGE + 1)
        if not line:
            break
        if len(line) > MAX_MESSAGE:
            while line and not line.endswith(b"\n"):
                line = sys.stdin.buffer.readline(MAX_MESSAGE + 1)
            print(json.dumps({"jsonrpc": "2.0", "id": None, "error": {
                "code": -32600, "message": "Request exceeds the size limit."
            }}), flush=True)
            continue
        request = None
        try:
            request = json.loads(line)
            if not isinstance(request, dict) or request.get("jsonrpc") != "2.0":
                raise ValueError("Invalid JSON-RPC request")
            if "id" not in request:
                continue
            result = handle(request)
            reply = {"jsonrpc": "2.0", "id": request["id"], "result": result}
        except (ValueError, TypeError, json.JSONDecodeError) as error:
            reply = {"jsonrpc": "2.0", "id": request.get("id") if isinstance(request, dict) else None, "error": {"code": -32600, "message": str(error)}}
        print(json.dumps(reply, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
