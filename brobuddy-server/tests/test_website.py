"""Guards for the public website (website/): links resolve, EN/VI stay paired, no stale branding."""

from __future__ import annotations

import difflib
import re
import shutil
import subprocess
import unittest
from html.parser import HTMLParser
from pathlib import Path
from posixpath import normpath
from urllib.parse import urlsplit

REPO = Path(__file__).resolve().parents[2]
# The site is a Vite build (website/ is the source); everything below checks what gets published.
SITE = REPO / "website/dist"
if not (SITE / "index.html").is_file():
    raise unittest.SkipTest("website/dist not built: run `cd website && npm ci && npm run build`")
PAGES = sorted(SITE.rglob("*.html"))
INDEX, INDEX_VI = SITE / "index.html", SITE / "vi/index.html"

# Files that scripts/build_release.py publish_website() adds at release time.
RELEASE_PROVIDED = re.compile(r"^(downloads/.*|latest[^/]*\.json|terms\.md)$")
EXTERNAL_OK = ("huy100408.github.io", "github.com", "apps.apple.com", "testflight.apple.com",
               "brew.sh")  # brew.sh: the install guides point to Homebrew
EXTERNAL_SCHEMES_OK = ("mailto:",)
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}


class _Tree(HTMLParser):
    """Collects (tag, attrs) for every start tag plus a parent -> [child lang] map."""

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self.tags: list[tuple[str, dict[str, str | None]]] = []
        self.langs: dict[int, list[str]] = {}
        self._stack = [0]
        self._n = 0

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        self._n += 1
        self.tags.append((tag, a))
        if a.get("lang") in ("en", "vi") and tag != "html":
            self.langs.setdefault(self._stack[-1], []).append(a["lang"])
        if tag not in VOID:
            self._stack.append(self._n)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        if tag not in VOID:
            self._stack.pop()

    def handle_endtag(self, tag):
        if tag not in VOID and len(self._stack) > 1:
            self._stack.pop()


def parse(path: Path) -> _Tree:
    t = _Tree()
    t.feed(path.read_text(encoding="utf-8"))
    return t


def local_target(page: Path, ref: str) -> str | None:
    """Site-relative path a local href/src points to, or None for external/fragment refs."""
    if ref.startswith(("#", "data:", "javascript:")) or urlsplit(ref).scheme or ref.startswith("//"):
        return None
    path = urlsplit(ref).path
    if not path:
        return None
    base = page.parent.relative_to(SITE).as_posix()
    rel = normpath(("" if path.startswith("/") else base + "/") + path.lstrip("/")).lstrip("./")
    return rel + "/" if path.endswith("/") and rel else rel


def refs(tree: _Tree):
    for tag, a in tree.tags:
        for key in ("href", "src"):
            if a.get(key):
                yield tag, key, a[key]


