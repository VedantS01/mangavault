"""Voice narration for downloaded manga.

Two phases, both resumable and stored under <manga>/narration/:

1. Transcription — each page image goes through Gemini vision with a
   reading-order prompt (panels right-to-left then top-to-bottom for
   manga, top-to-bottom for webtoons; bubbles ordered within each
   panel). Output: narration/<chapter-dir>.json.
2. TTS (optional) — every dialogue line becomes an audio clip via
   Gemini TTS, one stable voice per character, tone-driven delivery.
   Clips land in narration/<chapter-dir>/ and are referenced from the
   JSON; the reader falls back to the browser's speech synthesis for
   chapters without clips.

Requires GEMINI_API_KEY (or GOOGLE_API_KEY) — a free key from
https://aistudio.google.com/apikey works; calls are rate-limited to
stay inside the free tier.
"""

from __future__ import annotations

import base64
import hashlib
import json
import os
import shutil
import struct
import subprocess
import time
from pathlib import Path
from typing import Any, Callable

import httpx

from .library import load_manifest, parse_chapter_selection

API = "https://generativelanguage.googleapis.com/v1beta"
# Free-tier picks. The "-latest" aliases track Google's current models so
# they don't 404 as generations roll over (pinned 2.5 names are already
# closed to new keys now that Gemini 3 has shipped). flash-lite sits in the
# highest free requests-per-day tier and is vision-capable, so it maximises
# pages transcribed per day. Bump to gemini-flash-latest with --model for
# higher transcription quality at a lower daily ceiling.
DEFAULT_VISION_MODEL = "gemini-flash-lite-latest"
# TTS has a much smaller free daily cap and each line spends audio tokens
# against the per-minute token budget; flash-tts is the higher-limit option.
DEFAULT_TTS_MODEL = "gemini-2.5-flash-preview-tts"

# Documented free-tier requests/day by model, for an up-front estimate only;
# the real ceiling is whatever the API enforces (and Google adjusts these).
FREE_TIER_RPD = {
    "gemini-flash-lite-latest": 1000,
    "gemini-3.1-flash-lite-preview": 1000,
    "gemini-flash-latest": 250,
    "gemini-2.5-flash": 250,
    "gemini-3-flash-preview": 250,
    "gemini-2.5-flash-lite": 1000,
    "gemini-2.5-pro": 100,
}

NARRATOR_VOICE = "Charon"
VOICE_PALETTE = [
    "Puck", "Kore", "Fenrir", "Aoede", "Leda", "Orus", "Zephyr",
    "Autonoe", "Callirrhoe", "Despina", "Erinome", "Gacrux", "Umbriel",
]

TRANSCRIBE_PROMPT_RTL = """\
You are preparing a manga page for spoken narration. This is a Japanese-style
manga page: panels are read RIGHT to LEFT, then TOP to BOTTOM. Within each
panel, speech bubbles are also read right-to-left, top-to-bottom.

Walk the page in exactly that reading order and transcribe every text element.
Return ONLY a JSON object of this shape (no markdown fences):

{"items": [{"panel": <1-based panel number in reading order>,
  "type": "dialogue" | "thought" | "narration" | "sfx",
  "speaker": "<character name if identifiable, else short description like 'boy with dark hair', or null for narration/sfx>",
  "text": "<the text, translated/kept in English as printed>",
  "tone": "<one or two words for delivery: e.g. calm, excited, shouting, whispering, tense, sad, cheerful, neutral>"}]}

Rules:
- The items array must follow reading order across the whole page.
- Keep speaker names consistent with the printed dialogue when characters
  are named; reuse the same name/description for the same character.
- "sfx" is for onomatopoeia / sound-effect lettering; keep those short.
- If the page has no text at all, return {"items": []}.
"""

TRANSCRIBE_PROMPT_TTB = """\
You are preparing a webtoon/manhwa page segment for spoken narration. It is
read TOP to BOTTOM (left-to-right where side by side).

Walk the image in that reading order and transcribe every text element.
Return ONLY a JSON object of this shape (no markdown fences):

{"items": [{"panel": <1-based panel number in reading order>,
  "type": "dialogue" | "thought" | "narration" | "sfx",
  "speaker": "<character name if identifiable, else short description, or null>",
  "text": "<the text as printed>",
  "tone": "<one or two words for delivery: e.g. calm, excited, shouting, whispering, tense, neutral>"}]}

Rules:
- The items array must follow top-to-bottom reading order.
- Keep speaker names consistent for the same character.
- "sfx" is for sound-effect lettering; keep those short.
- If the segment has no text, return {"items": []}.
"""


