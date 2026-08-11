import io
import json
import wave

from mangavault.library import save_manifest
from mangavault.narrator import (
    NARRATOR_VOICE,
    VOICE_PALETTE,
    narrate_manga,
    narration_json_path,
    pcm_to_wav,
    style_prompt,
    voice_for_speaker,
)

PNG_1PX = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c489"
    "0000000d4944415478da63f8ffff3f0300050001a5f645400000000049454e44ae426082"
)


def test_pcm_to_wav_is_valid():
    pcm = b"\x00\x01" * 2400
    with wave.open(io.BytesIO(pcm_to_wav(pcm)), "rb") as w:
        assert w.getframerate() == 24000
        assert w.getnchannels() == 1
        assert w.getsampwidth() == 2
        assert w.getnframes() == 2400


def test_voice_assignment_stable_and_in_palette():
    assert voice_for_speaker(None) == NARRATOR_VOICE
    assert voice_for_speaker("Ashito") == voice_for_speaker("  ashito ")
    assert voice_for_speaker("Ashito") in VOICE_PALETTE


class _Resp:
    def __init__(self, text, obj):
        self.text = text
        self._obj = obj

    def json(self):
        return self._obj


def test_daily_quota_detection():
    from mangavault.narrator import _is_daily_quota

    per_day = _Resp(
        '{"error":{"details":[{"violations":[{"quotaId":'
        '"GenerateRequestsPerDayPerProjectPerModel-FreeTier"}]}]}}',
        {"error": {"details": [
            {"violations": [{"quotaId": "GenerateRequestsPerDayPerProject-FreeTier"}]}]}},
    )
    per_min = _Resp(
        '{"error":{"details":[{"violations":[{"quotaId":'
        '"GenerateRequestsPerMinutePerProjectPerModel-FreeTier"}],'
        '"retryDelay":"31s"}]}}',
        {"error": {"details": [
            {"violations": [{"quotaId": "GenerateRequestsPerMinute-FreeTier"}],
             "retryDelay": "31s"}]}},
    )
    long_retry = _Resp('{"error":{}}', {"error": {"details": [{"retryDelay": "3600s"}]}})
    assert _is_daily_quota(per_day) is True
    assert _is_daily_quota(per_min) is False
    assert _is_daily_quota(long_retry) is True


def test_style_prompt_by_type():
    assert style_prompt({"type": "dialogue", "text": "Hi", "tone": "excited"}).startswith(
        "Say this manga dialogue line in a excited voice"
    )
    assert "storyteller" in style_prompt({"type": "narration", "text": "Later..."})
    assert "sound effect" in style_prompt({"type": "sfx", "text": "WHAM"})


class FakeGemini:
    def __init__(self):
        self.transcribed = 0
        self.voiced = 0

    def transcribe_page(self, image, mime, direction, model):
        self.transcribed += 1
        return [
            {"panel": 1, "type": "dialogue", "speaker": "A", "text": "line one", "tone": "calm"},
            {"panel": 1, "type": "sfx", "speaker": None, "text": "WHAM", "tone": None},
            {"panel": 2, "type": "dialogue", "speaker": "B", "text": "line two", "tone": "excited"},
        ]

    def tts(self, item, model):
        self.voiced += 1
        return pcm_to_wav(b"\x00\x00" * 240)


def _make_library(root):
    manga = root / "fixtest"
    d = manga / "ch-0001"
    d.mkdir(parents=True)
    for page in (1, 2):
        (d / f"{page:03d}.png").write_bytes(PNG_1PX)
    save_manifest(
        manga,
        {
            "slug": "fixtest",
            "title": "Fix Test",
            "chapters": [
                {"id": "c1", "number": "1", "title": "", "pages": 2,
                 "dir": "ch-0001", "files": ["001.png", "002.png"]},
            ],
        },
    )
    return root


def test_narrate_transcribes_and_resumes(tmp_path):
    root = _make_library(tmp_path)
    fake = FakeGemini()
    narrate_manga(root, "fixtest", tts_engine="none", client=fake)
    assert fake.transcribed == 2
    jpath = narration_json_path(root / "fixtest", "ch-0001")
    narr = json.loads(jpath.read_text())
    assert [p["page"] for p in narr["pages"]] == [1, 2]
    assert len(narr["pages"][0]["items"]) == 3

    # second run: nothing new to transcribe
    narrate_manga(root, "fixtest", tts_engine="none", client=fake)
    assert fake.transcribed == 2


def test_narrate_tts_clips_and_resume(tmp_path):
    root = _make_library(tmp_path)
    fake = FakeGemini()
    narrate_manga(root, "fixtest", tts_engine="gemini", client=fake)
    # sfx excluded by default: 2 pages x 2 spoken items
    assert fake.voiced == 4
    narr = json.loads(narration_json_path(root / "fixtest", "ch-0001").read_text())
    for page in narr["pages"]:
        for item in page["items"]:
            if item["type"] == "sfx":
                assert "audio" not in item
            else:
                clip = root / "fixtest" / "narration" / item["audio"]
                assert clip.is_file() and clip.stat().st_size > 0

    # re-run: all clips exist, no new TTS calls
    narrate_manga(root, "fixtest", tts_engine="gemini", client=fake)
    assert fake.voiced == 4
