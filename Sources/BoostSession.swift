import Foundation
import AppKit

// No automatic startup. Each session requires an explicit button press and the
// macOS administrator dialog. The helper has its own timeout if this process dies.
final class BoostSession: ObservableObject {
    @Published private(set) var status = "Fan boost off"
    @Published private(set) var running = false
    private var listener:Int32 = -1
    private var channel:Int32 = -1
    private var path = ""
    private var launch:Process?
    private var curve = BoostCurve()
    private var began = Date.distantPast, last = Date.distantPast
    private var received = Date.distantPast
    private var sentStop = false
    @Published private(set) var requested = 0
    private(set) var fixedRPM: Int?
    private var sleepToken:NSObjectProtocol?
    private let simulation: Bool

    init(simulation:Bool = false) {
        self.simulation = simulation
        sleepToken = NSWorkspace.shared.notificationCenter.addObserver(
            forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in self?.stop() }
    }
    deinit {
        if let token = sleepToken { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        disconnect()
    }
    private func disconnect() {
        if channel >= 0 { close(channel); channel = -1 }
        if listener >= 0 { close(listener); listener = -1 }
        if !path.isEmpty {
            unlink(path)
            rmdir((path as NSString).deletingLastPathComponent)
            path = ""
        }
    }
    private func finish(_ message:String) {
        disconnect()
        status = message
        running = false
    }
    func stop() {
        guard running, !sentStop else { return }
        sentStop = true
        if channel < 0 { finish("Authorization canceled · boost off"); return }
        status = "Returning control to macOS…"
        _ = BoostLink.send(BoostLink.stop,channel)
        shutdown(channel,SHUT_WR)
    }

    private static func quote(_ text:String) -> String {
        "'" + text.replacingOccurrences(of:"'",with:"'\\''") + "'"
    }
    static func command(binary:String, socket:String, uid:uid_t, fixedRPM:Int? = nil) -> String {
        // Stage in a root-only directory, verify the embedded digest, run with
        // no user environment and delete the staged binary on normal exit.
        let suffix = fixedRPM.map { " " + String($0) } ?? ""
        let script = """
        set -eu
        umask 077
        d=$(/usr/bin/mktemp -d /private/var/run/gpucoord.XXXXXXXX)
        trap '/bin/unlink "$d/boost" 2>/dev/null || true; /bin/rmdir "$d"' EXIT
        /usr/bin/install -m 0500 \(quote(binary)) "$d/boost"
        hash=$(/usr/bin/shasum -a 256 "$d/boost")
        [ "${hash%% *}" = "\(helperDigest)" ] || exit 7
        "$d/boost" \(uid) \(quote(socket))\(suffix)
        """
        return "/usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c " + quote(script)
    }
    func start(rpm:Int? = nil) {
        guard !running, !simulation, let bundle = Bundle.main.executableURL else { return }
        if rpm == nil {
            let dialog = NSAlert()
            dialog.messageText = "Start a 30-minute fan curve?"
            dialog.informativeText = "Close other fan utilities first. This experimental helper requires administrator approval. Verify Automatic after stopping."
            dialog.addButton(withTitle:"Continue").keyEquivalent = ""
            dialog.addButton(withTitle:"Cancel").keyEquivalent = "\r"
            guard dialog.runModal() == .alertFirstButtonReturn else { return }
        }
        fixedRPM = rpm
        requested = 0
        let dir = "/private/tmp/gpucoord-" + UUID().uuidString
        guard mkdir(dir,0o700) == 0 else { status = "Cannot create private session"; return }
        path = dir + "/control"
        listener = socket(AF_UNIX,SOCK_STREAM,0)
        guard listener >= 0, BoostLink.endpoint(listener,path:path,bindServer:true),
              listen(listener,1) == 0, fcntl(listener,F_SETFL,O_NONBLOCK) == 0 else {
            finish("Cannot create local connection"); return
        }
        let helper = bundle.deletingLastPathComponent().appendingPathComponent("GPUFanBoost").path
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
        // The Apple event only waits for the authorization command. Ownership
        // is tied to the private socket, with a separate four-second watchdog.
        let eventWait = rpm == nil ? "2000" : "30000000"
        process.arguments = ["-e","on run argv","-e","with timeout of " + eventWait + " seconds",
                             "-e","do shell script (item 1 of argv) with administrator privileges",
                             "-e","end timeout","-e","end run",Self.command(binary:helper,socket:path,uid:getuid(),fixedRPM:rpm)]
        process.currentDirectoryURL = URL(fileURLWithPath:"/")
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin"]
        do { try process.run() } catch { finish("Could not request authorization"); return }
        launch = process
        began = Date()
        last = .distantPast
        curve = BoostCurve()
        sentStop = false
        status = "Waiting for authorization…"
        running = true
    }
    func tick(_ snap:Snapshot, policy:ThermalPolicy, settings:BoostSettings) {
        guard running else { return }
        let now = Date()
        if channel < 0 {
            let peer = accept(listener,nil,nil)
            if peer < 0 {
                if launch?.isRunning != true || now.timeIntervalSince(began) > 90 {
                    finish("Authorization canceled or helper unavailable")
                }
                return
            }
            guard BoostLink.peer(peer,is:0) else { close(peer); finish("Untrusted helper"); return }
            var preventSignal: Int32 = 1
            guard setsockopt(peer,SOL_SOCKET,SO_NOSIGPIPE,&preventSignal,4) == 0 else {
                close(peer); finish("Unable to set up connection"); return
            }
            channel = peer
            close(listener); listener = -1
            received = now
            began = now
        }
        var byte:UInt8 = 0
        while true {
            let n = recv(channel,&byte,1,MSG_DONTWAIT)
            if n == 0 { finish("Connection lost · verify automatic fan control"); return }
            if n < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                finish("Connection error · verify automatic fan control"); return
            }
            received = now
            switch BoostReply(rawValue:byte) {
            case .active:
                status = fixedRPM.map { "Holding · \(String($0)) RPM target" } ?? "Curve active · \(requested)% of range"
            case .waiting:
                if let rpm = fixedRPM { status = "Waiting · fans at or above \(String(rpm)) RPM" }
                else if requested == 0 { status = "Waiting · below start temperature" }
                else { status = "Waiting · macOS still in control" }
            case .outOfRange: finish("Outside the supported fan range"); return
            case .released: finish("Off · returned to macOS"); return
            case .refused: finish("Stopped · check sensors and fan support"); return
            case .modeDenied: finish("Fan controller refused manual mode"); return
            case .targetDenied: finish("Fan controller refused the requested RPM"); return
            case .modeUnconfirmed: finish("Manual mode did not engage · boost stopped"); return
            case .targetUnconfirmed: finish("Target RPM was not confirmed · boost stopped"); return
            case .readbackFailed: finish("Fan readings lost · verify automatic mode"); return
            case .firmwareDenied: finish("Firmware declined fan control · boost stopped"); return
            case .permissionDenied: finish("macOS denied access to the fan controller"); return
            case .thermalStop: finish("Thermal limit reached · boost stopped"); return
            case .sensorStop: finish("Missing sensor data · boost stopped"); return
            case .restoreFailed: finish("Handback failed · restart Mac to reset fans"); return
            default: finish("Unexpected reply · check fans"); return
            }
        }
        if now.timeIntervalSince(received) > 7 {
            finish("No helper response · verify automatic fan control"); return
        }
        if sentStop || now.timeIntervalSince(last) < 1 { return }
        guard fixedRPM != nil || now.timeIntervalSince(began) < BoostLink.maximum-2, let cooling = snap.cooling,
              let value = cooling.hardware.temperature(policy.source),
              ![Pressure.serious,.critical,.unknown].contains(cooling.pressure) else { stop(); return }
        if let rpm = fixedRPM {
            guard cooling.hardware.commonRPM?.contains(rpm) == true else { stop(); return }
            requested = Int(BoostLink.hold)
        } else {
            requested = curve.sample(value,load:snap.load,now:now.timeIntervalSince1970,settings:settings)
        }
        guard BoostLink.send(UInt8(requested),channel) else { finish("Disconnected · check fan mode"); return }
        last = now
    }
}
