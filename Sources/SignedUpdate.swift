import Foundation
import CryptoKit
import Darwin

enum UpdateError:Error { case invalid, rollbackFailed }

enum SignedUpdate {
    static let team = "K5K2SPTZVV"

    static func run(_ tool:String, _ args:[String], limit:Int = 65536) throws -> Data {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath:tool)
        task.arguments = args
        task.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        task.standardInput = FileHandle.nullDevice
        try task.run()
        var data = Data()
        let handle = pipe.fileHandleForReading
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.count > limit {
                try? handle.close()
                if task.isRunning { task.terminate() }
                task.waitUntilExit()
                throw UpdateError.invalid
            }
        }
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw UpdateError.invalid }
        return data
    }

    static func supports(_ minimum:String, on current:OperatingSystemVersion) -> Bool {
        let fields = minimum.split(separator:".",omittingEmptySubsequences:false)
        guard (1...3).contains(fields.count), fields.allSatisfy({ Int($0).map { $0 >= 0 } ?? false }) else { return false }
        let v = fields.compactMap { Int($0) } + [0,0]
        return (v[0],v[1],v[2]) <= (current.majorVersion,current.minorVersion,current.patchVersion)
    }

    static func verify(_ app:URL, version:String, predecessor:Bool = false) throws {
        let requirement = "identifier \"local.gpucoordinator.app\" and anchor apple generic and certificate leaf[subject.OU] = " + team + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        _ = try run("/usr/bin/codesign",["--verify","--strict","--deep","-R="+requirement,app.path])
        _ = try run("/usr/sbin/spctl",["--assess","--type","execute",app.path])
        let data = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        let names = try FileManager.default.contentsOfDirectory(atPath:app.appendingPathComponent("Contents/MacOS").path)
        // A legacy Standard installation may be the source of a migration,
        // never a candidate for the unified update channel.
        let legacy = predecessor && version.compare("1.3.0",options:.numeric) == .orderedAscending
        let executables = Set(names)
        guard let plist = try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any],
              plist["CFBundleShortVersionString"] as? String == version,
              plist["CFBundleIdentifier"] as? String == "local.gpucoordinator.app",
              let min = plist["LSMinimumSystemVersion"] as? String,
              supports(min,on:ProcessInfo.processInfo.operatingSystemVersion),
              executables == ["GPUCoordinator","GPUFanBoost"] || (legacy && executables == ["GPUCoordinator"])
              else { throw UpdateError.invalid }
    }

    static func install(_ app:URL, candidate:URL, current:String, next:String) throws {
        guard next.compare(current,options:.numeric) == .orderedDescending else { throw UpdateError.invalid }
        try verify(app,version:current,predecessor:true)
        try verify(candidate,version:next)
        try exchange(app,candidate)
        do {
            try verify(app,version:next)
        } catch {
            guard (try? exchange(app,candidate)) != nil else { throw UpdateError.rollbackFailed }
            throw error
        }
    }

    // Extract only known regular files to fresh paths. Never let the archive choose a destination.
    static func extract(_ archive:URL, digest:String, directory:URL, version:String) throws -> URL {
        guard let size = try archive.resourceValues(forKeys:[.fileSizeKey]).fileSize, size < 32000000 else { throw UpdateError.invalid }
        let hash = SHA256.hash(data:try Data(contentsOf:archive)).map { String(format:"%02x",$0) }.joined()
        guard digest == "sha256:" + hash else { throw UpdateError.invalid }
        let app = directory.appendingPathComponent("Hot Load.app")
        try FileManager.default.createDirectory(at:app,withIntermediateDirectories:false)
        let raw = try run("/usr/bin/unzip",["-Z1",archive.path])
        var seen = Set<String>()
        var total = 0
        for part in String(decoding:raw,as:UTF8.self).split(separator:"\n") {
            let file = String(part)
            if file.hasSuffix("/") || part.split(separator:"/").last?.hasPrefix("._") == true { continue }
            guard file.range(of:"^Hot Load\\.app/Contents/([A-Za-z0-9_-]+/)*[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+)*\\z",options:.regularExpression) != nil,
                  seen.insert(file.lowercased()).inserted, seen.count <= 96 else { throw UpdateError.invalid }
            let data = try run("/usr/bin/unzip",["-p",archive.path,file],limit:20000000)
            total += data.count
            guard total <= 48000000 else { throw UpdateError.invalid }
            let dest = directory.appendingPathComponent(file)
            try FileManager.default.createDirectory(at:dest.deletingLastPathComponent(),withIntermediateDirectories:true)
            try data.write(to:dest,options:.withoutOverwriting)
            let mode = file.hasPrefix("Hot Load.app/Contents/MacOS/") ? 0o755 : 0o644
            try FileManager.default.setAttributes([.posixPermissions:mode],ofItemAtPath:dest.path)
        }
        try verify(app,version:version)
        return app
    }

    static func exchange(_ installed:URL, _ staged:URL) throws {
        guard renamex_np(installed.path,staged.path,UInt32(RENAME_SWAP)) == 0 else { throw UpdateError.invalid }
    }
}
