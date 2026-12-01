"""Keep uv logged in to a GitLab package registry with a token that renews itself."""

import argparse
import json
import shutil
import sys
import webbrowser
from dataclasses import asdict, dataclass
from datetime import date, timedelta
from getpass import getpass
from pathlib import Path
from urllib.error import URLError

from uv_gitlab_auth import credentials, gitlab, launchd

CONFIG_DIR = Path.home() / ".config" / "uv-gitlab-auth"
CONFIG_PATH = CONFIG_DIR / "config.json"
RESCUE_PATH = CONFIG_DIR / "unsaved-token"
ROTATE_WHEN_DAYS_LEFT = 60
NEW_TOKEN_LIFETIME_DAYS = 180


@dataclass(frozen=True)
class Config:
    index_url: str
    uv: str


def load_config() -> Config:
    if not CONFIG_PATH.exists():
        sys.exit("Not set up yet. Run: uv-gitlab-auth login <index-url>")
    return Config(**json.loads(CONFIG_PATH.read_text()))


def save_config(config: Config) -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    CONFIG_PATH.write_text(json.dumps(asdict(config), indent=2) + "\n")


def needs_rotation(info: gitlab.TokenInfo, today: date) -> bool:
    if info.expires_at is None:
        return False
    return (info.expires_at - today).days <= ROTATE_WHEN_DAYS_LEFT


def rotate(config: Config, today: date, force: bool = False) -> None:
    api = gitlab.api_url(config.index_url)
    token = credentials.read_token(config.uv, config.index_url)
    info = gitlab.token_info(api, token)
    if not force and not needs_rotation(info, today):
        print(f"{today}: {info.name} expires {info.expires_at}, nothing to do")
        return

    new = gitlab.rotate(api, token, today + timedelta(days=NEW_TOKEN_LIFETIME_DAYS))
    try:
        credentials.store_token(config.uv, config.index_url, new.token)
    except Exception:
        # The old token is already revoked, so losing the new one would lock the user out.
        CONFIG_DIR.mkdir(parents=True, exist_ok=True)
        RESCUE_PATH.touch(mode=0o600)
        RESCUE_PATH.write_text(new.token)
        raise
    print(f"{today}: rotated {info.name}, the new token expires {new.expires_at}")


def cmd_login(args: argparse.Namespace) -> None:
    index_url = gitlab.without_userinfo(args.index_url)
    api = gitlab.api_url(index_url)
    uv = shutil.which("uv")
    program = shutil.which("uv-gitlab-auth")
    if uv is None:
        sys.exit("uv is not on your PATH")
    if program is None:
        sys.exit("Install this tool first, so it can run in the background: uv tool install ...")

    if sys.stdin.isatty():
        url = gitlab.new_token_url(api)
        print(f"Create a token with the read_api and self_rotate scopes at:\n  {url}")
        webbrowser.open(url)
        token = getpass("Paste the token: ").strip()
    else:
        token = sys.stdin.read().strip()

    info = gitlab.token_info(api, token)
    if missing := gitlab.missing_scopes(info):
        sys.exit(f"{info.name} is missing the {', '.join(missing)} scope. Create a new token.")

    uv_config = credentials.uv_config_path()
    for change in credentials.configure_uv(uv_config, index_url):
        print(f"{uv_config}: {change}")
    credentials.store_token(uv, index_url, token)
    save_config(Config(index_url=index_url, uv=uv))
    launchd.install(program)
    RESCUE_PATH.unlink(missing_ok=True)

    print(f"Saved {info.name} to the keychain. It renews itself from now on.")
    launchd.notify("This is where you'll hear about it if your GitLab token can't be renewed.")
    print(
        "Sent a test notification. If macOS asks, allow notifications for Script Editor:"
        " that's how it shows notifications for this tool."
    )


def cmd_rotate(args: argparse.Namespace) -> None:
    try:
        rotate(load_config(), date.today(), force=args.force)
    except (URLError, TimeoutError) as e:
        sys.exit(f"{date.today()}: could not reach GitLab, trying again next run: {e}")
    except Exception:
        launchd.notify("Could not renew your GitLab token. Run uv-gitlab-auth status for details.")
        raise


def cmd_status(args: argparse.Namespace) -> None:
    config = load_config()
    api = gitlab.api_url(config.index_url)
    print(f"Index:   {config.index_url}")
    print(f"Renewal: {'scheduled' if launchd.is_loaded() else 'NOT scheduled, run login again'}")
    print(f"Log:     {launchd.LOG_PATH}")
    if RESCUE_PATH.exists():
        print(f"A renewed token could not be saved. Run: uv-gitlab-auth login < {RESCUE_PATH}")

    token = credentials.read_token(config.uv, config.index_url)
    try:
        info = gitlab.token_info(api, token)
    except gitlab.TokenRejected as e:
        sys.exit(f"Token:   {e}. Run uv-gitlab-auth login again.")
    if info.expires_at is None:
        print(f"Token:   {info.name}, never expires")
        return
    renews = info.expires_at - timedelta(days=ROTATE_WHEN_DAYS_LEFT)
    print(f"Token:   {info.name}, expires {info.expires_at}, renews from {renews}")


def cmd_uninstall(args: argparse.Namespace) -> None:
    launchd.uninstall()
    CONFIG_PATH.unlink(missing_ok=True)
    print("Stopped renewing the token. It stays in the keychain until you run uv auth logout.")


def main() -> None:
    parser = argparse.ArgumentParser(prog="uv-gitlab-auth", description=__doc__)
    commands = parser.add_subparsers(required=True)

    login = commands.add_parser("login", help="save a token and start renewing it")
    login.add_argument("index_url", help="the registry's simple index URL")
    login.set_defaults(func=cmd_login)

    rotate_cmd = commands.add_parser("rotate", help="renew the token if it expires soon")
    rotate_cmd.add_argument("--force", action="store_true", help="renew even if it has time left")
    rotate_cmd.set_defaults(func=cmd_rotate)

    commands.add_parser("status", help="show the token and its renewal").set_defaults(
        func=cmd_status
    )
    commands.add_parser("uninstall", help="stop renewing the token").set_defaults(
        func=cmd_uninstall
    )

    args = parser.parse_args()
    args.func(args)
