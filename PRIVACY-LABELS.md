# App Store privacy label worksheet

For filling in your app's App Privacy section in App Store Connect when it
includes keroseen. It's a starting point, not legal advice: the answers depend on
how you use the SDK, and they're yours to give.

Don't add keroseen's SDKs or diagnostics library to an app directed to children,
including an app in Apple's Kids Category.

Nothing leaves the device until a report is sent, except the request for the
project's settings (and what KeroseenDiagnostics sends, if you add it: below).
Someone sends a report from the report sheet, or your app does:
**`Keroseen.report(...)` sends a report without the person choosing to, at your
app's instruction**, with nothing for them to check or leave out, so the
optional-disclosure exemption doesn't apply to it. If your testers only use
keroseen in debug and TestFlight builds (you don't call `Keroseen.start` in App
Store builds), these answers don't apply to what you ship: Apple's label covers
data collected from your App Store users.

`scripts/check-privacy-manifest.py` holds `PrivacyInfo.xcprivacy` to the code. It
declares the same types as below, which Xcode merges into your app's privacy report.

## Does keroseen use data for tracking?

**No.** No tracking domains, no advertising identifier, nothing shared with data
brokers.

## What to declare

Every type is **for App Functionality**, **not used for tracking**, and **linked
to the user**: a report can carry `identify()` details and an on-device id. If you
never call `identify()`, the name and email below don't apply.

| App Store label | What keroseen collects | When | Can the reporter leave it out? |
|---|---|---|---|
| Photos or Videos | The masked screenshot, and the masked screen recording. A video playing in your app, a live stream included, is in them unless you mark it private or set `privacy.maskVideo`; camera previews, and calls drawn with Metal, OpenGL or `AVSampleBufferDisplayLayer`, aren't | A report with them | Yes |
| Audio Data | The voice note. If keroseen's service transcribes voice notes for your project, it also makes a text transcript of it on its servers, with a speech model (the check step says so when it does) | A voice note | Yes |
| Customer Support | The note the reporter typed | A report | Yes, with a voice note instead |
| Product Interaction | Screens visited; taps with their position and accessibility label, never typed text | A report | Yes |
| Performance Data | Memory, battery and heat; network call timings | A report | Yes: memory, battery and heat with "Device and app", call timings with "Network calls" |
| Other Diagnostic Data | Device model, OS and app versions, channel, locale, network type, addresses of network calls without query strings, log lines your app passes to `Keroseen.log`; in an app built with React Native or Flutter, that framework and its version | A report | Mostly: the app's name and version, channel, OS version, screen size and framework stay |
| Email Address | What your app passes to `Keroseen.identify(email:)` | When your app calls it | No (shown on the check step) |
| Name | What your app passes to `Keroseen.identify(name:)` | When your app calls it | No (shown on the check step) |
| User ID | A random on-device id, a file in your app's own container that goes when the app is deleted from the device (offloading the app keeps it), so a reporter can follow their reports and keroseen can limit how many one reporter sends | A report (made at the first) | No (not shown to the reporter) |

## If you add KeroseenDiagnostics

The crash reports and handled errors library ([README › Crash reports and handled
errors](README.md#crash-reports-and-handled-errors)) has its own manifest, merged
only into apps that add it. Unlike a report, what it collects goes **without anyone
choosing to send it**, so the optional-disclosure exemption doesn't apply: declare it.
Nothing is collected until the project turns crash reports on. Your app says at
start whether it asks its users first (`start(requireConsent:)`, which has no
default: an app with users in the EU should pass `true`), and has its own switch for
them (`setCollectionAllowed`).

| App Store label | What it collects | Linked to the user? |
|---|---|---|
| Crash Data | Crash reports from Apple's MetricKit: the call stacks as binary UUIDs and offsets, the exception's type, code and signal, the termination reason and memory region, an uncaught Objective-C exception's name, class and message format, and the build, channel, device model and iOS version | Without exception messages (the default), no: no identifier, and nothing the person typed, as long as your app doesn't join the reports to its own data about its users. With the project's exception messages on, yes, as for handled errors below: an exception's composed message goes too, and can hold personal data that scrubbing misses |
| Performance Data | Hang reports from MetricKit: how long the main thread didn't respond, its sampled stack as binary UUIDs and offsets, and the build, channel, device model and iOS version | No: no identifier |
| Other Diagnostic Data | Handled errors (`KeroseenDiagnostics.record`): the error's domain and code, its description and your `context` with emails, tokens and keys taken out, the screen your app named, the call stack as binary UUIDs and offsets, and the app's version, channel, device model and iOS version | Yes: an error's description or context can hold personal data that scrubbing misses. It carries no `identify()` details and no on-device id |

For App Functionality, not for tracking. Declare each kind the project has on or may
turn on (Settings › iOS app › Crash reports): an admin's switch changes what's
collected without an app update. Tell your users in your privacy policy if it runs
in App Store builds.

The library's manifest declares Crash Data not linked, as without exception
messages, and can't follow the project's switch. With exception messages on, declare
it linked in your app's label, whatever Xcode's privacy report (made from the
manifest) says.

## If you change the defaults

- **Network request and response bodies** (`network_bodies` on in the project):
  they count as Other Diagnostic Data, and may hold whatever your API returns.
  Sensitive keys are redacted, but check what your responses contain.
- **`privacy.maskMedia` off** puts camera previews, games, maps and video calls
  in screenshots and recordings (Photos or Videos).
- **Free storage** is sent only if the reporter switches it on: Other Diagnostic Data.
- **keroIQ** (keroseen's AI, on for the project): reports, with any transcripts, go
  to keroseen's AI provider. The check step tells the reporter that it may read
  the report. See keroseen's sub-processor list.

## Not collected

Typed text, passwords and other masked fields, request or response headers (so
never `Authorization` or `Cookie`), query strings, other apps, notifications, the
keyboard, sound in recordings, location, contacts, crash data (core has no crash
handler; KeroseenDiagnostics' crash reports, above, are Apple's, from MetricKit),
advertising data, or anything in the background beyond the last screens, taps,
network calls, device readings and log lines kept for the next report.

## Permissions your app must declare

- **`NSMicrophoneUsageDescription`**, only if you want voice notes. Without it,
  Talk instead doesn't appear.
- Nothing for screen recording, which only records your app's own window.

## Before you submit

- Check Xcode's privacy report (Product › Archive, then Generate Privacy Report),
  which merges this package's manifest with your other SDKs'.
- The screenshot trigger (taking a screenshot offers to report the screen) is
  never in App Store builds. The other ways to report (shake, the floating
  button, `showReporter()` and `report(...)`) work in any build that starts
  keroseen.
- Tell your users about it in your privacy policy if it runs in App Store builds.
