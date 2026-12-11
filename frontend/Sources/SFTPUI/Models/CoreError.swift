import Foundation

/// Standard protocol error keys defined by the NDJSON JSON-RPC 2.0 specification.
public enum CoreErrorKey: String, Codable, Sendable, CaseIterable {
    case invalidRequest = "ERR_INVALID_REQUEST"
    case methodNotFound = "ERR_METHOD_NOT_FOUND"
    case invalidParams = "ERR_INVALID_PARAMS"
    case authFailed = "ERR_AUTH_FAILED"
    case hostKeyMismatch = "ERR_HOST_KEY_MISMATCH"
    case hostKeyRejected = "ERR_HOST_KEY_REJECTED"
    case connectionNotFound = "ERR_CONNECTION_NOT_FOUND"
    case connectionLost = "ERR_CONNECTION_LOST"
    case permissionDenied = "ERR_PERMISSION_DENIED"
    case notFound = "ERR_NOT_FOUND"
    case alreadyExists = "ERR_ALREADY_EXISTS"
    case remoteCommandMissing = "ERR_REMOTE_COMMAND_MISSING"
    case remoteExecUnsupported = "ERR_REMOTE_EXEC_UNSUPPORTED"
    case archiveUnsupportedFormat = "ERR_ARCHIVE_UNSUPPORTED_FORMAT"
    case cancelled = "ERR_CANCELLED"
    case `internal` = "ERR_INTERNAL"
}

/// Structured error payload returned in JSON-RPC error `data`.
public struct CoreErrorData: Codable, Sendable, Equatable {
    public var errorKey: String
    public var detail: String?
    public var method: String?
    public var hostName: String?
    public var fingerprint: String?
    public var connectionId: String?
    public var path: String?
    public var command: String?
    public var suggestion: String?
    public var requestId: String?

    /// Creates a structured protocol error data payload.
    public init(
        errorKey: String,
        detail: String? = nil,
        method: String? = nil,
        hostName: String? = nil,
        fingerprint: String? = nil,
        connectionId: String? = nil,
        path: String? = nil,
        command: String? = nil,
        suggestion: String? = nil,
        requestId: String? = nil
    ) {
        self.errorKey = errorKey
        self.detail = detail
        self.method = method
        self.hostName = hostName
        self.fingerprint = fingerprint
        self.connectionId = connectionId
        self.path = path
        self.command = command
        self.suggestion = suggestion
        self.requestId = requestId
    }

    /// Returns the strongly typed `CoreErrorKey` if recognized.
    public var typedErrorKey: CoreErrorKey? {
        CoreErrorKey(rawValue: errorKey)
    }
}

/// JSON-RPC 2.0 error object received from `sftp-core` or synthesized locally.
public struct CoreError: Error, Codable, Sendable, Equatable, LocalizedError {
    public var code: Int
    public var message: String
    public var data: CoreErrorData?

    /// Creates a `CoreError` with a JSON-RPC code, human message, and optional structured data.
    public init(code: Int, message: String, data: CoreErrorData? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    /// Returns the recognized protocol error key, if present.
    public var errorKey: CoreErrorKey? {
        data?.typedErrorKey
    }

    /// Provides a user-facing localized error description.
    public var errorDescription: String? {
        if let key = errorKey {
            switch key {
            case .remoteCommandMissing:
                let cmd = data?.command ?? "archive tool"
                if let suggestion = data?.suggestion, !suggestion.isEmpty {
                    return "Remote host is missing `\(cmd)`. Install `\(cmd)` on the server or switch to `.\(suggestion)`."
                }
                return "Remote host is missing required command `\(cmd)`."
            case .remoteExecUnsupported:
                return "Remote SSH account does not allow shell execution (SFTP-only / restricted shell). Remote archive operations require SSH exec."
            case .authFailed:
                return "SSH authentication failed: \(data?.detail ?? message)"
            case .hostKeyMismatch:
                return "Host key fingerprint mismatch for \(data?.hostName ?? "remote host")."
            case .hostKeyRejected:
                return "Connection aborted because the host key was not trusted."
            case .connectionLost:
                return "Remote connection was lost. \(data?.detail ?? "Please reconnect.")"
            case .permissionDenied:
                return "Permission denied for \(data?.path ?? "target path")."
            default:
                break
            }
        }
        if let detail = data?.detail, !detail.isEmpty, !message.contains(detail) {
            return "\(message) (\(detail))"
        }
        return message
    }

    /// Builds a standard local client transport or internal error.
    public static func internalError(_ message: String, detail: String? = nil) -> CoreError {
        CoreError(
            code: -32099,
            message: message,
            data: CoreErrorData(errorKey: CoreErrorKey.internal.rawValue, detail: detail)
        )
    }
}
