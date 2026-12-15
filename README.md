# stash-releases
Stash. — The visual library for Mac (Official Releases &amp; Beta Feedback)

## Install (macOS, Apple Silicon)

```bash
curl -fsSL https://raw.githubusercontent.com/stashlab-app/stash-releases/main/install.sh | bash
```

The installer downloads the latest release, checks its SHA-256 against the checksum GitHub records for that file, and stops if they don't match. It quits Stash. if it's open, waits for it to close, then swaps the new version in. If anything fails along the way, your current version is kept.
