# Cloudflare Status Bar

A macOS menu bar app that shows the state of a Cloudflare account at a glance.

## Architecture

```
Cloudflare API ──► cfsync (cron) ──► SQLite DB ◄── menu bar app (read-only)
```

- **`cfsync`** (Swift CLI): read-only collector. Run from cron. Reads the API token from `~/.config/cfsync/.env` (chmod 600).
- **SQLite database** (WAL): `~/Library/Application Support/CloudflareStatusBar/cloudflare.sqlite`
  (override with `CFSYNC_DB`).
- **Menu bar app** : reads the DB only. No token, no network.
- Never modifies anything in your Cloudflare account.

## Development

    make test            # swift test
    make install-cfsync  # build, copy to ~/.local/bin, create/upgrade DB

Requires macOS 14+, Xcode 16+ (Swift 6).

## Status

- Phase 0-1: collector, SQLite layer, menu bar app. Done.
- Phase 2: Pages, tunnels, R2, D1, KV. Done.
- Phase 3: traffic (24h / 7d / month-to-date, 14-day sparkline), Workers usage, R2 storage and operations,
  subscriptions, invoices and an *estimated* month-to-date cost. Done.
- Next: Phase 4 (alerts, notifications, settings window, launch at login).

## Notes

- Usage (GraphQL) sections refresh every 15 minutes and billing every 6 hours, even though cron runs every
  5 minutes. `cfsync sync --force` ignores the throttle. A failed section is retried on the next run.
- Cloudflare does not expose the next invoice amount for every account. The app shows a month-to-date
  *estimate* from list prices (`PriceTable`) and projects the next invoice only when the last two non-zero
  invoices are a regular monthly pattern.
- R2's bucket list omits non-default jurisdictions (for example EU); the bucket count merges in the buckets
  seen by storage analytics.
- The API client is read-only: GET requests, plus POST of GraphQL queries to `/graphql` only (mutations are
  refused before anything is sent).
