import AppKit
import SwiftUI
import Testing

@testable import WorkbenchUI

@MainActor private final class FoldState: ObservableObject {
    @Published var shown = 0
    @Published var hidden = 0
    @Published var innerTaps = 0
}

private struct FoldWithButton: View {
    @ObservedObject var state: FoldState

    var body: some View {
        Fold {
            Text("Inside").onAppear { state.shown += 1 }.onDisappear { state.hidden += 1 }
        } label: {
            HStack {
                Text("Settings")
                Spacer()
                Button("Inner") { state.innerTaps += 1 }.buttonStyle(.plain)
            }
        }
        .frame(width: 300, height: 60, alignment: .topLeading)
    }
}

extension KeyWindowTests {
    @MainActor struct FoldTests {
        @Test func theTitleOpensAndClosesTheFoldWhileAButtonInItKeepsItsOwnClick() async throws {
            let state = FoldState()
            let window = HiddenWindow(size: CGSize(width: 300, height: 60))
            window.contentView = NSHostingView(rootView: FoldWithButton(state: state))
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(300))

            func click(x: CGFloat) async throws {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try #require(
                        NSEvent.mouseEvent(
                            with: type, location: CGPoint(x: x, y: 50), modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                    window.sendEvent(event)
                }
                try await Task.sleep(for: .milliseconds(300))
            }

            func settle(_ done: () -> Bool) async throws {
                for _ in 0..<30 where !done() { try await Task.sleep(for: .milliseconds(100)) }
            }

            try await click(x: 40)
            try await settle { state.shown == 1 }
            #expect(state.shown == 1)
            try await click(x: 5)
            try await settle { state.hidden == 1 }
            try await click(x: 5)
            try await settle { state.shown == 2 }
            #expect(state.shown == 2)
            try await click(x: 285)
            try await settle { state.innerTaps == 1 }
            #expect(state.innerTaps == 1 && state.shown == 2)
        }
    }
}
