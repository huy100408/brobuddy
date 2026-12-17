import pytest

from brobuddy_core.i18n import (PRONOUNS, UserNameRequired, build_system_prompt, require_user_name,
                              validate_user_name, vi_status, vietnamese_address)
from brobuddy_core.voice.speech import GoogleSpeechSynthesizer

READER = "744c96768ad9470099d989a1b1135d3a"


def test_vietnamese_reader_default():
    assert GoogleSpeechSynthesizer(tts_engine="native").fish_reference_id_vi == READER


@pytest.mark.parametrize("bad", [None, "", "  ", "Sir", "Ma'am", "Thưa ngài", "x" * 40, "a1", "<b>"])
def test_invalid_names_rejected(bad):
    assert validate_user_name(bad) is None
    with pytest.raises(UserNameRequired):
        require_user_name(bad)


def test_valid_name_normalized():
    assert validate_user_name("  Nguyễn  Huy ") == "Nguyễn Huy"


def test_vi_prompt_requires_and_uses_name():
    with pytest.raises(UserNameRequired):
        build_system_prompt("vi", "Sir")
    p = build_system_prompt("vi", "Huy")
    assert "Huy" in p and "Thưa ngài" not in p and "{honorific}" not in p
    assert "Sir" in build_system_prompt("en")


def test_vi_status_uses_name():
    assert "Huy" in vi_status("voice_online", "Huy")
    assert "thưa ngài" not in vi_status("voice_online", "Huy")


def test_vietnamese_address_explicit_prefix_wins():
    assert vietnamese_address("Huy", "Anh") == "Anh Huy"
    assert vietnamese_address("Huy", "Chị") == "Chị Huy"
    assert vietnamese_address("Huy", "Bạn") == "Bạn Huy"
    # An explicit name-only choice returns the bare name, even over a legacy honorific.
    assert vietnamese_address("Huy", "") == "Huy"
    assert vietnamese_address("Huy", "", "Chị Huy") == "Huy"
    assert vietnamese_address("Huy", None) == "Huy"


def test_vietnamese_address_upgrades_legacy_prefixed_honorific():
    # Older installs stored the whole address in honorific; keep it, never English.
    assert vietnamese_address("Huy", None, "Chị Huy") == "Chị Huy"
    assert vietnamese_address("Huy", None, "Sir") == "Huy"


def test_vietnamese_address_requires_a_real_name():
    assert vietnamese_address("Sir", "Anh") is None
    assert vietnamese_address("", "Anh") is None


def test_vietnamese_address_uses_a_name_saved_only_as_the_address():
    # The Mac/iPhone "How should I address you?" field saves to honorific only;
    # a real name there must work for Vietnamese instead of failing every reply.
    assert vietnamese_address("", None, "Huy") == "Huy"
    assert vietnamese_address("", "Anh", "Huy") == "Anh Huy"
    assert vietnamese_address("", None, "Anh Huy") == "Anh Huy"
    assert vietnamese_address("", "", "Chị Lan") == "Lan"
    # Generic or English titles are still not names.
    for title in ("Sir", "Ma'am", "Thưa ngài", "Mr. Stark", "Boss", "Dr. Strange", ""):
        assert vietnamese_address("", None, title) is None, title


def test_pronoun_rule_only_for_validated_sets():
    for pronoun in PRONOUNS:
        assert f"use {pronoun} pronouns" in build_system_prompt("en", "Huy", pronoun)
    assert "pronouns" not in build_system_prompt("en", "Huy", "xe/xem")
    assert "pronouns" not in build_system_prompt("en", "Huy", "")


def test_vietnamese_prompt_keeps_prefix_and_pronouns_without_english_fallback():
    prompt = build_system_prompt("vi", "Anh Huy", "they/them")
    assert "Anh Huy" in prompt and "they/them" in prompt
    assert "Sir" not in prompt and "Thưa ngài" not in prompt
