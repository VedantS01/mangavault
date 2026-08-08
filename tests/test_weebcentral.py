from mangavault.weebcentral import (
    WeebCentral,
    _CHAPTER_RE,
    _IMG_RE,
    parse_chapter_name,
)


def test_parse_chapter_name():
    assert parse_chapter_name("Chapter 410") == ("410", "")
    assert parse_chapter_name("Chapter 10.5") == ("10.5", "")
    assert parse_chapter_name("Special Oneshot") == (None, "Special Oneshot")


def test_is_id():
    assert WeebCentral.is_id("01J76XYCRSG391MCSWQARXCZZ2")
    assert not WeebCentral.is_id("ao ashi")
    assert not WeebCentral.is_id("b73371d4-02dd-4db0-b448-d9afa3d698f1")


def test_chapter_list_parsing():
    html = """
    <a href="/chapters/01JYC56C0C9XEKKXYJ1HQ46H6D" class="x">
      <span class="me-2"><img src="/static/badge.svg"></span>
      <span class="grow"><span class="">Chapter 410</span></span>
    </a>
    <a href="/chapters/01JX82EVTP5X09RCZ3A9QHGJZV" class="x">
      <span class="grow"><span class="">Chapter 409</span></span>
    </a>
    """
    found = _CHAPTER_RE.findall(html)
    assert found == [
        ("01JYC56C0C9XEKKXYJ1HQ46H6D", "Chapter 410"),
        ("01JX82EVTP5X09RCZ3A9QHGJZV", "Chapter 409"),
    ]


def test_image_url_parsing():
    html = """
    <img src="/static/images/brand.svg">
    <img src="https://scans.lastation.us/manga/Ao-Ashi/0410-001.png" alt="">
    <img src="https://scans.lastation.us/manga/Ao-Ashi/0410-002.png" alt="">
    """
    assert _IMG_RE.findall(html) == [
        "https://scans.lastation.us/manga/Ao-Ashi/0410-001.png",
        "https://scans.lastation.us/manga/Ao-Ashi/0410-002.png",
    ]
