import AppKit
import SwiftUI
import WorkbenchCore

enum PopupKey {
    static let left = "popup.left"
    static let top = "popup.top"
}

final class PopupPanel: NSPanel {
    static let width: CGFloat = 344
    static let margin: CGFloat = 8

    private var watchers: [Task<Void, Never>] = []
    private var height: CGFloat = 0
    private var isPlacing = false
    private var anchor: CGPoint? {
        didSet {
            if let anchor {
                UserDefaults.standard.set(anchor.x, forKey: PopupKey.left)
                UserDefaults.standard.set(anchor.y, forKey: PopupKey.top)
            } else {
                UserDefaults.standard.removeObject(forKey: PopupKey.left)
                UserDefaults.standard.removeObject(forKey: PopupKey.top)
            }
        }
    }

    init(session: AppSession) {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        animationBehavior = .none
        ignoresMouseEvents = true
        let defaults = UserDefaults.standard
        if defaults.object(forKey: PopupKey.left) != nil {
            anchor = CGPoint(x: defaults.double(forKey: PopupKey.left), y: defaults.double(forKey: PopupKey.top))
        }
        let content = NSHostingView(
            rootView: PopupContent(
                session: session, fit: { [weak self] height in self?.fit(height) },
                home: { [weak self] in self?.goHome() }))
        content.sizingOptions = []
        contentView = content
        place()
        watchers = [
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(
                    named: NSApplication.didChangeScreenParametersNotification)
                {
                    self?.place()
                }
            },
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(
                    named: NSWindow.didMoveNotification, object: self)
                {
                    self?.moved()
                }
            },
        ]
        orderFrontRegardless()
    }

    deinit { for watcher in watchers { watcher.cancel() } }

    override var canBecomeKey: Bool { false }

    static func frame(size: CGSize, anchor: CGPoint?, in area: CGRect) -> CGRect {
        let height = max(size.height, 1)
        guard let anchor else {
            return CGRect(
                x: area.maxX - size.width - margin, y: area.maxY - height - margin, width: size.width, height: height)
        }
        let left = min(max(anchor.x, area.minX), area.maxX - size.width)
        let top = min(max(anchor.y, area.minY + height), area.maxY)
        return CGRect(x: left, y: top - height, width: size.width, height: height)
    }

    private func fit(_ height: CGFloat) {
        self.height = height
        ignoresMouseEvents = height < 1
        place()
    }

    private func goHome() {
        anchor = nil
        place()
    }

    private func moved() {
        guard !isPlacing, height >= 1 else { return }
        anchor = CGPoint(x: frame.minX, y: frame.maxY)
    }

    private func place() {
        let screens = NSScreen.screens
        let screen = anchor.flatMap { point in screens.first { $0.frame.insetBy(dx: -1, dy: -1).contains(point) } }
        guard let area = (screen ?? NSScreen.main)?.visibleFrame else { return }
        isPlacing = true
        setFrame(Self.frame(size: CGSize(width: Self.width, height: height), anchor: anchor, in: area), display: true)
        isPlacing = false
    }
}

struct PopupContent: View {
    let session: AppSession
    let fit: (CGFloat) -> Void
    let home: () -> Void
    @AppStorage(IslandKey.style) private var style = AlertStyle.notch
    @State private var dismissed: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(PopupSchedule(starts: session.today.meetings.meetings.map(\.start))) { context in
            let cards = cards(at: context.date)
            VStack(alignment: .trailing, spacing: Space.s) {
                ForEach(cards) { card in
                    PopupCardView(card: card, now: context.date, act: { act($0, on: card) })
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .padding(Space.m)
            .frame(width: PopupPanel.width, alignment: .topTrailing)
            .animation(Motion.settle(reduceMotion: reduceMotion), value: cards.map(\.id))
            .contextMenu { Button("Move back to the corner", action: home) }
            .onGeometryChange(for: CGFloat.self) {
                cards.isEmpty ? 0 : $0.size.height
            } action: {
                fit($0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: style) {
            guard style == .popup else { return }
            while !Task.isCancelled {
                await session.today.refreshMeetings()
                try? await Task.sleep(for: .seconds(300))
            }
        }
    }

    private func cards(at now: Date) -> [PopupCard] {
        guard style == .popup else { return [] }
        return PopupCards.make(
            recording: session.capture.call, offer: session.callWatcher.offer?.source.service,
            meetings: session.today.meetings.meetings, dismissed: dismissed, now: now)
    }

    private func act(_ action: PopupAction, on card: PopupCard) {
        switch action {
        case .end: session.capture.stopCall()
        case .record: session.callWatcher.record()
        case .recordAlways: session.callWatcher.recordAlways()
        case .notNow: session.callWatcher.dismiss()
        case .join:
            if case .meeting(let meeting) = card, let url = meeting.joinURL { NSWorkspace.shared.open(url) }
            dismissed.insert(card.id)
        case .close: dismissed.insert(card.id)
        }
    }
}

struct PopupSchedule: TimelineSchedule {
    static let slow: TimeInterval = 15

    let starts: [Date]

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = startDate
        return AnyIterator {
            defer {
                let near = starts.contains { next >= $0.addingTimeInterval(-120) && next < $0.addingTimeInterval(90) }
                next = next.addingTimeInterval(near && mode == .normal ? 1 : Self.slow)
            }
            return next
        }
    }
}

enum PopupAction {
    case end, record, recordAlways, notNow, join, close
}

struct PopupCardView: View {
    let card: PopupCard
    let now: Date
    let act: (PopupAction) -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var scheme

    private var ink: NotionInk { NotionInk(dark: scheme == .dark) }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            tile
            VStack(alignment: .leading, spacing: 1) {
                title
                detail.font(.system(size: 12)).foregroundStyle(ink.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            buttons.font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(ink.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(ink.card, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ink.ring))
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.1), radius: 3, y: 3)
        .shadow(color: .black.opacity(scheme == .dark ? 0.4 : 0.2), radius: 12, y: 9)
        .contentShape(.rect(cornerRadius: 8))
        .gesture(WindowDragGesture())
        .onTapGesture { if case .meeting = card { act(.join) } }
        .overlay(alignment: .topLeading) { closeButton }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .contain)
        .help("Drag to move. Right-click to move it back to the corner.")
    }

