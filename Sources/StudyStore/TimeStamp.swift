import Foundation
import StudyCore

#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Keep both integer components of the filesystem timestamp for backups and
/// transactional writes. Converting to Date and back would round nanoseconds.
struct FileMoment: Codable, Sendable, Equatable {
    let seconds: Int
    let nanos: Int

    init(stamp: Stamp) {
        seconds = stamp.modifiedSeconds
        nanos = stamp.modifiedNanos
    }

    init(date: Date) {
        let instant = date.timeIntervalSinceReferenceDate
        let start = floor(instant)
        let fraction = Int(((instant - start) * 1_000_000_000).rounded())
        seconds = Int(start + Date.timeIntervalBetween1970AndReferenceDate) + fraction / 1_000_000_000
        nanos = fraction % 1_000_000_000
    }

    var date: Date {
        // Use the same epoch as EventClock before adding fractions. Rounding
        // Unix seconds first would split equivalent dates into adjacent anchors.
        let start = Double(seconds) - Date.timeIntervalBetween1970AndReferenceDate
        return Date(timeIntervalSinceReferenceDate: start + Double(nanos) / 1_000_000_000)
    }

    var isValid: Bool {
        (0..<1_000_000_000).contains(nanos) && EventClock.valid(date)
    }

    /// Called only on fresh copies before their final atomic rename. Never
    /// modify a source entry or follow an untrusted link to set its timestamp.
    func install(on file: URL) throws {
        let handle = file.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard handle >= 0 else { throw ContentError(file.lastPathComponent, "无法设置文件时间") }
        defer { _ = close(handle) }
        var info = stat()
        guard isValid, fstat(handle, &info) == 0,
            info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_nlink == 1
        else { throw ContentError(file.lastPathComponent, "文件时间或新建副本无效") }
        #if os(Linux)
        let atime = info.st_atim
        #else
        let atime = info.st_atimespec
        #endif
        let dates = [atime, timespec(tv_sec: seconds, tv_nsec: nanos)]
        guard futimens(handle, dates) == 0 else {
            throw ContentError(file.lastPathComponent, "无法保存原时间，请检查目标卷和权限")
        }
    }
}

extension Stamp {
    var moment: FileMoment { FileMoment(stamp: self) }
}

typealias FileMoments = [String: FileMoment]
