import Foundation

/// A message of the Jupyter kernel protocol, in the JSON form the Jupyter
/// server uses on its WebSocket.
public struct JupyterMessage {
    public var header: [String: JSONValue]
    public var parentHeader: [String: JSONValue]
    public var metadata: [String: JSONValue]
    public var content: [String: JSONValue]
    public var channel: String

    public var type: String { header["msg_type"]?.stringValue ?? "" }
    public var id: String { header["msg_id"]?.stringValue ?? "" }
    public var parentID: String { parentHeader["msg_id"]?.stringValue ?? "" }

    public static func make(type: String, content: [String: JSONValue], session: String,
                            channel: String = "shell") -> JupyterMessage {
        let formatter = ISO8601DateFormatter()
        let header: [String: JSONValue] = [
            "msg_id": .string(UUID().uuidString.lowercased()),
            "username": .string("username"),
            "session": .string(session),
            "date": .string(formatter.string(from: Date())),
            "msg_type": .string(type),
            "version": .string("5.3"),
        ]
        return JupyterMessage(header: header, parentHeader: [:], metadata: [:], content: content, channel: channel)
    }

    public func json() -> String {
        JSONWriter.compactString(.object([
            "header": .object(header),
            "parent_header": .object(parentHeader),
            "metadata": .object(metadata),
            "content": .object(content),
            "channel": .string(channel),
            "buffers": .array([]),
        ]))
    }

    public static func parse(_ text: String) -> JupyterMessage? {
        guard let root = try? JSONParser.parse(text), case .object(let o) = root else { return nil }
        return JupyterMessage(header: o["header"]?.objectValue ?? [:],
                              parentHeader: o["parent_header"]?.objectValue ?? [:],
                              metadata: o["metadata"]?.objectValue ?? [:],
                              content: o["content"]?.objectValue ?? [:],
                              channel: o["channel"]?.stringValue ?? "")
    }

    public static func execute(code: String, session: String, stopOnError: Bool = true) -> JupyterMessage {
        make(type: "execute_request", content: [
            "code": .string(code),
            "silent": .bool(false),
            "store_history": .bool(true),
            "user_expressions": .object([:]),
            "allow_stdin": .bool(true),
            "stop_on_error": .bool(stopOnError),
        ], session: session)
    }

    public static func complete(code: String, cursor: Int, session: String) -> JupyterMessage {
        make(type: "complete_request", content: ["code": .string(code), "cursor_pos": .int(cursor)], session: session)
    }

    public static func inspect(code: String, cursor: Int, session: String) -> JupyterMessage {
        make(type: "inspect_request", content: [
            "code": .string(code), "cursor_pos": .int(cursor), "detail_level": .int(0),
        ], session: session)
    }

    public static func kernelInfo(session: String) -> JupyterMessage {
        make(type: "kernel_info_request", content: [:], session: session)
    }

    public static func inputReply(_ value: String, session: String) -> JupyterMessage {
        make(type: "input_reply", content: ["value": .string(value)], session: session, channel: "stdin")
    }

    /// A request of the debug adapter protocol, carried on the control channel.
    public static func debug(command: String, arguments: [String: JSONValue], seq: Int, session: String) -> JupyterMessage {
        make(type: "debug_request", content: [
            "type": .string("request"),
            "seq": .int(seq),
            "command": .string(command),
            "arguments": .object(arguments),
        ], session: session, channel: "control")
    }
}

/// Applying the output messages of a kernel to the outputs of a cell.
public enum OutputReducer {
    /// Add the output carried by a message. Stream text is merged with the
    /// stream output before it, as Jupyter does.
    public static func append(_ message: JupyterMessage, to outputs: inout [JSONValue]) {
        var output = message.content
        output["output_type"] = .string(message.type)
        switch message.type {
        case "stream":
            let text = output["text"]?.stringValue ?? ""
            if case .object(var last)? = outputs.last, last["output_type"]?.stringValue == "stream",
               last["name"] == output["name"] {
                let merged = ANSIParser.applyControlCharacters((last["text"]?.stringValue ?? "") + text)
                last["text"] = .string(merged)
                outputs[outputs.count - 1] = .object(last)
            } else {
                output["text"] = .string(ANSIParser.applyControlCharacters(text))
                outputs.append(.object(output))
            }
        case "execute_result", "display_data":
            if output["metadata"] == nil { output["metadata"] = .object([:]) }
            outputs.append(.object(output))
        case "error":
            outputs.append(.object(output))
        default:
            break
        }
    }

    /// Replace the outputs which were shown under a display id.
    public static func update(displayID: String, with message: JupyterMessage, in outputs: inout [JSONValue]) {
        for (index, output) in outputs.enumerated() {
            guard case .object(var o) = output, o["transient"]?["display_id"]?.stringValue == displayID else { continue }
            o["data"] = message.content["data"]
            o["metadata"] = message.content["metadata"] ?? .object([:])
            outputs[index] = .object(o)
        }
    }
}