class TestWebsite(unittest.TestCase):
    def test_pages_exist(self):
        self.assertTrue(INDEX.is_file() and INDEX_VI.is_file())
        self.assertGreaterEqual(len(PAGES), 5)

    def test_local_links_resolve(self):
        for page in PAGES:
            for tag, key, ref in refs(parse(page)):
                target = local_target(page, ref)
                if target is None or RELEASE_PROVIDED.match(target):
                    continue
                with self.subTest(page=page.relative_to(SITE).as_posix(), ref=ref):
                    p = SITE / target
                    self.assertTrue(p.is_file() or (p.is_dir() and (p / "index.html").is_file()),
                                    f"{tag}[{key}] -> {target} not found")

    def test_css_urls_resolve(self):
        for css in SITE.rglob("*.css"):
            for ref in re.findall(r"url\(\s*['\"]?([^'\")]+)", css.read_text(encoding="utf-8")):
                if ref.startswith(("data:", "#")) or urlsplit(ref).scheme:
                    continue
                with self.subTest(css=css.name, ref=ref):
                    self.assertTrue((css.parent / urlsplit(ref).path).is_file())

    def test_external_links_allow_listed(self):
        for page in PAGES:
            for _, key, ref in refs(parse(page)):
                if ref.startswith(EXTERNAL_SCHEMES_OK):
                    continue
                if urlsplit(ref).scheme or ref.startswith("//"):
                    with self.subTest(page=page.name, ref=ref):
                        self.assertIn(urlsplit(ref).hostname, EXTERNAL_OK)
                        self.assertEqual(urlsplit(ref).scheme, "https")

    def test_en_vi_spans_are_paired(self):
        for page in (INDEX, INDEX_VI):
            tree = parse(page)
            self.assertGreater(len(tree.langs), 20, "expected a bilingual page")
            for parent, langs in tree.langs.items():
                with self.subTest(page=page.name, parent=parent):
                    self.assertEqual(langs.count("en"), langs.count("vi"), f"unpaired lang siblings: {langs}")

    def test_vi_page_is_a_copy_with_vi_default(self):
        en, vi = INDEX.read_text(encoding="utf-8"), INDEX_VI.read_text(encoding="utf-8")
        self.assertIn('data-lang-default="vi"', vi)
        self.assertNotIn("data-lang-default", en)

        def norm(text: str, page: Path) -> list[str]:
            text = text.replace(' data-lang-default="vi"', "").replace('<html lang="vi"', '<html lang="en"')

            def fix(m):  # resolve relative refs so ../assets/x and assets/x compare equal
                t = local_target(page, m.group(2))
                return f'{m.group(1)}="{m.group(2) if t is None else "/" + t}"'

            return re.sub(r'\b(href|src)="([^"]*)"', fix, text).splitlines()

        a, b = norm(en, INDEX), norm(vi, INDEX_VI)
        self.assertEqual(len(a), len(b), "line count differs")
        changed = [(x, y) for x, y in zip(a, b) if x != y]
        # title, description, canonical, og:* only (default text and URLs of the chosen language)
        allowed = ("<title", 'name="description"', 'rel="canonical"', "og:")
        self.assertLessEqual(len(changed), 8, "\n".join(difflib.unified_diff(a, b, lineterm="", n=0))[:2000])
        for x, y in changed:
            self.assertTrue(any(k in x for k in allowed), f"unexpected difference:\n{x[:200]}\n{y[:200]}")

    def test_macos_minimum_matches_package_swift(self):
        pkg = (REPO / "brobuddy-ios/Package.swift").read_text(encoding="utf-8")
        m = re.search(r'\.macOS\("([\d.]+)"\)', pkg)
        self.assertIsNotNone(m, "Package.swift has no .macOS(...) platform")
        wanted = m.group(1)
        seen = set()
        for page in PAGES:
            seen |= set(re.findall(r"macOS (\d+(?:\.\d+)+)", page.read_text(encoding="utf-8")))
        self.assertEqual(seen, {wanted}, f"site says {seen}, Package.swift says {wanted}")

    def test_no_stale_jarvis_branding(self):
        for f in SITE.rglob("*"):
            if f.suffix in {".html", ".js", ".css", ".xml", ".txt", ".webmanifest", ".json"}:
                text = f.read_text(encoding="utf-8").replace("jarvis-install", "")  # published URL path
                with self.subTest(file=f.relative_to(SITE).as_posix()):
                    self.assertIsNone(re.search("jarvis", text, re.I))

    def test_js_budget_and_syntax(self):
        import gzip
        classic = sorted((SITE / "assets").glob("*.js"))  # plain scripts copied from website/public
        bundles = sorted((SITE / "app").glob("*.js"))     # Vite output (three.js stage is one lazy chunk)
        self.assertTrue(classic and bundles)
        self.assertLess(sum(s.stat().st_size for s in classic), 60 * 1024)
        gz = sum(len(gzip.compress(s.read_bytes(), 9)) for s in bundles)
        self.assertLess(gz, 350 * 1024, f"bundled JS is {gz // 1024} KB gzipped")
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        for s in classic + bundles:
            with self.subTest(script=s.name):
                r = subprocess.run([node, "--check", str(s)], capture_output=True, text=True, timeout=30)
                self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == "__main__":
    unittest.main()
