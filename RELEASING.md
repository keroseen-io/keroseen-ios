# Releasing

Each release, in order. Nothing here is automated except what CI runs.

## Before tagging

- [ ] CI is green on the commit: package tests, app-hosted tests, the UI tests
      against the mock API (`scripts/e2e.sh`), the coverage floor,
      `scripts/check-privacy-manifest.py`, and `scripts/footprint.sh --launch`.
- [ ] `scripts/e2e.sh` passes (the report flow against the mock API).
- [ ] `scripts/e2e-staging.sh` passes against a staging project (needs a key).
- [ ] Pixel tests have run on the oldest iOS simulator Xcode can still install,
      and on the newest iOS beta if there is one. Only iOS 26.3 has been run so far.
      That includes `FloatingButtonTests`, whose mask for `KeroseenReportButton`
      in a bar, and wait for a menu to close, rely on SwiftUI and UIKit details
      checked only on iOS 26.3.
- [ ] A real device, on the oldest and newest iOS you can reach: shake, screenshot
      and markup, recording with a secure field on screen, a voice note, offline
      and back online.
- [ ] On a device with a passcode: two reports carry the same `guest_token`; after
      deleting the app and installing it again, the next carries another.
- [ ] On a device, a live camera preview and a Metal view (a map will do) are
      grey in a screenshot and a recording. With `privacy.maskMedia: false`, note
      whether the device draws their frames at all (a camera's hasn't been
      tried, as the Simulator has none).
- [ ] On a device, a playing video (`AVPlayerLayer`, `AVPlayerViewController` and
      SwiftUI's `VideoPlayer`): note whether its frame is in a screenshot and a
      recording, as it is in the Simulator's, or blank, and that nothing of it
      is grey; with `privacy.maskVideo: true`, it's grey. A FairPlay video is
      blank. Then make the README's limits under What's masked say so.
- [ ] A voice note from a device has been transcribed on staging (the speech model
      and its handling of M4A have been checked only through a mock so far), and
      its check step said "Turned into text by AI after it's sent". Against
      production, where voice notes aren't transcribed (`voice_transcription`
      false), the voice note's row says nothing under its title.

## App Review

- [ ] Nothing in the SDK asks for a permission before someone taps something.
- [ ] `NSMicrophoneUsageDescription` is checked at runtime, and the example app declares it.
- [ ] No private APIs: `xcrun nm -u` on the footprint app shows nothing new.
- [ ] The screenshot trigger is off in App Store builds (`ConfigTests`).
- [ ] The sample app has been through TestFlight review.

## Privacy

- [ ] A new kind of data, or a new required-reason API, is in `PrivacyInfo.xcprivacy`,
      `scripts/check-privacy-manifest.py`, `PRIVACY-LABELS.md` and the README's "What's captured".
- [ ] Apple's required-reason list hasn't changed under what's declared.
- [ ] keroseen's sub-processor list and privacy pages say what this release needs.

### Before the first unlock, and after a restore

A Simulator has no data protection, so these are only held by stand-ins in the tests. On an
iPhone with a passcode, with a local copy of the example app (not committed) that iOS launches in
the background (a VoIP push, or significant location changes):

- [ ] Send a report and, offline, queue another. Restart the phone, and cause the background launch
      without unlocking it: Console (subsystem `io.keroseen.sdk`) shows no report dropped. Unlock,
      open the app online: the queued report arrives, once, with the same `guest_token` as before.
      (Closer to hand: in a debug build set `guest_token` and a report's `meta.json` to
      `FileProtectionType.complete`, lock the phone for 15 seconds and read them from a background
      task: the same refusal.)
- [ ] With `start(requireConsent: false)` and `setCollectionAllowed(false)` called once, do the same
      with crash reports on for the project: nothing is collected in that launch, or after the
      unlock. Again with `true`: it goes on collecting, and the library's `.marks` (in
      `Application Support/io.keroseen.sdk/diagnostics`) has the same `since.crash` before and after.
