# Cloudflare Status Bar

A macOS menu bar app that shows the state of a Cloudflare account at a glance.

## Architecture

```
Cloudflare API ──► cfsync (cron) ──► SQLite DB ◄── menu bar app (read-only)
```

- **`cfsync`** (Swift CLI): read-only collector, run every 5 minutes by a per-user launchd agent. Reads the API
  token from `~/.config/cfsync/.env` (chmod 600).
- **SQLite database** (WAL): `~/Library/Application Support/CloudflareStatusBar/cloudflare.sqlite`
  (override with `CFSYNC_DB`).
- **Menu bar app** : reads the DB only. No token, no network.
- Never modifies anything in your Cloudflare account.

## Development

    make test            # swift test
    make install-cfsync  # build, install to ~/.local/bin, create/upgrade DB
    make install-agent   # install-cfsync + run `cfsync sync` every 5 min via launchd
    make uninstall-agent # stop and remove the launchd agent
    make install-app     # build the menu bar app into /Applications
    make logs            # stream the unified log (cfsync + app)
    make icon            # regenerate the app icon PNGs
    make set-version V=x.y.z  # bump the version (VERSION file is the source of truth)

## Scheduling and logs

- `make install-agent` writes `~/Library/LaunchAgents/com.fpandol.cfsync.plist` and loads it with `launchctl`.
  It runs at load and every 5 minutes, and once on wake if a run was missed while asleep. Re-run it after
  upgrading cfsync. macOS shows a one-time "Background Items Added" notification; that is expected.
- `cfsync agent status` shows whether the agent is loaded and its last exit code.
- Failed runs append to `~/Library/Logs/cfsync.log` (stderr only, so it stays small).
- Everything else goes to the unified log under the subsystem `com.fpandol.cloudflare-status-bar`
  (`make logs`, `make logs-recent`, or Console.app). Account and zone ids are redacted; the token is never logged.

Requires macOS 14+, Xcode 16+ (Swift 6).

## Status

- Phase 0-1: collector, SQLite layer, menu bar app. Done.
- Phase 2: Pages, tunnels, R2, D1, KV. Done.
- Phase 3: traffic (24h / 7d / month-to-date, 14-day sparkline), Workers usage, R2 storage and operations,
  subscriptions, invoices and an *estimated* month-to-date cost. Done.
- Phase 4: macOS notifications for down/degraded tunnels, failed Pages deployments, error-rate spikes,
  request and spend limits, and stale data; settings window; launch at login. Done.
- Workers AI: neurons used today (UTC) against the free 10,000/day allowance, as a meter at the top of the popover
  with a reset countdown. Alerts at a configurable percentage (default 80%) and when the limit is reached; the
  allowance and threshold are editable in Settings → Alerts. A third alert warns early when the current burn rate
  will use the whole allowance before the reset (only once a quarter of it is used). Synced every 5 minutes.
  Below the meter: burn rate with a projection ("limit reached in ~2h 10m" or "~5.2K by reset"), the top three
  models with average latency, requests and tokens, the split by request source and tag, failed requests by error
  code, and a 14-day neurons-per-day chart with the allowance marked. All of it comes from one GraphQL request.
- Phase 5: launchd agent, unified logging, app icon. Done. Next: signing and distribution.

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

## Alerts and settings

- Each problem notifies once when it starts and once when it clears (optional). State is persisted, so
  restarting the app does not re-notify. Alerts are evaluated on every tick, which is how a dead cron job
  or revoked token surfaces as a "data is stale" alert.
- The error-rate alert needs a minimum request volume, so a handful of failed requests on a quiet day does
  not fire it.
- Settings (menu bar text, refresh interval, stale threshold, visible sections, alert thresholds, R2
  prices, launch at login) are stored in `UserDefaults` as JSON. The API token is not an app setting: it
  lives in `~/.config/cfsync/.env`, used only by `cfsync`.
