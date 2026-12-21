import CoreServices
import Foundation

/// Наблюдение за папками через FSEvents. События от самого Retamp не приходят (IgnoreSelf),
/// а с сохранённого номера события система досылает всё, что изменилось, пока Retamp не работал.
public final class Watcher {
    public struct Event: Sendable {
        public let path: String
        public let flags: FSEventStreamEventFlags
        public let id: FSEventStreamEventId

        public var isFile: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0 }
        public var isDir: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 }
        public var mustRescan: Bool {
            flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped) != 0
        }
        public var historyDone: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone) != 0 }
        public var rootChanged: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 }
    }

    private var stream: FSEventStreamRef?
    private let handler: ([Event]) -> Void
    public private(set) var lastEventId: FSEventStreamEventId

    public init(paths: [String], since: UInt64, latency: Double = 3, queue: DispatchQueue, handler: @escaping ([Event]) -> Void) {
        self.handler = handler
        lastEventId = since == 0 ? FSEventStreamEventId(kFSEventStreamEventIdSinceNow) : since
        var ctx = FSEventStreamContext(version: 0, info: nil, retain: nil, release: nil, copyDescription: nil)
        ctx.info = Unmanaged.passUnretained(self).toOpaque()
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagIgnoreSelf | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer)
        let cb: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let me = Unmanaged<Watcher>.fromOpaque(info).takeUnretainedValue()
            let arr = unsafeBitCast(paths, to: NSArray.self)
            var events: [Event] = []
            events.reserveCapacity(count)
            for i in 0..<count {
                guard let p = arr[i] as? String else { continue }
                events.append(Event(path: p, flags: flags[i], id: ids[i]))
                me.lastEventId = max(me.lastEventId == FSEventStreamEventId(kFSEventStreamEventIdSinceNow) ? 0 : me.lastEventId, ids[i])
            }
            me.handler(events)
        }
        stream = FSEventStreamCreate(nil, cb, &ctx, paths as CFArray, lastEventId, latency, flags)
        if let stream { FSEventStreamSetDispatchQueue(stream, queue) }
    }

    public func start() { if let stream { FSEventStreamStart(stream) } }

    public func stop() {
        guard let s = stream else { return }
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
        stream = nil
    }

    /// Номер последнего события системы — чтобы следующий запуск начал с него.
    public static func currentEventId() -> UInt64 { FSEventsGetCurrentEventId() }

    deinit { stop() }
}
