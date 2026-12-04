# uv GitLab Auth

A macOS app that keeps [uv](https://docs.astral.sh/uv/) signed in to a private GitLab package
registry, so you never renew a token by hand.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/readme/app-dark.png">
  <source media="(prefers-color-scheme: light)" srcset=".github/readme/app-light.png">
  <img src=".github/readme/app-light.png" alt="Screenshot of uv GitLab Auth" width="420">
</picture>

## Why?

GitLab personal access tokens expire within a year. When yours does, `uv sync` fails with a 401
and you set everything up again. This app keeps the token in the macOS keychain and replaces it
before it runs out, using GitLab's
[self-rotation API](https://docs.gitlab.com/api/personal_access_tokens/#rotate-a-personal-access-token).
The token stays personal: it shows up in your GitLab settings and blocking your account revokes it.

## Getting started

```shell
brew install --cask jvacek/tap/uv-gitlab-auth
```

Open the app and pick where your registry lives:

- **GitLab.com**: click **Sign in…** and approve in the browser. The app creates a fine-grained
  token for uv that can only read packages, list your groups and renew itself, then drops the
  sign-in. If you can see more than one registry, pick one and click **Set up uv**.
- **Self-hosted**: enter your server and click **Create…** to make a token with the right scopes, then
  paste it, pick a registry and click **Set up uv**.

That gives uv the token, but a project only uses the registry once its `pyproject.toml` lists it,
without credentials:

```toml
[[tool.uv.index]]
name = "gitlab"
url = "https://gitlab.com/api/v4/groups/<group-id>/-/packages/pypi/simple"
authenticate = "always"
```

Every day and at login, a background job checks the token. With 60 days or fewer left, it rotates
it to one valid for 180 days. If that fails, you get a notification.

## Good to know

- **Use one token per Mac.** Rotation revokes the old token, so machines sharing one lock each
  other out.
- Setting up turns on uv's `native-auth` preview and adds an `explicit` index entry to
  `~/.config/uv/uv.toml`, so uv finds the keychain entry from any project. If the file already
  lists the registry, the app shows the diff first. It edits only those lines, keeps comments and
  formatting, and has uv check the result before writing it.
- Renewal only runs from a copy in `/Applications` or `~/Applications`. You can turn it off in
  System Settings › Login Items.
- Other tools can read the token too, for example for a Docker build secret:
  `UV_PREVIEW_FEATURES=native-auth uv auth token --username __token__ <index-url>`

## Security

- **Storage:** the token lives only in the macOS keychain. It never lands in uv.toml, preferences,
  logs, the clipboard or a command line.
- **Scope:** created tokens can only read packages, list your groups and rotate themselves, and live
  180 days at most. Pasted tokens with more access get a warning.
- **Sign-in:** OAuth with PKCE in a macOS browser sheet, so the app never sees your password.
  Temporary and replaced tokens are revoked.
- **Network:** https only and no analytics. The app talks only to your GitLab server, and to
  GitHub for updates.
- **Updates and releases:** signed with EdDSA, built by pinned GitHub Actions and approved by hand.

Found a hole? See [SECURITY.md](SECURITY.md) for how to report it privately.

## Development

```shell
just test
just run
```

Releases come from `v*` tags on main, each with a matching section in [CHANGELOG.md](CHANGELOG.md).
