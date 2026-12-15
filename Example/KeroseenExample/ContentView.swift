import Keroseen
import KeroseenDiagnostics
import SwiftUI

struct ContentView: View {
    @Binding var customBar: Bool

    var body: some View {
        NavigationView {
            List {
                Section("Shop") {
                    NavigationLink("Checkout › Payment") { PaymentView() }
                    NavigationLink("Account") { AccountView() }
                }
                Section("More") {
                    NavigationLink("Sign in (UIKit)") { SignInScreen().navigationTitle("Sign in").navigationBarTitleDisplayMode(.inline) }
                    NavigationLink("Network calls") { NetworkView() }
                    Button("Race days with their own bar") { customBar = true }
                    NavigationLink("Settings") { SettingsView() }
                }
                Section {
                    Button("Report a problem") { Keroseen.showReporter() }
                } footer: {
                    Text("Or shake your phone. In the Simulator, use this button or the Help menu.")
                }
            }
            .navigationTitle("Meridian Health")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { HelpMenu() }
            }
            .keroseenScreen("Home")
        }
        .navigationViewStyle(.stack)
    }
}

/// A handled error the example app records (Help › Record a handled error).
enum CheckoutError: LocalizedError {
    case cardDeclined

    var errorDescription: String? { "The card was declined. Receipt to ana@example.com" }
}

/// A crash and a hang in functions of known names, for checking crash and
/// hang reports end to end on a device: once the app's dSYM is uploaded, the
/// project's Errors tab names `DeviceChecks.crash()` and `DeviceChecks.hang()`.
enum DeviceChecks {
    /// Array index out of range: `Swift runtime failure: Index out of range`.
    @inline(never)
    static func crash() {
        let empty: [Int] = []
        print(empty[Int.random(in: 1...2)])
    }

    /// The same crash 300 calls deep, for a stack deeper than the 128 frames
    /// a thread is sent with (and than JSON's limits, at about 250).
    @inline(never)
    static func crashDeep(_ depth: Int = 300) -> Int {
        if depth == 0 {
            crash()
            return 0
        }
        // Work after the call, so the recursion isn't turned into a loop.
        return crashDeep(depth - 1) &+ Int.random(in: 0...1)
    }

    /// The main thread busy for 5 seconds. MetricKit reports a hang only where
    /// hang detection is on (Settings › Developer › Hang Detection) or the
    /// device is in Apple's sampling group.
    @inline(never)
    static func hang() {
        let end = Date().addingTimeInterval(5)
        var turns = 0
        while Date() < end { turns &+= 1 }
        Keroseen.log("The main thread was busy for 5 seconds (\(turns) turns)", level: .info)
    }
}

/// The app's own Help menu, with keroseen's entry in it.
struct HelpMenu: View {
    /// The app's own switch for KeroseenDiagnostics, as an app's privacy settings would offer it.
    @AppStorage("example.diagnosticsAllowed") private var diagnosticsAllowed = true

    var body: some View {
        Menu {
            KeroseenReportButton()
            Button {
                Keroseen.showMaskPreview()
            } label: {
                Label("Preview what's masked", systemImage: "eye.slash")
            }
            Button {
                Keroseen.report("Silent report from the example app's Help menu", severity: .minor)
            } label: {
                Label("Send a silent report", systemImage: "paperplane")
            }
            Button {
                // What an app's catch block does: grouped on the Errors tab, nothing on the board.
                KeroseenDiagnostics.record(CheckoutError.cardDeclined, context: "Checkout")
            } label: {
                Label("Record a handled error", systemImage: "exclamationmark.triangle")
            }
            // For the device checks (RELEASING.md): MetricKit reports these at
            // the app's next launch. Open the app from the Home Screen, not
            // from Xcode, whose debugger catches the crash first.
            Button(role: .destructive) {
                DeviceChecks.crash()
            } label: {
                Label("Crash the app", systemImage: "bolt.trianglebadge.exclamationmark")
            }
            Button(role: .destructive) {
                _ = DeviceChecks.crashDeep()
            } label: {
                Label("Crash 300 calls deep", systemImage: "square.stack.3d.down.right")
            }
            Button {
                DeviceChecks.hang()
            } label: {
                Label("Hang for 5 seconds", systemImage: "hourglass")
            }
            Button {
                diagnosticsAllowed.toggle()
                KeroseenDiagnostics.setCollectionAllowed(diagnosticsAllowed)
            } label: {
                Label(diagnosticsAllowed ? "Stop crash reports from this device" : "Allow crash reports from this device",
                      systemImage: diagnosticsAllowed ? "hand.raised" : "checkmark.shield")
            }
        } label: {
            Image(systemName: "questionmark.circle")
        }
        .accessibilityLabel("Help")
    }
}

