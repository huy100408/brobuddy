"""Provider settings: atomic nonsecret metadata and OS credential storage."""
from __future__ import annotations

import json
import os
import re
import sys
import tempfile
import uuid
from pathlib import Path
from typing import Protocol

from brobuddy_core.i18n import PRONOUNS, VI_ADDRESS_PREFIXES, validate_user_name, vietnamese_address
from brobuddy_core.provider import ProviderClient, is_loopback, provider_origin, validate_base_url
from brobuddy_core.branding import support_dir


# English Fish voice. Settings saved with the previous default move to the new one.
DEFAULT_FISH_REFERENCE_ID_EN = "5d54f31470f743a796e3ee669941d449"
LEGACY_FISH_REFERENCE_ID_EN = "14129c3e320149449d6bada6862f7338"


class SettingsError(RuntimeError):
    def __init__(self, message: str, status: int = 503):
        super().__init__(message)
        self.status = status


class SecretStore(Protocol):
    def get(self, account: str) -> str | None: ...
    def set(self, account: str, value: str) -> None: ...
    def delete(self, account: str) -> None: ...


class KeychainSecretStore:
    """Use the native OS backend directly; never permit plaintext/fallback backends.

    Imported lazily so tests can inject a fake without touching Keychain.
    """
    service = "com.jarvis.provider-settings"

    def _backend(self):
        try:
            import sys
            if sys.platform == "win32":  # Windows Credential Manager; never a plaintext file
                from keyring.backends.Windows import WinVaultKeyring
                return WinVaultKeyring()
            if sys.platform != "darwin":
                raise RuntimeError
            from keyring.backends.macOS import Keyring
            return Keyring()
        except Exception:
            raise SettingsError("The system credential store is unavailable; credentials were not saved.") from None

    def get(self, account: str) -> str | None:
        try:
            return self._backend().get_password(self.service, account)
        except Exception:
            raise SettingsError("Unable to read provider credentials from the system credential store.") from None

    def set(self, account: str, value: str) -> None:
        try:
            self._backend().set_password(self.service, account, value)
            if self.get(account) != value:
                raise RuntimeError
        except Exception:
            raise SettingsError("Unable to save provider credentials to the system credential store.") from None

    def delete(self, account: str) -> None:
        try:
            self._backend().delete_password(self.service, account)
        except Exception:
            raise SettingsError("Unable to remove provider credentials from the system credential store.") from None


