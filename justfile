app := "build/uv GitLab Auth.app"
id := "io.github.jvacek.uv-gitlab-auth"

# List the recipes
default:
    @just --list

# Run the tests
test:
    swift test

# Build the app bundle into build/
build version="0.0.0":
    scripts/bundle.sh {{ version }}

# Build and open the setup window
run: build
    open "{{ app }}"

# Build and open it, letting this copy install the renewal job though it isn't in Applications
run-anywhere: build
    open "{{ app }}" --args -allowAnyLocation YES

# Build and do one renewal run, as launchd would
renew: build
    "{{ app }}/Contents/MacOS/uv-gitlab-auth" --renew

# Follow the app's log
logs:
    log stream --level debug --predicate 'subsystem == "{{ id }}"'

# Show the app's log from the last day, including background runs
logs-recent period="1d":
    log show --last {{ period }} --info --debug --predicate 'subsystem == "{{ id }}"'

# Copy the icon layers exported from design/logo.af into AppIcon.icon
icons:
    python3 scripts/import-icon-layers.py

# Tag a release from main and push it, which starts the release workflow
[confirm("Tag and push this release? It publishes the app and updates the Homebrew cask.")]
release version:
    #!/usr/bin/env bash
    set -euo pipefail
    [[ "{{ version }}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Version must look like 1.2.3" >&2; exit 1; }
    [[ "$(git branch --show-current)" == main ]] || { echo "Releases only come from main" >&2; exit 1; }
    [[ -z "$(git status --porcelain)" ]] || { echo "The working tree isn't clean" >&2; exit 1; }
    git fetch origin main
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main isn't in sync with origin/main" >&2; exit 1; }
    grep -qx "## {{ version }}" CHANGELOG.md || { echo "CHANGELOG.md has no '## {{ version }}' section" >&2; exit 1; }
    git tag -m "v{{ version }}" "v{{ version }}"
    git push origin "v{{ version }}"

# Remove build output
clean:
    rm -rf build dist .build