- [ ] With crash reports on and allowed, Help › Crash the app, and don't open it again. Restart the
      phone, cause the background launch before unlocking it, then unlock and open the app online:
      the crash arrives (a Debug build's log never says a crash report from before KeroseenDiagnostics
      was collecting them wasn't kept), in that run or, if the background launch read it but
      couldn't write its file before the unlock, at the next launch while MetricKit still lists the
      payload: nothing hands it over again in the run that read it. Note which. A handled error
      recorded before the first unlock is lost: its file can't be made then.
- [ ] `attributesOfItem(atPath:)[.protectionKey]` is
      `completeUntilFirstUserAuthentication` for `guest_token` and a queued `meta.json`, and `none`
      for `io.keroseen.diagnostics.allowed` and the library's `.marks` (a Simulator gives nil).
- [ ] Restore an encrypted backup onto the phone, and transfer phone to phone (Quick Start): the next
      report carries a new `guest_token`, and the answer about crash reports is kept, its protection
      still `none` (with another class, a launch before the first unlock can't read it and collects
      nothing). Whether a direct transfer honours the backup exclusion isn't documented: if it
      doesn't, say so in the README.

## KeroseenDiagnostics

- [ ] `KEROSEEN_REPO=… scripts/check-diagnostics-contract.sh` passes against the API this
      release needs (its `contracts/diagnostics.ts`), and `scripts/e2e.sh` with
      `KEROSEEN_REPO` set parses the item the mock took.
- [ ] On staging: a handled error from a debug build reaches the project's Errors tab,
      named once the app's dSYM is uploaded; turning handled errors off in Settings › iOS
      app deletes what was waiting (relaunch the app to read it at once).
- [ ] On a device, from a Release build of the footprint or example app: a handled error's
      first frame is the call to `record` (look it up with `atos` in the dSYM), its
      addresses carry no pointer signature (arm64e system frames), and the app's binary is
      in `app_images`.
- [ ] The library's manifest and PRIVACY-LABELS.md say what this release collects
      (Crash Data, Performance Data and Other Diagnostic Data).
- [ ] Its footprint is within its own budget (`scripts/footprint.sh`).
- [ ] The MetricKit checks below have passed on this release's newest iOS.

### MetricKit on a device

Crash and hang reports can't be tested in CI: MetricKit gives a Simulator nothing. Run
these once before crash reports ship, and again on each new major iOS. Each says what
to fix if it fails.

You need: an iPhone on iOS 17 or later (the newest), and one on the oldest iOS you can
reach (16.1 at least); Settings › Developer › Hang Detection on; a staging project with
crash reports, crashes and hangs on (Settings › iOS app › Crash reports) that allows the
app's bundle ID; and the example app built for the iPhone, signed with your team, with
the project's key and `https://staging-api.keroseen.io` in its Settings screen.

- **Two builds.** A Release archive for the crash and symbol steps: keep it, its dSYMs
  name the frames. A Debug build (Xcode's Run) where a step reads the library's log: it
  logs only in debug builds (Console, subsystem `io.keroseen.sdk`); a Release build shows
  nothing there, so with it look at the Errors tab.
- **Open the app from the Home Screen** every time, never from Xcode, whose debugger
  catches the crash first.
- **The project's switches take an hour.** The app keeps the project's settings for an
  hour (`ConfigRules.maxAge`) and asks again only at a launch or return to the foreground
  after that. After changing a switch, wait an hour, then open the app; or delete the
  app and install it again, which also clears the library's marks (do that only before a
  step, never in the middle of one). The app's own switch (Help › Stop crash reports from
  this device) takes effect at once.
- **The first minute.** A report's time is the minute it began. On iOS 17 and later a
  crash's process ID ties it to a launch that was collecting, so a crash in the first
  minute of collecting is sent; on iOS 16, crash after that first minute. A hang's launch
  goes on, so a hang in that first minute is never sent: cause hangs after it.

- [ ] **A crash, end to end.** Help › Crash the app, then open it again. Within a minute
      the project's Errors tab has a crash, `EXC_BREAKPOINT (SIGTRAP) in KeroseenExample`,
      needing symbols, with the build, the iPhone's model and iOS, and the minute it
      happened ("around"). Nothing: repeat with the Debug build and read its log, and check
      the project's switches.
- [ ] **Named.** Drag the archive's `dSYMs` onto Settings › iOS app › Symbols. Within about
      10 minutes it's `Swift runtime failure: Index out of range in DeviceChecks.crash()`,
      and every caller is the function that called it. A wrong caller (a neighbouring
      closure) means the return address's −1 is applied twice or not at all: the SDK sends
      MetricKit's offsets unchanged and keroseen's resolver applies it.
- [ ] **Its time.** Note the clock time of each crash you cause. The Errors tab's "around"
      is that minute. If it shows the arrival time instead, the report covered more than an
      hour (the SDK then sends no time): note the iOS version. Check this on the oldest iOS
      too, where MetricKit has batched reports by day. On an iOS that does, a report from
      the first day of collecting is dropped as from before (its window began before
      collecting did; the Debug build's log says so): say so if you see it.
- [ ] **A deep stack.** Help › Crash 300 calls deep, then open the app again, twice. It must
      open normally. Then either the crash arrives with its top 128 frames,
      `DeviceChecks.crashDeep(_:)` below the crash, or MetricKit's serializer threw for it (as
      it did on the Simulator for made-up trees over about 130 frames deep): the payload is
      dropped and the Debug build's log names the exception ("MetricKit couldn't write a
      payload out (…), so it was dropped."). Note which, and report the second. If the app
      ends as it opens, stop and report: the launch after should log that payloads from then
      or before won't be read again, and open normally.
