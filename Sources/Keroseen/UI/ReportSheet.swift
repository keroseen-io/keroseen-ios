import SwiftUI
import UIKit

/// What the sheet asks its presenter to do.
@MainActor
struct ReportActions {
    var cancel: () -> Void
    var markUp: () -> Void
    var record: () -> Void
    var removeRecording: () -> Void
    var removeVoice: () -> Void
    var review: () -> Void
    var send: () -> Void
}

/// The report sheet: "Report a problem", then "Check and send", with a page
/// that lists everything that's sent.
struct ReportFlowView: View {
    enum Step { case compose, review, details }

    @ObservedObject var draft: ReportDraft
    @ObservedObject var voice: VoiceNoteRecorder
    let actions: ReportActions
    @State private var step: Step = .compose
    /// Read here and handed down: an `@Environment` in each view costs the
    /// SDK about 2 KB of code apiece.
    private var text: ContentSizeCategory { ContentSizeCategory(draft.textSize) ?? .large }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground).ignoresSafeArea()
            Group {
                switch step {
                case .compose:
                    ComposeView(draft: draft, voice: voice, actions: actions, text: text, review: {
                        actions.review()
                        withAnimation(.easeInOut(duration: 0.25)) { step = .review }
                    })
                    .transition(.move(edge: .leading))
                case .review:
                    ReviewView(draft: draft, actions: actions, text: text,
                               back: { withAnimation(.easeInOut(duration: 0.25)) { step = .compose } },
                               details: { withAnimation(.easeInOut(duration: 0.25)) { step = .details } })
                        .transition(.move(edge: .trailing))
                case .details:
                    DetailsView(draft: draft, text: text, done: { withAnimation(.easeInOut(duration: 0.25)) { step = .review } })
                        .transition(.move(edge: .trailing))
                }
            }
            // A readable column, centred: on an iPad the sheet is far wider
            // than a phone, and rows stretched across it are hard to follow.
            .frame(maxWidth: 560)
        }
        .accentColor(Color(draft.accent))
        // A swipe can't discard a report with something in it; the
        // presenter asks instead.
        .interactiveDismissDisabled(draft.hasContent)
    }
}

// MARK: - Pieces

/// The sheet's small secondary text (`Theme.quietText`, 4.5:1 or more).
extension Color {
    static let quiet = Color(Theme.quietText)
}

extension ContentSizeCategory {
    /// A text style's line height at this size, for frames that grow with
    /// the text (cheaper in the SDK's binary than `@ScaledMetric`).
    func lineHeight(_ style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(self))).lineHeight
    }
}

struct SheetHeader: View {
    let leading: String
    let title: String
    /// The text size (`ReportFlowView` reads it).
    let text: ContentSizeCategory
    let action: () -> Void

    var body: some View {
        // At the accessibility sizes the title can't fit beside the button
        // without running into it, so it goes under it, leading.
        let stacked = text.isAccessibilityCategory
        ZStack(alignment: stacked ? .topLeading : .leading) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .lineLimit(stacked ? nil : 2)
                .multilineTextAlignment(stacked ? .leading : .center)
                .frame(maxWidth: .infinity, alignment: stacked ? .leading : .center)
                .padding(stacked ? EdgeInsets(top: text.lineHeight(.body) + 4, leading: 0, bottom: 0, trailing: 0)
                                 : EdgeInsets(top: 0, leading: 90, bottom: 0, trailing: 90))
            Button(leading, action: action)
                .font(.body)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .padding(.top, 6)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    let accent: Color
    var isEnabled = true
    var height: CGFloat = 52

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, accent: accent, height: height, isEnabled: isEnabled)
    }

    private struct PrimaryButtonBody: View {
        let configuration: Configuration
        let accent: Color
        let height: CGFloat
        let isEnabled: Bool

        var body: some View {
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: height)
                .padding(.horizontal, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(isEnabled ? accent : Color(.tertiarySystemFill)))
                .foregroundColor(isEnabled ? .white : Color(.secondaryLabel))
                .opacity(configuration.isPressed ? 0.8 : 1)
                // As tall as its whole label, even with the keyboard up at the
                // largest sizes: the scrolling part above gives way instead.
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundColor(.primary)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// One of the sheet's actions: an icon of a fixed width, then its name.
struct ActionRow<Icon: View>: View {
    let title: String
    /// Grows with the text, so a large symbol doesn't run into the name.
    var iconWidth: CGFloat = 22
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon().frame(width: iconWidth).accessibilityHidden(true)
            Text(title)
        }
    }
}

