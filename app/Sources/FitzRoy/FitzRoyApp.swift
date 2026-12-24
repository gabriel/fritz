import FritzChatUI
import SwiftUI

@main
struct FitzRoyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @State private var edit: NameEdit?
    @State private var modelsPresented = false

    var body: some Scene {
        Window("Fitz Roy", id: "chat") {
            switch delegate.workspace {
            case .success(let workspace):
                ChatWindow(workspace: workspace, edit: $edit, modelsPresented: $modelsPresented)
            case .failure(let error):
                ContentUnavailableView("Couldn’t Open Chats", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
                    .frame(minWidth: 440, minHeight: 320)
                    .fritzWindowBackground()
            }
        }
        .defaultSize(width: 940, height: 700)
        .fritzWindowStyle()
        .commands {
            CommandGroup(replacing: .newItem) {
                if case .success(let workspace) = delegate.workspace {
                    Button("New Chat") {
                        openWindow(id: "chat")
                        workspace.newChat()
                    }
                    .keyboardShortcut("n")
                    .disabled(workspace.history.project == nil || edit != nil || modelsPresented)
                    Button("New Project…") {
                        openWindow(id: "chat")
                        edit = .newProject
                    }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                    .disabled(edit != nil || modelsPresented)
                }
            }
        }
    }
}

@MainActor private final class AppDelegate: NSObject, NSApplicationDelegate {
    let workspace: Result<Workspace, Error>
    private var shuttingDown = false

    override init() {
        workspace = Result {
            let environment = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser
            let models = environment["FRITZ_MODELS_DIR"].map { URL(filePath: $0) } ?? home.appending(path: "Models")
            let data = environment["FRITZ_DATA_DIR"].map { URL(filePath: $0) }
                ?? URL.applicationSupportDirectory.appending(path: "Fitz Roy")
            let filename = Bundle.main.bundleIdentifier ?? "dev.fritz.FitzRoy"
            return try Workspace(database: data.appending(path: "\(filename).sqlite"), modelsDirectory: models,
                                 runtime: NativeRuntime())
        }
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        FritzSheetTermination.install()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard case .success(let workspace) = workspace else { return .terminateNow }
        guard !shuttingDown else { return .terminateCancel }
        shuttingDown = true
        Task {
            await workspace.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
