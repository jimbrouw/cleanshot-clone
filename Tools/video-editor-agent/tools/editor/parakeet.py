#!/usr/bin/env python3
"""Local Parakeet transcription (parakeet-mlx) -> source-time word JSON.

Free and offline after the one-time model download. Output is the same
`{"words": [{"text", "start", "end"}]}` shape the catalog (`--transcript`,
`<media>.words.json` sidecars) and the video-qa engine already read.

Configuration (environment first, then the pack's `.env`):
  PARAKEET_BIN      parakeet-mlx executable (required)
  PARAKEET_MODEL    Hugging Face model id (default: the CLI's own default)
  PARAKEET_HF_HOME  where model weights are cached (passed to the CLI as HF_HOME)

Usage:
  python3 tools/editor/parakeet.py MEDIA [-o OUT.json | -o -] [--model ID]
Default output is a `<media>.words.json` sidecar next to MEDIA.

Stdlib only and Python 3.9-compatible so any python3 can call it; the heavy
model code lives in parakeet-mlx's own environment.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

PACK_ROOT = Path(__file__).resolve().parents[2]
SETTINGS = ("PARAKEET_BIN", "PARAKEET_MODEL", "PARAKEET_HF_HOME")


def settings(env_file=None):
    """Environment wins; the pack `.env` fills gaps. Never executes `.env`."""
    found = {k: os.environ.get(k, "").strip() for k in SETTINGS}
    env_file = Path(env_file) if env_file else PACK_ROOT / ".env"
    if env_file.is_file():
        for line in env_file.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if line.startswith("export "):
                line = line[len("export "):]
            key, sep, value = line.partition("=")
            key = key.strip()
            if sep and key in found and not found[key]:
                found[key] = value.strip().strip("\"'")
    return found


def merge_tokens(tokens):
    """Join parakeet sub-word tokens into words. A token that starts with a
    space opens a new word; anything else (word pieces, punctuation) attaches
    to the current word."""
    words = []
    for token in tokens:
        text = token.get("text", "")
        if not text.strip():
            continue
        confidence = token.get("confidence")
        if words and not text[:1].isspace():
            word = words[-1]
            word["text"] += text
            word["end"] = max(word["end"], float(token["end"]))
            if confidence is not None:
                word["confidence"] = min(word.get("confidence", confidence), confidence)
        else:
            word = {"text": text.strip(), "start": float(token["start"]), "end": float(token["end"])}
            if confidence is not None:
                word["confidence"] = confidence
            words.append(word)
    for word in words:
        word["start"] = round(word["start"], 3)
        word["end"] = round(word["end"], 3)
        if "confidence" in word:
            word["confidence"] = round(word["confidence"], 3)
    return words


def words_from_output(data):
    tokens = [t for sentence in data.get("sentences", []) for t in sentence.get("tokens", [])]
    return merge_tokens(tokens)


def transcribe(source, output=None, model=None, env_file=None):
    """Transcribe SOURCE (audio or video). Returns the result dict and, unless
    OUTPUT is "-", writes it to OUTPUT (default `<source>.words.json`)."""
    source = Path(source).resolve()
    if not source.is_file():
        raise ValueError(f"Media file not found: {source}")
    cfg = settings(env_file)
    exe = cfg["PARAKEET_BIN"]
    if not exe or not (Path(exe).is_file() or shutil.which(exe)):
        raise ValueError("PARAKEET_BIN is not set or not found; point it at the parakeet-mlx executable in .env")
    model = model or cfg["PARAKEET_MODEL"] or None
    ffmpeg = os.environ.get("FFMPEG") or os.environ.get("FFMPEG_PATH") or shutil.which("ffmpeg") or "ffmpeg"
    env = dict(os.environ, PYTHONWARNINGS="ignore", HF_HUB_DISABLE_PROGRESS_BARS="1")
    if cfg["PARAKEET_HF_HOME"]:
        env["HF_HOME"] = cfg["PARAKEET_HF_HOME"]
    with tempfile.TemporaryDirectory(prefix="parakeet-") as temporary:
        wav = Path(temporary) / "audio.wav"
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-y", "-i", str(source), "-vn",
                        "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", str(wav)], check=True)
        command = [exe, str(wav), "--output-format", "json", "--output-dir", temporary]
        if model:
            command += ["--model", model]
        result = subprocess.run(command, env=env, capture_output=True, text=True)
        produced = Path(temporary) / "audio.json"
        if result.returncode != 0 or not produced.is_file():
            noise = [l for l in (result.stderr + result.stdout).splitlines()
                     if l.strip() and "Ignoring invalid distribution" not in l]
            raise ValueError("parakeet-mlx failed:\n" + "\n".join(noise[-15:]))
        data = json.loads(produced.read_text(encoding="utf-8"))
    words = words_from_output(data)
    doc = {"engine": "parakeet-mlx", "model": model or "default", "source": source.name,
           "text": data.get("text", "").strip(), "words": words}
    if output != "-":
        target = Path(output) if output else source.with_suffix(".words.json")
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        doc["path"] = str(target)
    return doc


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("media")
    parser.add_argument("-o", "--output", help='output JSON path, or "-" for stdout (default: <media>.words.json)')
    parser.add_argument("--model", help="Hugging Face model id (default: PARAKEET_MODEL or the CLI default)")
    args = parser.parse_args(argv)
    try:
        doc = transcribe(args.media, args.output, args.model)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        print("ERROR: " + str(error), file=sys.stderr)
        return 1
    if args.output == "-":
        json.dump(doc, sys.stdout, indent=2, ensure_ascii=False)
        sys.stdout.write("\n")
    else:
        print(f"{len(doc['words'])} words -> {doc['path']}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
