"""The GitLab personal access token endpoints this tool needs."""

import json
from dataclasses import dataclass
from datetime import date
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit, urlunsplit
from urllib.request import Request, urlopen

READ_SCOPES = {"read_api", "api"}
ROTATE_SCOPES = {"self_rotate", "api"}
TIMEOUT_SECONDS = 30


class TokenRejected(Exception):
    pass


@dataclass(frozen=True)
class TokenInfo:
    name: str
    scopes: frozenset[str]
    expires_at: date | None


@dataclass(frozen=True)
class RotatedToken:
    token: str
    expires_at: date


def without_userinfo(url: str) -> str:
    parts = urlsplit(url)
    netloc = parts.hostname or ""
    if parts.port:
        netloc += f":{parts.port}"
    return urlunsplit((parts.scheme, netloc, parts.path, parts.query, parts.fragment))


def api_url(index_url: str) -> str:
    """The API root of the GitLab instance serving a package registry URL."""
    parts = urlsplit(without_userinfo(index_url))
    prefix, found, _ = parts.path.partition("/api/v4/")
    if not found:
        raise ValueError(f"{index_url} is not a GitLab package registry URL: no /api/v4/ in it")
    return urlunsplit((parts.scheme, parts.netloc, f"{prefix}/api/v4", "", ""))


def new_token_url(api: str) -> str:
    web = api.removesuffix("/api/v4")
    return (
        f"{web}/-/user_settings/personal_access_tokens"
        "?name=uv-gitlab-auth&scopes=read_api,self_rotate"
    )


def missing_scopes(info: TokenInfo) -> list[str]:
    missing = []
    if not info.scopes & READ_SCOPES:
        missing.append("read_api")
    if not info.scopes & ROTATE_SCOPES:
        missing.append("self_rotate")
    return missing


def token_info(api: str, token: str) -> TokenInfo:
    body = _request("GET", f"{api}/personal_access_tokens/self", token)
    return TokenInfo(
        name=body["name"],
        scopes=frozenset(body["scopes"]),
        expires_at=_parse_date(body["expires_at"]),
    )


def rotate(api: str, token: str, expires_at: date) -> RotatedToken:
    """Swap the token for a new one. GitLab revokes the old token immediately."""
    body = _request(
        "POST",
        f"{api}/personal_access_tokens/self/rotate",
        token,
        {"expires_at": expires_at.isoformat()},
    )
    return RotatedToken(token=body["token"], expires_at=date.fromisoformat(body["expires_at"]))


def _parse_date(value: str | None) -> date | None:
    return date.fromisoformat(value) if value else None


def _request(method: str, url: str, token: str, form: dict[str, str] | None = None) -> dict:
    data = urlencode(form).encode() if form else None
    request = Request(url, data=data, method=method, headers={"PRIVATE-TOKEN": token})
    try:
        with urlopen(request, timeout=TIMEOUT_SECONDS) as response:
            return json.load(response)
    except HTTPError as e:
        if e.code == 401:
            raise TokenRejected(
                f"GitLab rejected the token: it was revoked, expired or rotated elsewhere ({url})"
            ) from e
        raise RuntimeError(f"{method} {url} failed with HTTP {e.code}: {e.read().decode()}") from e
