# Changelog

## 0.7.0

4th December 2026

### Changed

- While saving, renewing or testing, the window says what it's doing next to the spinner, such as "Creating a token…" or "Updating uv.toml…"
- Test uv asks the registry alone and never builds a package, so other indexes in uv.toml can't answer for it or run code
- The renewal job removes itself once the app is deleted
- A token with more scopes than uv needs gets a warning
- Bug reports leave out anything that looks like a token
- Updates are checked before they're unpacked, and the update feed is signed
- A self-hosted server is checked once you press Return or leave the field, so a token never goes to a half-typed address
- A token written in plain text in uv.toml's entry for the registry is taken out, after showing the change
- Release builds no longer look for libraries in the build machine's toolchain folders

### Fixed

- The window no longer freezes while uv edits uv.toml or saves the token, since uv now runs off the main thread
- When saving fails after signing in, the token GitLab just created and the sign-in are revoked instead of staying valid
- The daily renewal no longer quits between renewing the token and saving it, and a uv that hangs is stopped after two minutes
- Setting up while the daily renewal runs no longer lets the renewal save over the new token

## 0.6.1

3rd December 2026

### Fixed

- With a uv older than 0.11.22, which can't read `preview-features` from uv.toml, the app now says to update uv instead of showing uv's parse error
- A long error no longer pushes the form and buttons out of the window. It scrolls in its own space above the buttons

## 0.6.0

3rd December 2026

### Added

- Link to the GitHub page in the About window
- Report Bug… under unexpected errors, which opens a new GitHub issue filled in with the error and the app, macOS and uv versions

### Changed

- When GitLab can't be reached, the window says so and offers Try again, instead of asking for a new token

### Fixed

- Updating a uv.toml entry for the registry that has no `name` now adds one, since uv requires a name on an explicit index. A uv.toml broken this way by an earlier version is offered the same fix
- uv.toml edits handle the rest of TOML: inline `index = [...]` lists, `preview = false`, other preview features already listed, `[[ index ]]` with spaces, quotes and comments in values, and a host in capitals. Comments, quote style and Windows line endings are kept
- Switching to another registry updates the app's uv.toml entry instead of adding a second one
- uv checks every uv.toml change before it's written, so the app never leaves a file uv refuses
- A uv.toml that can't be read as text is left alone instead of being replaced
- Homebrew deprecation warnings for the cask's `depends_on macos` and `postflight`

## 0.5.2

3rd December 2026

### Added

- Link to all release notes in the update window, and a Version History button when no update is found

## 0.5.1

3rd December 2026

### Changed

- The Registry row stays in place while the registry is being checked, instead of being replaced by a separate Checking row

## 0.5.0

2nd December 2026

### Added

- Support for fine-grained tokens
- OAuth sign-in for GitLab.com, which creates the token on the fly
- Info button listing the scopes a self-hosted token needs

### Changed

- Clearer wording on the save button

## 0.4.1

2nd December 2026

- Switching registry after Renew now no longer fails with "GitLab rejected the token"
- If the connection drops while the token is being renewed, you get a notification right away instead of a day later
- The warning about renewal not running shows the date in your time zone

## 0.4.0

2nd December 2026

- Renewal now runs as a launch agent instead of a Login Item, which stopped starting after app updates. Open the app once after updating to switch over.
- Renewal only runs from a copy of the app in Applications
- A new one-page window that shows whether uv is signed in, offers the fix when it isn't, and gives the lines for pyproject.toml
- Changing the registry no longer needs a new token
- A saved token is never sent to a different server
- Checks for updates weekly instead of daily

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
