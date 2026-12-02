# uv-gitlab-auth

Keep [uv](https://docs.astral.sh/uv/) logged in to a private GitLab package registry, without ever
renewing a token by hand.

GitLab personal access tokens always expire, at most a year after you create them. When yours
does, `uv sync` starts failing with a 401 and you go through the setup again. This macOS app
stores your token in the keychain through uv's own credential store, and renews it in the
background with GitLab's [self-rotation API](https://docs.gitlab.com/api/personal_access_tokens/#rotate-a-personal-access-token)
before it runs out. The token stays personal: it expires, it shows up in your GitLab settings, and
blocking your account revokes it.

macOS only.

## Setup

1. Install the app:

   ```shell
   brew install --cask jvacek/tap/uv-gitlab-auth
   ```

   It isn't signed with an Apple Developer ID yet. The cask removes the quarantine flag so it
   still opens.

2. Open **uv GitLab Auth**, enter your GitLab server and click **Create…** next to the token field.
   GitLab opens with the name, a description naming this Mac, and the `read_api` and `self_rotate`
   scopes filled in. (GitLab only lets admins create these tokens through the API, so this one
   click stays manual.) Any expiry date works: if it's less than 60 days away, the first run swaps the token for one that lasts
   180 days.

3. Paste the token, pick the registry from the ones it can read, and click **Save**.

That's it. Projects keep their index URL as it is, without credentials:

```toml
[[tool.uv.index]]
name = "gitlab"
url = "https://gitlab.com/api/v4/groups/<group-id>/-/packages/pypi/simple"
authenticate = "always"
```

## What Save changes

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
  unaffected. If your uv.toml already lists the registry, the window shows the lines it
  would change before touching them.
- **A launch agent**, `~/Library/LaunchAgents/io.github.jvacek.uv-gitlab-auth.renewal.plist`,
  renews the token. It shows up in System Settings › Login Items, where you can turn it off.
  It's a plain launch agent and not one registered through the app, because macOS pins those to
  the app's exact code signature when the app has no Apple Team ID, and then refuses to start
  them after an update. Opening the app rewrites the file if the app has moved.

## How renewal works

The app runs in the background every day at 10:00 and at every login. Each run checks the
token's expiry date. When 60 days or fewer are left, it rotates the token to a new one that is
valid for 180 days and saves that to the keychain. Every other run does nothing. A Mac can stay
off for about four months before the token runs out. The same run installs app updates through
Sparkle.

If a renewal fails, you get a notification. Offline runs fail quietly and try again the next day.
The app's window shows when it last checked and has a **Renew now** button.

## Things to know

- **Use one token per machine.** Rotation revokes the old token, and GitLab revokes every token in
  the chain when an old one is used again. Two machines sharing a token would lock each other out.
- **The new token is saved straight away.** GitLab revokes the old token the moment it rotates, so
  if the keychain write fails, the new token goes to
  `~/Library/Application Support/uv-gitlab-auth/unsaved-token` (readable only by you).
- **Other tools can read the token from the keychain** instead of an environment variable, for
  example to pass it to a Docker build as a secret:

  ```shell
  UV_PREVIEW_FEATURES=native-auth uv auth token --username __token__ <index-url>
  ```

- uv's keychain store is a preview feature. If macOS asks whether uv may use the keychain after
  you update uv, choose "Always Allow".

## Development

```shell
swift test
scripts/bundle.sh 0.0.0   # builds "build/uv GitLab Auth.app"
```

Releases come from `v*` tags on main. Each one needs a matching section in
[`CHANGELOG.md`](CHANGELOG.md).