/// The keroseen flame, from the same blocks and colours as the dashboard's
/// (LogoMark.tsx), except the base block: the text colour here, so it reads in
/// light and dark, where the brand mark's is white.
struct KeroseenMark: View {
    var body: some View {
        GeometryReader { geo in
            let scale = geo.size.height / LogoMark.size.height
            ForEach(LogoMark.blocks.indices, id: \.self) { i in
                let b = LogoMark.blocks[i]
                (b.tone == .base ? Color.primary : Color(LogoMark.color(b.tone)))
                    .frame(width: b.rect.width * scale, height: b.rect.height * scale)
                    .offset(x: b.rect.minX * scale, y: b.rect.minY * scale)
            }
        }
        .aspectRatio(LogoMark.size, contentMode: .fit)
    }
}

/// Who made the sheet, quietly: the mark and name, below the main button.
struct KeroseenFooter: View {
    var body: some View {
        HStack(spacing: 5) {
            KeroseenMark().frame(height: 15)
            Text(verbatim: "keroseen").font(.caption.weight(.semibold)).foregroundColor(.quiet)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.string("sheet.footer"))
    }
}

/// A `UITextView` with a placeholder, so the note looks like the design and
/// supports Dynamic Type and VoiceOver properly on iOS 15.
struct NoteEditor: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .secondarySystemGroupedBackground
        view.layer.cornerRadius = 12
        view.textContainerInset = UIEdgeInsets(top: 12, left: 10, bottom: 12, right: 10)
        view.delegate = context.coordinator
        view.accessibilityLabel = L10n.string("sheet.note.label")
        view.accessibilityHint = placeholder
        let label = UILabel()
        label.text = placeholder
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .placeholderText
        label.numberOfLines = 0
        label.isAccessibilityElement = false
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 15),
            label.widthAnchor.constraint(equalTo: view.widthAnchor, constant: -30),
        ])
        context.coordinator.placeholder = label
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if view.text != text { view.text = text }
        context.coordinator.placeholder?.isHidden = !text.isEmpty
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        weak var placeholder: UILabel?

        init(text: Binding<String>) { self.text = text }

        /// The API takes a note of up to 2000 characters.
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            let current = textView.text as NSString
            return current.replacingCharacters(in: range, with: text).utf16.count <= WireLimits.comment
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            placeholder?.isHidden = !textView.text.isEmpty
        }
    }
}

// MARK: - Compose

struct ComposeView: View {
    @ObservedObject var draft: ReportDraft
    @ObservedObject var voice: VoiceNoteRecorder
    let actions: ReportActions
    let text: ContentSizeCategory
    let review: () -> Void

