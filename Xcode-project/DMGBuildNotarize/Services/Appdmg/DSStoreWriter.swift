import Foundation

/// Writes the `.DS_Store` that holds the DMG window layout, without the Finder.
///
/// Swift port of the `ds-store` (0.1.6) and `macos-alias` (0.2.12) npm packages used by
/// appdmg, both by Linus Unnebäck, MIT licence. Like `ds-store`, it fills a fixed, empty
/// "Bud1" store (`template`) with one B-tree leaf node of records, which is all the Finder
/// needs for a handful of entries.
struct DSStoreWriter {
    enum WriteError: LocalizedError {
        case tooManyRecords
        case aliasFailed(String)

        var errorDescription: String? {
            switch self {
            case .tooManyRecords:
                return ".DS_Store records do not fit in one node."
            case .aliasFailed(let reason):
                return "Could not create the background alias: \(reason)"
            }
        }
    }

    private struct Record {
        let filename: String
        let structureID: String
        let dataType: String
        let payload: Data

        var bytes: Data {
            let name = Array(filename.utf16)
            var data = Data()
            data.appendUInt32(UInt32(name.count))
            for unit in name { data.appendUInt16(unit) }
            data.append(contentsOf: Array(structureID.utf8))
            data.append(contentsOf: Array(dataType.utf8))
            data.append(payload)
            return data
        }
    }

    var iconSize = 80
    var windowX = 100
    var windowY = 100
    var windowWidth = 640
    var windowHeight = 480
    /// RGB, 0…1.
    var backgroundColor: (Double, Double, Double)?
    /// Absolute path of the background picture inside the mounted volume.
    var backgroundPath: String?
    private var iconPositions: [(name: String, x: Int, y: Int)] = []

    mutating func setIconPosition(name: String, x: Int, y: Int) {
        iconPositions.append((name, x, y))
    }

    func write(to url: URL) throws {
        var records = [Record]()
        records.append(
            Record(
                filename: ".",
                structureID: "vSrn",
                dataType: "long",
                payload: Data(uint32: 1)
            )
        )
        for icon in iconPositions {
            var blob = Data()
            blob.appendUInt32(UInt32(truncatingIfNeeded: icon.x))
            blob.appendUInt32(UInt32(truncatingIfNeeded: icon.y))
            blob.append(contentsOf: [0xFF, 0xFF, 0xFF, 0x00, 0, 0, 0, 0])
            records.append(Self.blobRecord(icon.name, "Iloc", blob))
        }

        // The Finder's window bounds include a 22-point title bar.
        let bwsp: [String: Any] = [
            "ContainerShowSidebar": true,
            "ShowPathbar": false,
            "ShowSidebar": true,
            "ShowStatusBar": false,
            "ShowTabView": false,
            "ShowToolbar": false,
            "SidebarWidth": 0,
            "WindowBounds":
                "{{\(windowX), \(windowY)}, {\(windowWidth), \(windowHeight + 22)}}",
        ]
        records.append(Self.blobRecord(".", "bwsp", try Self.binaryPlist(bwsp)))

        var icvp: [String: Any] = [
            "backgroundType": 1,
            "backgroundColorRed": 1.0,
            "backgroundColorGreen": 1.0,
            "backgroundColorBlue": 1.0,
            "showIconPreview": true,
            "showItemInfo": false,
            "textSize": 12.0,
            "iconSize": Double(iconSize),
            "viewOptionsVersion": 1,
            "gridSpacing": 100.0,
            "gridOffsetX": 0.0,
            "gridOffsetY": 0.0,
            "labelOnBottom": true,
            "arrangeBy": "none",
        ]
        if let (red, green, blue) = backgroundColor {
            icvp["backgroundColorRed"] = red
            icvp["backgroundColorGreen"] = green
            icvp["backgroundColorBlue"] = blue
        }
        if let backgroundPath {
            icvp["backgroundType"] = 2
            icvp["backgroundImageAlias"] = try MacAlias.create(
                path: backgroundPath
            )
        }
        records.append(Self.blobRecord(".", "icvp", try Self.binaryPlist(icvp)))

        records.sort(by: Self.recordOrder)

        var node = Data()
        node.appendUInt32(0)  // leaf node: no rightmost child
        node.appendUInt32(UInt32(records.count))
        for record in records { node.append(record.bytes) }
        guard node.count <= 3840 else { throw WriteError.tooManyRecords }

        var store = Self.template
        store.replaceSubrange(
            76..<80,
            with: Data(uint32: UInt32(records.count))
        )
        store.replaceSubrange(4100..<4100 + node.count, with: node)
        try store.write(to: url)
    }

