# Changelog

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
