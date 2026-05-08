import Darwin
import Foundation
import mosh

public enum MoshCoreSessionError: Error, Sendable {
    case pipeFailed(Int32)
    case fileOpenFailed
    case closed
    case writeFailed(Int32)
}

public final class MoshCoreSession: @unchecked Sendable {
    public let output: AsyncStream<[UInt8]>

    private let continuation: AsyncStream<[UInt8]>.Continuation
    private let stateLock = NSLock()
    private let windowSize: UnsafeMutablePointer<winsize>
    private var inputWriteFD: Int32
    private var outputReadFD: Int32
    private var isClosed = false

    public init(
        host: String,
        port: Int,
        key: String,
        columns: Int,
        rows: Int,
        predictionMode: String = "adaptive"
    ) throws {
        var capturedContinuation: AsyncStream<[UInt8]>.Continuation?
        output = AsyncStream<[UInt8]> { continuation in
            capturedContinuation = continuation
        }
        continuation = capturedContinuation!

        var inputPipe = [Int32](repeating: 0, count: 2)
        var outputPipe = [Int32](repeating: 0, count: 2)
        guard pipe(&inputPipe) == 0 else {
            throw MoshCoreSessionError.pipeFailed(errno)
        }
        guard pipe(&outputPipe) == 0 else {
            Darwin.close(inputPipe[0])
            Darwin.close(inputPipe[1])
            throw MoshCoreSessionError.pipeFailed(errno)
        }

        guard let inputFile = fdopen(inputPipe[0], "r"),
              let outputFile = fdopen(outputPipe[1], "w")
        else {
            Darwin.close(inputPipe[0])
            Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0])
            Darwin.close(outputPipe[1])
            throw MoshCoreSessionError.fileOpenFailed
        }

        setvbuf(inputFile, nil, _IONBF, 0)
        setvbuf(outputFile, nil, _IONBF, 0)

        inputWriteFD = inputPipe[1]
        outputReadFD = outputPipe[0]
        windowSize = UnsafeMutablePointer<winsize>.allocate(capacity: 1)
        windowSize.initialize(to: Self.makeWindowSize(columns: columns, rows: rows))

        startReader(fileDescriptor: outputPipe[0])
        startMosh(
            inputFile: inputFile,
            outputFile: outputFile,
            host: host,
            port: String(port),
            key: key,
            predictionMode: predictionMode
        )
    }

    deinit {
        closeSync()
        windowSize.deinitialize(count: 1)
        windowSize.deallocate()
    }

    public func send(_ data: Data) throws {
        let fileDescriptor = try activeInputFileDescriptor()
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(
                    fileDescriptor,
                    baseAddress.advanced(by: written),
                    rawBuffer.count - written
                )
                if result < 0, errno == EINTR {
                    continue
                }
                guard result > 0 else {
                    throw MoshCoreSessionError.writeFailed(errno)
                }
                written += result
            }
        }
    }

    public func resize(columns: Int, rows: Int) {
        stateLock.lock()
        windowSize.pointee = Self.makeWindowSize(columns: columns, rows: rows)
        stateLock.unlock()
    }

    public func close() {
        closeSync()
    }

    private func activeInputFileDescriptor() throws -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed, inputWriteFD >= 0 else {
            throw MoshCoreSessionError.closed
        }
        return inputWriteFD
    }

    private func closeSync() {
        stateLock.lock()
        if isClosed {
            stateLock.unlock()
            return
        }
        isClosed = true
        let inputFD = inputWriteFD
        let outputFD = outputReadFD
        inputWriteFD = -1
        outputReadFD = -1
        stateLock.unlock()

        if inputFD >= 0 {
            Darwin.close(inputFD)
        }
        if outputFD >= 0 {
            Darwin.close(outputFD)
        }
        continuation.finish()
    }

    private func startReader(fileDescriptor: Int32) {
        let continuation = continuation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = Darwin.read(fileDescriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR {
                    continue
                }
                guard count > 0 else {
                    break
                }
                continuation.yield(Array(buffer.prefix(count)))
            }
            self?.closeSync()
        }
    }

    private func startMosh(
        inputFile: UnsafeMutablePointer<FILE>,
        outputFile: UnsafeMutablePointer<FILE>,
        host: String,
        port: String,
        key: String,
        predictionMode: String
    ) {
        let resources = MoshInvocationResources(
            inputFile: inputFile,
            outputFile: outputFile,
            windowSize: windowSize
        )
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            host.withCString { hostPointer in
                port.withCString { portPointer in
                    key.withCString { keyPointer in
                        predictionMode.withCString { predictionPointer in
                            _ = mosh_main(
                                resources.inputFile,
                                resources.outputFile,
                                resources.windowSize,
                                moshStateCallback,
                                nil,
                                hostPointer,
                                portPointer,
                                keyPointer,
                                predictionPointer,
                                nil,
                                0,
                                nil
                            )
                        }
                    }
                }
            }
            fclose(resources.inputFile)
            fclose(resources.outputFile)
            self?.closeSync()
        }
    }

    private static func makeWindowSize(columns: Int, rows: Int) -> winsize {
        winsize(
            ws_row: UInt16(max(1, min(rows, Int(UInt16.max)))),
            ws_col: UInt16(max(1, min(columns, Int(UInt16.max)))),
            ws_xpixel: 0,
            ws_ypixel: 0
        )
    }
}

private let moshStateCallback: @convention(c) (
    UnsafeRawPointer?,
    UnsafeRawPointer?,
    Int
) -> Void = { _, _, _ in }

private struct MoshInvocationResources: @unchecked Sendable {
    var inputFile: UnsafeMutablePointer<FILE>
    var outputFile: UnsafeMutablePointer<FILE>
    var windowSize: UnsafeMutablePointer<winsize>
}
