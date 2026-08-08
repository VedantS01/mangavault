import json
import zipfile

from mangavault.library import save_manifest
from mangavault.pack import pack_manga


def _make_library(root):
    manga = root / "test-manga"
    for chno in (1, 2):
        d = manga / f"ch-{chno:04d}"
        d.mkdir(parents=True)
        for page in (1, 2):
            (d / f"{page:03d}.png").write_bytes(b"fakepng" * 10)
    (manga / "cover.jpg").write_bytes(b"fakejpg")
    save_manifest(
        manga,
        {
            "slug": "test-manga",
            "title": "Test Manga",
            "cover": "cover.jpg",
            "chapters": [
                {
                    "id": f"c{chno}",
                    "number": str(chno),
                    "title": "",
                    "pages": 2,
                    "dir": f"ch-{chno:04d}",
                    "files": ["001.png", "002.png"],
                }
                for chno in (1, 2)
            ],
        },
    )
    return root


def test_pack_all(tmp_path):
    root = _make_library(tmp_path)
    out = pack_manga(root, "test-manga", tmp_path / "out.zip")
    with zipfile.ZipFile(out) as z:
        names = set(z.namelist())
        assert "test-manga/manifest.json" in names
        assert "test-manga/cover.jpg" in names
        assert "test-manga/ch-0001/001.png" in names
        assert "test-manga/ch-0002/002.png" in names
        manifest = json.loads(z.read("test-manga/manifest.json"))
        assert len(manifest["chapters"]) == 2
        # stored, not deflated — the browser importer slices lazily
        assert all(i.compress_type == zipfile.ZIP_STORED for i in z.infolist())


def test_pack_chapter_selection(tmp_path):
    root = _make_library(tmp_path)
    out = pack_manga(root, "test-manga", tmp_path / "out2.zip", chapters_spec="2")
    with zipfile.ZipFile(out) as z:
        names = set(z.namelist())
        assert "test-manga/ch-0002/001.png" in names
        assert "test-manga/ch-0001/001.png" not in names
        manifest = json.loads(z.read("test-manga/manifest.json"))
        assert [c["number"] for c in manifest["chapters"]] == ["2"]
