import SwiftUI
import UIKit

// VPN4TV: «Поделиться» → VPN4TV in Telegram, Safari, Notes or any app that
// shares text or a link: a short window, without anything over it (HIG,
// activity views › share and action extensions: few steps, no modal view
// over the extension), that shows the key it found and what it holds, and
// Add. The key waits in the App Group (VPN4TVShareInbox, compiled in from
// Library) until VPN4TV opens or comes to the front, and VPN4TV adds it as a
// pasted key: this extension loads no core, opens no network and sends
// nothing (the data notice comes first, in the app). It cannot open VPN4TV
// itself (NSExtensionContext.open is for the Today and iMessage extensions),
// so the window says when the key is added. The colours of states are the
// app's (VPN4TVBrand, compiled in from ApplicationLibrary).
final class ShareViewController: UIViewController {
    private let model = SharedKeyModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] added in
            guard let context = self?.extensionContext else { return }
            if added {
                context.completeRequest(returningItems: nil)
            } else {
                context.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            }
        }
        let host = UIHostingController(rootView: SharedKeyView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        Task { @MainActor in
            await model.load(items)
        }
    }
}

@MainActor
final class SharedKeyModel: ObservableObject {
    enum State: Equatable {
        case loading
        /// The key found in what was shared (or all of it, when it holds
        /// none) and what it holds.
        case ready(text: String, summary: VPN4TVShareInbox.Summary)
    }

    @Published private(set) var state = State.loading
    /// The key could not be kept for the app.
    @Published private(set) var saveFailed = false
    var finish: ((Bool) -> Void)?

    var canAdd: Bool {
        guard case let .ready(_, summary) = state else { return false }
        return summary != .notAKey
    }

    func load(_ items: [NSExtensionItem]) async {
        var texts: [String] = []
        for item in items {
            if let text = await VPN4TVShareInbox.text(from: item.attachments ?? []) {
                texts.append(text)
            } else if let content = item.attributedContentText?.string,
                      !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                // A host that shares its text with the item, not as an
                // attachment.
                texts.append(content)
            }
        }
        let found = VPN4TVShareInbox.keyText(in: texts.joined(separator: "\n"))
        state = .ready(text: found.text, summary: found.summary)
    }

    func add() {
        guard canAdd, case let .ready(text, _) = state else { return }
        if VPN4TVShareInbox.save(text) {
            VPN4TVShareInbox.notifyApp()
            finish?(true)
        } else {
            saveFailed = true
        }
    }

    func cancel() {
        finish?(false)
    }
}

struct SharedKeyView: View {
    @ObservedObject var model: SharedKeyModel

    var body: some View {
        navigation {
            content
                .navigationTitle("Add Key")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        cancelButton
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            model.add()
                        }
                        .disabled(!model.canAdd)
                    }
                }
        }
    }

    @ViewBuilder
    private func navigation<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(iOS 16.0, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content)
                .navigationViewStyle(.stack)
        }
    }

    @ViewBuilder private var cancelButton: some View {
        if #available(iOS 26.0, *) {
            Button(role: .cancel) {
                model.cancel()
            }
        } else {
            Button("Cancel") {
                model.cancel()
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case let .ready(text, summary):
            List {
                if !text.isEmpty {
                    Section {
                        Text(verbatim: text)
                            .font(.system(.footnote, design: .monospaced))
                            .lineLimit(8)
                            .textSelection(.enabled)
                    } header: {
                        Text("Key or Link")
                    }
                }
                Section {
                    summaryLabel(summary)
                } footer: {
                    if summary != .notAKey {
                        Text("The key will be added when you open VPN4TV.")
                    }
                }
                if model.saveFailed {
                    Text("Couldn't pass the key to VPN4TV. Copy it and paste it in the app.")
                        .foregroundStyle(Color.vpn4tvFailure)
                }
            }
        }
    }

    /// What the key holds, in the app's colours: found (green), a link
    /// (plain: its servers come once it is added), not a key (red).
    @ViewBuilder
    private func summaryLabel(_ summary: VPN4TVShareInbox.Summary) -> some View {
        switch summary {
        case let .servers(count):
            Label("Servers found: \(count)", systemImage: "checkmark.circle")
                .foregroundStyle(Color.vpn4tvSuccess)
        case let .link(host):
            Label("Key link: \(host)", systemImage: "link")
        case .key:
            Label("Key found", systemImage: "checkmark.circle")
                .foregroundStyle(Color.vpn4tvSuccess)
        case .notAKey:
            Label("This doesn't look like a key", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.vpn4tvFailure)
        }
    }
}
