#if os(macOS)
    import Foundation
    import os
    import SystemExtensions

    private let logger = Logger(category: "SystemExtension")

    public class SystemExtension: NSObject, OSSystemExtensionRequestDelegate {
        private let forceUpdate: Bool
        private let inBackground: Bool
        private let semaphore = DispatchSemaphore(value: 0)
        private var result: OSSystemExtensionRequest.Result?
        private var properties: [OSSystemExtensionProperties]?
        private var error: Error?

        private init(_ forceUpdate: Bool = false, _ inBackground: Bool = false) {
            self.forceUpdate = forceUpdate
            self.inBackground = inBackground
        }

        public func request(_: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties, withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
            if forceUpdate {
                return .replace
            }
            if existing.isAwaitingUserApproval, !inBackground {
                return .replace
            }
            if existing.bundleIdentifier == ext.bundleIdentifier,
               existing.bundleVersion == ext.bundleVersion,
               existing.bundleShortVersion == ext.bundleShortVersion
            {
                logger.info("Skip update system extension")
                return .cancel
            } else {
                logger.info("Update system extension")
                return .replace
            }
        }

        public func requestNeedsUserApproval(_: OSSystemExtensionRequest) {
            semaphore.signal()
        }

        public func request(_: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
            self.result = result
            semaphore.signal()
        }

        public func request(_: OSSystemExtensionRequest, didFailWithError error: Error) {
            self.error = error
            semaphore.signal()
        }

        public func request(_: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
            self.properties = properties
            semaphore.signal()
        }

        public func activation() throws -> OSSystemExtensionRequest.Result? {
            let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: AppConfiguration.systemExtensionBundleID, queue: .main)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
            semaphore.wait()
            if let error {
                throw error
            }
            return result
        }

        public func deactivation() throws -> OSSystemExtensionRequest.Result? {
            let request = OSSystemExtensionRequest.deactivationRequest(forExtensionWithIdentifier: AppConfiguration.systemExtensionBundleID, queue: .main)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
            semaphore.wait()
            if let error {
                throw error
            }
            return result
        }

        public func getProperties() throws -> [OSSystemExtensionProperties] {
            let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: AppConfiguration.systemExtensionBundleID, queue: .main)
            request.delegate = self
            OSSystemExtensionManager.shared.submitRequest(request)
            semaphore.wait()
            if let error {
                throw error
            }
            return properties!
        }

        public static func isInstalled() async -> Bool {
            await (try? Task {
                try await isInstalledBackground()
            }.result.get()) == true
        }

        public nonisolated static func isInstalledBackground() async throws -> Bool {
            for _ in 0 ..< 3 {
                do {
                    let propList = try SystemExtension().getProperties()
                    if propList.isEmpty {
                        return false
                    }
                    for extensionProp in propList {
                        if !extensionProp.isAwaitingUserApproval, !extensionProp.isUninstalling {
                            return true
                        }
                    }
                } catch {
                    try await Task.sleep(nanoseconds: NSEC_PER_SEC)
                }
            }
            return false
        }

        public nonisolated static func install(forceUpdate: Bool = false, inBackground: Bool = false) async throws -> OSSystemExtensionRequest.Result? {
            try await Task.detached {
                try SystemExtension(forceUpdate, inBackground).activation()
            }.result.get()
        }

        // MARK: - VPN4TV: the replacement at launch

        private static let replacementLock = NSLock()
        private static var replacementTask: Task<Void, Never>?

        /// This build's extension in the place of an earlier build's, if there
        /// is one: asked for at launch, before anything can start the tunnel.
        @discardableResult
        public nonisolated static func replaceAtLaunch() -> Task<Void, Never> {
            let task = Task.detached {
                do {
                    guard await isInstalled() else { return }
                    _ = try await install()
                } catch let error as OSSystemExtensionError where error.code == .requestCanceled {
                    // This very build runs already (actionForReplacingExtension).
                } catch {
                    logger.error("replace at launch: \(error.localizedDescription, privacy: .public)")
                }
            }
            replacementLock.lock()
            replacementTask = task
            replacementLock.unlock()
            return task
        }

        /// The replacement asked for at launch. A start of the tunnel waits for
        /// it (ExtensionProfile.start): for some seconds after an update the old
        /// extension is still there, the tunnel would start in it, the app ask
        /// the new one for its servers, and the replacement cut it off.
        public nonisolated static var replacement: Task<Void, Never>? {
            replacementLock.lock()
            defer { replacementLock.unlock() }
            return replacementTask
        }

        public nonisolated static func uninstall() async throws -> OSSystemExtensionRequest.Result? {
            try await Task.detached {
                try SystemExtension().deactivation()
            }.result.get()
        }
    }
#endif
