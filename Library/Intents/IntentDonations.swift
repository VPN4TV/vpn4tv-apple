#if os(iOS)
    import AppIntents
    import Foundation
    import os

    private let logger = Logger(category: "IntentDonations")

    /// VPN4TV: what the person does in the app, told to the system as the
    /// matching intents (HIG, Siri: sharing contextual information), so iOS
    /// can suggest «Запустить VPN4TV» on the Lock Screen, in Search and in
    /// Siri Suggestions at the times the person usually connects. Only for
    /// actions the person takes in the app: Siri and the Shortcuts app donate
    /// the intents they run themselves. Each donation goes after the action
    /// is done. A deleted key takes its donations along. iOS 17 and later,
    /// with the intents (VPN4TVIntentsPackage). A donation the system turns
    /// down is an error in the log (category IntentDonations), with the
    /// system's reason in the clear: the app declares no App Intents package
    /// of its own, and whether the system takes these from it shows only on
    /// a device.
    @available(iOS 17.0, *)
    public enum VPN4TVIntentDonations {
        /// Connect on Home brought the tunnel up, with this key.
        public static func connected(key profile: Profile?) {
            let key = profile.flatMap { $0.id == nil ? nil : KeyEntity($0) }
            donate(StartServiceIntent(key: key), "connect")
        }

        /// Disconnect on Home brought it down.
        public static func disconnected() {
            donate(StopServiceIntent(), "disconnect")
        }

        /// A server picked in the server list.
        public static func serverChosen(_ tag: String) {
            donate(ConnectServerIntent(server: ServerEntity(tag: tag)), "server")
        }

        /// The servers of a key, read before its config goes with it
        /// (ProfileRemover).
        public static func servers(of profile: Profile) async -> [String] {
            await VPN4TVServers.list(of: profile)?.tags ?? []
        }

        /// A deleted key: the donations that name it, and those that name one
        /// of its servers no other key has.
        public static func keyDeleted(id: Int64, servers: [String]) {
            Task.detached(priority: .utility) {
                var remaining = Set<String>()
                for profile in (try? await ProfileManager.list()) ?? [] {
                    remaining.formUnion(await VPN4TVServers.list(of: profile)?.tags ?? [])
                }
                var entities = [EntityIdentifier(for: KeyEntity.self, identifier: Int(id))]
                entities += Set(servers).subtracting(remaining).map {
                    EntityIdentifier(for: ServerEntity.self, identifier: $0)
                }
                for entity in entities {
                    do {
                        _ = try await IntentDonationManager.shared.deleteDonations(matching: .entityIdentifier(entity))
                    } catch {
                        logger.error("delete donations: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }

        private static func donate(_ intent: some AppIntent, _ action: String) {
            Task.detached(priority: .utility) {
                do {
                    _ = try await IntentDonationManager.shared.donate(intent: intent)
                } catch {
                    logger.error("donate \(action, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }
#endif