class NarrationError(RuntimeError):
    pass


class QuotaExhaustedError(NarrationError):
    """Free-tier daily quota is spent — retrying now won't help; resume later."""


def api_key() -> str:
    key = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    if not key:
        raise NarrationError(
            "no GEMINI_API_KEY (or GOOGLE_API_KEY) in the environment.\n"
            "Get a free key at https://aistudio.google.com/apikey and:\n"
            "  export GEMINI_API_KEY=...\n"
        )
    return key


def _is_daily_quota(resp: httpx.Response) -> bool:
    """True when a 429 is a per-day quota rather than a per-minute burst.

    Google returns structured QuotaFailure details; per-day violations carry
    a 'PerDay' quota id / 'per day' text, and RetryInfo asks for a long wait.
    """
    body = resp.text or ""
    low = body.lower()
    if "perday" in low.replace("_", "") or "per day" in low or "requests per day" in low:
        return True
    try:
        details = resp.json().get("error", {}).get("details", [])
        for d in details:
            for viol in d.get("violations", []):
                blob = json.dumps(viol).lower()
                if "perday" in blob.replace("_", "") or "day" in blob:
                    return True
            retry = d.get("retryDelay", "")
            if isinstance(retry, str) and retry.endswith("s"):
                try:
                    if float(retry[:-1]) > 300:  # >5 min → daily-scale wait
                        return True
                except ValueError:
                    pass
    except (ValueError, AttributeError):
        pass
    return False


def voice_for_speaker(speaker: str | None) -> str:
    """Stable voice per character; narrator/sfx get the narrator voice."""
    if not speaker:
        return NARRATOR_VOICE
    digest = hashlib.md5(speaker.strip().lower().encode()).digest()
    return VOICE_PALETTE[digest[0] % len(VOICE_PALETTE)]


def style_prompt(item: dict[str, Any]) -> str:
    """Delivery instruction + text for the TTS model."""
    tone = (item.get("tone") or "").strip()
    kind = item.get("type") or "dialogue"
    text = item["text"]
    if kind == "narration":
        lead = f"Narrate this manga caption in a {tone or 'measured'} storyteller tone"
    elif kind == "thought":
        lead = f"Say this inner thought softly, {tone or 'reflective'}"
    elif kind == "sfx":
        lead = "Say this sound effect quickly and dramatically"
    else:
        lead = f"Say this manga dialogue line in a {tone or 'natural'} voice"
    return f"{lead}: {text}"


def pcm_to_wav(pcm: bytes, rate: int = 24000, channels: int = 1, width: int = 2) -> bytes:
    byte_rate = rate * channels * width
    block_align = channels * width
    return (
        b"RIFF"
        + struct.pack("<I", 36 + len(pcm))
        + b"WAVEfmt "
        + struct.pack("<IHHIIHH", 16, 1, channels, rate, byte_rate, block_align, 8 * width)
        + b"data"
        + struct.pack("<I", len(pcm))
        + pcm
    )


