import Foundation
import Libbox
import Library
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public struct NewProfileMenuView: View {
    @EnvironmentObject private var environments: ExtensionEnvironments
    @Environment(\.dismiss) private var dismiss
    @State private var alert: AlertState?
    @State private var importRequest: NewProfileView.ImportRequest?
    @State private var localImportRequest: NewProfileView.LocalImportRequest?
    #if os(tvOS)
        @State private var importCompleted = false
    #else
        @State private var showFileImporter = false
        @State private var showQRScanner = false
    #endif
    #if os(macOS)
        @State private var showNewProfile = false
        // macOS presents the onboarding as a sheet — macOSBody has no
        // NavigationStack, so a FormNavigationLink would render inactive.
        @State private var showVPN4TVOnboarding = false
        @State private var showPasteImport = false
    #endif

    public init() {}

    public var body: some View {
        #if os(macOS)
            macOSBody
        #else
            otherBody
        #endif
    }

    #if os(macOS)
        private var macOSBody: some View {
            VStack(alignment: .leading, spacing: 0) {
                Text("Add Key")
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 12)

                menuContent
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    Divider()
                    HStack {
                        Spacer()
                        Button("Cancel") {
                            dismiss()
                        }
                    }
                    .padding()
                    .background(Color(NSColor.controlBackgroundColor))
                }
            }
            .alert($alert)
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.profile, .json],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .sheet(isPresented: $showNewProfile) {
                NewProfileView(onSuccess: { profile in
                    await SharedPreferences.selectedProfileID.set(profile.mustID)
                    dismiss()
                })
                .environmentObject(environments)
            }
            .sheet(isPresented: $showVPN4TVOnboarding) {
                NavigationStack {
                    VPN4TVOnboardingView()
                        .environmentObject(environments)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showVPN4TVOnboarding = false }
                            }
                        }
                }
                .frame(minWidth: 500, minHeight: 480)
            }
            .sheet(isPresented: $showPasteImport) {
                NavigationStack {
                    PasteImportView()
                        .environmentObject(environments)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { showPasteImport = false }
                            }
                        }
                }
                .frame(minWidth: 500, minHeight: 420)
            }
            .sheet(item: $localImportRequest) { request in
                NewProfileView(localImportRequest: request, onSuccess: { profile in
                    await SharedPreferences.selectedProfileID.set(profile.mustID)
                    dismiss()
                })
                .environmentObject(environments)
            }
            .sheet(isPresented: $showQRScanner) {
                QRScannerView { result in
                    handleQRScanResult(result)
                }
                .frame(minWidth: 500, minHeight: 400)
            }
            .sheet(item: $importRequest) { request in
                NewProfileView(request, onSuccess: { profile in
                    await SharedPreferences.selectedProfileID.set(profile.mustID)
                    dismiss()
                })
                .environmentObject(environments)
            }
        }
    #endif

    private var otherBody: some View {
        Group {
            if let request = importRequest {
                NewProfileView(request, onSuccess: { profile in
                    await SharedPreferences.selectedProfileID.set(profile.mustID)
                    dismiss()
                })
                .environmentObject(environments)
            } else if let request = localImportRequest {
                NewProfileView(localImportRequest: request, onSuccess: { profile in
                    await SharedPreferences.selectedProfileID.set(profile.mustID)
                    dismiss()
                })
                .environmentObject(environments)
            } else {
                menuContent
            }
        }
        .navigationTitle("Add Key")
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
        #endif
            .alert($alert)
        #if os(tvOS)
            .onChange(of: importCompleted) { newValue in
                if newValue {
                    dismiss()
                }
            }
        #else
            .fileImporter(
                    isPresented: $showFileImporter,
                    allowedContentTypes: [.profile, .json],
                    allowsMultipleSelection: false
                ) { result in
                    handleFileImport(result)
                }
        #endif
        #if !os(tvOS)
        .sheet(isPresented: $showQRScanner) {
            QRScannerView { result in
                handleQRScanResult(result)
            }
        }
        #endif
    }

    private var menuContent: some View {
        FormView {
            Section {
                // VPN4TV: primary onboarding — QR/code via the Telegram bot.
                #if os(macOS)
                    FormButton {
                        showVPN4TVOnboarding = true
                    } label: {
                        // VPN4TV: where the key is bought in the app nothing
                        // says «via Telegram» (StoreBilling.buysInStore).
                        if StoreBilling.shared.buysInStore {
                            Label("Buy or Add a Key →", systemImage: "key.fill")
                        } else {
                            Label("Add Key via Telegram →", systemImage: "paperplane.fill")
                        }
                    }
                #else
                    FormNavigationLink {
                        VPN4TVOnboardingView()
                            .environmentObject(environments)
                    } label: {
                        // VPN4TV: where the key is bought in the app nothing
                        // says «via Telegram» (StoreBilling.buysInStore).
                        if StoreBilling.shared.buysInStore {
                            Label("Buy or Add a Key →", systemImage: "key.fill")
                        } else {
                            Label("Add Key via Telegram →", systemImage: "paperplane.fill")
                        }
                    }
                #endif
                #if os(tvOS)
                    FormNavigationLink {
                        ImportProfileView(onComplete: {
                            importCompleted = true
                        })
                        .environmentObject(environments)
                    } label: {
                        Label("Import from iPhone or iPad", systemImage: "iphone.and.arrow.forward")
                    }
                    // VPN4TV: LAN web import (open a URL on a phone, paste a key).
                    FormNavigationLink {
                        LanImportView().environmentObject(environments)
                    } label: {
                        Label("Import over Local Network", systemImage: "network")
                    }
                #endif

                #if os(macOS)
                    // VPN4TV: paste a link/key (sheet — macOSBody has no NavigationStack).
                    FormButton {
                        showPasteImport = true
                    } label: {
                        Label("Import from Link or Key", systemImage: "link")
                    }
                #elseif os(iOS)
                    FormNavigationLink {
                        PasteImportView().environmentObject(environments)
                    } label: {
                        Label("Import from Link or Key", systemImage: "link")
                    }
                #endif

                #if !os(tvOS)
                    FormButton {
                        showFileImporter = true
                    } label: {
                        Label("Import from File", systemImage: "doc.badge.plus")
                    }
                #endif

                #if !os(tvOS)
                    FormButton {
                        showQRScanner = true
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                    }
                #endif

                #if os(macOS)
                    FormButton {
                        showNewProfile = true
                    } label: {
                        Label("Create Manually", systemImage: "square.and.pencil")
                    }
                #else
                    FormNavigationLink {
                        NewProfileView(onSuccess: { profile in
                            await SharedPreferences.selectedProfileID.set(profile.mustID)
                            dismiss()
                        })
                        .environmentObject(environments)
                    } label: {
                        Label("Create Manually", systemImage: "square.and.pencil")
                    }
                #endif
            }
        }
    }

    #if !os(tvOS)
        private func handleFileImport(_ result: Result<[URL], Error>) {
            Task { @MainActor in
                do {
                    let urls = try result.get()
                    guard let url = urls.first else { return }

                    if url.pathExtension.lowercased() == "json" {
                        let fileName = url.deletingPathExtension().lastPathComponent
                        localImportRequest = NewProfileView.LocalImportRequest(name: fileName, fileURL: url)
                        return
                    }

                    let data = try await BlockingIO.run {
                        try url.withRequiredSecurityScopedAccess(
                            or: NSError(domain: "NewProfileMenuView", code: 0, userInfo: [NSLocalizedDescriptionKey: String(localized: "Missing access to selected file")])
                        ) {
                            try Data(contentsOf: url)
                        }
                    }
                    let content = try LibboxProfileContent.from(data)

                    alert = AlertState(
                        title: String(localized: "Add Key"),
                        message: String(localized: "Do you want to add the key “\(content.name)”?"),
                        primaryButton: .default(String(localized: "Import")) {
                            Task {
                                do {
                                    try await content.importProfile()
                                    environments.profileUpdate.send()
                                    dismiss()
                                } catch {
                                    alert = AlertState(action: "import profile", error: error)
                                }
                            }
                        },
                        secondaryButton: .cancel()
                    )
                } catch {
                    alert = AlertState(action: "read imported profile file", error: error)
                }
            }
        }
    #endif

    #if !os(tvOS)
        private func handleQRScanResult(_ result: QRScanResult) {
            switch result {
            case let .qrCode(string, _):
                handleQRCodeString(string)
            case let .qrsData(data):
                handleQRSData(data)
            }
        }

        private func handleQRCodeString(_ string: String) {
            var error: NSError?
            let remoteProfile = LibboxParseRemoteProfileImportLink(string, &error)
            if let error {
                alert = AlertState(action: "parse QR code profile link", error: error)
                return
            }
            guard let remoteProfile else {
                alert = AlertState(errorMessage: String(localized: "The QR code does not contain a valid profile import link."))
                return
            }
            importRequest = NewProfileView.ImportRequest(name: remoteProfile.name, url: remoteProfile.url)
        }

        private func handleQRSData(_ data: Data) {
            do {
                let (actualData, _, _) = try BinaryMeta.readFileHeaderMeta(buffer: data)
                let content = try LibboxProfileContent.from(actualData)
                alert = AlertState(
                    title: String(localized: "Add Key"),
                    message: String(localized: "Do you want to add the key “\(content.name)”?"),
                    primaryButton: .default(String(localized: "Import")) {
                        Task {
                            do {
                                try await BlockingIO.run {
                                    var error: NSError?
                                    LibboxCheckConfig(content.config, &error)
                                    if let error {
                                        throw error
                                    }
                                }
                                try await content.importProfile()
                                environments.profileUpdate.send()
                                dismiss()
                            } catch {
                                alert = AlertState(action: "import profile", error: error)
                            }
                        }
                    },
                    secondaryButton: .cancel()
                )
            } catch {
                alert = AlertState(action: "decode QRS profile data", error: error)
            }
        }
    #endif
}
