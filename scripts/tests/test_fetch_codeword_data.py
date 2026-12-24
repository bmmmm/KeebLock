"""Tests for the HTML parsing / attribution helpers in fetch_codeword_data.py.

Fixture-driven only — no network calls. Every fixture is a fixed HTML string
fed directly into extract_facts()/_ParagraphCollector, or a fixed dict fed
into the attribution helpers.
"""

from __future__ import annotations

import json
import sys

import fetch_codeword_data as fcd
import pytest


# ---------- superscript / subscript transliteration ----------
# Regression coverage for the documented bug: SKIP_TAGS used to include
# "sup", silently deleting exponents — "6×10<sup>5</sup>" collapsed to "6×10"
# (see CLAUDE.md pitfalls + commit 2aaa491).

def test_superscript_exponent_becomes_unicode():
    html = (
        "<p>The eruption released about 6×10<sup>5</sup> m<sup>3</sup> of magma "
        "per second, according to studies of the volcanic vent system near the "
        "crater during that catastrophic year of unusually intense activity.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "6×10⁵ m³" in facts[0]
    assert "<sup>" not in facts[0]


def test_subscript_chemical_formula_becomes_unicode():
    html = (
        "<p>The mineral composition is dominated by silicon dioxide, chemically "
        "written as SiO<sub>2</sub>, which forms the bulk of the surrounding "
        "country rock in this particular geological formation near the summit.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "SiO₂" in facts[0]
    assert "<sub>" not in facts[0]


def test_nested_sup_does_not_reset_outer_buffer():
    # A nested inline tag inside <sup> (e.g. an <i>) must not clobber the
    # already-open script buffer, per the comment in handle_starttag.
    html = (
        "<p>The measured flux was about 4×10<sup>2<i>a</i></sup> units, based on "
        "field surveys conducted over several decades near the caldera rim area.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "4×10²ᵃ" in facts[0]


def test_to_script_falls_back_to_raw_text_for_exotic_chars():
    # Mapping only covers 0-9 and a handful of letters/symbols; anything else
    # degrades to plain text instead of raising or corrupting the output.
    assert fcd._to_script("5", fcd._SUPERSCRIPT) == "⁵"
    assert fcd._to_script("Q", fcd._SUPERSCRIPT) == "Q"  # not in mapping -> raw
    assert fcd._to_script("", fcd._SUPERSCRIPT) == ""


# ---------- citation marker stripping ----------

def test_reference_sup_is_dropped_entirely():
    html = (
        "<p>Some text about the crater.<sup class=\"mw-ref reference\">[1]</sup> "
        "More text follows to make this paragraph long enough to pass the eighty "
        "character threshold required for inclusion in the extracted facts.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "[1]" not in facts[0]
    assert "reference" not in facts[0]


def test_literal_bracket_citation_marker_is_regex_stripped():
    # Citation markers that already appear as bare text (not wrapped in a
    # <sup>) are stripped by the post-processing regex in handle_endtag.
    html = (
        "<p>Some text about the crater[2] and its long eruptive history spanning "
        "many centuries of documented volcanic activity in the surrounding region.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "[2]" not in facts[0]


# ---------- tag stripping (SKIP_TAGS + references list) ----------

def test_table_content_inside_paragraph_is_skipped():
    html = (
        "<p>Text before the nested table content that should survive extraction "
        "in full.<table><tr><td>hidden table cell text</td></tr></table> Text "
        "after the table also survives and keeps the paragraph long enough.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "hidden table cell text" not in facts[0]
    assert "Text before the nested table" in facts[0]
    assert "Text after the table" in facts[0]


def test_figure_and_aside_content_is_skipped():
    html = (
        "<p>Lead paragraph text that continues on with enough substance to pass "
        "the minimum length filter for extraction into the facts array output."
        "<figure><figcaption>A caption nobody should see</figcaption></figure>"
        "<aside>An aside nobody should see either</aside></p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "caption nobody should see" not in facts[0]
    assert "aside nobody should see" not in facts[0]


def test_references_ordered_list_is_skipped():
    html = (
        "<p>Paragraph one has plenty of substantial content describing the "
        "volcano's eruptive history across several centuries of documented "
        "activity in the region surrounding the crater.</p>"
        "<ol class=\"references\"><li>Some Author, Some Journal, 2001.</li></ol>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "Some Author" not in facts[0]


def test_div_wrapping_a_paragraph_suppresses_extraction():
    # SKIP_TAGS includes "div" (undocumented in the class docstring, which
    # only mentions table/figure/aside/ol.references). Any top-level <div>
    # ancestor before the <p> keeps skip_depth > 0 for the whole paragraph,
    # so it is never collected. Documents actual current behavior — not
    # asserting this is (or isn't) a real-world defect, see task report.
    html = (
        "<div><p>This paragraph has more than enough characters to normally "
        "qualify for inclusion in the extracted facts list output array.</p></div>"
    )
    facts = fcd.extract_facts(html)
    assert facts == []


# ---------- stub filtering (<80 chars) ----------

def test_short_paragraph_is_dropped():
    html = "<p>Too short.</p>"
    assert fcd.extract_facts(html) == []


def test_whitespace_is_collapsed():
    html = (
        "<p>This    paragraph   has\n\nirregular\twhitespace scattered throughout "
        "its body text but is still long enough to clear the minimum length "
        "filter applied by the paragraph collector during extraction.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "  " not in facts[0]
    assert "\n" not in facts[0]
    assert "\t" not in facts[0]


def test_limit_truncates_paragraph_count():
    paragraph = (
        "<p>This is a sufficiently long paragraph about volcanic rock formations "
        "and their mineral composition across many different regions worldwide.</p>"
    )
    html = paragraph * 5
    facts = fcd.extract_facts(html, limit=3)
    assert len(facts) == 3


# ---------- HTML entity decoding (stdlib HTMLParser convert_charrefs) ----------

def test_named_and_numeric_entities_decode_in_paragraph_text():
    html = (
        "<p>Basalt &amp; andesite are common volcanic rocks; the term &#8220;a&#8217;a&#8221; "
        "describes a rough, rubbly lava surface type found in many eruptions worldwide.</p>"
    )
    facts = fcd.extract_facts(html)
    assert len(facts) == 1
    assert "Basalt & andesite" in facts[0]
    assert "&amp;" not in facts[0]
    assert "a’a" in facts[0] or "a'a" in facts[0]


# ---------- _strip_html (used for Commons attribution HTML) ----------

def test_strip_html_removes_tags_and_decodes_entities():
    raw = '<a href="https://example.com">Jane &amp; Bob&#39;s Photo</a>'
    assert fcd._strip_html(raw) == "Jane & Bob's Photo"


def test_strip_html_empty_input():
    assert fcd._strip_html("") == ""
    assert fcd._strip_html(None) == ""


def test_strip_html_collapses_whitespace():
    raw = "<b>Some   \n text</b>&nbsp;here"
    assert fcd._strip_html(raw) == "Some text here"


# ---------- commons_filename_from_url ----------

def test_commons_filename_direct_form():
    url = "https://upload.wikimedia.org/wikipedia/commons/a/ab/Mount_Vesuvius.jpg"
    assert fcd.commons_filename_from_url(url) == "Mount_Vesuvius.jpg"


def test_commons_filename_thumb_form():
    url = (
        "https://upload.wikimedia.org/wikipedia/commons/thumb/a/ab/"
        "Mount_Vesuvius.jpg/1200px-Mount_Vesuvius.jpg"
    )
    assert fcd.commons_filename_from_url(url) == "Mount_Vesuvius.jpg"


def test_commons_filename_no_commons_segment_falls_back_to_last_path_part():
    url = "https://example.com/some/other/path/file.jpg"
    assert fcd.commons_filename_from_url(url) == "file.jpg"


# ---------- _parse_html_artist / _parse_bool / build_attribution ----------

def test_parse_html_artist_extracts_name_and_absolute_url():
    html = '<a href="//commons.wikimedia.org/wiki/User:Jane">Jane Doe</a>'
    name, url = fcd._parse_html_artist(html)
    assert name == "Jane Doe"
    assert url == "https://commons.wikimedia.org/wiki/User:Jane"


def test_parse_html_artist_relative_url_gets_commons_prefix():
    html = '<a href="/wiki/User:Jane">Jane Doe</a>'
    _, url = fcd._parse_html_artist(html)
    assert url == "https://commons.wikimedia.org/wiki/User:Jane"


def test_parse_html_artist_empty_input():
    assert fcd._parse_html_artist("") == ("", None)


def test_parse_bool_variants():
    assert fcd._parse_bool("true") is True
    assert fcd._parse_bool("Yes") is True
    assert fcd._parse_bool("0") is False
    assert fcd._parse_bool("no") is False
    assert fcd._parse_bool("") is None
    assert fcd._parse_bool("maybe") is None


def test_build_attribution_shape():
    info = {
        "pageid": 42,
        "title": "File:Mount_Vesuvius.jpg",
        "imageinfo": {
            "user": "SomeUploader",
            "extmetadata": {
                "Artist": {"value": '<a href="//commons.wikimedia.org/wiki/User:Jane">Jane Doe</a>'},
                "License": {"value": "cc-by-sa-4.0"},
                "LicenseShortName": {"value": "CC BY-SA 4.0"},
                "LicenseUrl": {"value": "https://creativecommons.org/licenses/by-sa/4.0"},
                "Credit": {"value": "Own work"},
                "AttributionRequired": {"value": "true"},
            },
        },
    }
    attribution = fcd.build_attribution("Mount_Vesuvius.jpg", info)
    assert attribution["author"] == "Jane Doe"
    assert attribution["license_spdx"] == "CC-BY-SA-4.0"
    assert attribution["license_name"] == "CC BY-SA 4.0"
    assert attribution["uploader"] == "SomeUploader"
    assert attribution["attribution_required"] is True
    assert attribution["commons_page_url"] == (
        "https://commons.wikimedia.org/wiki/File:Mount_Vesuvius.jpg"
    )


def test_build_attribution_without_licence_is_none():
    info = {"pageid": 1, "title": "File:X.jpg",
            "imageinfo": {"user": "u", "extmetadata": {"Artist": {"value": "A"}}}}
    assert fcd.build_attribution("X.jpg", info) is None


def test_build_attribution_missing_extmetadata_degrades_gracefully():
    info = {"pageid": 1, "title": "File:X.jpg",
            "imageinfo": {"extmetadata": {"LicenseShortName": {"value": "CC0"}}}}
    attribution = fcd.build_attribution("X.jpg", info)
    assert attribution["author"] is None
    assert attribution["license_spdx"] is None
    assert attribution["attribution_required"] is None


# ---------- main(): which entries survive a run ----------

def _setup_main(monkeypatch, tmp_path, fetch_word):
    """Point main() at a two-word manifest with images and a fake fetch_word."""
    manifest = tmp_path / "codeword_data.json"
    manifest.write_text(json.dumps({
        "data": {w: {"theme": "t", "summary": "old", "did_you_know": [f"{w} dyk"]}
                 for w in ("etna", "fuego")},
        "unavailable": [],
    }))
    images = tmp_path / "images"
    images.mkdir()
    for w in ("etna", "fuego"):
        (images / f"{w}.jpg").write_bytes(b"old image")
    monkeypatch.setattr(fcd, "REPO_ROOT", tmp_path)
    monkeypatch.setattr(fcd, "MANIFEST_PATH", manifest)
    monkeypatch.setattr(fcd, "IMAGES_DIR", images)
    monkeypatch.setattr(fcd, "WORDS_BY_THEME", {"t": ["etna", "fuego", "hekla"]})
    monkeypatch.setattr(fcd, "fetch_word", fetch_word)
    monkeypatch.setattr(fcd.time, "sleep", lambda _: None)


def _run_main(monkeypatch, tmp_path, *argv):
    monkeypatch.setattr(sys, "argv", ["fetch", *argv])
    status = fcd.main()
    return status, json.loads((tmp_path / "codeword_data.json").read_text())


def _entry(word, summary="old"):
    return {"theme": "t", "summary": summary, "did_you_know": [f"{word} dyk"]}


LICENCE = {"license_name": "CC BY-SA 4.0"}


def _fetch_ok(word, force):
    return {"summary": "new", "image_attribution": LICENCE}


def _fetch_giving_up_on(bad_word, outcome):
    """Like the real fetch_word: the image is gone by the time it gives up."""
    def fetch(word, force):
        if word != bad_word:
            return _fetch_ok(word, force)
        (fcd.IMAGES_DIR / f"{word}.jpg").unlink(missing_ok=True)
        if outcome is None:
            return None
        raise outcome
    return fetch


def test_force_only_keeps_the_other_entries(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    status, manifest = _run_main(monkeypatch, tmp_path, "--force", "--only", "etna")
    assert status == 0
    assert manifest["data"] == {
        "etna": {**_entry("etna", "new"), "image_attribution": LICENCE},
        "fuego": _entry("fuego"),
    }


def test_force_refetches_every_entry(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    status, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert status == 0
    assert {w: e["summary"] for w, e in manifest["data"].items()} == {
        "etna": "new", "fuego": "new", "hekla": "new"}


def test_force_transient_error_keeps_entry_and_image_and_fails(monkeypatch, tmp_path, capsys):
    _setup_main(monkeypatch, tmp_path,
                _fetch_giving_up_on("fuego", fcd.TransientFetchError("timeout")))
    status, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert status == 1
    assert manifest["data"]["fuego"] == _entry("fuego")
    assert manifest["data"]["etna"]["summary"] == "new"
    assert (tmp_path / "images" / "fuego.jpg").read_bytes() == b"old image"
    assert "fuego" in capsys.readouterr().err


def _fetch_without_licence(word, force):
    (fcd.IMAGES_DIR / f"{word}.jpg").write_bytes(b"new image")
    return {"summary": "new", "image_attribution": None}


def _record_licence(tmp_path, word):
    path = tmp_path / "codeword_data.json"
    manifest = json.loads(path.read_text())
    manifest["data"][word]["image_attribution"] = {"license_name": "CC BY 4.0"}
    path.write_text(json.dumps(manifest))
    return manifest["data"][word]


def test_failed_licence_lookup_keeps_the_recorded_licence(monkeypatch, tmp_path, capsys):
    _setup_main(monkeypatch, tmp_path, _fetch_without_licence)
    licensed = _record_licence(tmp_path, "etna")
    status, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert status == 1
    assert manifest["data"]["etna"] == licensed
    assert (tmp_path / "images" / "etna.jpg").read_bytes() == b"old image"
    # Nothing recorded, nothing to lose: these take the new data.
    assert manifest["data"]["fuego"]["summary"] == "new"
    assert manifest["data"]["hekla"]["summary"] == "new"
    err = capsys.readouterr().err
    assert "re-run for: etna\n" in err
    assert "without licence data, re-run for: fuego,hekla\n" in err


def test_new_word_without_licence_is_kept_but_fails_the_run(monkeypatch, tmp_path, capsys):
    _setup_main(monkeypatch, tmp_path, _fetch_without_licence)
    status, manifest = _run_main(monkeypatch, tmp_path, "--only", "hekla")
    assert status == 1
    assert manifest["data"]["hekla"]["summary"] == "new"
    assert "without licence data, re-run for: hekla\n" in capsys.readouterr().err


@pytest.mark.parametrize("found, expected", [(None, 1), ({"license_name": "CC0"}, 0)])
def test_licence_backfill_decides_the_exit_code(monkeypatch, tmp_path, found, expected):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    monkeypatch.setattr(fcd, "fetch_attribution_only", lambda url: found)
    status, manifest = _run_main(monkeypatch, tmp_path, "--only", "etna")
    assert status == expected
    assert manifest["data"]["etna"].get("image_attribution") == found


def test_interrupted_write_leaves_the_manifest_intact(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    before = (tmp_path / "codeword_data.json").read_text()

    def interrupted(self, text, **kwargs):
        self.write_bytes(text[:10].encode())
        raise KeyboardInterrupt

    monkeypatch.setattr(fcd.Path, "write_text", interrupted)
    monkeypatch.setattr(sys, "argv", ["fetch", "--force"])
    with pytest.raises(KeyboardInterrupt):
        fcd.main()
    assert (tmp_path / "codeword_data.json").read_text() == before


@pytest.mark.parametrize("aborted_at, images, summaries", [
    ("fuego", {"etna": b"new image", "fuego": b"old image"}, {"etna": "new", "fuego": "old"}),
    ("hekla", {"etna": b"new image", "fuego": b"new image"}, {"etna": "new", "fuego": "new"}),
])
def test_aborted_run_leaves_images_and_entries_matching(
        monkeypatch, tmp_path, aborted_at, images, summaries):
    def fetch(word, force):
        (fcd.IMAGES_DIR / f"{word}.jpg").write_bytes(b"new image")
        if word == aborted_at:
            raise KeyboardInterrupt
        return _fetch_ok(word, force)

    _setup_main(monkeypatch, tmp_path, fetch)
    with pytest.raises(KeyboardInterrupt):
        _run_main(monkeypatch, tmp_path, "--force")
    manifest = json.loads((tmp_path / "codeword_data.json").read_text())
    assert {w: e["summary"] for w, e in manifest["data"].items()} == summaries
    assert {f.stem: f.read_bytes() for f in (tmp_path / "images").iterdir()} == images


def _fetch_with_new_image(word, force):
    (fcd.IMAGES_DIR / f"{word}.jpg").write_bytes(b"new image")
    return _fetch_ok(word, force)


def test_failed_save_puts_the_old_image_back(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_with_new_image)

    def disk_full(src, dst):
        raise OSError("disk full")

    monkeypatch.setattr(fcd.os, "replace", disk_full)
    with pytest.raises(OSError, match="disk full"):
        _run_main(monkeypatch, tmp_path, "--force")
    assert (tmp_path / "images" / "etna.jpg").read_bytes() == b"old image"


def test_obsolete_word_loses_its_entry_and_image(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    monkeypatch.setattr(fcd, "WORDS_BY_THEME", {"t": ["etna"]})
    _, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert list(manifest["data"]) == ["etna"]
    assert [f.name for f in (tmp_path / "images").iterdir()] == ["etna.jpg"]


def test_failed_save_keeps_the_image_of_an_obsolete_word(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    monkeypatch.setattr(fcd, "WORDS_BY_THEME", {"t": []})

    def disk_full(src, dst):
        raise OSError("disk full")

    monkeypatch.setattr(fcd.os, "replace", disk_full)
    with pytest.raises(OSError, match="disk full"):
        _run_main(monkeypatch, tmp_path)
    assert (tmp_path / "images" / "etna.jpg").exists()


def test_new_licence_replaces_the_recorded_one(monkeypatch, tmp_path):
    new = {"license_name": "CC0"}
    _setup_main(monkeypatch, tmp_path,
                lambda word, force: {"summary": "new", "image_attribution": new})
    _record_licence(tmp_path, "etna")
    status, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert status == 0
    assert manifest["data"]["etna"]["image_attribution"] == new


def test_failed_licence_lookup_without_an_old_image_leaves_none(monkeypatch, tmp_path):
    # An image left behind would make the next run count the word as complete,
    # pairing the new picture with the old licence.
    _setup_main(monkeypatch, tmp_path, _fetch_without_licence)
    licensed = _record_licence(tmp_path, "etna")
    image = tmp_path / "images" / "etna.jpg"
    image.unlink()
    status, manifest = _run_main(monkeypatch, tmp_path, "--only", "etna")
    assert status == 1
    assert manifest["data"]["etna"] == licensed
    assert not image.exists()


def test_no_usable_data_keeps_existing_entry_and_image(monkeypatch, tmp_path, capsys):
    _setup_main(monkeypatch, tmp_path, _fetch_giving_up_on("fuego", None))
    status, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert status == 0
    assert manifest["data"]["fuego"] == _entry("fuego")
    assert manifest["unavailable"] == []
    assert (tmp_path / "images" / "fuego.jpg").read_bytes() == b"old image"
    assert "[fuego] warning" in capsys.readouterr().err


def test_no_usable_data_for_a_new_word_marks_it_unavailable(monkeypatch, tmp_path):
    _setup_main(monkeypatch, tmp_path, _fetch_giving_up_on("hekla", None))
    _, manifest = _run_main(monkeypatch, tmp_path, "--force")
    assert "hekla" not in manifest["data"]
    assert manifest["unavailable"] == ["hekla"]


@pytest.mark.parametrize("only", ["", " , ", "etnaa", "etna,etnaa"])
def test_only_rejects_empty_and_unknown_words(monkeypatch, tmp_path, only):
    _setup_main(monkeypatch, tmp_path, _fetch_ok)
    before = (tmp_path / "codeword_data.json").read_text()
    with pytest.raises(SystemExit) as exc:
        _run_main(monkeypatch, tmp_path, "--force", "--only", only)
    assert exc.value.code == 2
    assert (tmp_path / "codeword_data.json").read_text() == before