class Gemini:
    """Minimal REST client with free-tier-friendly pacing."""

    def __init__(self, key: str, rpm: float = 8.0):
        self._client = httpx.Client(
            base_url=API,
            headers={"x-goog-api-key": key},
            timeout=120.0,
        )
        self._min_interval = 60.0 / max(rpm, 0.1)
        self._last = 0.0

    def close(self) -> None:
        self._client.close()

    def _post(self, path: str, payload: dict) -> dict:
        for attempt in range(6):
            wait = self._min_interval - (time.monotonic() - self._last)
            if wait > 0:
                time.sleep(wait)
            self._last = time.monotonic()
            try:
                resp = self._client.post(path, json=payload)
            except httpx.TransportError:
                time.sleep(min(2**attempt, 30))
                continue
            if resp.status_code == 429:
                if _is_daily_quota(resp):
                    # Per-day cap: backing off for seconds is pointless. Stop
                    # cleanly; narrate_manga has saved progress and can resume.
                    raise QuotaExhaustedError(
                        "hit the free-tier daily quota for this model. Progress "
                        "is saved — re-run the same command later (quota resets "
                        "daily, ~midnight Pacific) to continue where it stopped.\n"
                        "  • larger daily budget: --model gemini-2.5-flash-lite "
                        "(1000/day) for transcription\n"
                        "  • skip baked audio: --tts none (the reader still "
                        "narrates with free on-device voices)"
                    )
                delay = float(resp.headers.get("Retry-After") or min(15 * (attempt + 1), 90))
                time.sleep(delay)
                continue
            if resp.status_code >= 500:
                time.sleep(min(2**attempt, 30))
                continue
            if resp.is_error:
                raise NarrationError(
                    f"Gemini {path}: HTTP {resp.status_code}: {resp.text[:300]}"
                )
            return resp.json()
        raise NarrationError(f"Gemini {path}: gave up after repeated 429/5xx")

    @staticmethod
    def _text_of(data: dict) -> str:
        try:
            parts = data["candidates"][0]["content"]["parts"]
            return "".join(p.get("text", "") for p in parts)
        except (KeyError, IndexError) as e:
            raise NarrationError(f"unexpected Gemini response shape: {e}") from e

    def transcribe_page(
        self, image: bytes, mime: str, direction: str, model: str
    ) -> list[dict[str, Any]]:
        prompt = TRANSCRIBE_PROMPT_TTB if direction == "ttb" else TRANSCRIBE_PROMPT_RTL
        payload = {
            "contents": [{
                "parts": [
                    {"inline_data": {"mime_type": mime,
                                     "data": base64.b64encode(image).decode()}},
                    {"text": prompt},
                ],
            }],
            "generationConfig": {"responseMimeType": "application/json"},
        }
        text = self._text_of(self._post(f"/models/{model}:generateContent", payload))
        cleaned = text.strip().removeprefix("```json").removeprefix("```").removesuffix("```")
        try:
            items = json.loads(cleaned).get("items", [])
        except json.JSONDecodeError as e:
            raise NarrationError(f"model returned invalid JSON: {e}") from e
        out = []
        for it in items:
            if not isinstance(it, dict) or not (it.get("text") or "").strip():
                continue
            out.append({
                "panel": it.get("panel"),
                "type": it.get("type") or "dialogue",
                "speaker": it.get("speaker"),
                "text": str(it["text"]).strip(),
                "tone": it.get("tone"),
            })
        return out

    def tts(self, item: dict[str, Any], model: str) -> bytes:
        """Render one line to WAV bytes."""
        payload = {
            "contents": [{"parts": [{"text": style_prompt(item)}]}],
            "generationConfig": {
                "responseModalities": ["AUDIO"],
                "speechConfig": {
                    "voiceConfig": {
                        "prebuiltVoiceConfig": {
                            "voiceName": voice_for_speaker(
                                item.get("speaker") if item.get("type") in ("dialogue", "thought") else None
                            )
                        }
                    }
                },
            },
        }
        data = self._post(f"/models/{model}:generateContent", payload)
        try:
            b64 = data["candidates"][0]["content"]["parts"][0]["inlineData"]["data"]
        except (KeyError, IndexError):
            try:
                b64 = data["candidates"][0]["content"]["parts"][0]["inline_data"]["data"]
            except (KeyError, IndexError) as e:
                raise NarrationError(f"no audio in TTS response: {e}") from e
        return pcm_to_wav(base64.b64decode(b64))

    def list_tts_models(self) -> list[str]:
        try:
            data = self._client.get("/models", params={"pageSize": 1000}).json()
            return sorted(
                m["name"].removeprefix("models/")
                for m in data.get("models", [])
                if "tts" in m["name"]
            )
        except (httpx.HTTPError, ValueError, KeyError):
            return []


def _compress_wav(wav_path: Path) -> Path:
    """WAV -> AAC .m4a via macOS afconvert when available (≈8x smaller)."""
    if not shutil.which("afconvert"):
        return wav_path
    m4a = wav_path.with_suffix(".m4a")
    try:
        subprocess.run(
            ["afconvert", "-f", "m4af", "-d", "aac", "-b", "64000",
             str(wav_path), str(m4a)],
            check=True, capture_output=True,
        )
    except subprocess.CalledProcessError:
        return wav_path
    wav_path.unlink(missing_ok=True)
    return m4a


def narration_json_path(manga_dir: Path, chapter_dir: str) -> Path:
    return manga_dir / "narration" / f"{chapter_dir}.json"


def _log(msg: str) -> None:
    print(msg, flush=True)


