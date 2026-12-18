"""README media: every image the README shows exists, ships in the public export and stays small."""
import importlib.util
import re
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
if not (REPO / "scripts/export_public.py").exists():  # the public repo does not ship the export script
    import pytest
    pytest.skip("scripts/export_public.py is private", allow_module_level=True)
spec = importlib.util.spec_from_file_location("export_public", REPO / "scripts/export_public.py")
ep = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ep)


def test_readme_images_exist_export_and_fit_budget():
    readme = (REPO / "README.md").read_text(encoding="utf-8")
    images = set(re.findall(r'<img src="(docs/assets/[^"]+)"', readme))
    assert len(images) >= 8  # header, hero, six feature GIFs
    for name in images:
        path = REPO / name
        assert path.is_file(), name
        assert ep.exclusion(name) is None, name
        assert path.stat().st_size <= 2 * 1024 * 1024, name
    assert sum(p.stat().st_size for p in (REPO / "docs/assets").iterdir()) <= 12 * 1024 * 1024
