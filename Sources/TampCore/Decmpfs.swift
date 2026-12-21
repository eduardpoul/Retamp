import Compression
import Darwin
import Foundation

/// Алгоритм сжатия файла. Номера типов decmpfs проверены на macOS 27.3:
/// LZFSE 11 (внутри атрибута) / 12 (resource fork), LZVN 7 / 8.
/// LZVN в libcompression не объявлен, но доступен под номером 0x900 и даёт «сырой» поток, который ждёт ядро.
public enum Algorithm: String, Codable, CaseIterable, Sendable {
    case lzfse, lzvn

    var inlineType: UInt32 { self == .lzfse ? 11 : 7 }
    var forkType: UInt32 { self == .lzfse ? 12 : 8 }
    var lib: compression_algorithm { self == .lzfse ? COMPRESSION_LZFSE : compression_algorithm(rawValue: 0x900) }

    public var title: String { self == .lzfse ? "LZFSE" : "LZVN" }
}

enum Decmpfs {
    static let blockSize = 65536
    static let magic: UInt32 = 0x636d_7066 // 'cmpf'
    static let maxInline = 3786            // данные, которые помещаются в сам атрибут
    static let dstCapacity = blockSize + 4096
    static let maxFork = UInt64(UInt32.max) // смещения в таблице и position у setxattr — 32 бита

    static func header(type: UInt32, size: UInt64) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: magic.littleEndian) { out.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: type.littleEndian) { out.replaceSubrange(4..<8, with: $0) }
        withUnsafeBytes(of: size.littleEndian) { out.replaceSubrange(8..<16, with: $0) }
        return out
    }

    /// Таблица смещений блоков в начале resource fork: n+1 чисел по 4 байта.
    static func table(sizes: [UInt32]) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity((sizes.count + 1) * 4)
        var off = UInt32((sizes.count + 1) * 4)
        func put(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
        put(off)
        for s in sizes { off &+= s; put(off) }
        return out
    }

    static func forkSize(sizes: [UInt32], payload: UInt64) -> UInt64 { UInt64(sizes.count + 1) * 4 + payload }
}

/// Буферы одного потока: блок исходных данных, сжатый блок, рабочая память кодека и буфер записи.
/// Берутся из пула и возвращаются, чтобы не выделять память на каждый файл.
final class Buffers {
    static let ioSize = 256 << 10
    let src = UnsafeMutablePointer<UInt8>.allocate(capacity: Decmpfs.blockSize)
    let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: Decmpfs.dstCapacity)
    let io = UnsafeMutablePointer<UInt8>.allocate(capacity: Buffers.ioSize)
    let scratch: UnsafeMutableRawPointer

    init() {
        let n = max(compression_encode_scratch_buffer_size(COMPRESSION_LZFSE),
                    compression_encode_scratch_buffer_size(Algorithm.lzvn.lib))
        scratch = UnsafeMutableRawPointer.allocate(byteCount: max(n, 1), alignment: 16)
    }

    deinit {
        src.deallocate(); dst.deallocate(); io.deallocate(); scratch.deallocate()
    }

    /// Сжимает `count` байт из `src` в `dst`. Возвращает размер или 0 при ошибке.
    func encode(_ count: Int, _ algo: Algorithm) -> Int {
        let n = compression_encode_buffer(dst, Decmpfs.dstCapacity, src, count, scratch, algo.lib)
        if algo == .lzvn, n == 0 || n >= count {
            // Несжимаемый блок LZVN: байт 0x06 и сами данные, так его понимает ядро.
            dst[0] = 0x06
            memcpy(dst + 1, src, count)
            return count + 1
        }
        return n
    }
}

final class BufferPool: @unchecked Sendable {
    static let shared = BufferPool()
    private let lock = NSLock()
    private var free: [Buffers] = []

    func get() -> Buffers {
        lock.lock(); defer { lock.unlock() }
        return free.popLast() ?? Buffers()
    }

    func put(_ b: Buffers) {
        lock.lock(); defer { lock.unlock() }
        if free.count < 2 { free.append(b) }
    }

    /// Отдать память, когда работы нет.
    func drain() {
        lock.lock(); free.removeAll(); lock.unlock()
    }
}

/// Читает до `count` байт с позиции `offset`, повторяя короткие чтения.
func readFull(_ fd: Int32, _ buf: UnsafeMutablePointer<UInt8>, _ count: Int, _ offset: off_t) -> Int {
    var got = 0
    while got < count {
        let r = pread(fd, buf + got, count - got, offset + off_t(got))
        if r < 0 {
            if errno == EINTR { continue }
            return -1
        }
        if r == 0 { break }
        got += r
    }
    return got
}
