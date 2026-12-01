# uv-gitlab-auth

Keep [uv](https://docs.astral.sh/uv/) logged in to a private GitLab package registry, without ever
renewing a token by hand.

GitLab personal access tokens always expire, at most a year after you create them. When yours
does, `uv sync` starts failing with a 401 and you go through the setup again. This tool stores
your token in the macOS keychain through uv's own credential store, and a small launch agent
renews it with GitLab's [self-rotation API](https://docs.gitlab.com/api/personal_access_tokens/#rotate-a-personal-access-token)
before it runs out. The token stays personal: it expires, it shows up in your GitLab settings, and
blocking your account revokes it.

macOS only.

## macOS app (preview)

[`app/`](app) holds a macOS app that does the same job with a setup window instead of a
terminal. It finds the registry from your token, renews in the background as a login item,
sends notifications under its own name, and updates itself with Sparkle. It will replace the
command-line tool once it's released:

```shell
brew install --cask jvacek/tap/uv-gitlab-auth
```

The app isn't signed with an Apple Developer ID yet.

## Setup

1. Install the tool:

   ```shell
   uv tool install git+https://github.com/jvacek/uv-gitlab-auth
   ```

2. Log in with your registry's simple index URL:

   ```shell
   uv-gitlab-auth login https://gitlab.com/api/v4/groups/<group-id>/-/packages/pypi/simple
   ```

   It opens GitLab's new token page with the name and the `read_api` and `self_rotate` scopes
   filled in, then asks you to paste the token. (GitLab only lets admins create these tokens
   through the API, so this one click stays manual.) Any expiry date works: if it's less than
   60 days away, the first run swaps the token for one that lasts 180 days.

That's it. Projects keep their index URL as it is, without credentials:

```toml
[[tool.uv.index]]
name = "gitlab"
url = "https://gitlab.com/api/v4/groups/<group-id>/-/packages/pypi/simple"
authenticate = "always"
```

## What login changes

- **The token** goes into the macOS keychain through `uv auth login`.
- **`~/.config/uv/uv.toml`** gets two settings:

  ```toml
  preview-features = ["native-auth"]

  [[index]]
  name = "uv-gitlab-auth"
  url = "https://__token__@gitlab.com/api/v4/groups/<group-id>/-/packages/pypi/simple"
  explicit = true
  ```

  The first makes uv use the keychain instead of its plaintext credentials file. The second is
  there because uv looks up keychain entries by username and URL, and a project's index URL has
  no username. This entry gives uv the username for that URL in every project. Because it's
  `explicit`, uv never searches it for packages, so projects that don't use the registry are
  unaffected.
- **A launch agent** in `~/Library/LaunchAgents` renews the token.

## How renewal works

The launch agent runs `uv-gitlab-auth rotate` every day at 10:00 and at every login. Each run
checks the token's expiry date. When 60 days or fewer are left, it rotates the token to a new one
that is valid for 180 days and saves that to the keychain. Every other run does nothing. A Mac can
stay off for about four months before the token runs out.

If a renewal fails, you get a notification. Offline runs fail quietly and try again the next day.

```shell
uv-gitlab-auth status        # the token, its expiry and whether renewal is scheduled
uv-gitlab-auth rotate --force
uv-gitlab-auth uninstall     # stop renewing; the token stays in the keychain
```

The log is at `~/Library/Logs/uv-gitlab-auth.log`.

## Things to know

- **Use one token per machine.** Rotation revokes the old token, and GitLab revokes every token in
  the chain when an old one is used again. Two machines sharing a token would lock each other out.
- **The new token is saved straight away.** GitLab revokes the old token the moment it rotates, so
  if the keychain write fails, the new token goes to `~/.config/uv-gitlab-auth/unsaved-token`
  (readable only by you). `status` tells you how to load it.
- **Other tools can read the token from the keychain** instead of an environment variable, for
  example to pass it to a Docker build as a secret:

  ```shell
  UV_PREVIEW_FEATURES=native-auth uv auth token --username __token__ <index-url>
  ```

- uv's keychain store is a preview feature. If macOS asks whether uv may use the keychain after
  you update uv, choose "Always Allow".

## Development

```shell
uv run pytest
uv run ruff check . && uv run ruff format .
```
