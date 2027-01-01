#if os(macOS)
    @testable import Library
    import XCTest

    /// VPN4TV: the connections the system extension gives to the app over XPC
    /// (CommandXPC): each one works, and none outlives the app that had it. A
    /// copy closed too early left the app without its extension (59302), one
    /// never closed hid from the command server that the app had gone (59301).
    final class CommandXPCTests: XCTestCase {
        /// The extension's side, without its check of the caller's signature.
        private final class Extension: NSObject, NSXPCListenerDelegate {
            let path: String

            init(path: String) {
                self.path = path
            }

            func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
                let interface = NSXPCInterface(with: CommandXPCProtocol.self)
                CommandXPC.configureInterface(interface)
                let handler = CommandXPCHandler(socketPath: path, service: nil)
                connection.exportedInterface = interface
                connection.exportedObject = handler
                connection.invalidationHandler = { handler.closeGiven() }
                connection.resume()
                return true
            }
        }

        private var path = ""
        private var server: Int32 = -1
        private var delegate: Extension!
        private var listener: NSXPCListener!

        override func setUpWithError() throws {
            path = NSTemporaryDirectory() + "c\(UInt32.random(in: 0 ... .max)).sock"
            server = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!.assumingMemoryBound(to: CChar.self), path, $0.count) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            XCTAssertEqual(bound, 0, String(cString: strerror(errno)))
            XCTAssertEqual(listen(server, 64), 0)
            delegate = Extension(path: path)
            listener = .anonymous()
            listener.delegate = delegate
            listener.resume()
        }

        override func tearDown() {
            listener.invalidate()
            close(server)
            unlink(path)
        }

        /// As CommandXPCDialer: a copy of the handle, then the XPC connection is let go.
        private func connection() throws -> Int32 {
            let xpc = NSXPCConnection(listenerEndpoint: listener.endpoint)
            let interface = NSXPCInterface(with: CommandXPCProtocol.self)
            CommandXPC.configureInterface(interface)
            xpc.remoteObjectInterface = interface
            xpc.resume()
            let answered = expectation(description: "an answer")
            var result: Int32 = -1
            var failure: Error?
            let proxy = xpc.remoteObjectProxyWithErrorHandler { failure = $0; answered.fulfill() } as! CommandXPCProtocol
            proxy.connectToCommandServer { handle, error in
                failure = error
                if let handle { result = dup(handle.fileDescriptor) }
                answered.fulfill()
            }
            wait(for: [answered], timeout: 5)
            xpc.invalidate()
            if let failure { throw failure }
            XCTAssertGreaterThanOrEqual(result, 0)
            return result
        }

        private func read(_ descriptor: Int32, within seconds: Int = 3) -> (count: Int, text: String) {
            var limit = timeval(tv_sec: seconds, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var buffer = [UInt8](repeating: 0, count: 16)
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            return (count, String(decoding: buffer.prefix(max(0, count)), as: UTF8.self))
        }

        /// The name the app looks for is the one the extension is registered
        /// under, and no other build has it.
        func testTheNameIsOfThisBuild() throws {
            let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("SystemExtension/Info.plist")
            let info = try XCTUnwrap(PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
            let extensionInfo = try XCTUnwrap(info["NetworkExtension"] as? [String: Any])
            let name = try XCTUnwrap(extensionInfo["NEMachServiceName"] as? String)
                .replacingOccurrences(of: "$(APP_GROUP_IDENTIFIER)", with: "TEAM.group")
                .replacingOccurrences(of: "$(MARKETING_VERSION)", with: "5.9.3")
                .replacingOccurrences(of: "$(CURRENT_PROJECT_VERSION)", with: "59303")
            XCTAssertEqual(name, AppConfiguration.systemExtensionMachServiceName(group: "TEAM.group", version: "5.9.3", build: "59303"))
            XCTAssertNotEqual(name, AppConfiguration.systemExtensionMachServiceName(group: "TEAM.group", version: "5.9.3", build: "59302"))
        }

        func testEveryConnectionWorksAndEndsWithTheApp() throws {
            for round in 0 ..< 40 {
                let app = try connection()
                let peer = accept(server, nil, nil)
                XCTAssertGreaterThanOrEqual(peer, 0)
                XCTAssertEqual(write(app, "ping", 4), 4, "round \(round)")
                XCTAssertEqual(read(peer).text, "ping", "round \(round)")
                XCTAssertEqual(write(peer, "pong", 4), 4)
                XCTAssertEqual(read(app).text, "pong", "round \(round)")
                close(app)
                XCTAssertEqual(read(peer).count, 0, "round \(round): the server does not hear that the app has gone")
                close(peer)
                if testRun?.hasSucceeded == false { return }
            }
        }
    }
#endif