/// The design's checkout screen: the Pay button stays grey (the bug a
/// tester would report), and the card fields are always masked.
struct PaymentView: View {
    @State private var number = "4242 4242 4242 4242"
    @State private var expiry = "12/29"
    @State private var cvc = "123"

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Telehealth consultation").font(.footnote).foregroundColor(.secondary)
                    Text("$40.00").font(.largeTitle.bold())
                    Text("Dr Ana Lim · Tue 4 Nov, 10:30").font(.footnote).foregroundColor(.secondary)
                }
                .padding(.vertical, 6)
            }
            Section("Card") {
                HStack {
                    Text("Number").frame(width: 80, alignment: .leading)
                    TextField("Card number", text: $number)
                        .textContentType(.creditCardNumber)
                        .keyboardType(.numberPad)
                }
                HStack {
                    Text("Expiry").frame(width: 80, alignment: .leading)
                    TextField("MM/YY", text: $expiry)
                }
                HStack {
                    Text("CVC").frame(width: 80, alignment: .leading)
                    SecureField("CVC", text: $cvc)
                        .keyboardType(.numberPad)
                }
            }
            Section {
                Button("Pay $40.00") {}
                    .disabled(true)
                    .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Payment")
        .navigationBarTitleDisplayMode(.inline)
        .keroseenScreen("Checkout › Payment", title: "Payment")
        .onAppear { Keroseen.log("Payment opened with a saved card", level: .info) }
    }
}

/// Private views: the balance and the account number are masked in every
/// screenshot and recording.
struct AccountView: View {
    @State private var email = "ana@example.com"

    var body: some View {
        Form {
            Section("Profile") {
                LabeledRow(title: "Name", value: "Ana Lim")
                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
            }
            Section("Balance") {
                Text("$12,480.22")
                    .font(.title.bold())
                    .keroseenPrivate()
                KeroseenPrivate {
                    LabeledRow(title: "Account", value: "062-000 1234 5678")
                }
            }
            Section {
                Button("Identify as Ana") {
                    Keroseen.identify(email: "ana@example.com", name: "Ana Lim")
                }
                Button("Forget who I am") {
                    Keroseen.identify(email: nil)
                }
            } footer: {
                Text("Reports are anonymous until the app calls Keroseen.identify(email:name:).")
            }
        }
        .navigationTitle("Account")
        .keroseenScreen("Account")
    }
}

struct LabeledRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.secondary)
        }
    }
}

struct SettingsView: View {
    @State private var apiBase = ExampleSettings.current.apiBase.absoluteString
    @State private var projectKey = ExampleSettings.current.projectKey
    @State private var button = ExampleSettings.current.buttonName
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                TextField("API base", text: $apiBase)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                TextField("Project key", text: $projectKey)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                Picker("Floating button", selection: $button) {
                    ForEach(["compact", "edge", "branded", "off"], id: \.self) { Text($0.capitalized).tag($0) }
                }
            } header: {
                Text("keroseen")
            } footer: {
                Text("The local API is http://localhost:8787. With the floating button off, Race days has keroseen's button in its navigation bar. Changes apply the next time the app starts. SDK \(Keroseen.sdkVersion).")
            }
            Button(saved ? "Saved. Restart the app." : "Save") {
                guard let url = URL(string: apiBase) else { return }
                ExampleSettings(apiBase: url, projectKey: projectKey, buttonName: button).save()
                saved = true
            }
        }
        .navigationTitle("Settings")
        .keroseenScreen("Settings")
    }
}
