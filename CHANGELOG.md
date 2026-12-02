# Changelog

## Unreleased

- Background renewal is now a plain launch agent in ~/Library/LaunchAgents. The Login Items agent it replaces stopped starting after every app update, because the app has no Apple Team ID. Open the app once after updating to switch over.
- The app checks for updates once a week instead of every day
- A new window layout
  - One page for setting up and for changing things later: server, token and registry, with the registry list appearing once the token checks out
  - Once set up, the top of the window says whether uv is signed in and, when something is wrong, offers the button that fixes it. It also says renewal keeps running after you quit the app.
  - The lines to add to a project's pyproject.toml, with a Copy button
  - Changing the registry no longer needs a new token
  - The window notices when macOS won't start the renewal, or hasn't for two days, and can restart it

## 0.3.0

2nd December 2026

- Setup window
  - New Test uv button: asks uv for a package from your registry the way a project would, and tells you if uv can't log in
  - Background renewal shows whether macOS actually loaded it, not just whether it's allowed in Login Items, and checks again when you come back from System Settings
  - Save no longer says renewal is running when it isn't
- The Python CLI is gone, and the app no longer moves settings over from it. If you still use the CLI, set the app up from scratch.

## 0.2.0

1st December 2026

- Only https GitLab addresses are accepted now, so the token never travels unencrypted. If you set up an http address, run the setup again with the https one.
- Renewal
  - Two renewals can no longer run at the same time, which could get GitLab to revoke the token
  - A renewed token is kept even when GitLab's reply is missing its expiry date
  - Says so when a renewed token couldn't be saved anywhere
- Setup window
  - Shows the registry you picked right after the first Save
  - A self-hosted GitLab keeps its port and path in the Server field
  - Picking another registry no longer leaves Save greyed out
  - Says when the saved registry address is the problem, instead of saying uv isn't installed
- uv settings
  - A uv.toml that is a symlink, as with stow or chezmoi, stays a symlink
  - Works with uv.toml files that have Windows line endings
  - Finds your registry entry when its address ends in a slash
- Other
  - Nothing GitLab sends back is kept on disk, and redirects aren't followed, since they would carry the token along
  - Long GitLab error pages are cut short

## 0.1.1

1st December 2026

- App icon

## 0.1.0

1st December 2026

- First release
