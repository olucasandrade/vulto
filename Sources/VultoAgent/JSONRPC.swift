import Foundation

public enum JSONRPCID: Hashable, Sendable {
    case number(Int)
    case string(String)
}

extension JSONRPCID: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) {
            self = .number(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "JSON-RPC id must be a number or a string"
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        }
    }
}

public struct JSONRPCErrorBody: Hashable, Sendable, Codable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }
}

/// One JSON-RPC 2.0 object. `jsonrpc` is optional because Codex app-server
/// omits it; ACP messages include `"jsonrpc":"2.0"`.
public struct JSONRPCMessage: Hashable, Sendable, Codable {
    public var jsonrpc: String?
    public var id: JSONRPCID?
    public var method: String?
    public var params: JSONValue?
    public var result: JSONValue?
    public var error: JSONRPCErrorBody?

    public init(
        jsonrpc: String? = "2.0",
        id: JSONRPCID? = nil,
        method: String? = nil,
        params: JSONValue? = nil,
        result: JSONValue? = nil,
        error: JSONRPCErrorBody? = nil
    ) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
        self.result = result
        self.error = error
    }

    public var isResponse: Bool {
        id != nil && method == nil
    }

    public var isRequest: Bool {
        id != nil && method != nil
    }

    public var isNotification: Bool {
        id == nil && method != nil
    }
}

public enum JSONRPCStandardError {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
}

public struct NewlineFramer: Sendable {
    public private(set) var buffer: Data

    public init() {
        buffer = Data()
    }

    public mutating func append(_ chunk: Data) throws -> [JSONRPCMessage] {
        try append(chunk) { try JSONDecoder().decode(JSONRPCMessage.self, from: $0) }
    }

    mutating func append(_ chunk: Data, decode: (Data) throws -> JSONRPCMessage) throws -> [JSONRPCMessage] {
        buffer.append(chunk)
        var messages: [JSONRPCMessage] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.prefix(upTo: newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            var payload = Data(line)
            if payload.last == 0x0D {
                payload.removeLast()
            }
            if payload.isEmpty {
                continue
            }
            messages.append(try decode(payload))
        }
        return messages
    }

    public static func encode(_ message: JSONRPCMessage) throws -> Data {
        var data = try JSONEncoder().encode(message)
        data.append(0x0A)
        return data
    }
}

public struct JSONRPCFramingError: Error, Equatable, Sendable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}
