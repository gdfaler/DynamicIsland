import Foundation
import CryptoKit

/// The relay and the app exchange only a fixed event type and an opaque turn key.
struct CodexEvent: Equatable {
    enum Kind: String, Decodable {
        case start = "UserPromptSubmit"
        case permission = "PermissionRequest"
        case progress = "PostToolUse"
        case stop = "Stop"
        case interrupt = "Interrupt"
    }

    static let notification = Notification.Name("local.dynamicisland.codex.v1")
    let kind: Kind
    let key: String

    private struct Input: Decodable {
        let hook_event_name: Kind
        let session_id: String
        let turn_id: String
    }

    static func parse(_ data: Data) -> Self? {
        guard let input = try? JSONDecoder().decode(Input.self, from: data),
              !input.session_id.isEmpty, !input.turn_id.isEmpty else { return nil }
        let digest = SHA256.hash(data: Data("\(input.session_id)\0\(input.turn_id)".utf8))
        return Self(kind: input.hook_event_name, key: Data(digest).base64EncodedString())
    }

    var message: String { kind.rawValue + ":" + key }

    static func decode(_ message: String) -> Self? {
        guard message.utf8.count < 80, let colon = message.firstIndex(of: ":"),
              let kind = Kind(rawValue: String(message[..<colon])) else { return nil }
        let key = String(message[message.index(after: colon)...])
        guard key.utf8.count == 44, Data(base64Encoded: key)?.count == 32 else { return nil }
        return Self(kind: kind, key: key)
    }
}

#if CODEX_HOOK
/// Built separately. No app launch, files, chat output or approval decisions.
@main
enum CodexRelay {
    static func main() {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        if let event = CodexEvent.parse(data) {
            DistributedNotificationCenter.default().postNotificationName(
                CodexEvent.notification, object: event.message, userInfo: nil, deliverImmediately: true)
        }
        print("{}")
    }
}
#endif
