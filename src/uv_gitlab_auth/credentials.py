"""Reading and writing the token through uv's credential store, backed by the system keychain."""

import os
import subprocess
import tomllib
from pathlib import Path

from uv_gitlab_auth.gitlab import without_userinfo

USERNAME = "__token__"
NATIVE_AUTH = "native-auth"
INDEX_NAME = "uv-gitlab-auth"


def read_token(uv: str, index_url: str) -> str:
    return _uv_auth(uv, ["token", "--username", USERNAME, index_url])


def store_token(uv: str, index_url: str, token: str) -> None:
    _uv_auth(uv, ["login", index_url, "--token", "-"], stdin=token)


def uv_config_path() -> Path:
    config_home = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    return Path(config_home) / "uv" / "uv.toml"


def configure_uv(path: Path, index_url: str) -> list[str]:
    """Set up the user's uv.toml so every project finds the token. Returns what changed.

    uv's keychain store is a preview feature; without it uv reads its plaintext file instead.
    The keychain entry is keyed by username, so uv only finds it when it knows the index's
    username. An explicit index in the user config tells it, for every project that uses this
    URL, without becoming a place uv looks for packages in other projects.
    """
    text = path.read_text() if path.exists() else ""
    config = tomllib.loads(text)
    changes = []

    if not (config.get("preview") is True or NATIVE_AUTH in config.get("preview-features", [])):
        if "preview-features" in config:
            raise RuntimeError(f'Add "{NATIVE_AUTH}" to preview-features in {path}, then run again')
        # Top-level keys must come before the first table, so the line goes first.
        text = f'preview-features = ["{NATIVE_AUTH}"]\n{text}'
        changes.append("turned on uv's keychain store")

    entry_url = index_url.replace("://", f"://{USERNAME}@", 1)
    existing = [i for i in config.get("index", []) if without_userinfo(i["url"]) == index_url]
    entry = f'[[index]]\nname = "{INDEX_NAME}"\nurl = "{entry_url}"\nexplicit = true\n'
    if not existing:
        text = f"{text.rstrip()}\n\n{entry}".lstrip()
        changes.append(f"added the {INDEX_NAME} index, which tells uv the token's username")
    elif not any(i["url"] == entry_url and i.get("explicit") for i in existing):
        raise RuntimeError(
            f"{path} already has an index for this registry. In that [[index]] entry, set\n\n"
            f'    url = "{entry_url}"\n    explicit = true\n\nthen run this again.'
        )

    if changes:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)
    return changes


def _uv_auth(uv: str, args: list[str], stdin: str | None = None) -> str:
    env = {**os.environ, "UV_PREVIEW_FEATURES": NATIVE_AUTH}
    try:
        result = subprocess.run(
            [uv, "auth", *args], input=stdin, capture_output=True, text=True, check=True, env=env
        )
    except subprocess.CalledProcessError as e:
        raise RuntimeError(f"uv auth {args[0]} failed: {e.stderr.strip()}") from e
    return result.stdout.strip()
