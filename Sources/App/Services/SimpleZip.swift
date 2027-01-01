import Foundation

/// 仅实现 store-only ZIP，满足插件包、Preset 自包含导出、诊断包分享。
/// 不做压缩：插件 dylib/IPA 本身已高度压缩，store 模式可靠且实现简单。
enum SimpleZip {
    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            table[i] = c
        }
        return table
    }()

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    struct Entry {
        let relativePath: String
        let data: Data
        let mode: UInt16
    }

    static func archive(files: [(URL, String)], to output: URL) throws {
        var entries: [Entry] = []
        for (url, relative) in files {
            let data = try Data(contentsOf: url)
            let isExecutable = (try? url.resourceValues(forKeys: [.isExecutableKey]).isExecutable) ?? false
            entries.append(Entry(relativePath: relative, data: data, mode: isExecutable ? 0o755 : 0o644))
        }
        try archive(entries: entries, to: output)
    }

    static func archive(directory: URL, to output: URL, baseDirectory: URL? = nil) throws {
        let base = baseDirectory ?? directory
        var files: [(URL, String)] = []
        let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
        while let item = enumerator?.nextObject() as? URL {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == false else { continue }
            let relative = item.path.replacingOccurrences(of: base.path + "/", with: "")
            files.append((item, relative))
        }
        try archive(files: files, to: output)
    }

    static func archive(entries: [Entry], to output: URL) throws {
        if FileManager.default.fileExists(atPath: output.path) {
            try FileManager.default.removeItem(at: output)
        }
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }

        var centralRecords: [Data] = []
        var offset: UInt32 = 0
        let dateTime = dosDateTime(Date())

        for entry in entries {
            let nameData = Data(entry.relativePath.utf8)
            let crc = crc32(entry.data)
            let localHeader = NSMutableData()
            localHeader.append(uint32(0x04034b50))
            localHeader.append(uint16(20))
            localHeader.append(uint16(0x0800)) // UTF-8 names
            localHeader.append(uint16(0)) // store
            localHeader.append(uint16(dateTime.time))
            localHeader.append(uint16(dateTime.date))
            localHeader.append(uint32(crc))
            localHeader.append(uint32(UInt32(entry.data.count)))
            localHeader.append(uint32(UInt32(entry.data.count)))
            localHeader.append(uint16(UInt16(nameData.count)))
            localHeader.append(uint16(0))
            localHeader.append(nameData)
            handle.write(localHeader as Data)
            handle.write(entry.data)

            let central = NSMutableData()
            central.append(uint32(0x02014b50))
            central.append(uint16(0x0314)) // version 2.0, made by Unix so external_attr is honored
            central.append(uint16(20))
            central.append(uint16(0x0800))
            central.append(uint16(0))
            central.append(uint16(dateTime.time))
            central.append(uint16(dateTime.date))
            central.append(uint32(crc))
            central.append(uint32(UInt32(entry.data.count)))
            central.append(uint32(UInt32(entry.data.count)))
            central.append(uint16(UInt16(nameData.count)))
            central.append(uint16(0))
            central.append(uint16(0))
            central.append(uint16(0)) // internal file attributes
            central.append(uint32((0o100000 | UInt32(entry.mode)) << 16)) // external_attr: S_IFREG | 0755/0644
            central.append(uint32(offset))
            central.append(nameData)
            centralRecords.append(central as Data)

            offset += UInt32(localHeader.length + entry.data.count)
        }

        let centralOffset = offset
        var centralSize: UInt32 = 0
        for record in centralRecords {
            handle.write(record)
            centralSize += UInt32(record.count)
        }

        let eocd = NSMutableData()
        eocd.append(uint32(0x06054b50))
        eocd.append(uint16(0))
        eocd.append(uint16(0))
        eocd.append(uint16(UInt16(entries.count)))
        eocd.append(uint16(UInt16(entries.count)))
        eocd.append(uint32(centralSize))
        eocd.append(uint32(centralOffset))
        eocd.append(uint16(0))
        handle.write(eocd as Data)
        try handle.synchronize()
    }

    private static func uint16(_ value: UInt16) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: MemoryLayout<UInt16>.size)
    }

    private static func uint32(_ value: UInt32) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: MemoryLayout<UInt32>.size)
    }

    private static func dosDateTime(_ date: Date) -> (date: UInt16, time: UInt16) {
        let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, (components.year ?? 1980) - 1980)
        let month = components.month ?? 1
        let day = components.day ?? 1
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let second = (components.second ?? 0) / 2
        let dosDate = UInt16((year << 9) | (month << 5) | day)
        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        return (dosDate, dosTime)
    }
}
