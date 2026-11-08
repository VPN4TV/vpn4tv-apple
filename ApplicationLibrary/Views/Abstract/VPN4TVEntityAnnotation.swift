#if os(iOS)
    import AppIntents
    import Library
    import SwiftUI

    /// VPN4TV: a row of the server list or of the keys says which server or
    /// key it shows (HIG, Siri: sharing contextual information; App Intents:
    /// associate entities with the views in your interface), so Siri with
    /// Apple Intelligence can take «this server» for the row on screen. The
    /// SwiftUI annotation of the iOS SDK (appEntityIdentifier, iOS 18.4 and
    /// later); before that nothing changes. The entities are those of the
    /// intents extension (ServerEntity, KeyEntity), which resolves them.
    /// Apple Intelligence has no Russian: this serves people whose device and
    /// Siri speak one of its languages.
    struct VPN4TVEntityAnnotation: ViewModifier {
        private enum Entity {
            case server(String)
            case key(Int)
        }

        private let entity: Entity

        static func server(_ tag: String) -> VPN4TVEntityAnnotation {
            VPN4TVEntityAnnotation(entity: .server(tag))
        }

        static func key(_ id: Int64) -> VPN4TVEntityAnnotation {
            VPN4TVEntityAnnotation(entity: .key(Int(id)))
        }

        func body(content: Content) -> some View {
            if #available(iOS 18.4, *) {
                content.appEntityIdentifier(identifier)
            } else {
                content
            }
        }

        @available(iOS 18.4, *)
        private var identifier: EntityIdentifier {
            switch entity {
            case let .server(tag):
                EntityIdentifier(for: ServerEntity.self, identifier: tag)
            case let .key(id):
                EntityIdentifier(for: KeyEntity.self, identifier: id)
            }
        }
    }
#endif