    // MARK: - Records

    private static func blobRecord(
        _ filename: String,
        _ structureID: String,
        _ blob: Data
    ) -> Record {
        var payload = Data(uint32: UInt32(blob.count))
        payload.append(blob)
        // Names are stored fully decomposed, as on HFS+ (TN1150).
        return Record(
            filename: filename.decomposedStringWithCanonicalMapping,
            structureID: structureID,
            dataType: "blob",
            payload: payload
        )
    }

    private static func binaryPlist(_ object: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: object,
            format: .binary,
            options: 0
        )
    }

    /// Records are sorted by file name (HFS+ case-insensitive order), then structure id.
    private nonisolated static func recordOrder(_ a: Record, _ b: Record) -> Bool {
        let nameOrder = hfsCompare(a.filename, b.filename)
        if nameOrder != 0 { return nameOrder < 0 }
        return a.structureID < b.structureID
    }

    /// Simplified TN1150 FastUnicodeCompare: UTF-16 units, case folded, ignoring
    /// U+0000 the way HFS+ does.
    private nonisolated static func hfsCompare(_ a: String, _ b: String) -> Int {
        func folded(_ string: String) -> [UInt16] {
            string.lowercased().utf16.filter { $0 != 0 }
        }
        let lhs = folded(a)
        let rhs = folded(b)
        for (x, y) in zip(lhs, rhs) where x != y {
            return x < y ? -1 : 1
        }
        return lhs.count == rhs.count ? 0 : (lhs.count < rhs.count ? -1 : 1)
    }

    // MARK: - Empty store

    /// `ds-store`'s `assets/DSStore-clean` (15364 bytes): a buddy-allocator header, its
    /// free list and a DSDB B-tree with one empty leaf node at 0x1004. Only the non-zero
    /// byte runs are listed.
    private static let template: Data = {
        var data = Data(count: 15364)
        let runs: [(Int, String)] = [
            (0x0003, "01427564310000200000000800000020000000100c"),
            (0x002E, "0800000008"),
            (0x0047, "02000000000000000700000001000010"),
            (0x0807, "01000000000000080b"),
            (
                0x0C27,
                "0100000020000000010000004000000001000000800000000100000100000000010000020000000001000004"
            ),
            (
                0x0C5B,
                "0100001000000000010000200000000001000040000000000100008000000000010001000000000001000200000000000100040000000000010008000000000001001000000000000100200000000000010040000000000001008000000000000101000000000000010200000000000001040000000000000108000000000000011000000000000001200000000000000140"
            ),
            (0x2007, "03000000000000200b000000450000100c"),
            (0x240F, "01044453444200000001"),
            (
                0x2430,
                "02000000200000006000000000000000010000008000000001000001000000000100000200000000010000040000000002000008000000280000000001000030"
            ),
            (
                0x2478,
                "01000040000000000100008000000000010001000000000001000200000000000100040000000000010008000000000001001000000000000100200000000000010040000000000001008000000000000101000000000000010200000000000001040000000000000108000000000000011000000000000001200000000000000140"
            ),
        ]
        for (offset, hex) in runs {
            var bytes = [UInt8]()
            var index = hex.startIndex
            while index < hex.endIndex {
                let next = hex.index(index, offsetBy: 2)
                bytes.append(UInt8(hex[index..<next], radix: 16)!)
                index = next
            }
            data.replaceSubrange(offset..<offset + bytes.count, with: bytes)
        }
        return data
    }()
}

