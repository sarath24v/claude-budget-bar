# Claude Budget Bar

A small macOS menu bar app that turns your monthly Claude spend limit into a **daily budget you can see at a glance**.

Unused days roll forward, so the number answers one question: *how much can I spend today?*

![Card](docs/card-light.png)

In the menu bar it shows a colored dot and the amount left, for example `● $182 left`. The dot slides from green to amber to red as your available amount shrinks, and turns red with `!` when you are over budget.

![Menu bar](docs/menubar.png)

## Prerequisites

| Need | Details |
|---|---|
| macOS | 13 Ventura or later, Apple silicon or Intel |
| Claude Code | Installed and **signed in on this Mac**. The app reuses its login, so there is nothing else to sign in to. |
| A spend limit | Your Claude account must have a monthly spend limit (for example a Team or Enterprise seat with a cap). Without one the app shows "No spend limit on this account". |
| Network | Access to `api.anthropic.com` |

You do not need Xcode, Homebrew, `jq`, Python or any API key to run the app.

## Install

1. Download `ClaudeBudgetBar-<version>.zip` from the repository's **Releases** page (or from the **Actions** run's artifacts).
2. Unzip it and drag **ClaudeBudgetBar.app** into **Applications**. Move it there before opening it, because running it from Downloads can break Launch at login.
3. **Open it, and allow it in macOS.** The app is not notarized by Apple, so macOS blocks the first launch with a warning that it can't verify the app. This is expected.
   1. Click **Done** on the warning. Do **not** click "Move to Trash".
   2. Open **System Settings → Privacy & Security** and scroll to the **Security** section.
   3. Find the message *"ClaudeBudgetBar" was blocked to protect your Mac* and click **Open Anyway**.
   4. Enter your Mac password, then click **Open Anyway** again in the dialog that follows.

   The Open Anyway button appears for about an hour after a blocked attempt. If it isn't there, open the app once more to trigger the warning, then check again.

   Prefer Terminal? This does the same thing: `xattr -dr com.apple.quarantine /Applications/ClaudeBudgetBar.app`
4. macOS asks whether `ClaudeBudgetBar` may use the Keychain item **"Claude Code-credentials"**. Choose **Always Allow**. This is how the app reads your Claude Code login.
5. The menu bar item appears after a few seconds. Click it for the card. To start it automatically, open **Settings → Launch at login**.

To check your download, run `shasum -a 256 -c ClaudeBudgetBar-<version>.zip.sha256` next to the `.sha256` file from the same release.

## How to read the card

- **Available today** is the headline number: what you can spend today.
- It is built from two parts, shown in the box:
  - **Today's budget**: one day's share of the month, for example $500 ÷ 23 weekdays = $21.74.
  - **Left from earlier days**: unused budget from previous days rolls forward. Overspending shows as **Overspent earlier** and reduces what is available.
- **Available today = today's budget + what's left from earlier days.**
- The bar shows spent (dark) against the allowance earned so far (light green, ending at the marker).
- The status line says how many days of budget are banked, or how long it takes to recover if you are over.
- **This month** shows total spent against your limit and the reset date.
- The ⓘ button explains the idea with a $200 / 20-day example.

![Over budget](docs/card-over.png)

## Settings (gear icon, or the pencil under the card)

| Setting | Options |
|---|---|
| Monthly budget | **Auto** uses your limit from Claude. **Custom** uses your own number, for example a stricter $400. Claude's real limit is not changed. |
| Days that earn budget | **Weekdays only** (default) or **Every day** (weekends and holidays earn a share too). |
| Daily base | **Even split**: budget ÷ days in the month. **Custom days**: budget ÷ N, accruing until day N. **Fixed $/day**: you set the daily amount, capped at the monthly budget. |
| Launch at login | Starts the app when you log in. |

Settings are stored locally and survive restarts. If Claude raises your limit mid-month, Auto recalculates the whole month at the new limit.

## Privacy and security

- The app reads your Claude Code access token from the macOS Keychain each time it refreshes and sends it **only to `api.anthropic.com`**, to read your spend and limit.
- The token is never written to disk or logged. The only file the app saves is your last spend total, in `~/Library/Application Support/ClaudeBudgetBar/last.json`.
- No analytics, no other servers.
- It refreshes every 15 minutes, when you open the card and when the Mac wakes.
- The code is open so you can see exactly what it does with your token. See [SECURITY.md](SECURITY.md) for how credentials are handled and how to report a vulnerability privately.

## Limitations

- It uses an **undocumented Claude endpoint** (`/api/oauth/usage`). It can change or stop working without notice. The card then shows the last value marked "Stale".
- It only knows the month's running total, not a per-day history, so it does not show how much you spent today. It shows how much you can still spend.
- Spend from any device or product on your account is included, because the total comes from Claude.

## Disclaimer

This is an unofficial tool and is not affiliated with Anthropic. It reuses your Claude Code login to read your own usage. Check your organization's policy and Anthropic's terms before using or sharing it, especially on a company-managed account.

## Troubleshooting

- **macOS says the app will damage your computer, or offers to move it to Trash:** this is the warning for apps that are not notarized. Follow step 3 under Install.
- **Launch at login won't turn on:** make sure the app is in Applications, then try again.
- **"No spend limit on this account":** your Claude account has no monthly spend limit, so there is nothing to track.
- **The card shows "Stale":** the last refresh failed. Check that Claude Code is signed in, then click Refresh.

## Uninstall

1. Turn off **Settings → Launch at login**, then quit from the card.
2. Delete `/Applications/ClaudeBudgetBar.app`.
3. Remove saved data:
   ```
   rm -rf ~/Library/Application\ Support/ClaudeBudgetBar
   defaults delete com.claudebudgetbar.app
   ```

## Build from source

Requires the Xcode command line tools (`xcode-select --install`).

```
./scripts/build.sh      # universal app + dist/ClaudeBudgetBar-<version>.zip, runs the self-tests
./scripts/dev.sh run    # build for this Mac and launch
./scripts/dev.sh test   # run the maths checks only
```

`scripts/dev.sh snapshot` renders the card with test numbers to `build/`, for example `./scripts/dev.sh snapshot 400 500` for an over-budget view.

Pushing a tag such as `v1.0.0` makes GitHub Actions build the zip and attach it to a Release.

## License

MIT, see [LICENSE](LICENSE).
