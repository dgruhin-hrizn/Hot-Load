import Foundation
@main struct Test {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let app = try SignedUpdate.extract(URL(fileURLWithPath:CommandLine.arguments[1]),digest:"sha256:" + CommandLine.arguments[2],directory:root,version:CommandLine.arguments[3],boost:CommandLine.arguments.count==5)
        print("PASS verified extraction")
        let second = root.appendingPathComponent("old")
        try FileManager.default.createDirectory(at:second,withIntermediateDirectories:false)
        try SignedUpdate.exchange(app,second)
        try SignedUpdate.exchange(app,second)
        precondition((try? SignedUpdate.verify(app,version:"0.0.0",boost:false)) == nil)
        try Data("tampered".utf8).write(to:app.appendingPathComponent("Contents/Resources/Guide.txt"))
        precondition((try? SignedUpdate.verify(app,version:CommandLine.arguments[3],boost:CommandLine.arguments.count==5)) == nil)
        print("PASS swap, rollback, wrong version and tampering")
    }
}
