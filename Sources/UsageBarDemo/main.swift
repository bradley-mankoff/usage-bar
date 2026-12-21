// The demo harness for usage-bar's menu: a borderless window showing
// bar-kit's Label view over its Popup view, driven through the model
// exactly as the app drives it — the Snapshot built by `SnapshotBuilder`
// from a fixed poll covering every account card, a Codex seat's banked
// resets, the OpenRouter balance and a link card. Nothing internal is
// on screen: only the Label and the Popup itself.
//
//     swift run UsageBarDemo                            # a window that plays the sequence
//     swift run UsageBarDemo --capture-video <folder>   # capture that window, ~10 frames a second
//
// The sequence holds the Popup, then hands the model a Snapshot built
// two minutes later — the call the Refresh button makes — so the
// Updated time and the countdowns visibly move. The window appears on
// screen while it plays or captures; it never takes keyboard input
// from the person: every step is driven through the model.
import AppKit
import Foundation
import SwiftUI
import UsageCore
import BarSnapshot
import BarKitUI

/// The demo window's size in points: the Popup's own width with its
/// 12-point padding on each side (24 points), and tall enough for the
/// Label row over the Popup at its full height. The width is read from
/// the Popup itself, so the window, the capture canvas below and the
/// video frames cannot drift apart.
let demoWindowWidth = Int(BarPopupView<EmptyView>.width) + 24
let demoWindowHeight = 800

/// Ends the demo with one plain message on stderr.
func abortDemo(_ message: String) -> Never {
    fputs("UsageBarDemo: \(message)\n", stderr)
    exit(1)
}

/// The fixed poll the demo shows, made once at `now` so every countdown
/// is real: Claude's windows, OpenCode Go's three, one Codex seat with
/// two banked resets (one expiring soon, shown orange), and
/// OpenRouter's credits.
func demoPoll(now: Date) -> Poll {
    Poll(
        claude: .success(SubscriptionUsage(name: "Claude", plan: "Max", windows: [
            UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.12,
                        resetsAt: now.addingTimeInterval(3 * 3600 + 12 * 60)),
            UsageWindow(id: "seven_day", label: "Weekly", usedFraction: 0.40,
                        resetsAt: now.addingTimeInterval(6 * 86400)),
        ])),
        openCodeGo: .success(SubscriptionUsage(name: "OpenCode Go", plan: nil, windows: [
            UsageWindow(id: "rolling", label: "5 Hour", usedFraction: 0.04,
                        resetsAt: now.addingTimeInterval(90 * 60)),
            UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.18,
                        resetsAt: now.addingTimeInterval(4 * 86400)),
            UsageWindow(id: "monthly", label: "Monthly", usedFraction: 0.72,
                        resetsAt: now.addingTimeInterval(20 * 86400)),
        ])),
        gemini: .success(SubscriptionUsage(name: "Gemini", plan: nil, windows: [
            UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.22,
                        resetsAt: now.addingTimeInterval(2 * 3600)),
            UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.47,
                        resetsAt: now.addingTimeInterval(5 * 86400)),
        ])),
        museCode: .success(SubscriptionUsage(name: "Muse Code", plan: "Everyday Usage", windows: [
            UsageWindow(id: "five_hour", label: "5 Hour", usedFraction: 0.10,
                        resetsAt: now.addingTimeInterval(2 * 3600 + 8 * 60)),
            UsageWindow(id: "weekly", label: "Weekly", usedFraction: 0.13,
                        resetsAt: now.addingTimeInterval(6 * 86400 + 8 * 3600)),
        ])),
        openRouter: [LoginPoll(login: "openrouter", result: .success(OpenRouter.Credits(totalCredits: 20, totalUsage: 3.37)))],
        codexSeats: [
            SeatPoll(email: "a-seat@example.com", login: "codex-a", result: .success(
                SubscriptionUsage(name: "Codex", plan: nil, windows: [
                    UsageWindow(id: "openai-codex:primary_window", label: "5 Hour",
                                usedFraction: 0.62, resetsAt: now.addingTimeInterval(2 * 3600 + 5 * 60)),
                    UsageWindow(id: "openai-codex:secondary_window", label: "Weekly",
                                usedFraction: 0.31, resetsAt: now.addingTimeInterval(5 * 86400)),
                ], resetCredits: [
                    ResetCredit(title: "Full reset (Weekly + 5 hr)",
                                expiresAt: now.addingTimeInterval(3 * 3600)),
                    ResetCredit(title: "Full reset (Weekly + 5 hr)",
                                expiresAt: now.addingTimeInterval(10 * 86400)),
                ]))),
        ]
    )
}

/// The fixed poll, taken once when the demo starts, so a Snapshot
/// built for a later `now` over the same poll counts its countdowns
/// down instead of pushing every reset later by the same shift.
let demoFixedPoll = demoPoll(now: Date())

/// The Snapshot the demo hands the model: the app's own builder over the
/// fixed poll, with the config's link card last.
func demoSnapshot(now: Date) -> Snapshot {
    let config = Config(
        providers: [.claude, .openCodeGo, .gemini, .museCode, .codex, .openRouter], menuBar: .claude,
        piAuthFile: URL(fileURLWithPath: "/nonexistent/auth.json"),
        refreshSeconds: 60,
        links: [Config.Link(title: "OpenAI usage",
                            url: URL(string: "https://platform.openai.com/usage")!)]
    )
    return SnapshotBuilder.build(config: config, poll: demoFixedPoll, now: now).snapshot
}

