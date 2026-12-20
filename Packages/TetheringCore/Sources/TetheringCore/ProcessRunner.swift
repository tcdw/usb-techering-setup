import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
    public let timedOut: Bool
}

/// 运行外部命令（adb / networksetup / osascript）。
///
/// stdout / stderr 写入临时文件而不是 Pipe：adb 首次调用会拉起后台 server，
/// 用 Pipe 时有可能因为子进程继承了写端而一直读不到 EOF。
public enum ProcessRunner {
    public static func run(
        _ executable: String,
        _ arguments: [String],
        timeout: TimeInterval = 30
    ) async throws -> ProcessResult {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("usb-tethering-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out")
        let errURL = base.appendingPathExtension("err")
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? fm.removeItem(at: outURL)
            try? fm.removeItem(at: errURL)
        }

        let outHandle = try FileHandle(forWritingTo: outURL)
        let errHandle = try FileHandle(forWritingTo: errURL)
        defer {
            try? outHandle.close()
            try? errHandle.close()
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outHandle
        process.standardError = errHandle

        let timedOut = Flag()
        let status: Int32 = try await withCheckedThrowingContinuation { cont in
            process.terminationHandler = { p in
                cont.resume(returning: p.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                cont.resume(throwing: error)
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if process.isRunning {
                    timedOut.set()
                    process.terminate()
                }
            }
        }

        let stdout = (try? Data(contentsOf: outURL)) ?? Data()
        let stderr = (try? Data(contentsOf: errURL)) ?? Data()
        return ProcessResult(
            exitCode: status,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self),
            timedOut: timedOut.value
        )
    }

    /// 通过系统授权对话框以管理员权限运行命令（osascript 的 `with administrator privileges`）
    public static func runAsAdministrator(
        _ executable: String,
        _ arguments: [String],
        prompt: String
    ) async throws -> ProcessResult {
        let command = ([executable] + arguments).map(shellQuote).joined(separator: " ")
        let script = "do shell script \(appleScriptString(command)) "
            + "with prompt \(appleScriptString(prompt)) with administrator privileges"
        return try await run("/usr/bin/osascript", ["-e", script], timeout: 300)
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set() { lock.withLock { _value = true } }
}