    @ViewBuilder private var tile: some View {
        switch card {
        case .recording:
            Circle().fill(ink.red).frame(width: 10, height: 10).symbolEffect(.pulse).popupTile(ink.redWash)
        case .offer:
            Image(systemName: "mic").font(.system(size: 14, weight: .medium)).foregroundStyle(ink.text)
                .popupTile(ink.grayWash)
        case .meeting:
            Image(systemName: "video").font(.system(size: 13, weight: .medium)).foregroundStyle(ink.blueText)
                .popupTile(ink.blueWash)
        }
    }

    @ViewBuilder private var title: some View {
        switch card {
        case .recording(_, let since):
            (Text("Recording · ") + Text(since, style: .timer)).font(.system(size: 14, weight: .semibold))
                .monospacedDigit()
        case .offer(let service): Text("\(service) call").font(.system(size: 14, weight: .semibold)).lineLimit(1)
        case .meeting(let meeting):
            HStack(spacing: 6) {
                Text(meeting.title.isEmpty ? "Meeting" : meeting.title).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                let tag = ink.tag(for: meeting, at: now)
                Text(PopupCards.when(meeting, at: now)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                    .foregroundStyle(tag.text).padding(.horizontal, 6).background(tag.wash, in: .rect(cornerRadius: 4))
                    .fixedSize()
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch card {
        case .recording(let label, _): Text(label)
        case .offer: Text("Record for notes?")
        case .meeting(let meeting):
            let detail = PopupCards.detail(meeting)
            Text(detail.isEmpty ? "Click to join" : detail)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch card {
        case .recording:
            Button("End") { act(.end) }.buttonStyle(PopupButtonStyle(fill: Color(hex: 0xC4352F)))
        case .offer:
            HStack(spacing: 2) {
                Button("Not now") { act(.notNow) }.buttonStyle(.plain).foregroundStyle(ink.secondary)
                    .padding(.horizontal, 6)
                Menu {
                    Button("Record this call") { act(.record) }
                    Button("Always record calls from this app") { act(.recordAlways) }
                } label: {
                    HStack(spacing: 3) {
                        Text("Record")
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                } primaryAction: {
                    act(.record)
                }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(PopupButtonStyle(fill: ink.blue)).fixedSize()
            }
        case .meeting:
            Button("Join") { act(.join) }.buttonStyle(PopupButtonStyle(fill: ink.blue))
        }
    }

    @ViewBuilder private var closeButton: some View {
        if isHovered, case .meeting = card {
            Button {
                act(.close)
            } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(ink.secondary)
                    .frame(width: 18, height: 18).background(ink.card, in: .circle)
                    .overlay(Circle().strokeBorder(ink.ring))
            }
            .buttonStyle(.plain)
            .offset(x: -6, y: -6)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
            .transition(.opacity)
        }
    }
}

struct NotionInk {
    let dark: Bool

    var card: Color { dark ? Color(hex: 0x252525) : .white }
    var ring: Color { dark ? .white.opacity(0.094) : .black.opacity(0.06) }
    var text: Color { dark ? Color(hex: 0xE6E6E5) : Color(hex: 0x37352F) }
    var secondary: Color { dark ? Color(hex: 0x9B9B9B) : Color(hex: 0x6F6E69) }
    var red: Color { dark ? Color(hex: 0xE55B52) : Color(hex: 0xC4352F) }
    var blue: Color { dark ? Color(hex: 0x1F6FC5) : Color(hex: 0x0B6BCB) }
    var blueText: Color { dark ? Color(hex: 0x7FB6DA) : Color(hex: 0x0B6E99) }
    var redWash: Color { dark ? Color(hex: 0x522E2A) : Color(hex: 0xFBE4E4) }
    var grayWash: Color { dark ? Color(hex: 0x2F2F2F) : Color(hex: 0xF1F1EF) }
    var blueWash: Color { dark ? Color(hex: 0x143A4E) : Color(hex: 0xE7F3F8) }

    func tag(for meeting: Meeting, at now: Date) -> (text: Color, wash: Color) {
        if now >= meeting.start {
            return dark ? (Color(hex: 0xFF8A80), redWash) : (Color(hex: 0xB4231B), redWash)
        }
        if PopupCards.isSoon(meeting, at: now) {
            return dark ? (Color(hex: 0xFFB066), Color(hex: 0x4A3220)) : (Color(hex: 0x8A4B0F), Color(hex: 0xFAEBDD))
        }
        return (blueText, blueWash)
    }
}

extension Color {
    fileprivate init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}

extension View {
    fileprivate func popupTile(_ wash: Color) -> some View {
        frame(width: 28, height: 28).background(wash, in: .rect(cornerRadius: 6))
    }
}

private struct PopupButtonStyle: ButtonStyle {
    let fill: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 28)
            .background(fill, in: .rect(cornerRadius: 6))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .contentShape(.rect(cornerRadius: 6))
            .pointerStyle(.link)
    }
}
