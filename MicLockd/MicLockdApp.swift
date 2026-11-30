import SwiftUI
import AppKit

@main
struct MicLockdApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var audioManager = AudioDeviceManager()

    var body: some Scene {
        Window("MicLockd", id: "main") {
            ContentView()
                .environmentObject(audioManager)
                .background(
                    MainWindowAccessor { window in
                        appDelegate.registerMainWindow(window)
                    }
                )
                .onAppear {
                    appDelegate.setAudioManager(audioManager)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 MicLockd") {
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
            }
        }
    }
}

private struct MainWindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                onResolve(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            if let window = nsView.window {
                onResolve(window)
            }
        }
    }
}
