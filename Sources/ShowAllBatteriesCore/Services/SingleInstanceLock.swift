import Darwin
import Foundation

/// Single-instance advisory file lock (`flock`) paired with `DistributedNotificationCenter`
/// so launching a second instance brings the primary window forward and exits cleanly.
public final class SingleInstanceLock: @unchecked Sendable {
    private var fd: Int32 = -1
    private let notificationName: Notification.Name
    private var observer: NSObjectProtocol?
    private let lockFileURL: URL

    public init(instanceKey: String? = nil) {
        let sanitized = (instanceKey ?? "default")
            .lowercased()
            .map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }
        let suffix = String(sanitized)
        self.notificationName = Notification.Name("com.vcdx71.ShowAllBatteries.activate.\(suffix)")
        AppPaths.ensureDirectoryExists(AppPaths.applicationSupportDirectory)
        self.lockFileURL = AppPaths.applicationSupportDirectory.appendingPathComponent(".instance-\(suffix).lock")
    }

    deinit {
        release()
    }

    /// Attempts to acquire the single-instance lock. Returns `true` if this is the primary instance.
    public func tryAcquire() -> Bool {
        let handle = open(lockFileURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard handle >= 0 else { return true } // Fail open if directory is unwritable

        if flock(handle, LOCK_EX | LOCK_NB) == 0 {
            fd = handle
            let pidString = "\(ProcessInfo.processInfo.processIdentifier)\n"
            ftruncate(handle, 0)
            lseek(handle, 0, SEEK_SET)
            _ = pidString.withCString { ptr in
                write(handle, ptr, strlen(ptr))
            }
            return true
        } else {
            close(handle)
            return false
        }
    }

    /// Signals the already-running instance to restore its dashboard window.
    public func notifyExistingInstance() {
        DistributedNotificationCenter.default().postNotificationName(
            notificationName,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public func observeActivationRequests(handler: @escaping @Sendable () -> Void) {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: notificationName,
            object: nil,
            queue: .main
        ) { _ in
            handler()
        }
    }

    public func release() {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
            self.observer = nil
        }
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }
}
