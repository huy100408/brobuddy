"""The public export ships the README/website hero media and still drops other recordings."""
import importlib.util
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
if not (REPO / "scripts/export_public.py").exists():  # the public repo does not ship the export script
    import pytest
    pytest.skip("scripts/export_public.py is private", allow_module_level=True)
spec = importlib.util.spec_from_file_location("export_public", REPO / "scripts/export_public.py")
ep = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ep)


def test_hero_media_is_public_other_recordings_are_not():
    assert ep.exclusion("docs/assets/brobuddy-hero.gif") is None
    assert ep.exclusion("docs/assets/brobuddy-hero.mp4") is None
    assert ep.exclusion("docs/demo.mp4") is not None
    assert ep.exclusion("docs/screenshots/x.mp4") is not None
    assert ep.exclusion("docs/assets/.env") is not None
    assert ep.exclusion("docs/assets/node_modules/a.mp4") is not None
