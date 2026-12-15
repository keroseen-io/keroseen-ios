# keroseen for iOS

Shake to report. A tester in your iOS app shakes the phone, marks up a
screenshot with private fields already hidden, adds a typed or voice note
or a short screen recording, checks exactly what will be sent, and sends
it. The report lands on your keroseen board with the device, app build,
recent screens, taps, network calls and logs.

- One module, no third-party dependencies, iOS 15 and later. Handled errors
  for the Errors tab are a second, opt-in one (`KeroseenDiagnostics`).
- One line to start, and no work at launch.
- Masked by default: secure, one-time-code and card fields are always grey
  blocks, on every screenshot and every frame of a recording, and so, unless
  you show them, are camera previews and views drawn with Metal, OpenGL or
  `AVSampleBufferDisplayLayer` (games, maps, most video calls). Video players
  show unless you mask them.
- No crash handler, no swizzling of Apple's frameworks: it runs alongside
  Crashlytics or Sentry.

> **Status:** 0.1.0, Release 1 ([CHANGELOG](CHANGELOG.md)).

## Install

Swift Package Manager. In Xcode: **File › Add Package Dependencies…**, enter
`https://github.com/keroseen-io/keroseen-ios`, and add the `Keroseen` library
to your app target.

Or in `Package.swift`:

```swift
.package(url: "https://github.com/keroseen-io/keroseen-ios", from: "0.1.0"),
// …
.target(name: "MyApp", dependencies: [.product(name: "Keroseen", package: "keroseen-ios")]),
```

