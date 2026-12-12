import Foundation

struct Launcher {
    let id:String
    let url:URL
    let content:Data
    init?(_ id:String, store:Store, resources:URL) {
        guard ["ffmpeg","handbrake","blender"].contains(id) else { return nil }
        self.id = id
        url = store.file("launch-" + id)
        let tool = id == "ffmpeg" ? "ffmpeg" : (id == "handbrake" ? "HandBrakeCLI" : "/Applications/Blender.app/Contents/MacOS/Blender")
        let module = resources.appendingPathComponent("Adapters/gpucoord.py").path.replacingOccurrences(of:"'",with:"'\\''")
        content = Data("""
        #!/bin/sh
        # Hot Load CPU launcher v1
        set -eu
        exec /usr/bin/python3 -I -B -S '\(module)' --cpu \(id) -- '\(tool)' "$@"

        """.utf8)
    }
    var installed:Bool {
        guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              info.isSymbolicLink == false, info.isRegularFile == true, info.fileSize == content.count,
              FileManager.default.isExecutableFile(atPath:url.path) else { return false }
        return (try? Data(contentsOf:url)) == content
    }
    func install() throws {
        try content.write(to:url,options:.withoutOverwriting)
        do { try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path) }
        catch { try? FileManager.default.removeItem(at:url); throw error }
        guard installed else { throw CocoaError(.fileWriteUnknown) }
    }
    func remove() throws {
        guard installed else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.removeItem(at:url)
    }
}
