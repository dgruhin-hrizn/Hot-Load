import AppKit

struct MenuBarLayout: Equatable {
    let display: MenuReadout
    let cpu: Int?
    let gpu: Int?
    let temperature: Int?
    let pressure: Pressure
    let speeds: [Int]
    let activity: MenuActivity
    let frames: [NSRect]
    let size: NSSize
    var statusItemWidth:CGFloat { size.width + 8 }

    init(_ display:MenuReadout, snapshot:Snapshot, cpuLoad:Int?) {
        self.display = display
        cpu = cpuLoad
        gpu = snapshot.load
        temperature = snapshot.cooling?.hardware.average.map { Int($0.rounded()) }
        pressure = snapshot.cooling?.pressure ?? .unknown
        speeds = display.speeds(snapshot.cooling?.hardware.fans ?? [])
        activity = MenuActivity(snapshot)
        var x:CGFloat = 0
        frames = display.visible.map { metric in
            let width:CGFloat
            switch metric {
            case .cpu,.gpu: width = 30
            case .temperature: width = 28
            case .fans: width = display.fanMode == .both ? 47 : 45
            case .activity: width = 14
            }
            defer { x += width + 2 }
            return NSRect(x:x,y:0,width:width,height:22)
        }
        size = NSSize(width:x-2,height:22)
    }

    private func text(_ value:String, in rect:NSRect, size:CGFloat, alpha:CGFloat = 1) {
        let font = NSFont.monospacedDigitSystemFont(ofSize:size,weight:.semibold)
        let attributes:[NSAttributedString.Key:Any] = [.font:font,.foregroundColor:NSColor.black.withAlphaComponent(alpha)]
        let string = value as NSString
        let bounds = string.size(withAttributes:attributes)
        let point = NSPoint(x:rect.maxX-bounds.width,y:rect.midY-bounds.height/2)
        string.draw(at:point,withAttributes:attributes)
    }

    private func symbol(_ name:String, in frame:NSRect) {
        guard let icon = NSImage(systemSymbolName:name,accessibilityDescription:nil) else { return }
        let scale = min(frame.width/icon.size.width,frame.height/icon.size.height)
        let w = icon.size.width*scale, h = icon.size.height*scale
        icon.draw(in:NSRect(x:frame.midX-w/2,y:frame.midY-h/2,width:w,height:h))
    }

    private func load(_ value:Int?, title:String, frame:NSRect) {
        text(title,in:NSRect(x:frame.minX,y:13,width:frame.width,height:9),size:8,alpha:0.8)
        text(value.map { "\($0)%" } ?? "—",in:NSRect(x:frame.minX,y:2,width:frame.width,height:11),size:11)
        guard let value else { return }
        let track = NSRect(x:frame.minX+2,y:0,width:frame.width-2,height:1.5)
        NSColor.black.withAlphaComponent(0.22).setFill()
        track.fill()
        NSColor.black.setFill()
        NSRect(x:track.minX,y:0,width:track.width*CGFloat(min(100,max(0,value)))/100,height:1.5).fill()
    }

    func image(icon:NSImage) -> NSImage {
        let image = NSImage(size:size,flipped:false) { _ in
            for (metric,frame) in zip(display.visible,frames) {
                switch metric {
                case .cpu: load(cpu,title:"CPU",frame:frame)
                case .gpu: load(gpu,title:"GPU",frame:frame)
                case .activity: symbol(activity.symbol,in:frame)
                case .temperature:
                    let glyph:String
                    switch pressure {
                    case .nominal: glyph = "thermometer.low"
                    case .fair: glyph = "thermometer.medium"
                    case .serious: glyph = "thermometer.high"
                    case .critical: glyph = "exclamationmark.triangle.fill"
                    case .unknown: glyph = "questionmark"
                    }
                    symbol(glyph,in:NSRect(x:frame.minX,y:11,width:frame.width,height:11))
                    text(temperature.map { "\($0)°" } ?? "—",in:NSRect(x:frame.minX,y:0,width:frame.width,height:11),size:10.5)
                case .fans:
                    icon.draw(in:NSRect(x:frame.minX,y:3,width:display.fanMode == .both ? 16 : 14,height:16))
                    if speeds.count == 2 {
                        for (i,rpm) in speeds.enumerated() {
                            text(String(rpm),in:NSRect(x:frame.minX+16,y:i == 0 ? 11 : 0,width:31,height:11),size:9.5)
                        }
                    } else {
                        text(speeds.first.map(String.init) ?? "—",in:frame,size:9.5)
                    }
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