/// The demo's window content: bar-kit's Label over its Popup, with the
/// app's Refresh and Quit as Footer buttons, exactly as the app wires
/// them. Refreshing in the demo rebuilds the same fixed Snapshot.
@MainActor
func demoPopup(model: BarSnapshotModel) -> some View {
    VStack(alignment: .trailing, spacing: 8) {
        BarLabelView(model: model)
            .padding(.trailing, 12)
        BarPopupView(model: model) {
            HStack(spacing: 6) {
                Button("Refresh") { model.setSnapshot(demoSnapshot(now: Date())) }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
    }
    .background(Color(nsColor: .windowBackgroundColor))
}

/// One moment of the played sequence: apply it, then hold for `hold` seconds.
/// `apply` is main-actor isolated because bar-kit 0.2.0 made
/// `BarSnapshotModel` main-actor isolated, so a step that hands a
/// Snapshot to the model must run on the main actor.
struct DemoStep {
    let hold: TimeInterval
    let apply: @MainActor () -> Void
}

/// The played sequence: the whole Popup — every account card with its
/// countdowns, the banked resets, the OpenRouter balance and the link
/// card — then the same refresh the Refresh button makes, two minutes
/// on, so the Updated time and countdowns move.
@MainActor
func makeDemoSteps(model: BarSnapshotModel) -> [DemoStep] {
    let later = Date().addingTimeInterval(120)
    return [
        DemoStep(hold: 2.5) {},
        DemoStep(hold: 3.0) { model.setSnapshot(demoSnapshot(now: later)) },
    ]
}

/// Plays the steps through the window on the main run loop. With
/// `loops`, the sequence repeats.
@MainActor
func play(steps: [DemoStep], from index: Int = 0, loops: Bool,
          whenFinished: @escaping () -> Void = {}) {
    steps[index].apply()
    let next = index + 1
    DispatchQueue.main.asyncAfter(deadline: .now() + steps[index].hold) {
        if next < steps.count {
            play(steps: steps, from: next, loops: loops, whenFinished: whenFinished)
        } else if loops {
            play(steps: steps, from: 0, loops: loops, whenFinished: whenFinished)
        } else {
            whenFinished()
        }
    }
}

/// Captures one PNG of the demo window — the window's own backing
/// surface, padded to the window's full proportions so the video frames
/// share one size.
@MainActor
func captureFrame(of window: NSWindow, index: Int, into folder: URL) {
    guard let captured = CGWindowListCreateImage(
        .null, .optionIncludingWindow, CGWindowID(window.windowNumber),
        [.boundsIgnoreFraming, .nominalResolution]
    ) else {
        abortDemo("the demo window did not capture for frame \(index)")
    }
    let canvasWidth = captured.width
    let canvasHeight = max(captured.height, canvasWidth * demoWindowHeight / demoWindowWidth)
    guard let context = CGContext(
        data: nil, width: canvasWidth, height: canvasHeight,
        bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        abortDemo("frame \(index) canvas did not create")
    }
    context.setFillColor(NSColor.windowBackgroundColor.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
    context.draw(
        captured,
        in: CGRect(x: 0, y: canvasHeight - captured.height, width: captured.width, height: captured.height)
    )
    guard let image = context.makeImage() else {
        abortDemo("frame \(index) did not compose")
    }
    let bitmap = NSBitmapImageRep(cgImage: image)
    guard let png = bitmap.representation(using: .png, properties: [:]) else {
        abortDemo("frame \(index) did not encode as a PNG")
    }
    let url = folder.appendingPathComponent(String(format: "frame%04d.png", index))
    do {
        try png.write(to: url)
    } catch {
        abortDemo("could not write \(url.path): \(error)")
    }
}

// The whole demo runs on the main actor, as the window does.
MainActor.assumeIsolated {
    let arguments = CommandLine.arguments
    let capturing = arguments.count > 1 && arguments[1] == "--capture-video"
    var framesFolder: URL?
    if capturing {
        guard arguments.count == 3 else {
            fputs("Usage: UsageBarDemo --capture-video <frames-folder>\n", stderr)
            exit(2)
        }
        framesFolder = URL(fileURLWithPath: arguments[2])
    }
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let model = BarSnapshotModel(snapshot: demoSnapshot(now: Date()))
    let hosting = NSHostingView(rootView: AnyView(demoPopup(model: model)))
    hosting.frame = NSRect(x: 0, y: 0, width: demoWindowWidth, height: demoWindowHeight)
    let window = NSWindow(
        contentRect: hosting.frame, styleMask: [],
        backing: .buffered, defer: false
    )
    window.contentView = hosting
    window.setFrame(NSRect(x: 100, y: 100, width: demoWindowWidth, height: demoWindowHeight), display: true)
    window.backgroundColor = .windowBackgroundColor
    window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    let steps = makeDemoSteps(model: model)
    if let framesFolder {
        try? FileManager.default.createDirectory(
            at: framesFolder, withIntermediateDirectories: true
        )
        var index = 0
        let timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                index += 1
                captureFrame(of: window, index: index, into: framesFolder)
            }
        }
        play(steps: steps, loops: false) {
            timer.invalidate()
            print("Captured \(index) frames to \(framesFolder.path)")
            exit(0)
        }
    } else {
        play(steps: steps, loops: true)
    }
    app.run()
}
