import AppKit
import WebKit

guard CommandLine.arguments.count > 1, CommandLine.arguments[1].hasPrefix("/") else { exit(64) }
let dir = URL(fileURLWithPath:CommandLine.arguments[1], isDirectory:true)
final class WebBench: NSObject,NSApplicationDelegate,WKScriptMessageHandler {
    let w = NSWindow(contentRect: NSRect(x:68,y:135,width:630,height:464), styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
    var coveringWindow: NSWindow?
    func applicationDidFinishLaunching(_ n:Notification) {
        w.title="Web Bench"
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(self,name:"check")
        let browser=WKWebView(frame:w.contentView!.bounds, configuration:config)
        browser.autoresizingMask=[.width,.height]
        w.contentView=browser
        guard let html=try? String(contentsOf:dir.appendingPathComponent("WebBench.html"),encoding:.utf8) else { exit(66) }
        browser.loadHTMLString(html,baseURL:nil)
        w.orderBack(nil)
        if CommandLine.arguments.contains("--overlap") {
            let sibling = NSWindow(contentRect: NSRect(x:70,y:138,width:625,height:450),
                                   styleMask:[.titled,.closable], backing:.buffered, defer:false)
            sibling.title = "Web Bench · cover"
            sibling.orderBack(nil)
            w.order(.below, relativeTo: sibling.windowNumber)
            coveringWindow = sibling
        }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard var vals=message.body as? [String:Any] else{return}
        vals["pid"]=getpid(); vals["window"]=w.windowNumber
        if let coveringWindow { vals["cover"]=coveringWindow.windowNumber }
        if let data=try? JSONSerialization.data(withJSONObject:vals,options:.sortedKeys){
            try? data.write(to:dir.appendingPathComponent("web.json"),options:.atomic)
        }
    }
}
final class EventMonitorApp: NSApplication {
    var events: [[String:Any]] = []
    override func sendEvent(_ event: NSEvent) {
        guard [.appKitDefined,.leftMouseDown,.leftMouseUp,.rightMouseDown,.leftMouseDragged].contains(event.type) else {
            return super.sendEvent(event)
        }
        var sample: [String:Any] = ["type":event.type.rawValue,"wid":event.windowNumber,"active":isActive,
            "key":keyWindow?.windowNumber ?? -1,"flags":event.modifierFlags.rawValue]
        if event.type == .appKitDefined {
            sample["subtype"] = event.subtype.rawValue
            sample["data1"] = event.data1
            sample["data2"] = event.data2
        }
        if let e=event.cgEvent {
            sample["point"]=[event.locationInWindow.x, event.locationInWindow.y]
            sample["position"]=[e.location.x,e.location.y]
            var fields:[String:Int64]=[:]
            for i: UInt32 in [0,1,2,3,4,6,7,8,11,39,40,41,42,43,44,45,46,51,52,55,58,59,87,88,91,92,93,94,101,110] {
                let value=e.getIntegerValueField(CGEventField(rawValue:i)!)
                if value != 0 {fields[String(i)]=value}
            }
            sample["fields"]=fields
        }
        super.sendEvent(event)
        sample["afterActive"] = isActive
        sample["afterKey"] = keyWindow?.windowNumber ?? -1
        sample["front"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        events.append(sample)
        if let data=try? JSONSerialization.data(withJSONObject:Array(events.suffix(48)),options:.sortedKeys) {
            try? data.write(to:dir.appendingPathComponent("events.json"),options:.atomic)
        }
    }
}
let app=EventMonitorApp.shared
app.setActivationPolicy(.regular)
let d=WebBench()
app.delegate=d
app.run()
