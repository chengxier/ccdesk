import AppKit
let running=NSRunningApplication.runningApplications(withBundleIdentifier:"com.zhangcheng.AgentCUA").first!
let infos=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as! [[String:Any]]
for row in infos where row[kCGWindowOwnerPID as String] as? Int32 == running.processIdentifier {
    let wid = row[kCGWindowNumber as String] as! UInt32
    let b=CGRect(dictionaryRepresentation:row[kCGWindowBounds as String] as! CFDictionary)!
    let layer=row[kCGWindowLayer as String] as! Int
    let title=row[kCGWindowName as String] as? String ?? ""
    guard layer > 0 else {continue}
    print(wid,layer,title,b)
    let tag=b.width>140 ? "pip" : "pointer"
    if CommandLine.arguments.count>1 && (b.width>140 || title=="Computer Use Pointer") {
        let task=Process();task.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
        task.arguments=["-x","-o","-l",String(wid),CommandLine.arguments[1]+tag+".png"]
        try task.run();task.waitUntilExit()
    }
}
