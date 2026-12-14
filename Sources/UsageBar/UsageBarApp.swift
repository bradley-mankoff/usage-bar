import SwiftUI
import AppKit
import BarKitUI

/// The app is bar-kit's renderer over the store's model: the menu bar
/// Label is `BarLabelView` (the Snapshot's two percents, colored as the
/// Snapshot says), and the menu is `BarPopupView`, with the app's own
/// Refresh and Quit as Footer buttons because they are not part of the
/// Snapshot. The Popup's appearing and disappearing publish Popup-open
/// to the model, which the store feeds to bar-kit's refresh schedule.
@main
struct UsageBarApp: App {
    @StateObject private var store = UsageStore()

    var body: some Scene {
        MenuBarExtra {
            BarPopupView(model: store.model) {
                HStack(spacing: 6) {
                    // The person's own tap asks the providers at once,
                    // even inside refreshSeconds; the limit binds the
                    // schedule.
                    Button("Refresh") { Task { await store.refresh(forceAsk: true) } }
                    Button("Quit") { NSApp.terminate(nil) }
                }
            }
        } label: {
            BarLabelView(model: store.model)
        }
        .menuBarExtraStyle(.window)
    }
}
