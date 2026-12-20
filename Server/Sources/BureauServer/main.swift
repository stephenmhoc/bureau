import BureauServerKit
import Foundation
import Logging

/// `BureauServer` runs the server. Other commands:
///
///     BureauServer keygen <path> [--key-id N]   write a new private key (mode 0600) and print its key config
///     BureauServer key-config                   print the key config of $BUREAU_KEY_FILE (base64) and fingerprint
///     BureauServer new-token <device-name>      print a new device token and the devices-file entry for it
func usage() -> Never {
    FileHandle.standardError.write(Data("""
        usage: BureauServer [serve]
               BureauServer keygen <path> [--key-id N]
               BureauServer key-config
               BureauServer new-token <device-name>

        """.utf8))
    exit(64)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func printKeyConfig(_ ring: KeyRing) {
    let config = ring.config
    print("key id:      \(config.keyID)")
    print("key config:  \(config.encoded.base64EncodedString())")
    print("fingerprint: \(config.fingerprint)")
}

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment

do {
    switch args.first ?? "serve" {
    case "serve":
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = env["LOG_LEVEL"].flatMap(Logger.Level.init(rawValue:)) ?? .info
            return handler
        }
        let logger = Logger(label: "bureau")
        let config = try ServerConfig.fromEnvironment()
        let parts = try ServerParts(config: config, logger: logger)
        logger.info("starting", metadata: [
            "port": "\(config.port)", "devices": "\(config.devices.count)", "fingerprint": "\(config.keys.config.fingerprint)",
        ])
        try await buildApplication(parts, logger: logger).runService()
    case "keygen":
        guard args.count >= 2 else { usage() }
        var keyID: UInt8 = 1
        if let i = args.firstIndex(of: "--key-id") {
            guard i + 1 < args.count, let v = UInt8(args[i + 1]) else { usage() }
            keyID = v
        }
        let key = try KeyRing.generateKey(at: args[1])
        print("wrote \(args[1]) (mode 0600)")
        printKeyConfig(try KeyRing(current: (keyID, key)))
    case "key-config":
        guard let path = env["BUREAU_KEY_FILE"] else { fail("BUREAU_KEY_FILE is not set") }
        let keyID = env["BUREAU_KEY_ID"].flatMap(UInt8.init) ?? 1
        printKeyConfig(try KeyRing(current: (keyID, try KeyRing.readKey(at: path))))
    case "new-token":
        guard args.count == 2 else { usage() }
        let token = DeviceRegistry.newToken()
        print("token (give this to the device, then forget it): \(token)")
        let entry = DeviceRegistry.Entry(name: args[1], tokenSHA256: DeviceRegistry.hash(token: token))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        print("devices-file entry: \(String(decoding: try encoder.encode(entry), as: UTF8.self))")
    default:
        usage()
    }
} catch {
    fail("\(error)")
}
