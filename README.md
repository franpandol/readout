# Cloudflare Status Bar

A macOS menu bar app that shows the state of a Cloudflare account at a glance.

## Architecture

```
Cloudflare API ──► cfsync (cron) ──► SQLite DB ◄── menu bar app (read-only)
```

- **`cfsync`** (Swift CLI): read-only collector. Run from cron. Holds the API token (Keychain).
- **SQLite database** (WAL): `~/Library/Application Support/CloudflareStatusBar/cloudflare.sqlite`
  (override with `CFSYNC_DB`).
- **Menu bar app** (not yet built): reads the DB only. No token, no network.
- Never modifies anything in your Cloudflare account.

## Development

    make test            # swift test
    make install-cfsync  # build, copy to ~/.local/bin, create/upgrade DB
    make cron-line       # print the crontab entry

Requires macOS 14+, Xcode 16+ (Swift 6).

## Status

Phase 0 (scaffold, SQLite layer, migrations): done.
Next: Phase 1 — token storage, API client, account/zones/workers sync, menu bar app.