- [ ] **A hang.** Help › Hang for 5 seconds, then relaunch now and then: MetricKit may hand it
      over at a later launch, or the next day. The Errors tab has a hang in
      `DeviceChecks.hang()`, with its duration. No hang has come from a device yet, so also
      run the probe app (`keroseen-metrickit-probe`, its 5 and 20 second hangs), check its
      hang JSON for anything personal, add it to `Tests/KeroseenDiagnosticsTests/Fixtures/metrickit/`
      and to `ReductionTests`, and check what `Reduction` assumed: each path ends up
      innermost first, `callStackPerThread` and `threadAttributed` (MetricKit leaves the
      latter out of an aggregated tree), and the `sampleCount`s.
- [ ] **An Objective-C exception's reason** (iOS 17 or later, from a TestFlight build of the
      probe, which step 0's Xcode installs didn't give): MetricKit writes it as the crash's
      `diagnosticMetaData.objectiveCexceptionReason` (seen on the Simulator's MetricKit, with
      made-up objects), which the SDK reads, with `exceptionReason` as a fallback. Check the
      device's JSON has it there; anywhere else, move the read (`Reduction.exception`) and
      add the JSON as a fixture. With exception messages on for the project, the Errors tab
      shows its composed message, scrubbed.
- [ ] **Not from before.** Help › Stop crash reports from this device, crash the app, open
      it, Help › Allow crash reports from this device, then relaunch twice: that crash never
      arrives (the Debug build's log says one from before collecting wasn't kept). Then one
      crash with them allowed arrives once, however often the app is relaunched. Once, also
      with the project's switch (an hour each way, above).
- [ ] **Delivered before the library subscribes.** In a local copy of the example app (not
      committed), start the library 30 seconds after launch
      (`DispatchQueue.main.asyncAfter(deadline: .now() + 30) { KeroseenDiagnostics.start(requireConsent: false) }`).
      Crash, open the app and wait: the crash still arrives, from MetricKit's past payloads.
      Then once after restarting the iPhone (a cold launch).
- [ ] **Offline.** Crash, turn on Airplane Mode, open the app: nothing arrives. Turn it off:
      the crash arrives within a minute.
- [ ] **Beside another subscriber.** Add Sentry with `options.enableMetricKit = true` to a local
      copy of the example app (not committed): one crash reaches both keroseen and Sentry.
      If either misses it, write the exclusion into the README (docs/crash-reports.md § 6),
      and change the README's "should get the same reports".
- [ ] **Launch time.** Linking MetricKit: install the footprint apps `WithKeroseen` and
      `WithDiagnostics` (`scripts/footprint/`, signed with your team: the second links
      MetricKit, the first doesn't) and time five launches of each with Instruments' App
      Launch template. The subscriber: the example app, five launches with crash reports on
      and five with them off (an hour after each change, above), and five without keroseen;
      all three link MetricKit (`KEROSEEN_DISABLED` only skips the starts). The subscriber is
      added on the library's queue once the settings are read, which can be after the
      launch metric ends, so this shows what it costs a launch, not that it was added. Write
      them into FOOTPRINT.md › KeroseenDiagnostics. Nothing is added on the main thread, so a
      difference beyond the runs' own spread is a finding.

      ```sh
      TEST_RUNNER_KEROSEEN_MEASURE_LAUNCH=1 \
      TEST_RUNNER_KEROSEEN_LAUNCH_API_BASE=https://staging-api.keroseen.io \
      TEST_RUNNER_KEROSEEN_LAUNCH_PROJECT_KEY=<the project's key> \
      xcodebuild test -project Example/KeroseenExample.xcodeproj -scheme KeroseenUITests \
        -destination id=<the iPhone's UDID> -only-testing:KeroseenUITests/LaunchTimeUITests \
        PRODUCT_BUNDLE_IDENTIFIER=<a bundle ID the project allows>
      ```

## Footprint

- [ ] `FOOTPRINT.md` and the README carry this release's numbers, from CI's run
      (CI's Xcode reads less than a Mac's older one), saying which run.
- [ ] Any raised budget has its reason in the CHANGELOG.

## Tag

- [ ] The API this release needs is in production first: its validation is strict, so
      a field the SDK adds is a 400 until then. A field the SDK sends only when the
      config's `accepts` lists it (as `device_profile`) is the exception: it waits for
      the API by itself.
- [ ] `SDKInfo.version`, the README's install line and the CHANGELOG all say the new version.
- [ ] Tag `x.y.z` (no `v`: Swift Package Manager reads the tag as the version).
- [ ] Swift Package Index picks it up, once the repo is public.
