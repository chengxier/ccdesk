import AppKit

// Only this project's floating, nonactivating panel can receive these test
// gestures. The tests do not target the user's desktop or move their pointer.
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier:"com.zhangcheng.AgentCUA").first,
      app.executableURL?.lastPathComponent == "AgentCUAApp", AXIsProcessTrusted() else { exit(2) }
let pid = app.processIdentifier
func preview() -> (UInt32,CGRect)? {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements], kCGNullWindowID) as? [[String:Any]] ?? []
    for item in windows {
        guard item[kCGWindowOwnerPID as String] as? Int32 == pid, item[kCGWindowName as String] as? String == "Computer Use",
              item[kCGWindowLayer as String] as? Int == 3,
              let wid = item[kCGWindowNumber as String] as? UInt32,
              let bounds = CGRect(dictionaryRepresentation:item[kCGWindowBounds as String] as! CFDictionary),
              bounds.width > 75 else { continue }
        return (wid,bounds)
    }
    return nil
}
guard let (id,initial) = preview() else {print("Missing preview");exit(3)}
let args=CommandLine.arguments
if args.count==1 {print(initial);exit(0)}
let gesture=args[1]
guard args.count >= 4, let a=Double(args[2]), let b=Double(args[3]) else {exit(4)}
let start = CGPoint(x:initial.minX+a,y:initial.minY+b)
guard initial.contains(start) else {exit(5)}
typealias Setter = @convention(c) (CGEvent, CGPoint) -> Void
let setLocal=unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern:-2),"CGEventSetWindowLocation")!,to:Setter.self)
let source = CGEventSource(stateID:.privateState)
func send(_ type:CGEventType, _ point:CGPoint) {
    guard let (current,frame) = preview(), current == id, let e = CGEvent(mouseEventSource:source,mouseType:type,mouseCursorPosition:point,mouseButton:gesture=="zoom" ? .right : .left) else {exit(6)}
    e.flags = gesture == "drag" && ProcessInfo.processInfo.environment["DOCK"] == nil ? .maskAlternate : []
    e.setIntegerValueField(.eventTargetUnixProcessID,value:Int64(pid))
    for k:UInt32 in [51,91,92] {e.setIntegerValueField(CGEventField(rawValue:k)!,value:Int64(id))}
    e.setIntegerValueField(.mouseEventClickState,value:1)
    e.setIntegerValueField(.mouseEventNumber,value:47)
    setLocal(e,CGPoint(x:point.x-frame.minX,y:point.y-frame.minY))
    e.postToPid(pid)
}
if gesture=="zoom" {
    // No real pointer hover is needed for the menu item. Resolve only this
    // test application's own menu and press the exact zoom command.
    send(.rightMouseDown,start)
    usleep(45000)
    send(.rightMouseUp,start)
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.2)
    func value(_ node:AXUIElement,_ attr:String)->CFTypeRef? {
        var v:CFTypeRef?
        return AXUIElementCopyAttributeValue(node,attr as CFString,&v) == .success ? v : nil
    }
    func find(_ node:AXUIElement,_ depth:Int)->AXUIElement? {
        guard depth<12 else{return nil}
        let role = value(node,kAXRoleAttribute) as? String
        guard role != "AXMenuBar" && role != "AXWebArea" else{return nil}
        if role == "AXMenuItem", value(node,kAXTitleAttribute) as? String == "Enlarge preview" {return node}
        for v in value(node,kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            if let item=find(v,depth+1){return item}
        }
        return nil
    }
    for _ in 0..<5 {
        usleep(65000)
        if let item = find(root,0), AXUIElementPerformAction(item,kAXPressAction as CFString) == .success {exit(0)}
    }
    if let focus = value(root,kAXFocusedUIElementAttribute), CFGetTypeID(focus)==AXUIElementGetTypeID(){
        let node=unsafeDowncast(focus,to:AXUIElement.self)
        if let item=find(node,0), AXUIElementPerformAction(item,kAXPressAction as CFString) == .success {exit(0)}
        if value(node,kAXRoleAttribute) as? String=="AXMenu" {AXUIElementPerformAction(node,kAXCancelAction as CFString)}
    }
    print("Zoom command unavailable")
    exit(9)
}
if gesture=="hover" {send(.mouseMoved,start);exit(0)}
guard ["drag","click"].contains(gesture) else {exit(7)}
send(.leftMouseDown,start)
usleep(30000)
var end=start
if gesture=="drag" {
    let dx = Double(args[4])!, dy = Double(args[5])!
    let seconds = args.count>6 ? Double(args[6])! : 0.82
    let begin = ProcessInfo.processInfo.systemUptime
    var unique = Set<String>()
    var samples: [[Double]] = []
    for i in 1...Int(seconds*90) {
        let next = begin + Double(i)/90
        let wait = next - ProcessInfo.processInfo.systemUptime
        if wait>0 {usleep(useconds_t(wait*1e6))}
        let u = Double(i)/Double(Int(seconds*90))
        let ratio = (1-cos(u*Double.pi))/2
        end = CGPoint(x:start.x+dx*ratio,y:start.y+dy*ratio)
        send(.leftMouseDragged,end)
        if let (_,frame) = preview() {
            unique.insert("\(frame.origin)")
            samples.append([ProcessInfo.processInfo.systemUptime-begin,frame.minX,frame.minY])
        }
    }
    let elapsed=ProcessInfo.processInfo.systemUptime-begin
    print("initial",initial,"delivery_time",elapsed,"distinct_positions",unique.count)
    if let data=try? JSONSerialization.data(withJSONObject:samples), let path=ProcessInfo.processInfo.environment["TRACE"] {
        try data.write(to:URL(fileURLWithPath:path))
    }
}
send(.leftMouseUp,end)
usleep(85000)
if let (_,final)=preview() {
    let diff=hypot(final.minX-initial.minX-(end.x-start.x),final.minY-initial.minY-(end.y-start.y))
    print("final",final,"delta_error",diff)
    if gesture=="drag" && ProcessInfo.processInfo.environment["DOCK"] == nil && diff>1 {exit(8)}
}
