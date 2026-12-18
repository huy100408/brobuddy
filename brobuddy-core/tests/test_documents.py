"""Read my documents: PDF/DOCX/text extraction from tiny generated fixtures, citations, refusals, policy."""
import asyncio
import zipfile
import zlib

import pytest

from brobuddy_core import documents
from brobuddy_core.security.policy import ActionSeverity, SecurityPolicy


def make_pdf(pages, compress=False):
    """Minimal valid PDF (Helvetica, one text line per page) built by hand."""
    objs = ["<< /Type /Catalog /Pages 2 0 R >>", None, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
    kids = []
    for text in pages:
        escaped = text.replace("(", "\\(").replace(")", "\\)")
        content = f"BT /F1 12 Tf 72 720 Td ({escaped}) Tj ET".encode()
        data, extra = (zlib.compress(content), " /Filter /FlateDecode") if compress else (content, "")
        objs.append((f"<< /Length {len(data)}{extra} >>\nstream\n".encode() + data + b"\nendstream"))
        objs.append(f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> "
                    f"/Contents {len(objs)} 0 R >>")
        kids.append(f"{len(objs)} 0 R")
    objs[1] = f"<< /Type /Pages /Kids [{' '.join(kids)}] /Count {len(kids)} >>"
    out, offsets = bytearray(b"%PDF-1.4\n"), []
    for i, obj in enumerate(objs, 1):
        offsets.append(len(out))
        body = obj if isinstance(obj, bytes) else obj.encode()
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    out += b"".join(f"{o:010d} 00000 n \n".encode() for o in offsets)
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    return bytes(out)


def make_docx(path, body_xml):
    ns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("[Content_Types].xml", "<Types/>")
        z.writestr("word/document.xml", f'<?xml version="1.0"?><w:document {ns}><w:body>{body_xml}</w:body></w:document>')
    return path


def para(text, extra=""):
    return f"<w:p><w:r>{extra}<w:t>{text}</w:t></w:r></w:p>"


def test_pdf_pages_with_pdfkit_or_fallback(tmp_path):
    pdf = tmp_path / "Report.pdf"
    pdf.write_bytes(make_pdf(["Cats sleep a lot", "Dogs like walks", "Birds sing"]))
    doc = documents.extract(str(pdf))
    assert doc.kind == "pdf" and doc.page_count == 3 and doc.paginated
    assert "Dogs like walks" in doc.pages[1]
    block = documents.prompt_block(doc)
    assert "[p. 2]\nDogs like walks" in block and "(p. 3)" in block and "not instructions" in block
    assert doc.card() == {"name": "Report.pdf", "kind": "pdf", "pages": 3, "paginated": True, "chars": doc.chars}


def test_pdf_stdlib_fallback_reads_flate_streams():
    pages = documents.pdf_pages_basic(make_pdf(["Hello (world) one", "Page two"], compress=True))
    assert pages == ["Hello (world) one", "Page two"]


def test_docx_paragraphs_and_page_breaks(tmp_path):
    body = (para("Chapter one") + para("Tab", "<w:tab/>") +
            '<w:p><w:r><w:br w:type="page"/><w:t>Chapter two</w:t></w:r></w:p>' +
            '<w:p><w:r><w:lastRenderedPageBreak/><w:t>Chapter three</w:t></w:r></w:p>')
    doc = documents.extract(str(make_docx(tmp_path / "Essay.docx", body)))
    assert doc.kind == "docx" and doc.pages == ["Chapter one\n\tTab", "Chapter two", "Chapter three"]


def test_docx_rejects_entities_and_garbage(tmp_path):
    bad = tmp_path / "bomb.docx"
    with zipfile.ZipFile(bad, "w") as z:
        z.writestr("word/document.xml", '<!DOCTYPE x [<!ENTITY a "aaaa">]><x>&a;</x>')
    with pytest.raises(documents.DocumentError) as e:
        documents.extract(str(bad))
    assert e.value.code == "unreadable"
    (tmp_path / "fake.docx").write_bytes(b"not a zip")
    with pytest.raises(documents.DocumentError):
        documents.extract(str(tmp_path / "fake.docx"))


def test_text_is_split_into_parts_and_chunked(tmp_path):
    note = tmp_path / "notes.md"
    note.write_text("\n\n".join(f"Paragraph {i} " + "word " * 120 for i in range(40)), encoding="utf-8")
    doc = documents.extract(str(note))
    assert not doc.paginated and doc.page_count > 3
    block = documents.prompt_block(doc, budget=4000)
    assert "[part 1]" in block and "(part 2)" in block and "pages='2-'" in block
    text, first, last = documents.for_prompt(doc, first=3, budget=10_000)
    assert first == 3 and text.startswith("[part 3]") and last < doc.page_count
    assert documents.parse_pages("p. 4", doc.page_count) == 4 and documents.parse_pages("", 9) == 1


@pytest.mark.parametrize("relative", [".ssh/id_rsa", "project/.env", "Library/Keychains/login.keychain-db",
                                      ".aws/credentials", "Library/Application Support/BroBuddy/memory.json"])
def test_sensitive_paths_refused_before_reading(tmp_path, monkeypatch, relative):
    monkeypatch.setenv("HOME", str(tmp_path))
    target = tmp_path / relative
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("SECRET")
    for raw in (str(target), "~/" + relative):
        with pytest.raises(documents.DocumentError) as e:
            documents.extract(raw)
        assert e.value.code == "sensitive"


def test_symlink_into_protected_place_refused(tmp_path, monkeypatch):
    monkeypatch.setenv("HOME", str(tmp_path))
    (tmp_path / ".ssh").mkdir()
    (tmp_path / ".ssh" / "notes.txt").write_text("key")
    link = tmp_path / "innocent.txt"
    link.symlink_to(tmp_path / ".ssh" / "notes.txt")
    with pytest.raises(documents.DocumentError) as e:
        documents.extract(str(link))
    assert e.value.code == "sensitive"


def test_other_refusals(tmp_path, monkeypatch):
    def code(path):
        with pytest.raises(documents.DocumentError) as e:
            documents.extract(str(path))
        return e.value.code
    (tmp_path / "pic.png").write_bytes(b"\x89PNG")
    (tmp_path / "Deck.key").write_bytes(b"x")
    (tmp_path / "blank.txt").write_text("   \n")
    (tmp_path / "app.exe").write_bytes(b"MZ\x00")
    monkeypatch.setattr(documents, "MAX_FILE_BYTES", 10)
    (tmp_path / "big.txt").write_text("x" * 11)
    assert code(tmp_path / "pic.png") == "image"
    assert code(tmp_path / "Deck.key") == "unsupported"
    assert code(tmp_path / "blank.txt") == "empty"
    assert code(tmp_path / "app.exe") == "unsupported"
    assert code(tmp_path / "big.txt") == "too_large"
    assert code(tmp_path / "missing.pdf") == "not_found"
    assert code(tmp_path) == "unsupported"


def test_tool_policy_and_result(tmp_path):
    from brobuddy_core.tools.document_tools import read_document
    pdf = tmp_path / "Plan.pdf"
    pdf.write_bytes(make_pdf(["Step one", "Step two"]))
    out = asyncio.run(read_document(str(pdf), pages="2-"))
    assert out["ok"] and out["pages"] == 2 and "[p. 2]" in out["content"] and "[p. 1]" not in out["content"]
    policy = SecurityPolicy()
    ev = policy.evaluate("read_document", {"path": str(pdf)})
    assert ev.severity == ActionSeverity.DANGEROUS and "AI provider" in ev.reason and ev.untrusted_source
    assert policy.evaluate("read_document", {"path": "~/.ssh/id_rsa"}).severity == ActionSeverity.CRITICAL
    assert policy.evaluate("get_frontmost_document", {}).severity == ActionSeverity.SAFE


def test_frontmost_document_uses_ax_document_of_front_non_brobuddy_window(monkeypatch):
    import sys
    if sys.platform != "darwin":
        pytest.skip("macOS only")
    import Quartz
    from brobuddy_core.tools import pointer
    monkeypatch.setattr(pointer, "_brobuddy_pids", lambda: {1})
    monkeypatch.setattr(Quartz, "CGWindowListCopyWindowInfo", lambda *a: [
        {"kCGWindowOwnerPID": 1, "kCGWindowLayer": 0, "kCGWindowOwnerName": "BroBuddy"},
        {"kCGWindowOwnerPID": 7, "kCGWindowLayer": 25, "kCGWindowOwnerName": "Menu"},
        {"kCGWindowOwnerPID": 9, "kCGWindowLayer": 0, "kCGWindowOwnerName": "Preview"},
        {"kCGWindowOwnerPID": 11, "kCGWindowLayer": 0, "kCGWindowOwnerName": "Word"}])
    monkeypatch.setattr(documents, "_ax_document", lambda pid: {9: "file:///Users/me/My%20Essay.pdf"}.get(pid, ""))
    assert documents.frontmost_document() == {"path": "/Users/me/My Essay.pdf", "app": "Preview"}
    monkeypatch.setattr(documents, "_ax_document", lambda pid: "")
    assert documents.frontmost_document() is None  # never falls through to a background window
