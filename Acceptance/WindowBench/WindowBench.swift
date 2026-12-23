import AppKit
import Foundation

// A local two-window target. Only this app's controls and the frontmost PID
// and pointer position are sampled. No keyboard data from the desktop.
// Launch Services can reopen the fixture without its test-runner arguments.
guard CommandLine.arguments.count > 1, CommandLine.arguments[1].hasPrefix("/") else {
    FileHandle.standardError.write(Data("Window Bench requires an absolute fixture directory.\n".utf8))
    exit(64)
}
let output = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
let demo = CommandLine.arguments.contains("--demo")
let t0 = DispatchTime.now().uptimeNanoseconds
func elapsed() -> Double { Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6 }
func store(_ name: String, _ object: Any) {
    if let data = try? JSONSerialization.data(withJSONObject:object,options:.sortedKeys) {
        try? data.write(to:output.appendingPathComponent(name + ".json"), options: .atomic)
    }
}
var rows = [[String:Any]]()
var items = [Target]()
var samples = [[String:Any]]()
@discardableResult func pointerSample(_ type: String) -> [String:Any] {
    let p = CGEvent(source:nil)?.location ?? .zero
    let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    let r: [String:Any] = ["ms":elapsed(),"x":p.x,"y":p.y,"pid":pid,"type":type]
    if samples.last?["pid"] as? Int32 != pid || samples.last?["x"] as? CGFloat != p.x || samples.last?["y"] as? CGFloat != p.y || type != "poll" {
        if samples.count > 420 { samples.removeFirst(90) }
        samples.append(r)
    }
    return r
}
func save() {
    store("state",["pid":getpid(),"at":elapsed(),"windows":items.map{$0.status()},"events":rows.suffix(60).map{$0},"desktop":samples.suffix(420).map{$0}])
}
class BenchApplication: NSApplication {
    override func sendEvent(_ e:NSEvent) {
        if demo { super.sendEvent(e); return }
        if [.leftMouseDown,.leftMouseUp,.rightMouseDown,.leftMouseDragged,.scrollWheel,.keyDown,.appKitDefined].contains(e.type) {
            var row = pointerSample("event")
            row["event"]=Int(e.type.rawValue)
            row["wid"]=e.windowNumber
            row["wx"]=e.locationInWindow.x
            row["wy"]=e.locationInWindow.y
            if let cg=e.cgEvent {
                row["flags"]=cg.flags.rawValue
                row["gx"]=cg.location.x
                row["gy"]=cg.location.y
                var fields:[String:Int64]=[:]
                for i:UInt32 in [0,1,2,3,4,6,7,8,11,39,40,41,42,43,44,45,46,51,52,55,58,59,87,88,91,92,93,94,101,110] {
                    let value=cg.getIntegerValueField(CGEventField(rawValue:i)!)
                    if value != 0 { fields[String(i)]=value }
                }
                row["fields"]=fields
            }
            rows.append(row)
            if rows.count>200 {rows.removeFirst(100)}
        }
        super.sendEvent(e)
    }
}
class Pad: NSView {
    var hits = 0, drags = 0, rights = 0, scrolls = 0
    var last = NSPoint.zero
    var pressed = false
    var anchor = NSPoint.zero
    var color = NSColor.systemIndigo
    override func mouseDown(with e:NSEvent){ pressed=true;anchor=convert(e.locationInWindow,from:nil);last=anchor;hits+=1;needsDisplay=true;save() }
    override func rightMouseDown(with e:NSEvent){ rights+=1;save() }
    override func scrollWheel(with e:NSEvent){ scrolls+=1;save() }
    override func mouseDragged(with e:NSEvent){ if pressed {last=convert(e.locationInWindow,from:nil);needsDisplay=true} }
    override func mouseUp(with e:NSEvent){let p=convert(e.locationInWindow,from:nil); if pressed && hypot(p.x-anchor.x,p.y-anchor.y)>5 {drags+=1}; pressed=false;last=p; needsDisplay=true;save()}
    override func draw(_ dirtyRect:NSRect){
        color.setFill();NSBezierPath(roundedRect:bounds,xRadius:12,yRadius:12).fill()
        for x in stride(from:30,to:400,by:60){for y in stride(from:25,to:145,by:50){NSColor.white.withAlphaComponent(0.55).setFill();NSBezierPath(ovalIn:NSRect(x:x-2,y:y-2,width:4,height:4)).fill()}}
        NSColor.white.setStroke();if hits>0 {let ring=NSBezierPath(ovalIn:NSRect(x:last.x-9,y:last.y-9,width:18,height:18));ring.lineWidth=2;ring.stroke()}
    }
}
class Target:NSObject {
    let w:NSWindow
    let name:String
    let field=NSTextField()
    let statusLabel=NSTextField(labelWithString:"")
    let pad=Pad()
    var count=0
    init(_ name:String,_ pos:NSPoint) {
        self.name=name
        w=NSWindow(contentRect:NSRect(origin:pos,size:NSSize(width:460,height:300)),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        super.init()
        w.title="Window Bench"
        w.isReleasedWhenClosed=false
        let b=NSButton(title:"Count +1",target:self,action:#selector(add))
        b.frame=NSRect(x:20,y:240,width:132,height:32)
        statusLabel.frame=NSRect(x:165,y:244,width:265,height:24)
        statusLabel.font = .monospacedSystemFont(ofSize:15,weight:.medium)
        field.frame=NSRect(x:20,y:201,width:420,height:26);field.placeholderString="Input "+name
        pad.frame=NSRect(x:20,y:20,width:420,height:160)
        if name=="B" {pad.color = .systemTeal}
        for v in [b,statusLabel,field,pad] {w.contentView!.addSubview(v)}
        w.orderBack(nil)
        refresh()
    }
    @objc func add(){count+=1;refresh();save()}
    func refresh(){let s="Window \(name)    \(count)  /  \(pad.hits)";if statusLabel.stringValue != s{statusLabel.stringValue=s}}
    func status()->[String:Any]{["id":w.windowNumber,"name":name,"count":count,"text":field.stringValue,"hits":pad.hits,"drags":pad.drags,"right":pad.rights,"scroll":pad.scrolls,"last":[pad.last.x,pad.last.y],"visible":w.isVisible,"active":NSApp.isActive,"key":w.isKeyWindow,"height":w.frame.height,"width":w.frame.width]}
}
class Run:NSObject,NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification:Notification) {
        items=[Target("A",NSPoint(x:145,y:220)),Target("B",NSPoint(x:175,y:230))]
        if CommandLine.arguments.contains("--four") || CommandLine.arguments.contains("--five") {
            items += [Target("C",NSPoint(x:195,y:260)),Target("D",NSPoint(x:235,y:290))]
            items[2].pad.color = .systemOrange
            items[3].pad.color = .systemPink
        }
        if CommandLine.arguments.contains("--five") {
            items.append(Target("E",NSPoint(x:275,y:310)))
            items[4].pad.color = .systemPurple
        }
        items[0].w.order(.below,relativeTo:items[1].w.windowNumber)
        if demo {
            // Live try-out needs only window IDs. Do not sample the desktop or store input.
            store("state", ["pid": getpid(), "windows": items.map { ["id": $0.w.windowNumber, "name": $0.name] as [String:Any] }])
            return
        }
        pointerSample("start");save()
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){_ in pointerSample("front")}
        _=Timer.scheduledTimer(withTimeInterval:0.01,repeats:true){_ in pointerSample("poll")}
        // Only expose our own test pad for a short optical pointer check.
        let marker = output.appendingPathComponent("show-test-target")
        _=Timer.scheduledTimer(withTimeInterval:0.04,repeats:true){_ in
            guard FileManager.default.fileExists(atPath:marker.path), let pad = items.last?.w else{return}
            try? FileManager.default.removeItem(at:marker)
            pad.ignoresMouseEvents = true
            pad.level = .floating
            pad.orderFrontRegardless()
            DispatchQueue.main.asyncAfter(deadline:.now()+2.5){
                pad.level = .normal
                pad.orderBack(nil)
                pad.ignoresMouseEvents = false
            }
        }
        _=Timer.scheduledTimer(withTimeInterval:0.08,repeats:true){_ in for item in items {item.refresh()}; save()}
    }
}
let app=BenchApplication.shared
// Demo and pointer-only fixtures must never request application activation.
// Keep normal AppKit behavior for background input compatibility measurements.
let nonactivating = demo || CommandLine.arguments.contains("--overlay-check")
app.setActivationPolicy(nonactivating ? .accessory : .regular)
let runner=Run()
app.delegate=runner
app.run()
