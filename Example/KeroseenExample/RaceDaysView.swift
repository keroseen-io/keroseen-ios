import Keroseen
import SwiftUI

/// A race-day list in the style of a racing club's app, for the floating
/// button's placement above a tab bar and above an app's own floating bar.
struct RaceDay: Identifiable {
    let id: Int
    let date: String
    let badge: String?
    let title: String
    let detail: String
    let color: Color
    let symbol: String

    static let all: [RaceDay] = [
        RaceDay(id: 1, date: "TUE 3 NOV", badge: "TODAY", title: "Melbourne Cup Day", detail: "The race that stops a nation",
                color: .pink, symbol: "trophy"),
        RaceDay(id: 2, date: "WED 4 NOV", badge: "ON SALE", title: "Oaks Club Lunch", detail: "Palladium · 12pm to 3pm",
                color: .purple, symbol: "fork.knife"),
        RaceDay(id: 3, date: "THU 5 NOV", badge: "ON SALE", title: "Oaks Day", detail: "Ladies Day · Flemington",
                color: .orange, symbol: "sun.max"),
        RaceDay(id: 4, date: "SAT 7 NOV", badge: "ON SALE", title: "Champions Stakes Day", detail: "Family Day · Flemington",
                color: .green, symbol: "flag.checkered"),
        RaceDay(id: 5, date: "SAT 14 NOV", badge: nil, title: "Twilight Races", detail: "Gates open 3pm",
                color: .indigo, symbol: "moon.stars"),
        RaceDay(id: 6, date: "SAT 21 NOV", badge: nil, title: "Members' Raceday", detail: "Members' Grandstand",
                color: .teal, symbol: "person.2"),
        RaceDay(id: 7, date: "SAT 28 NOV", badge: nil, title: "Summer Racing Opens", detail: "Eight races from 12:40pm",
                color: .red, symbol: "sparkles"),
        RaceDay(id: 8, date: "SAT 5 DEC", badge: nil, title: "Christmas Raceday", detail: "Carols on the lawn",
                color: .mint, symbol: "gift"),
    ]
}

struct RaceDayRow: View {
    let day: RaceDay

    var body: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 10)
                .fill(day.color.opacity(0.85))
                .frame(width: 64, height: 64)
                .overlay(Image(systemName: day.symbol).font(.title2).foregroundColor(.white))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(day.date).font(.caption.weight(.medium)).foregroundColor(.secondary)
                    if let badge = day.badge {
                        Text(badge).font(.caption2.bold()).foregroundColor(.white)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(badge == "TODAY" ? Color.indigo : Color.green, in: RoundedRectangle(cornerRadius: 4))
                    }
                }
                Text(day.title).font(.headline)
                Text(day.detail).font(.subheadline).foregroundColor(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            // Blue whatever the accent, so a UI test can tell keroseen's icon from them.
            Image(systemName: day.id == 1 ? "star.fill" : "star").foregroundColor(.blue).accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }
}

struct RaceDayList: View {
    var body: some View {
        List {
            Section("November 2026") {
                ForEach(RaceDay.all.prefix(7)) { RaceDayRow(day: $0) }
            }
            Section("December 2026") {
                ForEach(RaceDay.all.dropFirst(7)) { RaceDayRow(day: $0) }
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// The second tab. With the floating button off, keroseen's own button sits
/// in the navigation bar, as an app would put it there.
struct RaceDaysView: View {
    private let ownButton = ExampleSettings.current.button == .off

    var body: some View {
        NavigationView {
            RaceDayList()
                .navigationTitle("Race days")
                .toolbar {
                    ToolbarItemGroup(placement: .navigationBarLeading) {
                        if ownButton { KeroseenReportButton() }
                    }
                    ToolbarItemGroup(placement: .navigationBarTrailing) {
                        Button {} label: { Image(systemName: "star") }.accessibilityLabel("Favourites")
                        Button {} label: { Image(systemName: "magnifyingglass") }.accessibilityLabel("Search")
                    }
                }
                .keroseenScreen("Race days")
        }
        .navigationViewStyle(.stack)
    }
}

/// An app with its own floating bottom bar instead of a tab bar, like a
/// racing club's: keroseen can't see it, so the app says how much room it
/// takes (`Keroseen.floatingButtonInsets`), and the button sits above it.
struct CustomBarView: View {
    @Environment(\.dismiss) private var dismiss
    /// The bar's height (56) and its gap above the safe area (8).
    static let barRoom: CGFloat = 64

    var body: some View {
        NavigationView {
            RaceDayList()
                .safeAreaInset(edge: .bottom) { bar }
                .navigationTitle("Race days")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) { Button("Close") { dismiss() } }
                }
                .keroseenScreen("Race days › Own bar")
        }
        .navigationViewStyle(.stack)
        .onAppear { Keroseen.floatingButtonInsets = UIEdgeInsets(top: 0, left: 0, bottom: Self.barRoom, right: 0) }
        .onDisappear { Keroseen.floatingButtonInsets = .zero }
    }

    private var bar: some View {
        HStack {
            ForEach(["house", "calendar", "mappin.and.ellipse", "ticket", "person"], id: \.self) { symbol in
                Image(systemName: symbol)
                    .font(.title3)
                    .frame(maxWidth: .infinity)
                    .foregroundColor(symbol == "calendar" ? .accentColor : .secondary)
            }
        }
        .frame(height: 56)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The app's own tab bar")
    }
}
