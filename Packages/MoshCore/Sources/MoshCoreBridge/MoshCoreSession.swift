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
    private let resources: MoshInvocationResources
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

        guard let inputFile = fdopen(inputPipe[0], "r") else {
            Darwin.close(inputPipe[0])
            Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0])
            Darwin.close(outputPipe[1])
            throw MoshCoreSessionError.fileOpenFailed
        }
        guard let outputFile = fdopen(outputPipe[1], "w") else {
            fclose(inputFile)
            Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0])
            Darwin.close(outputPipe[1])
            throw MoshCoreSessionError.fileOpenFailed
        }

        setvbuf(inputFile, nil, _IONBF, 0)
        setvbuf(outputFile, nil, _IONBF, 0)

        let readerFD = Darwin.dup(outputPipe[0])
        guard readerFD >= 0 else {
            let error = errno
            fclose(inputFile)
            fclose(outputFile)
            Darwin.close(inputPipe[1])
            Darwin.close(outputPipe[0])
            throw MoshCoreSessionError.pipeFailed(error)
        }

        inputWriteFD = inputPipe[1]
        outputReadFD = outputPipe[0]
        let windowSize = UnsafeMutablePointer<winsize>.allocate(capacity: 1)
        windowSize.initialize(to: Self.makeWindowSize(columns: columns, rows: rows))
        resources = MoshInvocationResources(
            inputFile: inputFile,
            outputFile: outputFile,
            windowSize: windowSize
        )

        startReader(fileDescriptor: readerFD)
        startMosh(
            host: host,
            port: String(port),
            key: key,
            predictionMode: predictionMode
        )
    }

    deinit {
        closeSync()
    }

    public func send(_ data: Data) throws {
        let fileDescriptor = try duplicatedInputFileDescriptor()
        defer { Darwin.close(fileDescriptor) }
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
        resources.resize(to: Self.makeWindowSize(columns: columns, rows: rows))
    }

    public func close() {
        closeSync()
    }

    private func duplicatedInputFileDescriptor() throws -> Int32 {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed, inputWriteFD >= 0 else {
            throw MoshCoreSessionError.closed
        }
        let duplicated = Darwin.dup(inputWriteFD)
        guard duplicated >= 0 else {
            throw MoshCoreSessionError.writeFailed(errno)
        }
        guard Darwin.fcntl(duplicated, F_SETNOSIGPIPE, 1) == 0 else {
            let error = errno
            Darwin.close(duplicated)
            throw MoshCoreSessionError.writeFailed(error)
        }
        return duplicated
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
            defer { Darwin.close(fileDescriptor) }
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
            if let self {
                self.closeSync()
            } else {
                continuation.finish()
            }
        }
    }

    private func startMosh(
        host: String,
        port: String,
        key: String,
        predictionMode: String
    ) {
        let invocationResources = resources
        // A thread of its own: a dispatch worker can be neither signalled nor ended by the client.
        let thread = Thread {
            invocationResources.clientThreadDidStart()
            host.withCString { hostPointer in
                port.withCString { portPointer in
                    key.withCString { keyPointer in
                        predictionMode.withCString { predictionPointer in
                            _ = mosh_main(
                                invocationResources.inputFile,
                                invocationResources.outputFile,
                                invocationResources.windowSize,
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
        }
        thread.name = "com.magrathean.Termex.mosh"
        thread.qualityOfService = .userInitiated
        thread.start()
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

/// Its destructor runs on the client's thread however that thread ends. The client
/// can end it with `pthread_exit`, and then nothing after `mosh_main` runs.
private let moshClientThreadKey: pthread_key_t = {
    var key = pthread_key_t()
    let result = pthread_key_create(&key) { pointer in
        Unmanaged<MoshInvocationResources>.fromOpaque(pointer).takeRetainedValue().clientThreadWillEnd()
    }
    precondition(result == 0, "pthread_key_create failed: \(result)")
    return key
}()

private final class MoshInvocationResources: @unchecked Sendable {
    let inputFile: UnsafeMutablePointer<FILE>
    let outputFile: UnsafeMutablePointer<FILE>
    let windowSize: UnsafeMutablePointer<winsize>
    private let lock = NSLock()
    private var clientThread: pthread_t?

    init(
        inputFile: UnsafeMutablePointer<FILE>,
        outputFile: UnsafeMutablePointer<FILE>,
        windowSize: UnsafeMutablePointer<winsize>
    ) {
        self.inputFile = inputFile
        self.outputFile = outputFile
        self.windowSize = windowSize
    }

    func clientThreadDidStart() {
        pthread_setspecific(moshClientThreadKey, Unmanaged.passRetained(self).toOpaque())
        lock.lock()
        clientThread = pthread_self()
        lock.unlock()
    }

    /// The client reads the size again only when its own thread receives SIGWINCH.
    func resize(to size: winsize) {
        lock.lock()
        defer { lock.unlock() }
        windowSize.pointee = size
        if let clientThread {
            pthread_kill(clientThread, SIGWINCH)
        }
    }

    func clientThreadWillEnd() {
        lock.lock()
        clientThread = nil
        lock.unlock()
        fclose(inputFile)
        fclose(outputFile)
    }

    deinit {
        windowSize.deinitialize(count: 1)
        windowSize.deallocate()
    }
}
