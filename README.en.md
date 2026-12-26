<p align="center"><img src="docs/images/icon.png" width="88" alt=""></p>

# Surge Quota

[简体中文](README.md) · [Install](#install) · [Quick start](#quick-start) · [FAQ](#faq) · [Changelog](CHANGELOG.md#english) · [Releases and feedback](#releases-and-feedback)

See how much data each Surge plan has left in your Mac’s menu bar. Click for a side-by-side comparison of your **remaining data** and the **time left before each reset**.

![Three menu bar styles and the detail panel. North has 80% left, Lake 28% and Pine 60%.](docs/images/overview-en.png)

Lake has 28% of its data left with 35% of its billing cycle to go. Its orange bar falls short of the vertical time marker, so usage is ahead of pace. The screenshots show fictional plans in version 1.0.0.

- See up to three plans in the menu bar and all of them in the panel. Each has its own allowance, unit, reset day, time and time zone.
- Import several plans from the active profile, paste a subscription link or add a plan manually. Adjust usage with either the amount used or the balance.
- Readings refresh more often during heavy transfers. Optional alerts cover low balance, high usage and exhausted allowances.

Surge Quota is an independent open-source project unaffiliated with Surge. Install and run Surge Mac separately.

## Install

The app targets **Apple silicon** and **macOS 14 or later**. It uses the command-line tool bundled with Surge Mac. Version 1.0.0 was tried on macOS 27.3.1 with Surge Mac 6.13.1. Other combinations remain unverified.

1. In the repository’s **Releases**, look for the app archive ending in `-arm64.zip` and its matching `.zip.sha256` file. If no app archive is available, [build from source](#build-from-source). The automatic `Source code (zip)` archive contains source files only.
2. Save both files in one folder. Open Terminal in that folder and verify the checksum. Replace the example filename with the one you downloaded. Expect `OK`. Stop if verification fails.

   ```sh
   shasum -a 256 -c SurgeQuota-1.0.0-3-arm64.zip.sha256
   ```

3. Unzip the app, drag `Surge Quota.app` to Applications and open it. Settings opens on first launch. After that, use the menu bar at the top of the screen. The app has no persistent Dock icon.

The current packaging script uses an **ad-hoc signature without Apple notarization**. A matching checksum verifies file contents but cannot establish the publisher’s identity. If macOS blocks the app, keep your security settings in place and consult [Apple’s guidance](https://support.apple.com/en-us/102445) or build from source.

## Quick start

1. In **Settings → Plans**, choose **Import from Surge**. The app scans the active profile and combines groups that share a subscription source. Review the plan names and proxy counts, then deselect any plans you want to skip.
2. Choose **Fetch Allowance & Usage** or enter values yourself. Only an explicit fetch contacts the selected HTTPS subscriptions. Check the allowance and unit, then pick each monthly reset day. The defaults are GiB and midnight in your local time zone.
3. Click **Import Selected**. Leave usage blank if you don’t know it yet. The menu bar shows `—` until you set a starting value. Enter `0` only if you know you have used no data this cycle.
4. Open the menu bar panel and click **Adjust**. Enter the provider’s reading for data used or remaining. Surge must be available so the app can establish a baseline when you save.

<details>
<summary>See a three-plan import</summary>

![Import preview with proxy counts, allowances, usage, units and reset days for three fictional plans.](docs/images/import-en.png)

</details>

If no independent sources appear, try **Paste Link → Read Subscription**. When only names match, check each listed proxy before confirming. Different providers can reuse names. If you’re unsure, cancel and choose **Add Manually → Matching** to select groups, individual proxies or name prefixes.

Change the menu bar style, alert thresholds and login behavior in **Settings → General**. Alerts and launch at login are off by default.

**Check an existing plan** · Choose **Adjust → More options…**. For a plan bound to one independent subscription in the active profile, review the current host, click **Fetch usage**, check the difference and choose **Apply reading**. Each fetch contacts just that provider. For expired links, ambiguous assignments or different allowances, enter usage manually.

**Local agents** · Choose **Settings → General → Copy executable path**. The built-in [Agent CLI](docs/DEVELOPMENT.md#agent-cli) needs no installation. It can query usage by default. Enabling writes lets other processes running as your macOS user calibrate usage too.

## Usage and privacy

Surge Quota estimates usage for **monthly plans with a 1× traffic rate**. It adds uploads and downloads proxied by this Mac, including gateway traffic, and excludes direct connections. Other devices using a subscription independently, per-proxy multipliers and provider billing rules can cause differences. **Use your provider’s figures for billing.** Lowering a plan’s allowance clips recorded usage to the new limit. Raising the limit later cannot restore the excess.

Surge Quota requires no account. Routine metering never contacts your provider or changes Surge settings. A local JSON file stores plan names, prefixes, readings and settings. The app does not save subscription links or raw proxy lists. See [Privacy](PRIVACY.md#english).

## FAQ

| What you see | What to check |
| --- | --- |
| No plans or usage on import | Only the active profile is scanned. Mixed-source groups cannot be bound automatically. Overlaps with existing plans skip the entire row. Links must return a recognizable Surge profile or proxy list. For expiring links, redirects or missing usage fields, enter values or add a plan manually. |
| Readings update slowly | The idle interval is about 60 seconds. At 1 MB/s or more across assigned proxies it drops to about 5 seconds, or 1 second with the panel open. It returns to idle after 15 seconds below the threshold. Click Refresh in the panel to check now. |
| `—` or “Set starting usage” | Enter the current reading. If the Mac slept through a reset or sampling stopped, the app avoids assigning the entire gap to the new cycle. |
| `!` or “Check usage” | Open the panel for details. Resolve proxy conflicts in Matching. For a counter gap, check the current reading. If only the live stream is unavailable, periodic sampling can continue. |
| `Ⅱ` | Check that Surge is running, check the last sample time and click **Retry**. |

**Update or roll back** · Quit the app and keep the old copy and a backup of `~/Library/Application Support/Surge Quota/`. All copies under the same macOS account share the ledger. Before rolling back, save the latest data and check format compatibility. Restoring a backup may lose subsequent usage.

**Uninstall** · Disable **Open at login**, quit and remove the app. Local data stays on the Mac until you [remove it separately](PRIVACY.md#english).

## Build from source

Use an Xcode toolchain with Swift 6 and the macOS SDK. Run the following in the repository root. The script prints the path to the ZIP in a new temporary directory and writes the checksum beside it. It does not install or launch the app.

```sh
work="$(mktemp -d)" && scripts/package.sh "$work/dist"
```

See [Product behavior](docs/PRD.md) and [Technical design and tests](docs/DEVELOPMENT.md) for more details in Chinese. All copies under one macOS account share the same ledger. Use a separate test account when trying a modified build.

## Releases and feedback

Surge Quota is a personal project. The GitHub repository shares source code and release notes for selected stable versions. Day-to-day development happens elsewhere. There is no fixed release schedule.

You’re welcome to [report bugs or suggest improvements](CONTRIBUTING.md#english) through GitHub Issues. The maintainer considers feedback as time permits and cannot promise replies, new features, fixes or technical support. **The public repository does not accept pull requests.**

Use fictional examples. Never post subscription URLs, profiles, ledger files, raw logs or personal screenshots. Report security concerns [privately](SECURITY.md#english).

## License

The [MIT License](LICENSE) lets you fork, use, modify and redistribute the software, including commercially. Keep the copyright and permission notices in all copies or substantial portions of the software.

Copyright (c) 2026 Surge Quota Contributors

A [project script](scripts/AppIcon.swift) draws the app icon. The interface uses macOS system fonts and symbols. Surge and its command-line tool are distributed separately.