    private var accent: Color { Color(draft.accent) }
    /// The action icons' column: 22 points, and as wide as the largest symbols (about 0.85 of a line).
    private var iconWidth: CGFloat { max(22, text.lineHeight(.subheadline) * 0.9) }
    /// A phone's screenshot 118 points wide; a wider one, an iPad's, about
    /// 180 (256 points tall). From the shot's own shape, not the size class.
    private var thumbnailWidth: CGFloat {
        let shape = draft.image.size.width / max(draft.image.size.height, 1)
        return shape > 0.6 ? min(180, 256 * shape) : 118
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(leading: L10n.string("sheet.cancel"), title: L10n.string("sheet.title"), text: text, action: actions.cancel)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // First, so what's being typed stays clear of the keyboard.
                    NoteEditor(text: $draft.note, placeholder: L10n.string("sheet.note.placeholder"))
                        // Two lines of its text and the insets, so the placeholder
                        // (two lines at the largest sizes) is never cut off: 120
                        // points up to the first accessibility size, 166 at the largest.
                        .frame(minHeight: max(120, text.lineHeight(.body) * 2 + 40))
                    if text.isAccessibilityCategory {
                        // The actions first, so the largest text doesn't push
                        // them below the fold; the screenshot, kept short, after.
                        VStack(alignment: .leading, spacing: 12) {
                            buttons
                            thumbnail.frame(maxWidth: 160, maxHeight: 200, alignment: .leading)
                        }
                    } else {
                        HStack(alignment: .top, spacing: 14) {
                            thumbnail.frame(width: thumbnailWidth)
                            buttons
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
            // Held at the bottom, so the next step is always in the same place.
            VStack(spacing: 10) {
                Button(L10n.string("sheet.review"), action: review)
                    .buttonStyle(PrimaryButtonStyle(accent: accent, isEnabled: draft.canReview))
                    .disabled(!draft.canReview)
                    .accessibilityHint(draft.canReview ? "" : L10n.string("sheet.review.hint.empty"))
                KeroseenFooter()
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
    }

    private var thumbnail: some View {
        Button(action: actions.markUp) {
            Image(uiImage: draft.image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string(draft.capture.failedClosed ? "sheet.thumbnail.failed" : "sheet.thumbnail"))
        .accessibilityHint(L10n.string("sheet.markup.hint"))
    }

    private var buttons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: actions.markUp) {
                ActionRow(title: L10n.string("sheet.markup"), iconWidth: iconWidth) {
                    Image(systemName: "pencil.tip.crop.circle").foregroundColor(accent)
                }
            }
            .buttonStyle(CardButtonStyle())
            .accessibilityHint(L10n.string("sheet.markup.hint"))
            if draft.settings.screenRecording {
                if let recording = draft.recording {
                    HStack(spacing: 8) {
                        Image(systemName: "video.fill").foregroundColor(.secondary).accessibilityHidden(true)
                        Text(L10n.format("sheet.recording.attached", Duration.clock(recording.seconds)))
                            .font(.subheadline)
                        Spacer(minLength: 4)
                        Button(action: actions.removeRecording) {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.secondary).imageScale(.large)
                        }
                        .accessibilityLabel(L10n.string("sheet.recording.remove"))
                    }
                    .frame(minHeight: 46)
                    .padding(.horizontal, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                } else {
                    Button(action: actions.record) {
                        ActionRow(title: L10n.string("sheet.record"), iconWidth: iconWidth) {
                            Circle().fill(Color(.systemRed)).frame(width: 12, height: 12)
                        }
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityHint(L10n.string("sheet.record.hint"))
                }
            }
            if draft.settings.voiceNotes { voiceRow }
            Text(L10n.string("sheet.masked"))
                .font(.footnote)
                .foregroundColor(.quiet)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var voiceRow: some View {
        HStack(spacing: 12) {
            switch voice.state {
            case .recording:
                Circle().fill(Color(.systemRed)).frame(width: 12, height: 12).accessibilityHidden(true)
                Text(L10n.format("sheet.voice.recording", Duration.clock(voice.elapsed)))
                    .font(.body.monospacedDigit())
                Spacer()
                Button(L10n.string("sheet.voice.stop")) { voice.stop() }
                    .font(.headline)
                    .accessibilityLabel(L10n.string("sheet.voice.stop.label"))
            case .denied:
                Image(systemName: "mic.slash").foregroundColor(.secondary).accessibilityHidden(true)
                Text(L10n.string("sheet.voice.denied")).font(.footnote).foregroundColor(.quiet)
                Spacer(minLength: 0)
            default:
                if let clip = draft.voice {
                    Button { voice.togglePlayback(clip) } label: {
                        Image(systemName: voice.playing ? "pause.fill" : "play.fill")
                            .foregroundColor(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(accent))
                    }
                    .accessibilityLabel(L10n.string(voice.playing ? "sheet.voice.pause" : "sheet.voice.play"))
                    Text(L10n.format("sheet.voice.saved", Duration.clock(clip.seconds)))
                    Spacer()
                    Button(action: actions.removeVoice) {
                        Image(systemName: "trash").foregroundColor(.secondary)
                    }
                    .accessibilityLabel(L10n.string("sheet.voice.delete"))
                } else {
                    Button { voice.start() } label: {
                        ActionRow(title: L10n.string("sheet.talk"), iconWidth: iconWidth) {
                            Image(systemName: "mic.fill").foregroundColor(accent)
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(voice.state == .requesting)
                    .accessibilityHint(L10n.string("sheet.talk.hint"))
                }
            }
        }
        .frame(minHeight: 46)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

// MARK: - Check and send

struct ReviewView: View {
    @ObservedObject var draft: ReportDraft
    let actions: ReportActions
    let text: ContentSizeCategory
    let back: () -> Void
    let details: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(leading: L10n.string("review.back"), title: L10n.string("review.title"), text: text, action: back)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.string("review.intro"))
                        .font(.subheadline)
                        .foregroundColor(.quiet)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                            if index > 0 { Divider().padding(.leading, 16) }
                            // Two lines hold a few words at the largest sizes.
                            ReviewRow(row: row, lines: text.isAccessibilityCategory ? 6 : 2)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))

                    if let who = reporterText {
                        Text(L10n.format("review.identity", who))
                            .font(.footnote)
                            .foregroundColor(.quiet)
                            .padding(.horizontal, 4)
                    }
                    Button(L10n.string("review.details"), action: details)
                        .font(.subheadline)
                        .padding(.horizontal, 4)

                    Button(draft.sending ? L10n.string("review.sending") : L10n.string("review.send"), action: actions.send)
                        .buttonStyle(PrimaryButtonStyle(accent: Color(draft.accent), isEnabled: !(draft.sending || !draft.canSend)))
                        .disabled(draft.sending || !draft.canSend)
                        .accessibilityHint(draft.canSend ? "" : L10n.string("review.send.hint"))
                        .padding(.top, 4)
                    if !draft.canSend {
                        Text(L10n.string("review.send.hint"))
                            .font(.footnote)
                            .foregroundColor(.quiet)
                            .frame(maxWidth: .infinity)
                    }
                    VStack(spacing: 2) {
                        Text(footer)
                        if draft.settings.keroiqEnabled { Text(L10n.string("review.footer.keroiq")) }
                    }
                    .font(.footnote)
                    .foregroundColor(.quiet)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
    }

    private var footer: String {
        let name = draft.settings.projectName
        return name.isEmpty ? L10n.string("review.footer.unnamed") : L10n.format("review.footer", name)
    }

    private var reporterText: String? {
        let r = draft.context.reporter
        switch (r.name, r.email) {
        case let (name?, email?): return "\(name) (\(email))"
        case let (name?, nil): return name
        case let (nil, email?): return email
        default: return nil
        }
    }

    /// What the voice note's row says under its title: that keroseen turns it
    /// into text, only where it does (`voice_transcription`); otherwise nothing.
    static func voiceDetail(_ settings: EffectiveSettings) -> String? {
        settings.voiceTranscription ? L10n.string("review.voice.detail") : nil
    }

    struct Row {
        var title: String
        /// The line under the title, if there's something to say.
        var detail: String?
        var isOn: Binding<Bool>
    }

    /// Each row of the check step, as it's drawn. Not private, so a unit test
    /// can read what a row says (SheetTests).
    var rows: [Row] {
        var out: [Row] = []
        let inc = $draft.include
        let c = draft.context
        out.append(Row(title: L10n.string("review.screenshot"),
                       detail: draft.include.screenshot ? L10n.string(draft.hasMarkup ? "review.screenshot.markup" : "review.screenshot.plain") : L10n.string("review.screenshot.off"),
                       isOn: inc.screenshot))
        let note = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
        out.append(Row(title: L10n.string("review.note"), detail: note.isEmpty ? L10n.string("review.note.empty") : note, isOn: inc.note))
        if let voice = draft.voice {
            out.append(Row(title: L10n.format("review.voice", Duration.clock(voice.seconds)), detail: Self.voiceDetail(draft.settings), isOn: inc.voice))
        }
        if let recording = draft.recording {
            out.append(Row(title: L10n.format("review.recording", Duration.clock(recording.seconds)), detail: L10n.string("review.recording.detail"), isOn: inc.recording))
        }
        let a = c.appContext
        out.append(Row(title: L10n.string("review.device"),
                       detail: draft.include.device ? "\(a.deviceModel) · \(a.osName) \(a.osVersion) · \(a.appVersion) (\(a.appBuild))" : L10n.string("review.device.off"),
                       isOn: inc.device))
        let screens = c.trail.filter { $0.type == .navigate }.count
        let taps = c.trail.filter { $0.type == .click }.count
        out.append(Row(title: L10n.string("review.trail"),
                       detail: L10n.format("review.trail.detail", L10n.count("count.screens", screens), L10n.count("count.taps", taps)),
                       isOn: inc.trail))
        if !c.network.isEmpty {
            out.append(Row(title: L10n.string("review.network"),
                           detail: L10n.format(c.networkBodies ? "review.network.detail.bodies" : "review.network.detail", L10n.count("count.calls", c.network.count)),
                           isOn: inc.network))
        }
        if !c.logs.isEmpty {
            out.append(Row(title: L10n.string("review.logs"), detail: L10n.format("review.logs.detail", L10n.count("count.lines", c.logs.count)), isOn: inc.logs))
        }
        out.append(Row(title: L10n.string("review.disk"),
                       detail: c.diskFreeMb.map { ByteCountFormatter.string(fromByteCount: Int64($0) * 1_048_576, countStyle: .file) } ?? L10n.string("review.disk.unknown"),
                       isOn: inc.disk))
        return out
    }
}

private struct ReviewRow: View {
    let row: ReviewView.Row
    let lines: Int

    var body: some View {
        Toggle(isOn: row.isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.body)
                if let detail = row.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundColor(.quiet)
                        .lineLimit(lines)
                }
            }
        }
        .toggleStyle(SwitchToggleStyle(tint: Color(.systemGreen)))
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }
}

// MARK: - Everything that's sent

struct DetailsView: View {
    @ObservedObject var draft: ReportDraft
    let text: ContentSizeCategory
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(leading: L10n.string("review.back"), title: L10n.string("details.title"), text: text, action: done)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    let input = ReportBuilder.input(draft.parts(guestToken: nil), include: draft.include)
                    if draft.include.screenshot {
                        Image(uiImage: draft.image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 280)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .accessibilityLabel(L10n.string("sheet.thumbnail"))
                            .frame(maxWidth: .infinity)
                    }
                    section(L10n.string("review.note"), [input.comment.isEmpty ? L10n.string("review.note.empty") : input.comment])
                    section(L10n.string("details.screen"), [input.screenName])
                    section(L10n.string("details.app"), Self.appLines(input.appContext))
                    section(L10n.string("details.device"), Self.deviceLines(input.appContext))
                    section(L10n.string("review.trail"), (input.screenTrail ?? []).map(\.description))
                    section(L10n.string("review.network"), (input.networkLog ?? []).flatMap { call -> [String] in
                        var lines = ["\(call.method) \(call.url) · \(call.status.map(String.init) ?? "–") · \(call.durationMs) ms"]
                        if let body = call.requestBody { lines.append("  " + L10n.format("details.request", String(body.prefix(300)))) }
                        if let body = call.responseBody { lines.append("  " + L10n.format("details.response", String(body.prefix(300)))) }
                        return lines
                    })
                    section(L10n.string("review.logs"), (input.appLogs ?? []).map { "[\($0.level.rawValue)] \($0.message)" })
                    section(L10n.string("details.reporter"), [[input.authorName, input.authorEmail].compactMap { $0 }.joined(separator: " · ")].filter { !$0.isEmpty }.ifEmpty(L10n.string("details.anonymous")))
                }
                .padding(16)
            }
        }
    }

    static func appLines(_ a: AppContext) -> [String] {
        var lines = ["\(a.appName ?? a.bundleId) \(a.appVersion) (\(a.appBuild))", a.bundleId, a.channel.label, "keroseen \(a.sdkVersion)"]
        // A binding's framework, as it's sent: "react_native 0.88.1", "flutter".
        if let framework = a.framework, let name = framework["name"] ?? nil {
            lines.append((framework["version"] ?? nil).map { name + " " + $0 } ?? name)
        }
        return lines
    }

    /// The device's fields as they're sent, with the last minute's readings
    /// as ranges (free memory, heat).
    static func deviceLines(_ a: AppContext) -> [String] {
        var lines = ["\(a.deviceModel) · \(a.osName) \(a.osVersion)", "\(Int(a.screenWidth)) × \(Int(a.screenHeight)) @\(Int(a.screenScale))x"]
        if let v = a.locale { lines.append(v) }
        if let v = a.orientation { lines.append(v.rawValue) }
        if let v = a.networkType { lines.append(v.rawValue) }
        if let v = a.batteryLevel { lines.append("\(Int(v * 100))%") }
        if let v = a.lowPowerMode, v { lines.append(L10n.string("details.device.lowpower")) }
        if let v = a.memoryFreeMb { lines.append(L10n.format("details.device.memory", v)) }
        if let v = a.diskFreeMb { lines.append(L10n.format("details.device.storage", v)) }
        if let profile = a.deviceProfile, !profile.isEmpty {
            lines.append(L10n.format("details.profile", L10n.count("count.readings", profile.count)))
            var memory = (low: Int.max, high: Int.min), heat = (low: 3, high: -1)
            for reading in profile {
                if let m = reading["memory_free_mb"] { memory = (min(memory.low, m), max(memory.high, m)) }
                if let t = reading["thermal_level"].map({ min(max($0, 0), 3) }) { heat = (min(heat.low, t), max(heat.high, t)) }
            }
            if memory.low <= memory.high {
                lines.append("  " + (memory.low == memory.high ? L10n.format("details.device.memory", memory.low) : L10n.format("details.profile.memory", memory.low, memory.high)))
            }
            if heat.low <= heat.high {
                lines.append("  " + (heat.low == heat.high ? L10n.format("details.profile.heat.one", thermal(heat.low)) : L10n.format("details.profile.heat", thermal(heat.low), thermal(heat.high))))
            }
        }
        return lines
    }

    /// iOS's thermal state, 0 nominal to 3 critical, in words.
    private static func thermal(_ level: Int) -> String {
        L10n.string(["thermal.nominal", "thermal.fair", "thermal.serious", "thermal.critical"][level])
    }

    @ViewBuilder private func section(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if lines.isEmpty {
                Text(L10n.string("details.none")).font(.subheadline).foregroundColor(.quiet)
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line).font(.subheadline).foregroundColor(.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private extension Array where Element == String {
    func ifEmpty(_ fallback: String) -> [String] { isEmpty ? [fallback] : self }
}
