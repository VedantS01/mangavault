from mangavault.library import (
    chapter_dirname,
    parse_chapter_selection,
    slugify,
)
from mangavault.mangadex import chapter_sort_key, dedupe_chapters


def test_slugify():
    assert slugify("Ao Ashi") == "ao-ashi"
    assert slugify("Ao Ashi ~Brazil Arc~ (2023)") == "ao-ashi-brazil-arc-2023"
    assert slugify("進撃の巨人") == "untitled"
    assert slugify("  --  ") == "untitled"


def test_chapter_dirname():
    assert chapter_dirname("1", "x") == "ch-0001"
    assert chapter_dirname("120", "x") == "ch-0120"
    assert chapter_dirname("10.5", "x") == "ch-0010.5"
    assert chapter_dirname(None, "abcdef123456") == "oneshot-abcdef12"


def test_selection_all():
    pred = parse_chapter_selection(None)
    assert pred("1") and pred("400.5") and pred(None)


def test_selection_ranges():
    pred = parse_chapter_selection("1-3,7,10.5-11")
    assert pred("1") and pred("2.5") and pred("3") and pred("7")
    assert pred("10.5") and pred("11")
    assert not pred("4") and not pred("12") and not pred(None)


def test_sort_key():
    assert chapter_sort_key("2") == 2.0
    assert chapter_sort_key("2.5") == 2.5
    assert chapter_sort_key(None) == -1.0


def _ch(num, pages=20, external=False, cid="c"):
    return {
        "id": cid, "number": num, "title": "", "volume": None,
        "pages": pages, "external": external, "group": None,
    }


def test_dedupe_prefers_downloadable():
    chapters = [
        _ch("1", pages=0, external=True, cid="a"),
        _ch("1", pages=20, cid="b"),
        _ch("2", pages=18, cid="c"),
        _ch("2", pages=19, cid="d"),  # duplicate scanlation, first kept
        _ch("10", cid="e"),
    ]
    result = dedupe_chapters(chapters)
    assert [c["number"] for c in result] == ["1", "2", "10"]
    assert result[0]["id"] == "b"
    assert result[1]["id"] == "c"