For handled errors on the project's Errors tab, add the `KeroseenDiagnostics`
library too ([Crash reports and handled errors](#crash-reports-and-handled-errors)).

It needs Xcode 16 or later (tested with Xcode 26.3).

Don't add keroseen's SDKs or diagnostics library to an app directed to children,
including an app in Apple's Kids Category.

## Start

One line, with the project key from **Settings › iOS app** in keroseen (it
looks like `123e4567-e89b-42d3-a456-426614174000`). An AI agent connected to
keroseen's MCP server can read it with `get_app_setup`.
Add your app's bundle ID there too: reports are accepted only from the
bundle IDs the project lists.

SwiftUI:

```swift
import Keroseen
import SwiftUI

@main
struct MyApp: App {
    init() { Keroseen.start(projectKey: "YOUR_PROJECT_KEY") }
    var body: some Scene { WindowGroup { ContentView() } }
}
```

UIKit:

```swift
func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    Keroseen.start(projectKey: "YOUR_PROJECT_KEY")
    return true
}
```

`start` registers a few observers on the main thread (about a millisecond)
and does everything else on a utility queue: it creates its folder, reads
its queue and cached settings, and fetches the project's settings. Windows
are found only through `UIWindowScene`, so it suits the scene life cycle.

The project key is public: it ships in your app, like the web widget's
token. Bundle IDs and rate limits stop casual misuse.

**In the Simulator,** nothing shows at first: the floating button appears
once the project's settings arrive (a moment after launch), and only if the
project turns it on in Settings › iOS app. The Simulator has no
accelerometer, so shaking it does nothing (the first-run tip says to tap the
button instead): use the floating button or `Keroseen.showReporter()`.
Reports from the Simulator have no `memory_free_mb`, in the device fields or
the device profile, because it doesn't report the app's free memory.

## Options

Every option has a default; pass only what you change.

```swift
Keroseen.start(projectKey: "YOUR_PROJECT_KEY", options: .init(
    apiBase: URL(string: "http://localhost:8787")!,              // only to test against your own keroseen stack; default https://api.keroseen.io
    accentColor: .systemIndigo,                                  // the sheet's main buttons and the floating button's icon
    triggers: .init(shake: false, floatingButton: .edge),        // your app uses shake itself; the button as a tab on the side
    privacy: .init(alwaysMaskTextInputs: true),
    queue: .init(wifiOnly: true)
))
```

**The project decides what's on.** Triggers and capture paths are switched
on and off for the whole project in keroseen, without an app release.
These options can only make the SDK do less: switch a trigger or capture
path off, or mask more. They never turn on something the project has off.

| Option | Default | What it does |
|---|---|---|
| `apiBase` | `https://api.keroseen.io` | keroseen's API |
| `accentColor` | none | The colour of the report sheet's main buttons, the banners and the floating button's icon. Without it the sheet is keroseen blue (`#2f7bff`) and the button takes your window's `tintColor` |
| `triggers.shake` | `true` | Shake to report |
| `triggers.shakeSensitivity` | `.normal` | `.low` needs a firmer shake, `.high` a gentler one |
| `triggers.floatingButton` | `.compact` | The floating button's style, when the project turns it on: `.compact`, `.edge`, `.branded` or `.off` (see The floating button) |
| `triggers.floatingButtonInsets` | `.zero` | Room the floating button keeps clear for your own floating bar, beyond the safe area and the tab bars and toolbars it finds |
| `triggers.screenshot` | `true` | Taking a screenshot offers to report it (debug and TestFlight builds only) |
| `triggers.firstRunTip` | `true` | A one-time tip the first time a trigger is active |
| `privacy.alwaysMaskTextInputs` | `false` | Mask every text input even if the project allows them |
| `privacy.maskWebViews` | `true` | Mask `WKWebView`s whole (the SDK can't see their fields) |
| `privacy.maskMedia` | `true` | Mask camera previews (`AVCaptureVideoPreviewLayer`) and views drawn with Metal, OpenGL or `AVSampleBufferDisplayLayer` (games, maps, AR, most video calls) whole. Off shows every one in the app, camera previews included; to show one, set `keroseenShowContent` on its UIKit view instead (in SwiftUI, in a representable: see What's masked). Not video players: `maskVideo` |
| `privacy.maskVideo` | `false` | Mask video players (`AVPlayerLayer`) whole, whatever they play and whatever `maskMedia` says. Off shows them, live streams included; to hide one, mark it private |
| `privacy.recordTaps` | `true` | Record taps in the screen trail |
| `privacy.trackScreensAutomatically` | `true` | Record the top UIKit view controller as a screen |
| `network.allowBodies` | `true` | Allow request and response bodies when the project turns them on |
| `network.maxBodyBytes` | 4096 | The most of each body kept (the API keeps up to 4,096 characters) |
| `network.maxCalls` | `50` | Network calls kept |
| `queue.wifiOnly` | `false` | Send only on Wi-Fi or wired networks |
| `queue.maxReports` | `20` | Reports kept waiting; the oldest goes first |
| `queue.maxBytes` | 150 MB | Bytes kept waiting |
| `queue.maxAge` | 7 days | How long a report waits before it's given up |
| `features.voiceNotes` | `true` | Voice notes (also needs the microphone key, below) |
| `features.screenRecording` | `true` | The masked screen recorder |
| `features.deviceProfile` | `true` | Free memory and heat over the last minute, read every five seconds, with each report (when keroseen's API takes it: see below) |
| `debugLogging` | `true` | What the SDK does, in the console, in debug builds only |

## Ways to report

- **Shake.** The SDK reads the accelerometer, at 25 Hz, only while the app
  is active and the shake trigger is on. It needs no permission and no
  hook. It never sees or swallows your app's motion events, so your own
  `motionEnded` and shake-to-undo work as before (if your app has
  shake-to-undo, both will happen: switch one off). The Simulator has no
  accelerometer, so use the floating button or `showReporter()` there.
- **The floating button**, when the project turns it on, in the style you
  choose (below).
- **keroseen's button in your own bar or menu:** `KeroseenReportButton`
  (below).
- **Your own menu:** `Keroseen.showReporter()`.
- **A screenshot**, in debug and TestFlight builds only: a banner offers to
  report the screen. It's never in App Store builds.
- **No UI at all:** `Keroseen.report("Checkout failed", severity: .major)`
  sends a masked screenshot of the screen now, with the usual context. It
  sends a report without the person choosing to, at your app's instruction:
  there's no check step, so tell your users if you use it.

`Keroseen` is main-actor-only, `report` included (it draws the screen):
`start`, `showReporter`, `report`, `trackScreen`, `showMaskPreview`,
`floatingButtonInsets` and the callbacks. From other code, hop to the main
actor first, for example
`Task { @MainActor in Keroseen.report("Sync failed") }`. Only `log`,
`identify` and `instrument` can be called from any thread.

## The floating button

The project turns the floating button on in Settings › iOS app; your app
chooses how it looks with `triggers.floatingButton`.

```swift
// The default: a small glass button in your app's colours.
Keroseen.start(projectKey: "YOUR_PROJECT_KEY")

// A tab on the side of the screen, out of the way of your content.
Keroseen.start(projectKey: "YOUR_PROJECT_KEY", options: .init(triggers: .init(floatingButton: .edge)))

// The look from Settings › Branding, the same as the website widget's.
Keroseen.start(projectKey: "YOUR_PROJECT_KEY", options: .init(triggers: .init(floatingButton: .branded)))

// None: your app has keroseen's button in its own bar (below).
Keroseen.start(projectKey: "YOUR_PROJECT_KEY", options: .init(triggers: .init(floatingButton: .off)))
```

| Style | What it is |
|---|---|
| `.compact` (default) | A 40-point button with a 44-point target: Liquid Glass from iOS 26, the system's thick material before it, with the icon chosen in Settings › Branding in your `accentColor`, else your window's `tintColor` |
| `.edge` | A tab 26 by 52 points against the side of the screen (a 44 by 64 target), in the same glass, icon and colour. Drag it up or down, or to the other side; tap it to report. Where the safe area stops short of the screen's edge (landscape on an iPhone with a notch or Dynamic Island), it's a small rounded tab at the safe area's edge instead |
| `.branded` | The colour, size (58 or 44 points) and icon from keroseen's Settings › Branding, an uploaded icon included: the look the button had before 0.1.0's styles |
| `.off` | No floating button |

**The icon.** `.compact` and `.edge` show the icon chosen in keroseen's
Settings › Branding, in your app's colours: a preset (bug, pin, chat or star)
in your accent; the keroseen mark in its own colours, with its outline and
base in your accent; or your uploaded icon's shape in your accent, as the
website widget draws it in white. An uploaded icon that can't be opened, or
whose file is damaged so it draws nothing, is the preset chosen there. Before the project's settings first arrive, it's the
bug. A change in Settings › Branding reaches the app within an hour, the next
time it's opened. Only `.branded` takes Branding's colour and size too.

**Where it sits.** On the trailing side (the right, or the left in a
right-to-left language), 12 points above your tab bar or toolbar, or 16
points above the safe area if there are none. It finds UIKit's and SwiftUI's
tab bars (`UITabBarController`, `TabView`) and toolbars (a navigation
controller's, SwiftUI's `.bottomBar`, and any other `UITabBar` or `UIToolbar`
along the bottom of the screen and across most of it), and a bar you declare
with `additionalSafeAreaInsets`, from the screen's safe area and its views.
It looks again after each touch, about once a second while it shows (for a
bar that appears without a touch), when a window becomes key, and after a
rotation; it moves when a pushed screen hides your tab bar. It rises above
the keyboard while the keyboard is up.

It doesn't see a toolbar in an iPad's floating sidebar (iOS 26): give it room
with `floatingButtonInsets`, or keep it on the other side.

**Your own floating bar.** A bar the SDK can't see, drawn over your content
(SwiftUI's `.safeAreaInset`, or a view of your own), needs telling how much
room it takes: its height above the safe area as `bottom`.

```swift
// At start, for a bar that's always there:
Keroseen.start(projectKey: "YOUR_PROJECT_KEY", options: .init(
    triggers: .init(floatingButtonInsets: UIEdgeInsets(top: 0, left: 0, bottom: 64, right: 0))
))

// Or as the bar comes and goes:
MyScreen()
    .onAppear { Keroseen.floatingButtonInsets.bottom = 64 }
    .onDisappear { Keroseen.floatingButtonInsets = .zero }
```

`top`, `left` and `right` keep it from a header or a side rail the same way.
Negative values count as zero, and however large they are, the button stays
on screen.

**Moving it.** The reporter can drag it anywhere. It settles against the
nearer side (the edge tab flush with it), never beyond the safe area, and
back to its place above your bars when let go near them. Where they leave it
is kept for the next launch, as a distance above your bars, so it stays clear
of them on every screen.

**Out of the way.** While someone scrolls or drags your content, it fades to
30% (a touch on it still works), and comes back once the content has been
still for a second, a scroll's momentum included (any scroll view around
the touch that's still moving, a list's as well as a carousel's in it).
Under Reduce Motion it changes at once instead of fading, and under Reduce
Transparency or Increase Contrast it doesn't fade. The SDK sees the touches
through the observer it already has on your window for the tap trail:
nothing is swizzled, and your touches aren't delayed or taken.

**Accessibility.** VoiceOver reads it as "Report a problem", a button, with a
hint, and its double tap opens the reporter, the edge tab's included. It
keeps its size at larger text sizes, as bar buttons do; a long press shows it
in the Large Content Viewer. Under Reduce Transparency it's a solid fill
instead of glass. It follows your app's light or dark mode, even one your app
sets for itself, and if your accent wouldn't stand out from the button (under
3:1, as a navy accent in dark mode) the icon is black or white instead. The
check uses the button's usual light and dark colours: Liquid Glass over a busy
picture can still fall short, so choose `.branded`, or a solid accent, for a
screen that's mostly photos.

**Never in a report.** The button is in keroseen's own window above your app,
which screenshots and recordings never draw.

### keroseen's button in your own bar or menu

`KeroseenReportButton` is keroseen's button for your navigation bar, toolbar
or menu: a system glyph (not Branding's icon, so it matches your bar's other
buttons) that opens the reporter (`showReporter()`), with
"Report a problem" as its title in a menu and to VoiceOver, and the Large
Content Viewer in a bar. In a bar it takes the bar's look: on iOS 26, a glass
circle with a monochrome glyph, as the bar's own buttons are. Turn the
floating button off when you use it.

```swift
// SwiftUI (.navigationBarLeading works from iOS 15; .topBarLeading from 17)
.toolbar {
    ToolbarItem(placement: .navigationBarLeading) { KeroseenReportButton() }
}
Menu("Help") { KeroseenReportButton() }

// UIKit
navigationItem.leftBarButtonItem = .keroseenReport()
let menu = UIMenu(children: [UIAction.keroseenReport(), /* … */])
```

**In a bar** it's in your window, not keroseen's, so it's masked: a grey
block in screenshots and recordings, like anything private, so a report
doesn't show keroseen's own controls. This has been checked on iOS 26 (it
relies on how SwiftUI draws a styled button in a bar), and not yet on an older
iOS. **In a menu** there's nothing to mask: the reporter waits for
the menu to close (up to 0.6 seconds; checked on iOS 26) before it takes the
screenshot, for any menu item that opens it, `showReporter()` from your own
included. Either way,
the tap on "Report a problem" isn't recorded in the trail.

### From `floatingButton: Bool`

Before the styles, `triggers.floatingButton` was on or off. Code that sets it
to `true` or `false` still builds, with a deprecation warning: `true` is
now `.compact`, and `false` is `.off`.

```swift
// Before
triggers: .init(floatingButton: false)
// Now
triggers: .init(floatingButton: .off)
```

`true` used to be the Settings › Branding look; to keep it, use `.branded`.
Reading it as a `Bool` (`if options.triggers.floatingButton`) no longer
builds: compare it with `.off`.

## What the reporter sees

1. **Report a problem:** the masked screenshot, Mark up, Record screen, a
   note, and Talk instead (voice).
2. **Mark up:** pen and marker (PencilKit), arrow, box, text, and hide, in a
   choice of colours, with Undo. Done flattens it into the screenshot. Hide
   paints the same grey block as a mask, for good.
3. **Record screen:** asks once, then records this app (never other apps,
   notifications or sound) a few frames a second, with a bar under the
   Dynamic Island and Stop. It stops at the project's limit (3 minutes at
   most) or when the app goes to the background.
4. **Check and send:** every part with a switch: screenshot, note, voice
   note, recording, device and app, screens and taps, network calls, app
   logs, and free storage (off until they switch it on). Then Send report.
5. **Sent. Thank you**, or **Saved for later** while offline.

The sheet runs in its own window, so it never touches your view
hierarchy. It uses the system font and standard controls, supports Dynamic
Type (up to the largest accessibility size, where its header stacks and its
actions come before the screenshot), VoiceOver and dark mode, and its English
strings are in `Sources/Keroseen/Resources/en.lproj/Localizable.strings`.

## Screens, logs, network calls and identity

```swift
// SwiftUI: name a screen. Use › between levels.
PaymentView().keroseenScreen("Checkout › Payment")

// UIKit: screens are found from the top view controller when the reporter
// taps; name them yourself for better names.
Keroseen.trackScreen("Checkout › Payment")

// Log lines for reports (the last 200 are kept, across relaunches).
Keroseen.log("Card declined", level: .warning)

// Network calls: add the helper to your session's configuration.
let configuration = URLSessionConfiguration.default
Keroseen.instrument(configuration)
let session = URLSession(configuration: configuration)

// Tie reports to the person (a team member or a portal client).
Keroseen.identify(email: "ana@example.com", name: "Ana Lim")
```

`instrument` adds a `URLProtocol` to that configuration only. It forwards
each request through a session made from a copy of your configuration and
passes the response, data, redirects and authentication challenges back,
so certificate pinning and client certificates still reach your delegate.
It records the method, the address without its query string, the status
and the time taken. Each instrumented configuration gets its own forwarding
session, a copy of it as it was when you called `instrument`, so call it
after setting the configuration's other properties (`httpAdditionalHeaders`
included). The helper tags the configuration with an internal header,
which it removes before each request is sent. Background configurations
can't be instrumented.

`identify` is kept in memory only: call it after each launch once the user
has signed in, and `identify(email: nil)` to forget them. Reports are
anonymous until you call it.

## Callbacks

```swift
Keroseen.onOpen = { trigger in }           // the sheet opened (.shake, .floatingButton, …)
Keroseen.onDismiss = { sent in }           // it closed; sent is false if they cancelled
Keroseen.onSubmit = { reportID in }        // a report was queued
Keroseen.onReportEvent = { event in }      // .queued, .sending, .sent, .willRetry, .dropped, .paused
```

## What's captured

Only when a report is sent: someone sends one, or your app calls
`Keroseen.report(...)`, which sends one without the person choosing to, at
your app's instruction. Nothing is collected in the background except the
last screens, taps, network calls, device readings and log lines, in memory
(logs on disk), for the next report. (`KeroseenDiagnostics`, if you add it,
sends crash reports and handled errors without anyone acting:
[below](#crash-reports-and-handled-errors).)

| Part | What | Can the reporter leave it out? |
|---|---|---|
| Screenshot | The key window, masked, as JPEG at no more than 2× | Yes (then no screenshot is sent) |
| Markup | Flattened into the screenshot | Yes, with the screenshot |
| Note | What they typed (up to 2000 characters) | Yes, if a voice note goes instead |
| Voice note | AAC (M4A), mono, up to 5 minutes. If keroseen's service transcribes voice notes for your project, it turns it into text with a speech model after it's sent, marked as machine-made wherever it's shown, and the check step says so; otherwise it's kept as the recording only. The note plays either way | Yes |
| Screen recording | This app only, masked in every frame, H.264 MP4, no sound | Yes |
| Device and app | Model, iOS version, app version and build, channel (debug, TestFlight, App Store), locale, orientation, screen size, network type, battery, Low Power Mode, free memory, and free memory and heat over the last minute; in an app built with React Native or Flutter, that framework and its version | Yes (the app's name and version, the channel, the iOS version, the screen size, the framework, and just "iPhone" or "iPad" stay) |
| Free storage | Shown, and sent only if they switch it on | Off by default |
| Screens and taps | The last 60: screen names, and taps with their position and accessibility label | Yes |
| Network calls | Method, address without query string, status, time; request and response bodies only if the project turns them on (text only, sensitive keys redacted, at most 4 KB each) | Yes |
| App logs | The lines your app passed to `Keroseen.log` | Yes |
| Reporter | The name and email from `identify`, and a random on-device id, so they can follow their reports and keroseen can limit how many one reporter sends. The id is made at the first report and kept in a file in your app's own container, excluded from backups: it goes when the app is deleted from the device (offloading the app keeps it), and your other apps and extensions can't read it | No switch; the name and email are shown, the id isn't |

**Never captured:** typed text (taps record labels, never values), request
or response headers (so never `Authorization` or `Cookie`), query strings,
URL user names and passwords, other apps, notifications, the keyboard, and
sound in recordings.

**Network bodies** are off unless the project turns `network_bodies` on in
keroseen (and `network.allowBodies` is left on). Then each call carries its
request and response bodies, if they're text (JSON, form, XML or plain),
with values under keys such as `password`, `token`, `secret`, `card`,
`cvc` and `otp` replaced by `[redacted]`. A body over 4 KB isn't kept at
all, since a cut-off body can't be redacted reliably. The check step says
when bodies are included.

## What's masked

Masks are solid `#8E8E93` blocks, drawn into the image in the same step that
draws the window, so an unmasked image never exists outside that step:
markup, the queue and the video encoder only ever get the masked one.

- **Always:** secure text entry, and fields with the `oneTimeCode`,
  `password`, `newPassword` and credit-card content types. Nothing unmasks
  them.
- **By default:** every other text input (`mask_text_inputs`, on unless the
  project turns it off; `alwaysMaskTextInputs` keeps it on).
- **Web views:** whole, by default.
- **Camera previews, and views drawn with Metal, OpenGL or frame by frame:**
  whole, by default, since the SDK can't tell what's in their frames (an ID
  check, a scanner, a video call). It goes by the layer: a view is masked
  when its layer, or a layer anywhere under it, is an
  `AVCaptureVideoPreviewLayer` (a camera preview),
  `AVSampleBufferDisplayLayer` (video drawn frame by frame), `CAMetalLayer`
  or `CAEAGLLayer`, or it's an `MTKView`; so is one of those layers added
  straight to the window's layer. So camera previews, SceneKit, SpriteKit,
  ARKit and RealityKit views, games, maps (MapKit draws with Metal, in UIKit
  and SwiftUI), and video calls drawn with one of those layers (WebRTC's own
  renderers draw with Metal or OpenGL) are grey blocks. A call or a camera
  your app draws another way, into image views or a layer's `contents`, isn't
  recognised: mark it private. To show one that's safe, such as a game or a
  map, set `keroseenShowContent` on its UIKit view:

  ```swift
  gameView.keroseenShowContent = true   // this view's media, and its subviews'
  ```

  It shows only that media: views marked private, secure, password,
  one-time-code and card fields, and the text inputs and web views keroseen
  masks stay masked inside it.

  **In SwiftUI** it's the same property, on a UIKit view: `Map` doesn't give
  you its own. To show a map, use `MKMapView` in a representable and set it
  there.

  ```swift
  struct ShownMap: UIViewRepresentable {
      func makeUIView(context: Context) -> MKMapView {
          let map = MKMapView()
          map.keroseenShowContent = true
          return map
      }
      func updateUIView(_ map: MKMapView, context: Context) {}
  }
  ```

  `privacy.maskMedia: false` shows a SwiftUI `Map` too, but for the whole
  app: it also shows every camera preview and video call in it, which is what
  the default is there to hide. Prefer the representable.
- **Video players show,** by default, like the rest of the screen: a view's
  own `AVPlayerLayer`, `AVPlayerViewController`, SwiftUI's `VideoPlayer`, and
  Live Photos while they play. That's whatever the player plays: **a live
  stream played through `AVPlayer`** (a security camera, a class, over HLS)
  shows too, unless it's marked private or `maskVideo` is on. A video that
  could hold personal data (a live stream of a person, one the person
  recorded) is yours to mark private, or set `privacy.maskVideo: true` to
  mask every one in the app; `keroseenShowContent` then shows one (in SwiftUI, on an `AVPlayerViewController`'s `view`, in a
  `UIViewControllerRepresentable`).
  - **`maskMedia` and `maskVideo` are separate:** each covers its own layers,
    whatever the other says. `maskMedia: false` alone shows cameras, Metal,
    OpenGL and sample-buffer views, and videos; with `maskVideo: true` too,
    only video players are masked.
  - **A video never shows what's masked:** anything masked in, under or over
    it stays masked, and a view that holds both a player's layer and one of
    the layers above is masked whole. Anything marked private, above it or
    over it, masks it whatever the options say.
  - **Limits:** copy-protected video (FairPlay) is blank in a screenshot or a
    recording. Whether a device draws a playing video's frame into a
    screenshot hasn't been checked yet (the Simulator does), so it could be
    blank there.
- **Anything you mark private:**

  ```swift
  balanceLabel.keroseenPrivate = true          // UIKit, with everything inside it
  Text(balance).keroseenPrivate()              // SwiftUI
  KeroseenPrivate { AccountNumberView() }      // SwiftUI, a container
  ```

- **Snapshots:** whole, always. A `snapshotView` copy could be of anything.
- **keroseen's own button in your bar:** `KeroseenReportButton` and
  `.keroseenReport()`, always (checked on iOS 26). A menu it's in closes
  before the screenshot instead. The floating button is in keroseen's own
  window, which is never drawn.
- **Fails closed:** if a region's position can't be worked out, or the window
  can't be drawn, the whole screenshot (or frame) is grey. A view fading
  out stays masked until it's gone.

**Text and video on screen aren't masked by default.** Only form fields, web
views, camera previews, and Metal, OpenGL and sample-buffer views are. Before
real people's data goes through a report, mark names, balances, member and
account numbers, and videos and live streams of people, private, and check
with `Keroseen.showMaskPreview()`.

**What the SDK can't recognise, so mark it private yourself:**
- a PIN or code entry built from labels or custom views, and a "show password"
  toggle that swaps in a plain field, if the project turns off
  `mask_text_inputs`;
- an image you've made of private content (`UIImageView`, or your own drawing);
- in SwiftUI, content drawn outside its layout frame. Put `.keroseenPrivate()`
  after `.frame`, `.offset` and `.shadow`, so it covers them.

`Keroseen.showMaskPreview()` outlines, for three seconds, what a screenshot
of the current screen would mask.

## Permissions

The SDK asks for nothing at launch.

- **Voice notes** need `NSMicrophoneUsageDescription` in your Info.plist,
  which the SDK can't add. Without it, Talk instead isn't shown. With it,
  the microphone permission is asked the first time someone taps Talk
  instead. If they say no, they type instead.
- **Screen recording** needs no permission and no Info.plist key: it records
  only your app's own window. It asks the reporter once before the first
  recording.

## Offline and errors

Reports wait in a queue on disk (`Application Support/io.keroseen.sdk`,
excluded from backups) and send in a background task. Each has one UUID,
sent as `Idempotency-Key` on every attempt, so a retry never makes a second
report. Reports that can't be read yet, because the app was launched before
the device's first unlock, stay, and are sent once the app comes to the
foreground.

| Answer | What the SDK does |
|---|---|
| `201` (or a replay of it) | Done |
| `400 invalid_report` | Drops it (logged in debug builds) |
| `401 app_key_invalid`, `bundle_not_allowed` | Goes quiet; the report waits for the next launch |
| `402 feedback_limit`, `storage_limit` | Drops it; tells the reporter "Couldn't send this report" |
| `413 upload_too_large` | Drops the recording and tries once more, else drops it |
| `415 unsupported_media_type` | Drops it |
| `429 rate_limited` | Waits for `Retry-After` |
| `5xx`, no network | Keeps it; retries with backoff (5 s doubling to an hour, with jitter), and at once when the network returns |

The project's settings are cached for an hour. If they can't be fetched,
the SDK uses its cached copy, or safe defaults. If the key or bundle ID is
refused, or an admin pauses reporting, the SDK goes quiet: no triggers, and
one line in the console in debug builds.

- **A refused key or bundle ID** (`401`, from the settings or a report) is
  asked about again the next time the app starts, so fixing the key in your
  app, or adding the bundle ID in Settings › iOS app, then force-quitting
  and reopening the app, takes effect at once. Until the API answers, the
  SDK stays quiet; if that launch can't reach it, it asks again when the
  network returns. Once the API has answered, it doesn't ask again for an
  hour in that run.
- **A paused project** (or one the API says is off) stays quiet for the
  hour, across launches too, then asks again.

**Fields newer than the API.** The API refuses a report with a key it
doesn't know (`400 invalid_report`, and the report is dropped). So an
optional field added after Release 1, today only `device_profile`, is sent
only when `GET /api/app/config` lists it in `accepts`, and the device
profile isn't even read until then. A config without `accepts` comes from an
API older than those fields, and gets none of them; so does a first launch
before the settings arrive. What `accepts` said is cached with the rest of
the settings.

## Running alongside Crashlytics and Sentry

keroseen installs no crash handler and no signal handler, and swizzles
nothing in Apple's frameworks, so it doesn't compete with Crashlytics,
Sentry or any other crash reporter. Start them in any order. Neither does
`KeroseenDiagnostics`: its crash and hang reports are Apple's, from
MetricKit, made outside your app's process, and it subscribes to MetricKit
only on iOS 16.1 or later, where another SDK's subscriber can't crash the
app ([Crash reports and handled errors](#crash-reports-and-handled-errors)).

- **Network:** the keroseen helper is per configuration and sits in front of
  the configuration's own protocol classes; your requests reach the server
  unchanged. Sentry's and Firebase's network tracking hook every
  `URLSession` task, so for a session you instrument they may see each
  request twice (your task and the helper's forwarded one). This hasn't
  been tested with them yet.
- **Shake:** Sentry's feedback form can open on shake (`useShakeGesture`).
  Use one of the two.
- **Joining a report to a crash:** store the report ID as a custom key.

  ```swift
  Keroseen.onSubmit = { id in
      Crashlytics.crashlytics().setCustomValue(id.uuidString, forKey: "keroseen_report")
      // or: SentrySDK.configureScope { $0.setTag(value: id.uuidString, key: "keroseen_report") }
  }
  ```

## Privacy manifest

The package ships `PrivacyInfo.xcprivacy`
(`Sources/Keroseen/Resources/PrivacyInfo.xcprivacy`), which Xcode merges
into your app's privacy report. `KeroseenDiagnostics` has its own, merged
only if you add it ([Crash reports and handled errors](#crash-reports-and-handled-errors)).

- **Tracking:** none (`NSPrivacyTracking` is false, and there are no tracking
  domains).
- **Required-reason APIs:**
  - user defaults, `CA92.1` (the SDK's own flags);
  - system boot time, `35F9.1` (elapsed time for call durations and
    recordings), and `3D61.1`, reserved for a report the person chooses
    to send (no boot time is sent today);
  - disk space, `7D9E.1` (free storage, shown on the check step and sent
    only if the reporter switches it on).

  File timestamps aren't declared: the SDK reads none (the queue keeps each
  report's age in its own record, and reads only file sizes).
- **Collected data,** all for App Functionality and none for tracking:
  photos or videos (screenshots and recordings), audio (voice notes),
  customer support (the note), product interaction (screens and taps),
  performance data, other diagnostic data, email address, name, and user ID
  (the on-device id). They are declared as linked to the user, because a
  report can carry `identify()` details and the on-device id. Core collects
  no crash data, so it doesn't declare any: `KeroseenDiagnostics` declares
  its crash and hang reports in its own manifest.

For your App Store privacy label, declare the same types for the reports
your testers send: [PRIVACY-LABELS.md](PRIVACY-LABELS.md) is a worksheet for it.
When the project has keroIQ (keroseen's AI) on, the check step tells the
reporter that it may read the report.

`scripts/check-privacy-manifest.py` holds each manifest to its library's code in CI.

## Footprint

Measured with `scripts/footprint.sh` (Release, arm64): two otherwise
identical apps, with and without the SDK. These are CI's numbers for 0.1.0
(Xcode 26.6, run 47975761248 on the release's code, 4d6baa4); more in
[FOOTPRINT.md](FOOTPRINT.md).

| | Without | With keroseen | Added |
|---|---|---|---|
| App binary | 68.6 KB | 1174.9 KB | 1106.2 KB |
| Install (.app) | 80 KB | 1208 KB | 1128 KB |
| Download (zipped .app) | 7.8 KB | 465.7 KB | 457.9 KB |

Most of it is code (the report sheet's SwiftUI views and the recorder); the
resource bundle (strings and the privacy manifest) is 24 KB. The script
fails, in CI too, when keroseen adds more than 1120 KB to the binary, 460 KB
to the download (whole KB, rounded), or 300 ms to launch: in CI, 0.1.0 adds
1106 KB, 458 KB and no measurable launch time. Xcode 26.3 reads about 10 KB more download than CI's 26.6, and the
binary as much as a 16 KB page more, so compare a change against main on
the same Xcode, and go by CI's run for the budget.

`Keroseen.start()` takes about a millisecond on the main thread (1 to 5 ms
in a Debug build on the Simulator). The example app's launch on CI's iPhone
17 Pro Simulator (iOS 26.5), five launches each with
`XCTApplicationLaunchMetric` (`scripts/footprint.sh --launch`), was:

| | Launch |
|---|---|
| With `Keroseen.start()` | 1.558 s |
| Without | 1.650 s |

The difference (92 ms faster with keroseen, in this run) is within the noise. A Simulator isn't a device: measure on
one before publishing figures.

## Crash reports and handled errors

A second library in this package, **`KeroseenDiagnostics`**, sends your app's
crash and hang reports, from Apple's MetricKit, and the handled errors your
code records, to the project's **Errors** tab in keroseen, grouped, with
their call stacks named from your dSYMs. It installs no crash or signal
handler. It's a separate library so an app that doesn't add it links,
collects and declares nothing of it.

> **Status:** in the package from 0.1.0. keroseen turns crash reports on for
> iOS apps separately: until it does, the project's settings send every kind
> as off, so the library collects and sends nothing.

```swift
.target(name: "MyApp", dependencies: [
    .product(name: "Keroseen", package: "keroseen-ios"),
    .product(name: "KeroseenDiagnostics", package: "keroseen-ios"),
]),
```

```swift
import Keroseen
import KeroseenDiagnostics

// At launch. After Keroseen.start, or before: either works. With true, nothing
// is collected until the person has agreed (below); with false, it doesn't wait.
Keroseen.start(projectKey: "YOUR_PROJECT_KEY")
KeroseenDiagnostics.start(requireConsent: true)
```

```swift
// Your consent screen calls this with the person's answer, and your settings
// screen when they change it: never at launch, on their behalf (a flag of your
// own reads as false in a launch before the device's first unlock, and false
// deletes what was waiting).
func diagnosticsAnswered(agreed: Bool) {
    KeroseenDiagnostics.setCollectionAllowed(agreed)
}
```

```swift
// Where your code catches an error.
do { try checkout() } catch {
    KeroseenDiagnostics.record(error, context: "Checkout")
}
```

- **The project decides what's collected.** Nothing is, until an admin
  turns crash reports on for the project (Settings › iOS app › Crash
  reports, off by default), and then only the kinds it turns on. When they're
  turned off, or the project is paused, the library deletes what it had
  waiting and sends nothing more. The app keeps the project's settings for
  an hour, so a change reaches it the first time it's opened, or comes back
  to the foreground, after its copy is an hour old.
- **Your app decides about its users,** and says so: `requireConsent` has no
  default. With `start(requireConsent: true)` nothing is collected until you
  call `setCollectionAllowed(true)`; with `false` what the project turns on is
  collected from the start. **An app with users in the EU should pass `true`.**
  `setCollectionAllowed(false)` stops collecting, deletes what was waiting and
  sends nothing until it's `true` again. What you pass to
  `setCollectionAllowed` is remembered across launches, in a file of the
  library's own (kept in backups) that a launch before the device's first
  unlock can read too; if it can't be read, nothing is collected until it can
  (it's read again when the app comes to the foreground).
  If `start` is called more than once, consent is required if any call asks.
- **No one chooses to send it.** Unlike a report, a crash report or a
  handled error goes without anyone acting and with no check step, so keep
  personal data out of your errors' descriptions, of `context` and of your
  exceptions' messages.
- Every call is safe from any thread and never blocks. The library works on
  a utility queue of its own, and only reads core's settings and the screen's
  name on the main thread. Call `KeroseenDiagnostics.start(requireConsent:)` before your
  first `record`: an error recorded before it isn't kept. One recorded before
  core has the project's settings waits in memory for them.

### Crash and hang reports

- **Nothing more to call.** With crash or hang reports on for the project,
  `KeroseenDiagnostics.start(requireConsent:)` subscribes to MetricKit, on iOS 16.1 or later
  (on 16.0 a second MetricKit subscriber in an app, another SDK's, can crash
  it; handled errors still work from iOS 15). It removes its subscriber when
  they're turned off, the project is paused or your app withdraws consent.
- **They arrive at the next launch.** MetricKit hands a crash to the app the
  next time someone opens it (within seconds of that launch on the iPhone
  tested so far), and the library sends it a few seconds later, or when the
  network's back. MetricKit runs on devices only, so the Simulator gets
  nothing, and Xcode's debugger catches a crash before MetricKit does: test by
  opening the app from the Home Screen. A hang is reported only where hang
  detection is on (Settings › Developer › Hang Detection) or Apple samples the
  device. They're Apple's sample, not a count of every crash. When it
  subscribes, the library also reads MetricKit's past payloads, in case one
  was handed over before it did (if it starts late, or the settings come
  slowly); on the one iPhone tested so far that list was empty at every
  launch, so whether MetricKit keeps one there is a device check
  (RELEASING.md).
- **Only from while it was collecting, and each once.** A crash or hang from
  before the library collected that kind (before the project turned it on,
  while it was off or the project was paused, or while your app's users said
  no) is never sent, even when MetricKit hands it over later. MetricKit gives
  a report's time as the minute it began, so in the minute collecting began,
  a crash is sent only if its process ID (iOS 17 and later) is one of the
  launches that were collecting (a crash ends its launch, so that launch was
  collecting when it crashed; the library keeps those IDs on the device and
  never sends them), and a hang, whose launch went on, not at all. A report
  MetricKit hands over again (it keeps them for a while) is sent once. These
  marks are a file of the library's own on the device (not in backups), which
  a launch before the device's first unlock can read too; if it can't be read,
  nothing is collected until it can, rather than starting again from then.
- **A payload MetricKit can't write out.** On the Simulator, MetricKit's own
  serializer raised an Objective-C exception for made-up call stacks over
  about 130 frames deep. The library calls it where such an exception is
  caught: that payload is dropped (a debug build logs the exception's name,
  never its contents), its reports aren't sent, and it's tried again if
  MetricKit hands it over again. The library reads MetricKit's past payloads
  oldest first, and notes on disk which one it's reading. If the app ever ends
  while it reads or reduces a payload, later launches skip that payload and
  any older one among the past payloads, so it can't end there at every
  launch; newer past payloads, and every payload MetricKit delivers as it
  comes, still go.
- **Symbols.** Frames are sent as each binary's UUID and the offset into it.
  Give keroseen your archive's dSYMs (Settings › iOS app › Symbols) and the
  Errors tab names them; until then it shows the binary and offset.
- **Beside other crash reporters.** Crashlytics' and Sentry's handlers are
  untouched. Apple delivers MetricKit's reports to every subscriber, so
  another SDK subscribed to MetricKit (Sentry with `enableMetricKit`) should
  get the same reports; that hasn't been checked on a device yet
  (RELEASING.md › MetricKit on a device).

What a crash or hang report sends:

| Part | What |
|---|---|
| Call stacks | Up to 8 threads (the one that crashed or hung first, then the main thread), 128 frames each, as each binary's UUID and the offset into it, and the names of those binaries and of your app's own. A hang's is the main thread's most sampled path, with each frame's samples. No symbol names |
| Exception (a crash's) | The Mach exception's type and code, the signal, the termination reason, the memory region a bad access touched, and for an uncaught Objective-C exception (iOS 17 and later; none has come from a device yet) its name, class and message format, with emails, tokens and keys taken out. Its composed message only if the project turns exception messages on; never the format's arguments |
| Hang duration | How long the main thread didn't respond |
| App and device | The version and build that crashed (an older one if the app was updated since), its channel, the device model and iOS version, from Apple's report; the app's name and the SDK version |
| Time | The minute it began, from Apple's report (when the report spans an hour or less), in UTC. keroseen also keeps when it arrived |

Never sent: the process ID, the region format, signposts, low power mode, the
locale, anything `identify()` was told and the on-device id.

### Handled errors

What a handled error sends:

| Part | What |
|---|---|
| Error | Its domain and code (as `NSError` has them: a Swift enum's are its type and case), its `localizedDescription` with emails, tokens, API keys, database addresses, and addresses' query strings and fragments taken out, cut to 1,000 characters, and your `context:` (up to 200), scrubbed the same way. Never `userInfo`. keroseen's API scrubs both again |
| Screen | The one your app named last (`.keroseenScreen`, `Keroseen.trackScreen`), never a view controller's title. None if you name none |
| Call stack | This thread's, from your call to `record` outward (128 frames at most), each frame as its binary's UUID and the offset into it, and the names of those binaries and of your app's own. No symbol names: keroseen names the frames from your dSYMs |
| App and device | App name, version and build, channel (debug, TestFlight, App Store), the device's model identifier (`iPhone17,1`), iOS version, SDK version |
| Time | When it was recorded, in UTC |

Never sent: the error's `userInfo`, the locale, anything `identify()` was
told, the on-device id, other threads, and anything from before the project
or your app allowed it.

**Limits.** At most 20 handled errors a launch; the same error (domain,
code, context and where it was recorded) again within a minute isn't kept.
Crash and hang reports and handled errors wait on disk together
(`Application Support/io.keroseen.sdk/diagnostics`, with core's files and
excluded from backups; 50 at most, for 7 days), go up to 10 a post within
about two seconds, and keep to Wi-Fi with `queue.wifiOnly`.

| Answer from `POST /api/app/diagnostics` | What the library does |
|---|---|
| `202` | Deletes them, the ones the API didn't take too (they'd be refused again) |
| `400`, `404`, another `4xx` | Deletes them |
| `401 app_key_invalid`, `bundle_not_allowed` | Keeps them (7 days at most) and sends nothing more; core goes quiet too, as for a report's `401`, and the next launch asks again |
| `413` | Sends them once more with only the thread that failed, else deletes them |
| `429 rate_limited` | Waits for `Retry-After` |
| `5xx`, or no answer (DNS, TLS, a timeout) | Keeps them; tries the same post again with backoff (5 s doubling to an hour, and at least a `5xx`'s `Retry-After`), and at the next launch |
| No network (offline, or not on Wi-Fi with `wifiOnly`) | Keeps them; tries again within a minute |

**Privacy manifest.** The library has its own
(`Sources/KeroseenDiagnostics/Resources/PrivacyInfo.xcprivacy`): no
tracking; no required-reason API (your app's switch, and the library's marks
for which crash reports it has seen and since when it has collected them, are
files of its own); Crash Data (crash reports) and Performance Data (hang
reports), for App Functionality and not linked to the user, as they carry no
identifier; and Other Diagnostic Data (handled errors), for App Functionality,
declared as linked to the user because an error's description or context can
hold personal data. [PRIVACY-LABELS.md](PRIVACY-LABELS.md) has the label's
answers.

**Footprint.** Over core: about 103 KB of binary and 56 KB of download
(Xcode 26.3, `scripts/footprint.sh`; [FOOTPRINT.md](FOOTPRINT.md)). It links
Apple's MetricKit, a system framework, which an app that adds the library
loads at launch; an app with core alone doesn't link it.

## TestFlight feedback, with no SDK

keroseen can also turn your testers' TestFlight screenshot and crash feedback
into reports on the same board, without this package: an admin connects App
Store Connect in **Settings › iOS app › TestFlight**.

## The example app and tests

`Example/` has a SwiftUI example app with one UIKit screen: a checkout
payment screen with secure card fields, private views, a Help menu with
Report a problem and Record a handled error (KeroseenDiagnostics), and
instrumented network calls. It sends to
`http://localhost:8787` (the local keroseen API) unless you change it in
its Settings screen.

```sh
# Unit tests (the package: core and KeroseenDiagnostics)
xcodebuild test -scheme Keroseen-Package -destination 'platform=iOS Simulator,name=iPhone 17'

# Unit tests and the app-hosted pixel tests (real drawHierarchy, real windows)
xcodebuild test -project Example/KeroseenExample.xcodeproj -scheme KeroseenExample \
  -destination 'platform=iOS Simulator,name=iPhone 17'

# End to end: the report flow and the sheet's pages against a local mock of the API
scripts/e2e.sh

# Footprint and launch budgets
scripts/footprint.sh --launch

# The privacy manifests against the code
scripts/check-privacy-manifest.py

# KeroseenDiagnostics' wire format against keroseen's own schema (needs a keroseen checkout)
KEROSEEN_REPO=../keroseen scripts/check-diagnostics-contract.sh
```

[TESTING.md](TESTING.md) says what each kind of test covers, how to measure
coverage, and the floor CI holds it to. `scripts/mock-api.py` is a stand-in
for keroseen's API on your Mac that checks each report as the API does. The Xcode project is generated from
`Example/project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen)
(`xcodegen generate` in `Example/`); the generated project is committed.

## For binding authors

Apps don't use this section. keroseen's React Native and Flutter bindings
start this SDK through a few calls an app can't see: SPI in the
`KeroseenBindings` group (`@_spi(KeroseenBindings) import Keroseen` from a
Swift package; a binding whose podspec compiles these sources sees them
directly). They're documented in
[`Sources/Keroseen/Public/Bindings.swift`](Sources/Keroseen/Public/Bindings.swift):

- `Keroseen.start(projectKey:options:framework:frameworkVersion:bindingVersion:)`:
  `X-Keroseen-SDK` then names the binding (`ios/0.1.0 react-native/1.0.0`),
  and reports carry `app_context.framework` (`{ name, version }`) when the
  API's settings list `framework` in `accepts`. Screens are only the ones
  the binding names with `trackScreen`, never a view controller.
- `Keroseen.setCaptureHook(_:)`, for a framework that draws its own canvas
  (Flutter): an async call that answers the screen with its masks painted
  in, which the SDK uses for screenshots instead of drawing the window. It
  has half a second (`captureHookTimeout`); if it fails, answers nothing or
  something the SDK can't use, or runs out of time, the screenshot is all
  grey. While one is registered there's no screen recording. Its request
  carries the app's rules: `maskMedia` is cameras, video calls and GPU
  drawing, and `maskVideo` video players, off by default; a hook that can't
  tell a player from a camera (a Flutter `Texture`) masks it if either is set,
  so there every video stays grey unless `maskMedia` is off too.
- `Keroseen.recordNetworkCall(method:url:status:durationMs:startedAt:error:requestBody:responseBody:)`,
  for network calls the framework makes outside `URLSession` (React
  Native's `fetch` and `XMLHttpRequest`), as keroseen-android's
  `recordNetworkCall`. From any thread. It keeps what `instrument(_:)`'s
  helper keeps, redacted the same way: http and https addresses only,
  trimmed, without query string, fragment, user name, password or `;` path
  parameters; bodies (`Data`, their `Content-Type`, whole or not) only
  while the project and the app allow them, text only, sensitive keys
  replaced, none over the cap or cut short; no headers. An error's text
  loses query strings, user names and passwords and email addresses. Calls
  made before the project's settings are known (before `start`, while the
  first settings are fetched, or while a first launch can't reach the API)
  are kept without bodies, the most recent `network.maxCalls` (50 before
  `start`), and dropped if the first answer says keroseen is off for the
  project. Give it the address as a URL, encoded: a `/` or `@` in a
  password breaks any parser, and an address `URL` can't read is left out
  (from iOS 17 `URL` encodes a space itself; before, an unencoded space is
  one it can't read).

  Where it differs from keroseen-android's: Android keeps no call from
  before its settings arrive; a status of 0, like anything outside 100 to
  599, is none here (Android keeps 0 to 999); and a call with an error keeps
  no status here, as the `URLSession` helper's (Android keeps both).

  ```swift
  // The React Native module, on its own queue, for each finished fetch or
  // XMLHttpRequest (a status of -1, or anything outside 100 to 599, is none):
  Keroseen.recordNetworkCall(method: method, url: url, status: status, durationMs: durationMs,
                             startedAt: Date(timeIntervalSince1970: startedAtMs / 1000), error: error)
  ```

A native app calls none of them, and sends exactly what it did before.

## Licence

MIT. See [LICENSE](LICENSE).