/// Classic Mac OS alias record (version 2), as written by `macos-alias`'s `create()`.
/// The Finder resolves the DMG window's background picture through it.
enum MacAlias {
    static func create(path targetPath: String) throws -> Data {
        let target = try fileStatus(targetPath)
        let parentPath = (targetPath as NSString).deletingLastPathComponent
        let parent = try fileStatus(parentPath)
        let volumePath = try findVolume(
            startPath: targetPath,
            startStat: target
        )
        let volume = try fileStatus(volumePath)
        let isDirectory = (target.st_mode & S_IFMT) == S_IFDIR

        guard
            let volumeName = try? URL(fileURLWithPath: volumePath)
                .resourceValues(forKeys: [.volumeNameKey]).volumeName
        else {
            throw DSStoreWriter.WriteError.aliasFailed(
                "no volume name for \(volumePath)"
            )
        }
        let fileName = (targetPath as NSString).lastPathComponent
        let parentName = (parentPath as NSString).lastPathComponent
        guard targetPath.hasPrefix(volumePath) else {
            throw DSStoreWriter.WriteError.aliasFailed(
                "\(targetPath) is not inside \(volumePath)"
            )
        }
        let relativePath = String(targetPath.dropFirst(volumePath.count))

        var extras: [(type: Int16, data: Data)] = []
        extras.append((0, Data(parentName.utf8)))
        extras.append(
            (1, Data(uint32: UInt32(truncatingIfNeeded: parent.st_ino)))
        )
        extras.append((14, utf16Counted(fileName)))
        extras.append((15, utf16Counted(volumeName)))
        extras.append((18, Data(relativePath.utf8)))
        extras.append((19, Data(volumePath.utf8)))

        var buf = Data()
        buf.appendUInt32(0)  // user type
        buf.appendUInt16(0)  // total length, set below
        buf.appendUInt16(2)  // version
        buf.appendUInt16(isDirectory ? 1 : 0)
        buf.append(pascal(volumeName, size: 27))
        buf.appendUInt32(appleDate(volume.st_ctimespec))
        buf.append(contentsOf: Array("H+".utf8))
        buf.appendUInt16(volumePath == "/" ? 0 : 5)  // local : other
        buf.appendUInt32(UInt32(truncatingIfNeeded: parent.st_ino))
        buf.append(pascal(fileName, size: 63))
        buf.appendUInt32(UInt32(truncatingIfNeeded: target.st_ino))
        buf.appendUInt32(appleDate(target.st_ctimespec))
        buf.append(Data(count: 8))  // file type and creator
        buf.appendUInt16(0xFFFF)  // nlvlFrom = -1
        buf.appendUInt16(0xFFFF)  // nlvlTo = -1
        buf.appendUInt32(0x0000_0D02)  // volume attributes
        buf.appendUInt16(0)  // volume file system id
        buf.append(Data(count: 10))  // reserved
        for extra in extras {
            buf.appendUInt16(UInt16(bitPattern: extra.type))
            buf.appendUInt16(UInt16(extra.data.count))
            buf.append(extra.data)
            if extra.data.count % 2 == 1 { buf.append(0) }
        }
        buf.appendUInt16(0xFFFF)  // end marker (-1)
        buf.appendUInt16(0)

        buf.replaceSubrange(4..<6, with: Data(uint16: UInt16(buf.count)))
        return buf
    }

    private static func fileStatus(_ path: String) throws -> stat {
        var info = stat()
        guard stat(path, &info) == 0 else {
            throw DSStoreWriter.WriteError.aliasFailed(
                "cannot stat \(path): \(String(cString: strerror(errno)))"
            )
        }
        return info
    }

    /// Walks up until the device changes (a mount point) or the root is reached.
    private static func findVolume(startPath: String, startStat: stat) throws
        -> String
    {
        var lastPath = startPath
        var lastDev = startStat.st_dev
        var lastIno = startStat.st_ino
        while true {
            let parentPath = (lastPath as NSString).deletingLastPathComponent
            let parent = try fileStatus(parentPath.isEmpty ? "/" : parentPath)
            if parent.st_dev != lastDev || parent.st_ino == lastIno {
                return lastPath
            }
            lastDev = parent.st_dev
            lastIno = parent.st_ino
            lastPath = parentPath.isEmpty ? "/" : parentPath
        }
    }

    /// Seconds since 1904-01-01 UTC.
    private static func appleDate(_ time: timespec) -> UInt32 {
        let seconds =
            Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
            + 2_082_844_800
        return UInt32(truncatingIfNeeded: Int64(seconds.rounded()))
    }

    /// Length byte plus a fixed-size, zero-padded UTF-8 field.
    private static func pascal(_ string: String, size: Int) -> Data {
        let bytes = Array(string.utf8.prefix(size))
        var data = Data([UInt8(min(string.utf16.count, size))])
        data.append(contentsOf: bytes)
        data.append(Data(count: size - bytes.count))
        return data
    }

    private static func utf16Counted(_ string: String) -> Data {
        let units = Array(string.utf16)
        var data = Data(uint16: UInt16(units.count))
        for unit in units { data.appendUInt16(unit) }
        return data
    }
}

extension Data {
    init(uint32 value: UInt32) {
        self.init()
        appendUInt32(value)
    }

    init(uint16 value: UInt16) {
        self.init()
        appendUInt16(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    mutating func appendUInt16(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }
}
