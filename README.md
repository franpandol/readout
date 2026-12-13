# Readout

Readout for Cloudflare is an unofficial macOS menu bar app that shows the state of a Cloudflare account at a glance.

There is no signed download. It is built on your own Mac, with Homebrew or with `make`. The collector is read-only: it never modifies the account. The current version is 0.4.1.

![The popover: Workers AI usage, zones, Workers and Pages](screenshots/popover.png)

![Further down: traffic, billing and storage](screenshots/popover-billing.png)

The screenshots use made-up data.

## Setup

Requires macOS 14 or later and Xcode 16 (Swift 6).

### 1. Create a read-only API token

In the Cloudflare dashboard, open **My Profile → API Tokens** and create an **account-owned** token. Grant only these **Read** permissions:

- Account Settings
- Workers Scripts
- Pages
- Cloudflare Tunnel
- Workers R2 Storage
- D1
- Workers KV Storage
- Account Analytics
- Billing
- Zone
- Analytics

The client sends GET requests and GraphQL queries. It refuses GraphQL mutations before they are sent. It does not call the billing profile endpoint, which returns a name, address, and email.

### 2. Store the token

The token lives in a plaintext file, not the Keychain. `cfsync` refuses to read that file unless it is private to your user (no group or world permissions). Environment variables override the file. The token is never written into the launchd plist and never logged.

```sh
mkdir -p ~/.config/cfsync
chmod 700 ~/.config/cfsync
cat > ~/.config/cfsync/.env <<'EOF'
CLOUDFLARE_API_TOKEN=your-token
# Optional. Set this when the token can see more than one account.
# CLOUDFLARE_ACCOUNT_ID=
EOF
chmod 600 ~/.config/cfsync/.env
```

### 3. Install

With Homebrew:

```sh
brew install franpandol/tap/readout
cfsync verify
cfsync agent install
cp -R "$(brew --prefix readout)/Readout.app" /Applications/
open /Applications/Readout.app
```

After `brew upgrade`, copy the app again: remove `/Applications/Readout.app`, then repeat the `cp` line. Before uninstalling, run `cfsync agent uninstall`.

Or from a clone of this repository, which also needs [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`):

```sh
make install-agent   # ~/.local/bin/cfsync, then sync every 5 minutes
make install-app     # menu bar app into /Applications
```

`make install-agent` writes `~/Library/LaunchAgents/com.fpandol.cfsync.plist` and loads it with `launchctl`. It runs at load, every 5 minutes, and once on wake if a run was missed while asleep. Re-run it after upgrading `cfsync`. macOS shows a one-time "Background Items Added" notification; that is expected.

With `make`, put `~/.local/bin` on your `PATH` to run `cfsync` by name. Check the token with `cfsync verify`, the latest sync with `cfsync status`, and the agent with `cfsync agent status`. Failed runs append to `~/Library/Logs/cfsync.log` (stderr only). Other logs go to the unified log under `com.fpandol.readout` (`make logs`, `make logs-recent`, or Console.app). Account and zone ids are redacted.

`make install-app` copies an ad-hoc signed build into `/Applications` and launches it. Gatekeeper on another Mac blocks that build until it is signed with a Developer ID and notarized.

## Architecture

```
Cloudflare API ──► cfsync (launchd) ──► SQLite DB ◄── menu bar app (read-only)
```

- **`cfsync`** (Swift CLI): read-only collector. Reads the API token from `~/.config/cfsync/.env`.
- **SQLite database** (WAL): `~/Library/Application Support/Readout/cloudflare.sqlite` (override with `CFSYNC_DB`). A database already in `CloudflareStatusBar` is still read.
- **Menu bar app**: reads the database only. No token, no network. The bundle id is `com.fpandol.readout`.

## Development

```sh
make build           # swift build -c release
make test            # swift test
make coverage        # tests plus a coverage report outside the UI and tests
make install-cfsync  # build, install to ~/.local/bin, create/upgrade DB
make install-agent   # install-cfsync + run `cfsync sync` every 5 min via launchd
make uninstall-agent # stop and remove the launchd agent
make install-app     # build the menu bar app into /Applications
make logs            # stream the unified log (cfsync + app)
make logs-recent     # show the last hour of that log
make icon            # regenerate the app icon PNGs
make set-version V=x.y.z  # bump the version (VERSION file is the source of truth)
make clean           # swift package clean
```

`make app` stamps the build number from the git commit count. Settings → General shows that version. CI runs `swift build` and `swift test` on macOS 15.

## Status

- Phase 0-1: collector, SQLite layer, menu bar app. Done.
- Phase 2: Pages, tunnels, R2, D1, KV. Done.
- Phase 3: traffic (24h / 7d / month-to-date, 14-day sparkline), Workers usage, R2 storage and operations, subscriptions, invoices and an *estimated* month-to-date cost. Done.
- Phase 4: macOS notifications for down/degraded tunnels, failed Pages deployments, error-rate spikes, request and spend limits, and stale data; settings window; launch at login. Done.
- Workers AI: neurons used today (UTC) against the free 10,000/day allowance, as a meter at the top of the popover with a reset countdown. Alerts at a configurable percentage (default 80%) and when the limit is reached; the allowance and threshold are editable in Settings → Alerts. A third alert warns early when the current burn rate will use the whole allowance before the reset (only once a quarter of it is used). Synced every 5 minutes. Below the meter: burn rate with a projection ("limit reached in ~2h 10m" or "~5.2K by reset"), the top three models with average latency, requests and tokens, the split by request source and tag, failed requests by error code, and a 14-day neurons-per-day chart with the allowance marked. All of it comes from one GraphQL request.
- Phase 5: launchd agent, unified logging, app icon, and one version shared by `cfsync` and the app. Done. Next: signing and distribution.
- Public source: MIT license, the Readout name, this setup guide, and the trademark notice. Done.

## Notes

- Usage (GraphQL) sections refresh every 15 minutes and billing every 6 hours, even though the agent runs every 5 minutes. `cfsync sync --force` ignores the throttle. A failed section is retried on the next run.
- Cloudflare does not expose the next invoice amount for every account. The app shows a month-to-date *estimate* from list prices (`PriceTable`) and projects the next invoice only when the last two non-zero invoices are a regular monthly pattern.
- R2's bucket list omits non-default jurisdictions (for example EU); the bucket count merges in the buckets seen by storage analytics.
- The API client is read-only: GET requests, plus POST of GraphQL queries to `/graphql` only (mutations are refused before anything is sent).
- The app uses the hardened runtime and an ad-hoc signature. It is not sandboxed, because it reads the database written by `cfsync`.

## Alerts and settings

- Each problem notifies once when it starts and once when it clears (optional). State is persisted, so restarting the app does not re-notify. Alerts are evaluated on every tick, which is how a stopped agent or a revoked token surfaces as a "data is stale" alert.
- The error-rate alert needs a minimum request volume, so a handful of failed requests on a quiet day does not fire it.
- Settings (menu bar text, refresh interval, stale threshold, visible sections, alert thresholds, R2 prices, launch at login) are stored in `UserDefaults` as JSON. The API token is not an app setting.

## License

[MIT](LICENSE).

## Trademark

Cloudflare and the Cloudflare logo are trademarks of Cloudflare, Inc. Readout is an independent tool. It is not affiliated with, endorsed by, or sponsored by Cloudflare.
