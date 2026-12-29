import Darwin

/// Why a spawned test child has no exit status to compare.
enum ChildExitFailure: Error, Equatable {
    case waitFailed(errno: Int32)
    case signalled(Int32)
}

/// Waits for `pid` and returns its exit status. Throws when the wait fails or a signal ended the
/// child, because its status bits would otherwise read as exit 0.
func childExitStatus(of pid: pid_t) throws -> Int32 {
    var status: Int32 = 0
    var waited: pid_t
    repeat {
        waited = waitpid(pid, &status, 0)
    } while waited == -1 && errno == EINTR
    guard waited == pid else {
        throw ChildExitFailure.waitFailed(errno: errno)
    }
    // The low seven bits hold the signal and are zero after a normal exit.
    let signal = status & 0x7f
    guard signal == 0 else {
        throw ChildExitFailure.signalled(signal)
    }
    return (status >> 8) & 0xff
}
