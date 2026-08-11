from mangavault.asura import Asura, _SLUG_RE, _chapter_re, _title_from_slug


def test_is_id():
    assert Asura.is_id("solo-max-level-newbie-7e1f454a")
    assert Asura.is_id("overgeared-905990")
    assert not Asura.is_id("solo leveling")     # has a space -> title query
    assert not Asura.is_id("b73371d4-02dd-4db0-b448-d9afa3d698f1")  # uuid, not asura


def test_title_from_slug():
    assert _title_from_slug("solo-max-level-newbie-7e1f454a") == "Solo Max Level Newbie"
    assert _title_from_slug("overgeared-905990") == "Overgeared"


def test_slug_extraction():
    html = '''
    <a href="/comics/solo-farming-in-the-tower-7e1f454a">x</a>
    <a href="/comics/emperor-of-solo-play-7e1f454a">y</a>
    <a href="/comics/solo-farming-in-the-tower-7e1f454a">dup</a>
    '''
    slugs = _SLUG_RE.findall(html)
    assert "solo-farming-in-the-tower-7e1f454a" in slugs
    assert "emperor-of-solo-play-7e1f454a" in slugs


def test_chapter_regex():
    slug = "solo-max-level-newbie-7e1f454a"
    html = f'''
    <a href="/comics/{slug}/chapter/0">c0</a>
    <a href="/comics/{slug}/chapter/1">c1</a>
    <a href="/comics/{slug}/chapter/10.5">c10.5</a>
    '''
    nums = _chapter_re(slug).findall(html)
    assert nums == ["0", "1", "10.5"]


def test_search_ranking(monkeypatch):
    # server returns a broad browse list; search() should rank by token hits
    sample = '''
    <a href="/comics/emperor-of-solo-play-7e1f454a"></a>
    <a href="/comics/solo-max-level-newbie-7e1f454a"></a>
    <a href="/comics/unrelated-series-abc123"></a>
    '''

    class Resp:
        text = sample

    a = Asura()
    monkeypatch.setattr(a, "_get", lambda *args, **kw: Resp())
    results = a.search("solo max", limit=5)
    # 'solo-max-level-newbie' hits both tokens -> ranked first
    assert results[0]["id"] == "solo-max-level-newbie-7e1f454a"
    ids = [r["id"] for r in results]
    assert "unrelated-series-abc123" not in ids  # zero token hits dropped