def narrate_manga(
    root: Path,
    slug: str,
    chapters_spec: str | None = None,
    tts_engine: str = "gemini",
    direction: str = "rtl",
    vision_model: str = DEFAULT_VISION_MODEL,
    tts_model: str = DEFAULT_TTS_MODEL,
    rpm: float = 8.0,
    include_sfx: bool = False,
    client: Any | None = None,
) -> None:
    """Transcribe (and optionally voice) a manga. Resumable at every step."""
    manga_dir = root / slug
    manifest = load_manifest(manga_dir)
    if not manifest:
        raise NarrationError(f"no manga {slug!r} in {root} (see: mangavault list)")
    select = parse_chapter_selection(chapters_spec)
    chapters = [ch for ch in manifest.get("chapters", []) if select(ch["number"])]
    if not chapters:
        raise NarrationError("selection matches no downloaded chapters")

    gem = client or Gemini(api_key(), rpm=rpm)
    (manga_dir / "narration").mkdir(exist_ok=True)

    # --- preflight: how many calls, vs the free daily budget? ---
    pages_todo = 0
    for ch in chapters:
        jpath = narration_json_path(manga_dir, ch["dir"])
        done = set()
        if jpath.is_file():
            try:
                done = {p["page"] for p in json.loads(jpath.read_text())["pages"]}
            except (OSError, json.JSONDecodeError, KeyError):
                pass
        pages_todo += sum(1 for i in range(1, len(ch["files"]) + 1) if i not in done)
    cap = FREE_TIER_RPD.get(vision_model)
    if pages_todo:
        note = f"{pages_todo} page(s) left to transcribe"
        if cap and pages_todo > cap:
            days = -(-pages_todo // cap)  # ceil
            note += (f" — exceeds the ~{cap}/day free cap for {vision_model}; "
                     f"this spans ~{days} days and resumes automatically each run")
        elif cap:
            note += f" (free cap ~{cap}/day for {vision_model})"
        _log(note)

    try:
        _run_narration(
            gem, manga_dir, chapters, direction, tts_engine, vision_model,
            tts_model, include_sfx,
        )
    except QuotaExhaustedError as e:
        _log(f"\nstopped: {e}")
        return
    _log("narration ready — open the reader and press the 🔊 button")


def _run_narration(gem, manga_dir, chapters, direction, tts_engine, vision_model,
                   tts_model, include_sfx):
    for ci, ch in enumerate(chapters, 1):
        label = f"Ch. {ch['number']}" if ch["number"] is not None else ch["dir"]
        jpath = narration_json_path(manga_dir, ch["dir"])
        narr = {"chapter_dir": ch["dir"], "direction": direction, "pages": []}
        if jpath.is_file():
            try:
                narr = json.loads(jpath.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                pass
        done_pages = {p["page"] for p in narr.get("pages", [])}

        # --- phase 1: transcription ---
        todo = [i for i in range(1, len(ch["files"]) + 1) if i not in done_pages]
        if todo:
            _log(f"[{ci}/{len(chapters)}] {label}: transcribing {len(todo)} of "
                 f"{len(ch['files'])} pages ...")
        for pageno in todo:
            fname = ch["files"][pageno - 1]
            img = (manga_dir / ch["dir"] / fname).read_bytes()
            mime = "image/png" if img[:4] == b"\x89PNG" else "image/jpeg"
            items = gem.transcribe_page(img, mime, direction, vision_model)
            narr["pages"].append({"page": pageno, "items": items})
            narr["pages"].sort(key=lambda p: p["page"])
            jpath.write_text(json.dumps(narr, ensure_ascii=False, indent=1),
                             encoding="utf-8")
            _log(f"    p{pageno}: {len(items)} lines")

        # --- phase 2: voice clips ---
        if tts_engine != "gemini":
            continue
        clip_dir = manga_dir / "narration" / ch["dir"]
        clip_dir.mkdir(exist_ok=True)
        pending = []
        for page in narr["pages"]:
            for idx, item in enumerate(page["items"]):
                if item.get("type") == "sfx" and not include_sfx:
                    continue
                if item.get("audio") and (manga_dir / "narration" / item["audio"]).is_file():
                    continue
                pending.append((page, idx, item))
        if pending:
            _log(f"[{ci}/{len(chapters)}] {label}: voicing {len(pending)} lines ...")
        for n, (page, idx, item) in enumerate(pending, 1):
            wav = gem.tts(item, tts_model)
            wav_path = clip_dir / f"p{page['page']:03d}-{idx:02d}.wav"
            wav_path.write_bytes(wav)
            final = _compress_wav(wav_path)
            item["audio"] = f"{ch['dir']}/{final.name}"
            if n % 5 == 0 or n == len(pending):
                jpath.write_text(json.dumps(narr, ensure_ascii=False, indent=1),
                                 encoding="utf-8")
                _log(f"    {n}/{len(pending)} clips")
        jpath.write_text(json.dumps(narr, ensure_ascii=False, indent=1),
                         encoding="utf-8")
