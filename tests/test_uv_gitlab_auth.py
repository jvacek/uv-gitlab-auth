from datetime import date

import pytest

from uv_gitlab_auth import cli, credentials, gitlab

INDEX = "https://gitlab.com/api/v4/groups/123/-/packages/pypi/simple"
TODAY = date(2026, 12, 1)


def token_info(expires_at: date | None) -> gitlab.TokenInfo:
    return gitlab.TokenInfo(
        name="uv-laptop", scopes=frozenset({"read_api", "self_rotate"}), expires_at=expires_at
    )


class TestUrls:
    @pytest.mark.parametrize(
        ("index_url", "expected"),
        [
            (INDEX, "https://gitlab.com/api/v4"),
            (f"https://__token__@{INDEX.removeprefix('https://')}", "https://gitlab.com/api/v4"),
            (
                "https://git.example.com:8443/gitlab/api/v4/projects/7/packages/pypi/simple",
                "https://git.example.com:8443/gitlab/api/v4",
            ),
        ],
    )
    def test_api_url(self, index_url: str, expected: str) -> None:
        assert gitlab.api_url(index_url) == expected

    def test_api_url_rejects_other_registries(self) -> None:
        with pytest.raises(ValueError, match="not a GitLab package registry"):
            gitlab.api_url("https://pypi.org/simple")

    def test_without_userinfo(self) -> None:
        assert (
            gitlab.without_userinfo("https://user:pw@gitlab.com/a?b=1")
            == "https://gitlab.com/a?b=1"
        )


class TestScopes:
    @pytest.mark.parametrize(
        ("scopes", "missing"),
        [
            ({"read_api", "self_rotate"}, []),
            ({"api"}, []),
            ({"read_api"}, ["self_rotate"]),
            ({"self_rotate", "read_repository"}, ["read_api"]),
        ],
    )
    def test_missing_scopes(self, scopes: set[str], missing: list[str]) -> None:
        info = gitlab.TokenInfo(name="t", scopes=frozenset(scopes), expires_at=None)
        assert gitlab.missing_scopes(info) == missing


class TestNeedsRotation:
    @pytest.mark.parametrize(
        ("expires_at", "expected"),
        [
            (date(2027, 6, 1), False),
            (date(2027, 1, 31), False),
            (date(2027, 1, 30), True),
            (date(2026, 12, 2), True),
            (None, False),
        ],
    )
    def test_rotates_within_60_days_of_expiry(
        self, expires_at: date | None, expected: bool
    ) -> None:
        assert cli.needs_rotation(token_info(expires_at), TODAY) is expected


class TestRotate:
    @pytest.fixture
    def config(self, tmp_path, monkeypatch) -> cli.Config:
        monkeypatch.setattr(cli, "CONFIG_DIR", tmp_path)
        monkeypatch.setattr(cli, "RESCUE_PATH", tmp_path / "unsaved-token")
        monkeypatch.setattr(credentials, "read_token", lambda uv, url: "old-token")
        return cli.Config(index_url=INDEX, uv="/bin/uv")

    def test_skips_a_token_with_time_left(self, config, monkeypatch) -> None:
        monkeypatch.setattr(gitlab, "token_info", lambda api, t: token_info(date(2027, 6, 1)))
        monkeypatch.setattr(gitlab, "rotate", pytest.fail)

        cli.rotate(config, TODAY)

    def test_stores_the_new_token(self, config, monkeypatch) -> None:
        stored = []
        monkeypatch.setattr(gitlab, "token_info", lambda api, t: token_info(date(2027, 1, 1)))
        monkeypatch.setattr(
            gitlab, "rotate", lambda api, t, exp: gitlab.RotatedToken("new-token", exp)
        )
        monkeypatch.setattr(credentials, "store_token", lambda uv, url, t: stored.append(t))

        cli.rotate(config, TODAY)

        assert stored == ["new-token"]

    def test_force_rotates_a_token_with_time_left(self, config, monkeypatch) -> None:
        expiries = []
        monkeypatch.setattr(gitlab, "token_info", lambda api, t: token_info(date(2027, 6, 1)))
        monkeypatch.setattr(
            gitlab,
            "rotate",
            lambda api, t, exp: expiries.append(exp) or gitlab.RotatedToken("n", exp),
        )
        monkeypatch.setattr(credentials, "store_token", lambda uv, url, t: None)

        cli.rotate(config, TODAY, force=True)

        assert expiries == [date(2027, 5, 30)]

    def test_keeps_the_new_token_when_the_keychain_fails(self, config, monkeypatch) -> None:
        def broken_store(uv, url, token):
            raise RuntimeError("uv auth login failed: keychain locked")

        monkeypatch.setattr(gitlab, "token_info", lambda api, t: token_info(date(2027, 1, 1)))
        monkeypatch.setattr(
            gitlab, "rotate", lambda api, t, exp: gitlab.RotatedToken("new-token", exp)
        )
        monkeypatch.setattr(credentials, "store_token", broken_store)

        with pytest.raises(RuntimeError, match="keychain locked"):
            cli.rotate(config, TODAY)

        assert cli.RESCUE_PATH.read_text() == "new-token"
        assert cli.RESCUE_PATH.stat().st_mode & 0o777 == 0o600


ENTRY = (
    '[[index]]\nname = "uv-gitlab-auth"\n'
    f'url = "https://__token__@{INDEX.removeprefix("https://")}"\nexplicit = true\n'
)
NATIVE_AUTH = 'preview-features = ["native-auth"]\n'


class TestConfigureUv:
    def test_creates_the_file(self, tmp_path) -> None:
        path = tmp_path / "uv" / "uv.toml"

        assert len(credentials.configure_uv(path, INDEX)) == 2
        assert path.read_text() == f"{NATIVE_AUTH}\n{ENTRY}"

    def test_keeps_existing_settings(self, tmp_path) -> None:
        path = tmp_path / "uv.toml"
        path.write_text('[[index]]\nname = "other"\nurl = "https://example.com/simple"\n')

        credentials.configure_uv(path, INDEX)

        assert path.read_text() == (
            f'{NATIVE_AUTH}[[index]]\nname = "other"\nurl = "https://example.com/simple"\n\n{ENTRY}'
        )

    @pytest.mark.parametrize("enabled", [NATIVE_AUTH, "preview = true\n"])
    def test_leaves_a_configured_file_alone(self, tmp_path, enabled: str) -> None:
        path = tmp_path / "uv.toml"
        path.write_text(f"{enabled}\n{ENTRY}")

        assert credentials.configure_uv(path, INDEX) == []
        assert path.read_text() == f"{enabled}\n{ENTRY}"

    def test_asks_before_editing_other_preview_features(self, tmp_path) -> None:
        path = tmp_path / "uv.toml"
        path.write_text('preview-features = ["json-output"]\n')

        with pytest.raises(RuntimeError, match='Add "native-auth"'):
            credentials.configure_uv(path, INDEX)

    def test_asks_before_replacing_an_index_for_the_same_url(self, tmp_path) -> None:
        path = tmp_path / "uv.toml"
        original = (
            f'{NATIVE_AUTH}[[index]]\nname = "gitlab"\nurl = "https://__token__@{INDEX[8:]}"\n'
        )
        path.write_text(original)

        with pytest.raises(RuntimeError, match="already has an index"):
            credentials.configure_uv(path, INDEX)
        assert path.read_text() == original
