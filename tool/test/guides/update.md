# Update test guide

The in-app updater is tested twice per update platform (macOS, Linux
AppImage, Android, Windows installer):

- **old → new**: the previous published release (`versions.previous` in
  `$RUN/run.json`, assets in `$RUN/releases/<tag>/`) updates to the build under
  test (`versions.current`, assets in `$RUN/releases/v<current>/`).
- **new → next**: the build under test updates to the imaginary next release
  (`versions.next`): the same commit with a bumped version.

Both run against a fake GitHub that only you control:

```sh
S=tool/test/scripts
URL=$($S/fake_github.sh start $RUN <platform> <tag>...)   # e.g. v0.7.0 v0.7.1
$S/fake_github.sh serve $RUN <platform> <tag>...           # change what is served
$S/fake_github.sh contents $RUN <platform> <tag> assets/upgrade_messages.json <file>|none
$S/fake_github.sh requests $RUN <platform>                 # what the app fetched
$S/fake_github.sh stop $RUN <platform>
```

Hand `$URL` to the app: macOS `macos_vm.sh launch $RUN --fake-github $URL`,
Windows `windows_vm.sh launch $RUN --fake-github $URL`,
Linux `linux_env.sh app $RUN --env SHEETOPIA_GITHUB_API_URL=$URL --env SHEETOPIA_GITHUB_WEB_URL=$URL`, Android `android.sh fake-github $RUN $URL` and restart the app.
Releases older than the one supporting these variables ignore them and talk to
the real GitHub; that's why `old_to_new_update` may be disabled in the plan.

The server also answers the updater's request for the upgrade messages file
at the target tag (`/contents/...?ref=<tag>` in `requests`), with
`$RUN/contents/<tag>/assets/upgrade_messages.json` by default. `contents`
replaces it for this platform (`none`: 404), `serve` resets it. The next
release bundles and serves `$RUN/upgrade-messages-next.json`, the plain
release (`versions.plain`, only for tests that use it) an empty file.

## Preparing the starting state

1. The orchestrator already installed the starting version and copied the
   test files (see "Starting state" in your platform guide).
2. Start it once without the fake server, get through first-start prompts
   (Android: Bluetooth permission; Linux: answer "Integrate AppImage?" with
   **Later** unless your test is about integration).
3. If the library is empty, import the run's demo library through Settings >
   Import/Export > Import, picking `demo-library.zip` in the native file
   dialog.
4. Change a few settings so you can check they survive: theme Dark, "Flash on
   page turn" on, log level Debug.
5. **Baseline export:** Settings > Import/Export > Export, save it and copy
   it to `$RUN/results/<platform>-<phase>-before.zip`, where `<phase>` is
   `old-to-new` or `new-to-next` (the update it is the baseline for; setup
   uses `setup` when old → new is off). The export after the update is
   `<platform>-<phase>-after.zip`.
   - macOS/Linux/Windows: save dialog, then `pull` the file.
   - Android: the system save dialog, save to Downloads, then
     `android.sh adb $RUN pull /sdcard/Download/<file> <dest>`.
   Don't open scores between this export and the update.

## Running the update

1. Start the fake server with the starting and the target release, e.g.
   `start $RUN macos v0.7.0 v0.8.0`, and (re)start the app pointing at it.
2. The "New version available" dialog appears at start, except when:
   - the app asked GitHub less than 3 hours ago: it then uses the latest
     version it saw then without a request (`requests` stays empty). Setup
     starts the app without the fake server, so in the following hours the
     app still knows the real GitHub's latest version;
   - the dialog was shown in the last day (any choice, also Ignore and
     dismissing it);
   - that exact version was ignored (a newer one shows the dialog again).

   Settings > Version Checking > Check now skips all three and always asks
   the server. To see the dialog at start, move the clock forward by a day
   (or terminate the app and move the timestamps `version.last_check` and
   `version.last_displayed_dialog` back: rows of the `key_value` table in
   `sheetopia_database.sqlite`, milliseconds since the epoch) and serve a
   version that wasn't ignored. Check its texts and buttons, then press
   Install.
   View opens the releases page and closes the dialog, Check now brings it
   back.
   If the "Important Changes" dialog appears before the download, check it
   (`update.upgrade_messages`) and press Yes.
3. Watch the progress until the app restarts. Linux: Restart quits at once and
   the new version comes up about 10 s later (2 s delay plus the AppImage
   start). Click it once and poll the process list in one Bash loop before
   clicking again. Windows: the app exits and the installer wizard opens
   (UAC prompt: Yes), click through it; its last page starts the new
   version. On Android allow installing unknown apps and confirm the
   system installer; the installer ends the app, reopen it yourself.
4. `requests` must show the tag list, the upgrade messages file at the target
   tag (not for a previous release without upgrade messages) and the download
   of exactly the asset for this platform and target version.

## Verifying

- Version: Settings > About (and on macOS Info.plist, on Android
  `adb shell dumpsys package de.julianh.sheetopia | grep versionName`, on
  Windows the exe's ProductVersion, see the Windows guide).
- The toast "Successfully updated to v<target>!" appeared once; the dialog is
  gone after the restart. The toast only stays 2.5 s, too short for a
  screenshot after the relaunch: check the app log for the debug entry
  `Toast: Successfully updated to v<target>!` (exactly one, log level Debug
  from setup; Linux `sqlite3 ~/.local/share/de.julianh.sheetopia/sheetopia_database.sqlite
  "select time, message from log_message where message like 'Toast:%'"`,
  elsewhere Settings > Debug > View logs).
- The settings you changed are unchanged.
- Data: export again and diff against the baseline:
  `tool/test/scripts/tool.sh export_diff <before.zip> <after.zip> --json $RUN/results/<platform>-<phase>-diff.json`
  plus one `--ignore <pattern>` per entry of `data_verification.ignore_fields`
  and one `--unordered <pattern>` per entry of
  `data_verification.unordered_fields` in the plan. `MATCH` passes; any
  difference is a finding unless it is clearly a legitimate migration
  (explain it).
- The previous release ignores fields it doesn't know when it imports the
  demo library, as intended. The orchestrator checks that nothing else is
  lost (`update.demo_import`), don't report those missing fields.
- Look at the library, a setlist, an annotated score, practice statistics,
  the page bookmarks of The Entertainer (pages sheet: swipe up or the page
  bubble in the viewer), if the version that imported the demo library had
  bookmarks.
- `update.no_dialog_when_current`: serve only the target release and use
  Check now: no update offered.

If the update fails, collect the evidence (macOS `~/Library/Logs/Sheetopia/
update.log`, the app's logs page, `requests`) and mark it failed. After old → new
the orchestrator recreates the environment with the build under test itself,
whether the update passed or not. After new → next, install the target build
directly and say so in your result.