class ProviderSettings:
    def __init__(self, agent, manager, path: Path | None = None, secret_store: SecretStore | None = None):
        self.agent = agent
        self.manager = manager
        self.path = path or support_dir() / "server" / "provider-settings.json"
        self.secrets = secret_store if secret_store is not None else KeychainSecretStore()
        self._blocked = False
        self._data = {
            "base_url": agent.config.bridge.base_url,
            "protocol": agent.config.bridge.format,
            "model": agent.config.bridge.model,
            "computer_use_enabled": False,
            "turbo_mode": False,
            "auto_approve": False,
            "safe_mode": False,
            "approval_mode": "auto",
            "tts_engine": "kokoro",
            "kokoro_voice": "af_heart",
            "honorific": "Sir",
            "user_name": "",
            "vi_address_prefix": None,
            "pronouns": "",
            "fish_model": "s2.1-pro-free",
            "fish_reference_id": DEFAULT_FISH_REFERENCE_ID_EN,
            "fish_reference_id_vi": "744c96768ad9470099d989a1b1135d3a",
            "fish_secret_account": None,
            "composio_disabled": False,
            "admin_secret_account": None,
            "revision": 0,
            "secret_account": None,
            "remote_access_enabled": False,
            "router": None,
        }
        try:
            if self.path.exists():
                saved = json.loads(self.path.read_text())
                self._validate(saved)
                rev = saved.get("revision", 1)
                if not isinstance(rev, int) or rev < 0:
                    raise ValueError
                saved["revision"] = rev
                account = saved.get("secret_account")
                if account is not None and (not isinstance(account, str) or not (account.startswith("provider-") or account.startswith("provider_"))):
                    raise ValueError
                fish_account = saved.get("fish_secret_account")
                if fish_account is not None and (not isinstance(fish_account, str) or not fish_account.startswith("fish-")):
                    raise ValueError
                admin_account = saved.get("admin_secret_account")
                if admin_account is not None and (not isinstance(admin_account, str) or not admin_account.startswith("admin-")):
                    raise ValueError
                # Older installations stored a retired local proxy as the default.
                # Never use it or transfer its credential to the replacement model.
                _, host, port = provider_origin(saved["base_url"])
                if port == 20128 and is_loopback(host):
                    for field in ("base_url", "protocol", "model", "secret_account"):
                        saved.pop(field, None)
                self._data = {key: saved.get(key, value) for key, value in self._data.items()}
                # Approval modes replaced the Turbo / auto-approve switches: both map to Auto, strict to Safe.
                from brobuddy_core.security.approval_mode import migrate
                self._data["approval_mode"] = migrate(saved)
                self._data["turbo_mode"] = self._data["auto_approve"] = False
                self._data["remote_access_enabled"] = saved.get("remote_access_enabled") is True
                if self._data.get("fish_reference_id") == LEGACY_FISH_REFERENCE_ID_EN:
                    self._data["fish_reference_id"] = DEFAULT_FISH_REFERENCE_ID_EN
                if self._data.get("fish_reference_id_vi") == "efce6f430c594d9185f7c827c53a283b":
                    self._data["fish_reference_id_vi"] = "744c96768ad9470099d989a1b1135d3a"
                if self._data.get("user_name") is None:
                    self._data["user_name"] = ""
                # Backfill newer keys for settings files saved by older versions.
                _defaults = {"turbo_mode": False, "auto_approve": False, "safe_mode": False, "tts_engine": "kokoro", "kokoro_voice": "af_heart", "honorific": "Sir", "admin_secret_account": None}
                for _k, _v in _defaults.items():
                    if self._data.get(_k) is None:
                        self._data[_k] = _v
        except Exception:
            self._blocked = True
        self._apply()
        # Every chat request uses the saved provider, not stale defaults.
        self.agent.provider_factory = self.client
        from brobuddy_server.router_settings import RouterSettings
        self.router = RouterSettings(self)

    @staticmethod
    def _validate(data: dict) -> None:
        validate_base_url(data["base_url"])
        if data["protocol"] not in {"openai", "anthropic"}:
            raise ValueError("Unsupported provider protocol.")
        if not isinstance(data["model"], str) or not data["model"].strip() or len(data["model"]) > 256:
            raise ValueError("A model ID is required (maximum 256 characters).")
        if any(ord(char) < 32 for char in data["model"]):
            raise ValueError("Invalid model ID.")
        if type(data["computer_use_enabled"]) is not bool:
            raise ValueError("Computer access must be a boolean.")
        if "composio_disabled" in data and type(data["composio_disabled"]) is not bool:
            raise ValueError("Composio disabled must be a boolean.")
        if "turbo_mode" in data and type(data["turbo_mode"]) is not bool:
            raise ValueError("Turbo mode must be a boolean.")
        if "auto_approve" in data and type(data["auto_approve"]) is not bool:
            raise ValueError("Auto-approve mode must be a boolean.")
        if "safe_mode" in data and type(data["safe_mode"]) is not bool:
            raise ValueError("Safe Mode must be a boolean.")
        if "tts_engine" in data and data["tts_engine"] not in {"kokoro", "fish", "auto", "native"}:
            raise ValueError("Unknown TTS engine.")
        if "kokoro_voice" in data:
            from brobuddy_core.voice.kokoro_engine import KOKORO_VOICES_EN
            if data["kokoro_voice"] not in KOKORO_VOICES_EN:
                raise ValueError("Unknown Kokoro voice.")
        if "honorific" in data and (not isinstance(data["honorific"], str)
                or not data["honorific"].strip() or len(data["honorific"]) > 32):
            raise ValueError("Honorific must be 1-32 characters.")
        if "user_name" in data and data["user_name"] != "" and (
                not isinstance(data["user_name"], str) or validate_user_name(data["user_name"]) is None):
            raise ValueError("Enter your real name (letters only, no Sir/Ma'am).")
        if data.get("vi_address_prefix") not in (None, "", *VI_ADDRESS_PREFIXES):
            raise ValueError("Invalid Vietnamese form of address.")
        if data.get("pronouns", "") not in ("", *PRONOUNS):
            raise ValueError("Invalid pronouns.")

        if "fish_model" in data and data["fish_model"] not in {"s1", "s2-pro", "s2.1-pro", "s2.1-pro-free", "drama-3"}:
            raise ValueError("Unknown Fish Audio model.")
        for _voice_key in ("fish_reference_id", "fish_reference_id_vi"):
            if _voice_key in data and (not isinstance(data[_voice_key], str)
                    or not re.fullmatch(r"[a-fA-F0-9]{32}", data[_voice_key])):
                raise ValueError("Fish Audio voice reference must be a 32-character model ID.")

    def _ensure_available(self):
        if self._blocked:
            raise SettingsError("Provider settings could not be loaded safely. Repair the settings file before using the provider.")

    def _apply(self):
        config = self.agent.config
        config.bridge.base_url = self._data["base_url"]
        config.bridge.format = self._data["protocol"]
        config.bridge.model = self._data["model"]
        config.computer_use_enabled = self._data["computer_use_enabled"] if not self._blocked else False
        config.safe_mode = bool(self._data.get("safe_mode", False))
        # Live-apply Safe Turbo Mode and TTS engine to the running agent.
        # Approval mode (auto / safe / full) replaced the Turbo / auto-approve switches.
        config.security.turbo_mode = config.security.auto_approve = False
        try:
            self.agent.gatekeeper.set_turbo_mode(False)
            self.agent.gatekeeper.set_auto_approve(False)
            self.agent.gatekeeper.set_approval_mode(self._data.get("approval_mode", "auto"))
        except Exception:
            pass
        try:
            from brobuddy_core.tools.session import set_admin_password_loader
            set_admin_password_loader(self.admin_password)
        except Exception:
            pass
        from brobuddy_core.tools.composio_tools import set_key_loader
        set_key_loader(self.composio_key)
        config.voice.tts_engine = str(self._data.get("tts_engine", "kokoro") or "kokoro")
        config.voice.kokoro_voice = str(self._data.get("kokoro_voice", "af_heart") or "af_heart")
        config.voice.user_name = validate_user_name(self._data.get("user_name")) or ""
        config.voice.vi_address_prefix = self._data["vi_address_prefix"]
        config.voice.pronouns = self._data["pronouns"]
        config.voice.honorific = str(self._data.get("honorific", "Sir") or "Sir")
        try:
            self.agent.speech.tts_engine = config.voice.tts_engine
            self.agent.speech.kokoro_voice = config.voice.kokoro_voice
            self.agent.speech.fish_model = self._data["fish_model"]
            self.agent.speech.fish_reference_id = self._data["fish_reference_id"]
            self.agent.speech.fish_reference_id_vi = self._data.get(
                "fish_reference_id_vi", "744c96768ad9470099d989a1b1135d3a")
            self.agent.speech.fish_key_loader = self.fish_key
        except Exception:
            pass

    def public(self) -> dict:
        self._ensure_available()
        return {**{key: self._data[key] for key in ("base_url", "protocol", "model", "computer_use_enabled", "turbo_mode", "auto_approve", "safe_mode", "approval_mode", "tts_engine", "kokoro_voice", "honorific", "user_name", "fish_model", "fish_reference_id", "fish_reference_id_vi", "revision")},
                "vi_address": vietnamese_address(self._data["user_name"], self._data["vi_address_prefix"], self._data["honorific"]),
                "api_key_configured": self._data["secret_account"] is not None,
                "fish_api_key_configured": self._data["fish_secret_account"] is not None,
                "mac_admin_password_configured": self._data.get("admin_secret_account") is not None}

    @property
    def remote_access_enabled(self) -> bool:
        """LAN/Tailscale access for paired devices. Off unless the user turned it on."""
        return not self._blocked and self._data.get("remote_access_enabled") is True

    @property
    def approval_mode(self) -> str:
        return self._data.get("approval_mode", "auto")

    def set_approval_mode(self, mode: str) -> None:
        """Persist and apply at once. The route checks the master token; the mode is validated here."""
        from brobuddy_core.security.approval_mode import MODES
        self._ensure_available()
        if mode not in MODES:
            raise SettingsError("mode must be auto, safe or full.", 422)
        updated = {**self._data, "approval_mode": mode}
        self._persist(updated)
        self._data = updated
        self.agent.gatekeeper.set_approval_mode(mode)

    def set_remote_access(self, enabled: bool) -> None:
        self._ensure_available()
        if type(enabled) is not bool:
            raise SettingsError("enabled must be true or false.", 422)
        updated = {**self._data, "remote_access_enabled": enabled}
        self._persist(updated)
        self._data = updated

    @staticmethod
    def stored_remote_access(path: Path | None = None) -> bool:
        """The saved remote-access choice, read before the server binds."""
        try:
            saved = json.loads((path or support_dir() / "server" / "provider-settings.json").read_text())
            return isinstance(saved, dict) and saved.get("remote_access_enabled") is True
        except Exception:
            return False

    def admin_password(self) -> str | None:
        """Resolve the Mac administrator password if configured."""
        self._ensure_available()
        account = self._data.get("admin_secret_account")
        if not account:
            return None
        try:
            return self.secrets.get(account)
        except Exception:
            return None

    def fish_key(self) -> str:
        """Resolve the Fish credential only when the selected engine needs it."""
        self._ensure_available()
        account = self._data["fish_secret_account"]
        if not account:
            raise SettingsError("Fish Audio API key is not configured.")
        try:
            key = self.secrets.get(account)
        except Exception:
            raise SettingsError("Fish Audio credentials are unavailable in the system credential store.") from None
        if not key:
            raise SettingsError("Fish Audio credentials are missing. Save the key again.")
        return key

    def composio_key(self) -> str:
        self._ensure_available()
        if self._data.get("composio_disabled"):
            return ""
        return self.secrets.get("provider-composio") or ""

    def integrations(self) -> dict:
        self._ensure_available()
        result = {}
        for name, loader in (("fish", self.fish_key), ("composio", self.composio_key)):
            try:
                configured = bool(loader())
            except SettingsError:
                configured = False
            result[name] = {"configured": configured, "hint": "••••••••" if configured else ""}
        return result

    def set_integration(self, name: str, key: str | None, select_engine: bool = True) -> dict:
        self._ensure_available()
        task = self.manager._current_task
        if task is not None and not task.done():
            raise SettingsError("Wait for the active task to finish before changing integrations.", 409)
        if name == "fish":
            data = self.public()
            data.update({"fish_api_key": key} if key is not None else {"clear_fish_api_key": True})
            if key is not None and select_engine:
                data["tts_engine"] = "fish"
            self.save(data)
        elif name == "composio":
            # Persist disabled first: neither environment nor cached SDK sessions can bypass Skip.
            disabled = {**self._data, "composio_disabled": True}
            self._persist(disabled)
            self._data = disabled
            self._apply()
            try:
                if key is None:
                    if self.secrets.get("provider-composio"):
                        self.secrets.delete("provider-composio")
                else:
                    self.secrets.set("provider-composio", key)
                    enabled = {**self._data, "composio_disabled": False}
                    self._persist(enabled)
                    self._data = enabled
            except Exception:
                raise SettingsError("Integration could not be saved securely; Composio remains disabled.") from None
            self._apply()
        else:
            raise SettingsError("Unknown integration.", 404)
        return self.integrations()

    def client(self) -> ProviderClient:
        self._ensure_available()
        key = ""
        if self._data["secret_account"]:
            try:
                key = self.secrets.get(self._data["secret_account"])
            except Exception:
                raise SettingsError("Provider credentials are unavailable in the system credential store.") from None
            if not key:
                raise SettingsError("Provider credentials are missing from the system credential store. Save the key again.")
        return ProviderClient(self._data["base_url"], self._data["protocol"], self._data["model"], key,
                              timeout=self.agent.config.bridge.timeout_seconds)

    def _persist(self, data: dict):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        fd, temporary = tempfile.mkstemp(prefix=".provider-settings-", dir=self.path.parent)
        try:
            with os.fdopen(fd, "w") as handle:
                json.dump(data, handle)
                handle.flush()
                os.fsync(handle.fileno())
            os.replace(temporary, self.path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)

    def save(self, data: dict) -> dict:
        # Synchronous transaction: no await between idle check, commit and live reconfiguration.
        self._ensure_available()
        task = self.manager._current_task
        if task is not None and not task.done():
            raise SettingsError("Wait for the active task to finish before changing settings.", 409)
        if data and data.keys() <= {"honorific", "user_name", "vi_address_prefix", "pronouns"}:
            data = {**{key: self._data[key] for key in ("base_url", "protocol", "model", "computer_use_enabled")}, **data}
        try:
            self._validate(data)
        except (ValueError, KeyError, TypeError):
            raise SettingsError("Invalid settings. Use a valid provider URL, protocol, model and computer-access boolean.", 422) from None
        has_key = "api_key" in data
        clear = data.get("clear_api_key", False)
        if type(clear) is not bool or (has_key and clear):
            raise SettingsError("Supply a replacement key or clear_api_key, not both.", 422)
        if has_key and (not isinstance(data["api_key"], str) or not data["api_key"].strip()
                        or len(data["api_key"]) > 8192 or any(ord(c) < 32 or ord(c) > 126 for c in data["api_key"])):
            raise SettingsError("The replacement API key must be nonempty and contain no control characters.", 422)
        changed_origin = provider_origin(data["base_url"]) != provider_origin(self._data["base_url"])
        if changed_origin and not (has_key or clear):
            raise SettingsError("Changing provider origin requires a replacement key or explicit key removal.", 422)
        if (has_key or clear) and ("fish_api_key" in data or data.get("clear_fish_api_key", False)):
            raise SettingsError("Update AI and Fish credentials separately.", 422)
        updated = {**self._data, **{key: data[key] for key in ("base_url", "protocol", "model", "computer_use_enabled")}}
        updated["base_url"] = validate_base_url(updated["base_url"])
        updated["model"] = updated["model"].strip()
        # Optional toggles keep prior values when omitted by older clients.
        # Retired switches: older clients may still send them; approval_mode has its own master-only route.
        updated["turbo_mode"] = updated["auto_approve"] = False
        updated["safe_mode"] = bool(data.get("safe_mode", self._data.get("safe_mode", False)))
        engine = data.get("tts_engine", self._data["tts_engine"])
        updated["tts_engine"] = "kokoro" if engine == "auto" else engine
        updated["user_name"] = (validate_user_name(data["user_name"]) or "") if data.get("user_name") else (
            self._data.get("user_name", "") if "user_name" not in data else "")
        updated["vi_address_prefix"] = data.get("vi_address_prefix", self._data["vi_address_prefix"])
        updated["pronouns"] = data.get("pronouns", self._data["pronouns"])
        updated["fish_model"] = data.get("fish_model", self._data["fish_model"])
        updated["fish_reference_id"] = data.get("fish_reference_id", self._data["fish_reference_id"])
        updated["fish_reference_id_vi"] = data.get("fish_reference_id_vi", self._data.get(
            "fish_reference_id_vi", "744c96768ad9470099d989a1b1135d3a"))
        fish_has_key = "fish_api_key" in data
        fish_clear = data.get("clear_fish_api_key", False)
        if type(fish_clear) is not bool or (fish_has_key and fish_clear):
            raise SettingsError("Supply a replacement Fish key or clear_fish_api_key, not both.", 422)
        if fish_has_key and (not isinstance(data["fish_api_key"], str) or not data["fish_api_key"].strip()
                            or len(data["fish_api_key"]) > 8192
                            or any(ord(c) < 33 or ord(c) > 126 for c in data["fish_api_key"])):
            raise SettingsError("Invalid Fish Audio API key.", 422)
        old_fish_account = self._data["fish_secret_account"]
        new_fish_account = "fish-" + uuid.uuid4().hex if fish_has_key else None
        updated["fish_secret_account"] = new_fish_account if fish_has_key else (None if fish_clear else old_fish_account)
        if fish_clear and updated["tts_engine"] == "fish":
            updated["tts_engine"] = "kokoro"
        if updated["tts_engine"] == "fish" and not updated["fish_secret_account"]:
            raise SettingsError("Save a Fish Audio API key before selecting Fish Audio.", 422)
        updated["kokoro_voice"] = data.get("kokoro_voice", self._data.get("kokoro_voice", "af_heart"))
        updated["honorific"] = str(data.get("honorific", self._data.get("honorific", "Sir")) or "Sir").strip()[:32] or "Sir"

        # Mac Administrator Password (for sudo execution)
        admin_has_key = "mac_admin_password" in data
        admin_clear = data.get("clear_mac_admin_password", False)
        if type(admin_clear) is not bool or (admin_has_key and admin_clear):
            raise SettingsError("Supply a replacement Mac admin password or clear_mac_admin_password, not both.", 422)
        if admin_has_key:
            if not data.get("admin_consent_accepted", False):
                raise SettingsError("Saving Mac administrator password requires explicit security consent confirmation.", 422)
            if not isinstance(data["mac_admin_password"], str) or not data["mac_admin_password"].strip():
                raise SettingsError("The Mac administrator password must be nonempty.", 422)
            if any(ord(c) < 32 or ord(c) > 126 for c in data["mac_admin_password"]):
                raise SettingsError("The Mac administrator password contains invalid characters.", 422)
        old_admin_account = self._data.get("admin_secret_account")
        new_admin_account = "admin-" + uuid.uuid4().hex if admin_has_key else None
        updated["admin_secret_account"] = new_admin_account if admin_has_key else (None if admin_clear else old_admin_account)

        old_account = self._data["secret_account"]
        new_account = "provider-" + uuid.uuid4().hex if has_key else None
        updated.update(revision=self._data["revision"] + 1,
                       secret_account=new_account if has_key else (None if clear else old_account))
        # Prepare new secret first; metadata contains only an opaque Keychain account reference.
        try:
            if has_key:
                self.secrets.set(new_account, data["api_key"])
            if fish_has_key:
                self.secrets.set(new_fish_account, data["fish_api_key"])
            if admin_has_key:
                self.secrets.set(new_admin_account, data["mac_admin_password"])
            self._persist(updated)
        except Exception:
            for account in (new_account, new_fish_account, new_admin_account):
                if account:
                    try:
                        self.secrets.delete(account)
                    except Exception:
                        pass
            raise SettingsError("Settings could not be saved securely. Previous settings remain active.") from None
        # Retire one credential at a time. Disallow replacing both in a single
        # transaction so a failed deletion can safely restore the old metadata.
        for old, current in ((old_account, updated["secret_account"]),
                             (old_fish_account, updated["fish_secret_account"]),
                             (old_admin_account, updated["admin_secret_account"])):
            if old and old != current:
                try:
                    self.secrets.delete(old)
                except Exception:
                    try:
                        self._persist(self._data)
                        for account in (new_account, new_fish_account, new_admin_account):
                            if account:
                                self.secrets.delete(account)
                    except Exception:
                        self._blocked = True
                    raise SettingsError("Keychain credential removal failed; settings were not applied.") from None
        reset = any(updated[key] != self._data[key] for key in ("base_url", "protocol", "model", "computer_use_enabled", "safe_mode"))
        self._data = updated
        self._apply()
        if reset:
            self.agent.messages.clear()
            getattr(self.agent, "_histories", {}).clear()
        return self.public()
