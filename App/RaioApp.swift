import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class WindowSession {
    var panelVisible = false
    var paletteVisible = false
    var inlineAskVisible = false
    var paletteQuery = ""
}

@main
struct RaioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session = WindowSession()

    var body: some Scene {
        WindowGroup("Raio", id: "terminal") {
            MainWindowView()
                .environment(session)
        }
        .commands {
            CommandMenu("Raio") {
                Button("Toggle Agent Panel") {
                    session.panelVisible.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
                Button("Inline Ask") {
                    session.inlineAskVisible = true
                }
                .keyboardShortcut("k", modifiers: .command)
                Button("Quick Open") {
                    session.paletteVisible = true
                }
                .keyboardShortcut("p", modifiers: .command)
            }
        }
    }
}
