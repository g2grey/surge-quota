<p align="center"><img src="docs/images/icon.png" width="88" alt=""></p>

# Surge Quota

[简体中文](README.md) · [Download](https://github.com/g2grey/surge-quota/releases/latest) · [Install](#install) · [Quick start](#quick-start) · [Setup options](#setup-options) · [Everyday use](#everyday-use) · [Upgrade and uninstall](#upgrade-and-uninstall) · [FAQ](#faq) · [Changelog](CHANGELOG.md#english)

See how much data you have left on up to three Surge plans in the Mac menu bar. Open the panel to compare **data left** with **time until reset** for every plan.

![Three menu bar styles and the detail panel. North has 80% left, Lake 28% and Pine 60%.](docs/images/overview-en.png)

The bar shows the share of data left. The vertical marker shows the share of the cycle left. Lake has 28% of its data left with 52% of the cycle still to go, so the panel flags it as **Ahead of pace**. All plans shown here are fictional.

Surge Quota is an independent open-source app with no affiliation to Surge. It reads local statistics without changing your Surge configuration. **Usage is an estimate. Your provider’s records determine your bill.**

## Install

This guide covers **Surge Quota 1.5.0 (build 12)**. It requires Apple silicon and macOS 14 or later. Install and open Surge Mac first.

**Import from Surge, source discovery and provider checks require Surge Mac 6.11.0 or later.** Automatic checks also need successful subscription update times. Basic metering on earlier versions depends on counter and mapping support.

Local testing used macOS 27.3.1 and Surge Mac 6.13.1. Previous testing verified that the app matches subscriptions to their update times. The full automatic adjustment flow still needs live verification.

The app uses the `surge-cli` bundled with Surge Mac even if Terminal cannot find it. No separate CLI, PATH changes or Surge Skill are needed. Surge Quota includes its own Agent CLI. Leave writes off for assistant guidance. With no plans, **Check again** checks only installation and running status. **Import from Surge → Scan Again** reads local groups. If several copies exist, open only the one you want.

> **Upgrading?** [Quit and back up the old app and its data](#upgrade-and-uninstall) before replacing it. Versions up to 1.2.0 cannot open the ledger if any plan uses **Fixed days**.

1. Choose a version on [GitHub Releases](https://github.com/g2grey/surge-quota/releases). Download the app archive ending in `-arm64.zip` and its matching `.zip.sha256` file from that release. The `Source code (zip)` archive is for [building from source](#build-from-source).
2. Put just those two files in a new folder. Open Terminal in that folder and run the command below. Check that the output names your app archive and ends in `OK`. Stop if verification fails.

   ```sh
   shasum -a 256 -c SurgeQuota-*-arm64.zip.sha256
   ```

3. Unzip the archive, drag `Surge Quota.app` to Applications and open it. Settings opens on first launch. The Dock icon stays while Settings is open. Click it to restore the minimized window. Closing Settings leaves Surge Quota running in the menu bar.

The app is **ad-hoc signed and has not been notarized by Apple**. A matching checksum verifies file contents but cannot establish the publisher’s identity. If macOS blocks the app, keep your security settings in place and consult [Apple’s guidance](https://support.apple.com/en-us/102445) or build from source.

## Quick start

If each subscription has its own group in Surge, follow these steps. If you only have a mixed group, see [Add Manually](#setup-options).

1. In **Settings → Plans**, choose **Import from Surge**. The app scans the active profile locally and combines groups that share a subscription source. Check the names and proxy counts. Select only the plans you want.
2. **Choose GB or GiB before entering the allowance and current usage.** Changing units converts existing numbers. You can also click **Fetch Allowance & Usage**. This makes one HTTPS request per selected eligible source and fills only blank fields. **Leave unknown usage blank. Enter `0` only if you know you have used no data this cycle.**
3. Choose a [reset cycle](#reset-cycles) for each plan, review the values and click **Import Selected**. If the starting usage is accurate, you’re done. [Adjust usage](#adjust-usage) with a fresh reading if you see `—` or the estimate differs from your provider’s records.

<details>
<summary>See an example with three plans</summary>

![Lake resets every 30 days. North and Pine still need reset cycles before import.](docs/images/import-en.png)

</details>

## Setup options

| Your situation | What to choose in Settings → Plans |
| --- | --- |
| Each provider has a separate subscription group | **Import from Surge**. If the same proxies also appear in a mixed group, import only the separate sources. |
| You only have a mixed group or want to assign proxies yourself | **Add Manually**. Set the name, unit, allowance and reset cycle. Under **Matching**, choose groups, name prefixes or individual proxies. Review optional starting usage in step three. **Previous** keeps your entries. |
| You want to avoid contacting providers | Import from Surge and enter the numbers yourself, or add a plan manually. You can skip fetching in either case. |
| Direct import is unavailable and you have a trusted HTTPS link | **More → Paste Subscription Link…**. Read the privacy note below first. |

<details>
<summary>How to split a mixed group between two plans</summary>

Suppose the proxy names start with `North-` or `Lake-`. Add North manually, enter `North-` under **Matching → Name prefixes**, review the matches and save. Repeat with `Lake-` for Lake. Leave the mixed group unselected for both plans.

If the names have no distinct prefix, select individual proxies. Those selections take priority over groups and prefixes. If two plans claim the same proxy at the same priority, the app stops counting that proxy until you resolve the conflict.

</details>

**Subscription URLs may include access tokens. Keep them private, including when using an AI assistant.** Pasting alone sends no request. Verify the host before clicking **Read Subscription**. The app does not save the URL. If only names match, review every local proxy before confirming. Different providers can reuse names. When in doubt, go back to Plans and add the plan manually. **Enter Again** clears the current preview.

### Reset cycles

Choose **Monthly** for the same day each month. Use day 1 for calendar months. For **Fixed days**, enter an interval of 1–365 days and one known reset date, past or upcoming. **A subscription expiry date does not tell you when data resets.**

For example, after a reset on January 31, 2026, a monthly plan set to day 31 resets on **February 28**. A 30-day plan resets on **March 2**. The default is midnight in your local time zone. Check the provider’s time zone, time and next reset date.

### Get help from an AI assistant

1. Open **Settings → Plans → More → AI Setup Guide…**. For an existing plan, choose **Adjust… → AI Guide…**. Review the guidance before copying the prompt. Closing the guide leaves your clipboard unchanged.
2. Paste the prompt into an assistant you trust. You can stick to text guidance. The prompt asks the assistant to explain the risks, ask separately and wait for “Check once” before running one read-only query. **The assistant may upload or store the results.** These cover matches for all candidate sources or allowances, usage and status for all saved plans. Failed source queries may include a reason code and minimum version.
3. Review the suggestions yourself. You decide whether to contact a provider and save changes. The prompt cannot restrict the assistant’s permissions. Its behavior depends on the model and tools it uses. You can leave CLI writes off. [Review the privacy risks](PRIVACY.md#english).

## Everyday use

- **View and edit plans.** Click a name or usage amount in **Settings → Plans**. Details & Reset, Matching and Colors each save separately. Use the back button or ⌘[ to go up one level. Opening Settings again restores your current view.
- **Change an allowance or reset cycle.** You can enter a new reading and save both together. Lowering the allowance below current usage without a new reading permanently discards the excess. If the billing period changes, leave usage blank to adjust later.
- **Check balances.** Hover over the menu bar for balances and countdowns. Right-click or Control-click to refresh local readings or change styles. In the panel, hover over a bar for a daily budget or over a countdown for the exact reset time.
- **Choose visible plans.** Drag to reorder plans under **Settings → Plans**. Click the pin to keep a plan visible. The menu bar shows the first three pinned plans in list order, or the first three plans if none are pinned.
- **Alerts and login.** In **Settings → General**, choose alerts for low balances, high usage or exhausted allowances. You can also enable **Open at login**. Both notifications and Open at login are off by default.
- **Update checks.** **Settings → General → Allow update checks** is off by default. While off, the app sends no update requests. When enabled, it checks GitHub automatically at most once every 24 hours. You can also check manually. A notice appears when you open the panel. Skip that version or click **View** to open the release page. The app never downloads or installs updates automatically.

### Adjust usage

Click **Adjust** in the panel and enter your provider’s latest used or remaining amount for this cycle. The app calculates the other value. Surge must be available when you save so the app can count from this new starting point. Adjustments leave Surge statistics intact.

In Settings, click **Adjust…** on a plan row or in its details. For plans matched by groups alone, **Check with Provider** is selected first. Opening the dialog only checks the source locally. If the source cannot be verified or the plan is ineligible, the dialog opens **Enter Manually** instead. If the row shows **Check Matching**, review the proxies first or click the name to adjust usage from the details.

Hover over the usage amount to see the cycle, time zone and metering scope. Click the circled question mark to learn how other devices affect usage. The tip stays open when you move the pointer away. Click the question mark again, click outside or press Esc to close it.

<details>
<summary>See an example of manual adjustment</summary>

![North has used 20 GiB of 100 GiB. The field for the provider reading is blank.](docs/images/manual-en.png)

</details>

You can also open the same dialog from **Adjust → More options…** in the panel and switch methods there. Under **Check with Provider**, verify the host and click **Fetch usage**. This contacts just that source. Review the reading, time and difference before deciding whether to click **Apply reading**.

Byte readings take priority. If incomplete, the app may suggest amounts from Simplified Chinese, Traditional Chinese or English text in the same response. Verify the meaning and units before choosing **Fill in**. Existing values, including zero, are preserved. With only a balance, confirm the allowance before reviewing the calculated usage. Some providers label GiB as GB. Switching display units preserves bytes.

### Automatically adjust usage

**Off by default for each plan.** Save the plan and set this cycle’s initial usage. Click the plan name and choose **Automatic Adjustments → Enable Automatic Adjustments…**. Verify the host and extra request disclosure before confirming. This requires one dedicated HTTPS subscription without manually selected proxies, prefixes or mixed groups. Enabling only records the current update time. Upgrades keep valid permissions. While editing, use **Auto-Adjust · On** in the header to turn it off independently. Stop any fetch first. Discarding a draft won’t restore permission. If saving fails, checks pause for this run. Retry before restarting.

- If the resource list format is unrecognized, check your Surge version. If no valid update time is available, check that the subscription updated successfully in Surge and no update is in progress. If enabling failed, try enabling again. Enabled plans retry the local check automatically.
- After a successful scheduled or manual update in Surge, the app may send one extra GET. At most one automatic attempt per source every 24 hours, including failures. The provider sees your public IP and full path with query parameters. The app never triggers a Surge refresh. Sent requests cannot be recalled.
- Each cycle requires an update **more than one hour after reset**. For a midnight reset, an update at 01:00:00 is skipped even if seen at 02:00. One at 01:00:01 may qualify. Previous-cycle, early and rate-limited events are never queued. Manual checks stay available.
- The 24-hour interval starts at the last automatic attempt. If Surge updates daily at 08:00 and the app first sends a request at 08:01, the next day’s 08:00 update is skipped even if detected later. The next check may be on day three.
- Only complete byte headers with a matching allowance, verified ownership and continuous counters qualify. Each increase is limited to 1% of total bytes rounded down. Differences up to the smaller of 10 MB and this limit are normally ignored. Limits of 10 MB or less allow checks only. For 500 GB, an eligible increase of 2 GB or exactly 5 GB applies in full. Another byte above 5 GB requires review.
- Review decreases, changes in depletion status and large differences in the panel. Click the signed provider difference to inspect it, apply a valid reading or dismiss the event. There are no pop-ups or system notifications for differences. Billing may lag or include other devices. After applying a reading the app adds local usage. Other devices do not sync in real time.

### Appearance and colors

Under **Settings → Appearance**, choose System, Celadon, Tide, Dusk or Custom. New installations start with Celadon. Upgrades keep existing colors. You can change the menu bar style, warning colors and high usage threshold here. By default, the bar changes color when data trails time by 5 percentage points. At 10 points, the panel shows **Ahead of pace**.

<details>
<summary>See Tide with a custom color for one plan</summary>

![Appearance settings. North and Lake follow the global theme. Pine uses its own color.](docs/images/appearance-en.png)

Choose a plan under **Plan colors** or click its color dot in the plan list. Hover over the dot to see whether the plan uses global or custom colors. Use the system color picker or a six-digit HEX value for the panel bar, menu bar progress and text. The preview identifies low-contrast colors temporarily replaced by system colors. Your choices are preserved. Switching themes keeps individual colors. Confirm **Use global for all** to clear them together.

</details>

## Metering and privacy

The app adds uploads and downloads at a 1× rate for proxies it can assign to a plan on this Mac. This includes gateway traffic forwarded through the Mac and excludes direct connections. Independent usage on other devices, proxy multipliers and billing rules can cause differences. **Lowering the allowance discards any usage above the new limit. Raising it again cannot restore that usage.**

No account is required. Plan names, prefixes, readings and settings stay in a local, unencrypted JSON file under your macOS account. The app does not save proxy lists or subscription URLs. With automatic adjustments off, only explicit subscription reads contact providers. [Read the privacy guide](PRIVACY.md#english).

The built-in CLI needs no separate installation. Choose **Settings → General → Copy executable path**. Programs running under your macOS account can query usage by default. Enabling writes also lets them adjust usage. See the [Agent CLI reference](docs/DEVELOPMENT.md#agent-cli).

## Upgrade and uninstall

Version 1.5.0 uses the same ledger format as 1.4.1. Your plans, settings, usage and valid permissions for automatic adjustments carry over.

1. **Back up.** Quit Surge Quota and keep a copy of the old app. In Finder, press ⇧⌘G and enter `~/Library/Application Support/Surge Quota/`. Copy the entire folder to a safe place. All app copies under one macOS account share a ledger.
2. **Upgrade.** [Verify the download](#install) and replace the app. Leave the data folder in place. Open the new version and check your plans, usage, reset cycles and settings.
3. **If you need to roll back**, quit and save a separate copy of the latest data first. Versions up to 1.2.0 cannot read a ledger with fixed-day plans. Saving all plans as monthly restores the earlier format. A changed billing period requires recalibration. Version 1.3.0 reads both formats but drops automatic consent when saving. Opt in again after upgrading. Earlier versions may also drop newer appearance settings. If you need the pre-upgrade backup, restore the old app and its matching data folder while the app is closed. This discards readings recorded since that backup.

**Uninstall.** Disable **Open at login**, quit the app and remove it. Local data stays in place unless you [delete it separately](PRIVACY.md#english).

## FAQ

| What you see | What to check |
| --- | --- |
| Missing plans or skipped rows | Check that Surge is running with the right profile. Mixed groups cannot be split automatically. An overlap with a saved plan skips the entire row. See [setup options](#setup-options). |
| Missing or outdated provider usage | Providers may omit usage, delay updates or limit access times. Redirects are rejected. A pasted link must return a recognizable Surge profile or proxy list. Leave unknown usage blank and enter it later. |
| Provider check unavailable | Save pending edits. The plan must fully match one independent HTTPS source without prefixes or manual proxy selections. Adjust manually if the link expired, ownership is unclear or the allowance differs. |
| The assistant only gives instructions | Prompts include a read-only command only when the app is at `/Applications/Surge Quota.app`. The assistant also needs local execution capability and your consent. |
| Readings update slowly | The idle interval is about 60 seconds. At 1 MB/s or more across assigned proxies it drops to about 5 seconds, or 1 second with the panel open. It returns to idle after 15 seconds below the threshold. Click Refresh in the panel to check now. |
| `—` or “Set starting usage” | Enter the current reading. If the Mac slept through a reset or sampling stopped, the app avoids assigning the entire gap to the new cycle. |
| `!` or “Check usage” | Click the warning for details. Resolve proxy conflicts in Matching. For a counter gap, check usage. If only the live stream is unavailable, periodic sampling can continue. |
| `Ⅱ` | **Last recorded** shows the most recent successful reading for this cycle. Check that Surge is running, check the last sample time and click **Retry**. |

## Build from source

Use an Xcode toolchain with Swift 6 and the macOS SDK. Run the following in the repository root. The script prints the path to the ZIP in a new temporary directory and writes the checksum beside it. It does not install or launch the app.

```sh
work="$(mktemp -d)" && scripts/package.sh "$work/dist"
```

See [Product behavior](docs/PRD.md) and [Technical design and tests](docs/DEVELOPMENT.md) for more details in Chinese. All copies under one macOS account share the same ledger. Use a separate test account when trying a modified build.

## Releases and feedback

Surge Quota is a personal project. The GitHub repository shares source code and release notes for selected stable versions. Day-to-day development happens elsewhere. There is no fixed release schedule.

Read the [feedback guide](CONTRIBUTING.md#english) and use [GitHub Issues](https://github.com/g2grey/surge-quota/issues) to report bugs or suggest improvements. The maintainer considers feedback as time permits and cannot promise replies, new features, fixes or technical support. **The public repository does not accept pull requests.**

Use fictional examples. Never post subscription URLs, profiles, ledger files, raw logs or personal screenshots. Report security concerns [privately](SECURITY.md#english).

## License

The [MIT License](LICENSE) lets you fork, use, modify and redistribute the software, including commercially. Keep the copyright and permission notices in all copies or substantial portions of the software.

Copyright (c) 2026 Surge Quota Contributors

A [project script](scripts/AppIcon.swift) draws the app icon. The interface uses macOS system fonts and symbols. Surge and its command-line tool are distributed separately.
