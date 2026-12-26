import Foundation
import CoreServices

// MARK: - 基于 macOS 原生 FSEvents 的零轮询文件夹监听器

public final class FolderMonitor: @unchecked Sendable {
    private var streamRef: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.aurawall.foldermonitor", qos: .utility)
    private let queueSpecificKey = DispatchSpecificKey<Bool>()
    private var watchedPaths: [String] = []
    private let onFoldersChanged: @Sendable ([String]) -> Void
    private var pendingChangedPaths = Set<String>()
    private var debounceWorkItem: DispatchWorkItem?

    public init(onFoldersChanged: @escaping @Sendable ([String]) -> Void) {
        self.onFoldersChanged = onFoldersChanged
        self.queue.setSpecific(key: queueSpecificKey, value: true)
    }

    deinit {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        if let stream = streamRef {
            streamRef = nil
            if DispatchQueue.getSpecific(key: queueSpecificKey) == true {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
            } else {
                queue.sync {
                    FSEventStreamStop(stream)
                    FSEventStreamInvalidate(stream)
                    FSEventStreamRelease(stream)
                }
            }
        }
    }

    /// 更新当前需要实时监听的本地文件夹路径集合
    public func updateWatchedFolders(_ paths: [String]) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let validPaths = Array(Set(paths)).filter { path in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            }.sorted()

            guard validPaths != self.watchedPaths else { return }
            self.teardownStreamOnQueue()
            self.watchedPaths = validPaths

            guard !validPaths.isEmpty else { return }
            self.startStreamOnQueue(paths: validPaths)
        }
    }

    /// 停止所有监听（支持在自身串行队列或外部任意线程安全调用，杜绝自同步死锁）
    public func stopMonitoring() {
        if DispatchQueue.getSpecific(key: queueSpecificKey) == true {
            teardownStreamOnQueue()
            watchedPaths = []
        } else {
            queue.sync {
                teardownStreamOnQueue()
                watchedPaths = []
            }
        }
    }

    // MARK: - FSEventStream 生命周期

    private func startStreamOnQueue(paths: [String]) {
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { (_, clientCallBackInfo, numEvents, eventPaths, _, _) in
            guard let info = clientCallBackInfo else { return }
            let monitor = Unmanaged<FolderMonitor>.fromOpaque(info).takeUnretainedValue()
            guard let cfPaths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] else { return }
            let slice = Array(cfPaths.prefix(numEvents))
            monitor.handleRawEventsOnQueue(slice)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.streamRef = stream
    }

    private func teardownStreamOnQueue() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        pendingChangedPaths.removeAll()

        if let stream = streamRef {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            streamRef = nil
        }
    }

    private func handleRawEventsOnQueue(_ changedFiles: [String]) {
        // 找出变更文件归属的监听根目录
        for file in changedFiles {
            for root in watchedPaths where file.hasPrefix(root) {
                pendingChangedPaths.insert(root)
            }
        }

        guard !pendingChangedPaths.isEmpty else { return }

        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            let roots = Array(self.pendingChangedPaths)
            self.pendingChangedPaths.removeAll()
            if !roots.isEmpty {
                self.onFoldersChanged(roots)
            }
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
}
