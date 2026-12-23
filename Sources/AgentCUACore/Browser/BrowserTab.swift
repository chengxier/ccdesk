import Foundation
import AppKit
import WebKit

enum BrowserError: LocalizedError, Equatable {
    case invalidURL, tabNotFound, wrongSession, capacity, navigation, invalidAction, staleElement, noHistory, lastTab
    var errorDescription: String? {
        switch self {
        case .invalidURL: "Use a full HTTP or HTTPS URL without embedded credentials."
        case .tabNotFound: "This tab no longer belongs to this session."
        case .wrongSession: "Hidden tabs use an isolated browser session. Use computer_browser, not desktop input."
        case .capacity: "Close one of the five open tabs before creating another."
        case .navigation: "The page could not be loaded. Read the current tab before continuing."
        case .invalidAction: "Invalid browser action or unsuitable target. Observe the page before acting."
        case .staleElement: "This reference is stale, hidden, or covered. Obtain a fresh state and verify the target."
        case .noHistory: "No page is available in that direction."
        case .lastTab: "Select another tab before closing this one. Use computer_session_close to release all tabs."
        }
    }
}

struct BrowserCommand: Sendable {
    enum Operation: String, CaseIterable, Sendable {
        case open, newTab = "new_tab", list, select, closeTab = "close_tab"
        case state, navigate, click, fill, choose, check, uncheck, hover, scroll, move, back, forward, reload
    }
    let operation: Operation
    let url: URL?
    let reference: String?
    let value: String?
    let amount: Int?

    static func checkedURL(_ input: String) throws -> URL {
        guard input.utf8.count <= 8192, let url = URL(string: input),
              ["https", "http"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { throw BrowserError.invalidURL }
        return url
    }
}

struct BrowserReply: Sendable {
    let state: JSONValue
    let point: ScreenPoint?
    let visual: ActionVisualKind?
}

/// One volatile website store per browser lease. Tabs on the same site
/// share website state only until the last slot closes.
@MainActor
final class BrowserProfile {
    nonisolated init() {}
    lazy var dataStore = WKWebsiteDataStore.nonPersistent()
}

/// Hidden until a local user clicks the preview. Reveal the very same view
/// without moving its state into a personal browser or reloading a URL.
@MainActor
final class BrowserTab: NSObject, WindowCaptureSource, WKNavigationDelegate, WKUIDelegate {
    private let hub: FrameHub
    private let profile: BrowserProfile
    private var view: WKWebView?
    private var inspectionWindow: NSWindow?
    private var pump: Task<Void, Never>?
    private var slotID: String?
    private var rate = 1
    private var failed = false
    private var hasCommitted = false
    private var navigating = false
    private var cursor = ScreenPoint(x: 600, y: 400)
    private static let size = CGSize(width: 1200, height: 800)

    init(hub: FrameHub, profile: BrowserProfile) { self.hub = hub; self.profile = profile }

    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        guard case .browserTab = target, view == nil else { throw BrowserError.wrongSession }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = profile.dataStore
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let web = WKWebView(frame: CGRect(origin: .zero, size: Self.size), configuration: configuration)
        web.navigationDelegate = self
        web.uiDelegate = self
        view = web
        slotID = sessionID
        setFrameRate(framesPerSecond)
        web.loadHTMLString("<!doctype html><meta charset=utf-8><title>New tab</title><body></body>", baseURL: nil)
        pump = Task { [weak self] in
            var misses = 0
            while !Task.isCancelled {
                guard let self, self.slotID == sessionID else { return }
                do {
                    try await self.emitFrame()
                    misses = 0
                } catch {
                    misses += 1
                    if misses >= 12 {
                        await self.hub.closeSession(sessionID)
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(1_000 / self.rate))
            }
        }
    }

    func reveal() async throws {
        guard let view, slotID != nil else { throw BrowserError.tabNotFound }
        let window: NSWindow
        if let existing = inspectionWindow {
            window = existing
        } else {
            let visible = NSScreen.main?.visibleFrame.size ?? Self.size
            let scale = max(0.1, min(1, (visible.width - 24) / Self.size.width, (visible.height - 64) / Self.size.height))
            let rect = CGRect(x: 0, y: 0, width: Self.size.width * scale, height: Self.size.height * scale)
            window = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            let container = NSView(frame: rect)
            container.bounds = CGRect(origin: .zero, size: Self.size)
            container.addSubview(view)
            window.contentView = container
            window.center()
            inspectionWindow = window
        }
        window.title = "Computer Use · " + (view.url?.host ?? "Private tab")
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        // A nonactivating preview cannot hand over focus just by ordering a
        // window. Request the current process only, outside the main AX loop.
        if !NSApp.isActive {
            let pid = ProcessInfo.processInfo.processIdentifier
            await Task.detached(priority: .userInitiated) {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.3)
                AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            }.value
        }
        guard slotID != nil, inspectionWindow === window, window.isVisible else { throw BrowserError.tabNotFound }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        for _ in 0..<15 {
            if NSApp.isActive && window.isKeyWindow { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw AccessibilityReaderError.noApplication
    }

    func stop() {
        inspectionWindow?.close()
        view?.removeFromSuperview()
        inspectionWindow = nil
        pump?.cancel()
        pump = nil
        slotID = nil
        view?.navigationDelegate = nil
        view?.uiDelegate = nil
        view?.stopLoading()
        view = nil
    }

    var isRevealed: Bool { inspectionWindow?.isVisible == true }

    func setFrameRate(_ framesPerSecond: Int) {
        rate = framesPerSecond > 4 ? 12 : 2
        if framesPerSecond <= 4 { inspectionWindow?.orderOut(nil) }
    }
    func isStillAvailable() -> Bool { view != nil && slotID != nil }
    func pointer() -> ScreenPoint { cursor }

    private func emitFrame() async throws {
        guard let view, let slotID else { throw BrowserError.tabNotFound }
        let config = WKSnapshotConfiguration()
        let factor = max(1, view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        config.snapshotWidth = NSNumber(value: Double(Self.size.width / factor))
        config.afterScreenUpdates = true
        let stamp = DispatchTime.now().uptimeNanoseconds
        let image = try await view.takeSnapshot(configuration: config)
        guard self.slotID == slotID, !Task.isCancelled,
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: cg).representation(using: .jpeg, properties: [.compressionFactor: 0.81])
        else { throw FrameHubError.noFrame }
        let frame = FrameSnapshot(capturedAtMonotonicNanoseconds: stamp, pixelWidth: cg.width, pixelHeight: cg.height,
                                  logicalBounds: ScreenRect(x: 0, y: 0, width: Self.size.width, height: Self.size.height), jpeg: jpeg)
        await hub.publish(frame, sessionID: slotID)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let blank = url?.absoluteString == "about:blank" && !hasCommitted
        let permitted = blank || (try? BrowserCommand.checkedURL(url?.absoluteString ?? "")) != nil
        decisionHandler(permitted && action.targetFrame != nil && !action.shouldPerformDownload ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigating = true
        failed = false
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { hasCommitted = true; failed = false }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { navigating = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }; navigating = false
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }; navigating = false
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let slotID else { return }
        Task { await hub.closeSession(slotID) }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }

    func operate(_ command: BrowserCommand) async throws -> BrowserReply {
        guard let view else { throw BrowserError.tabNotFound }
        var point: ScreenPoint?
        var visual: ActionVisualKind?
        let op = command.operation
        switch op {
        case .open, .newTab, .navigate:
            guard let url = command.url else { throw BrowserError.invalidURL }
            failed = false
            guard view.load(URLRequest(url: url, timeoutInterval: 25)) != nil else { throw BrowserError.navigation }
        case .back: guard view.backForwardList.backItem?.url.absoluteString != "about:blank", view.goBack() != nil else { throw BrowserError.noHistory }
        case .forward: guard view.goForward() != nil else { throw BrowserError.noHistory }
        case .reload: guard view.reload() != nil else { throw BrowserError.navigation }
        case .click, .fill, .choose, .check, .uncheck, .hover, .move, .scroll:
            guard !view.isLoading, !navigating, !failed else { throw BrowserError.navigation }
            let args: [String: Any] = ["operation":op.rawValue, "ref":command.reference ?? "",
                                      "value":command.value ?? "", "pixels":command.amount ?? 0]
            guard let result = try await view.callAsyncJavaScript(Self.inputScript, arguments: args, in: nil,
                                                                   contentWorld: .defaultClient) as? [String:Any],
                  let x = result["x"] as? Double, let y = result["y"] as? Double else { throw BrowserError.staleElement }
            cursor = ScreenPoint(x: x, y: y)
            point = cursor
            visual = [.click, .check, .uncheck, .choose].contains(op) ? .click : op == .fill ? .type : op == .scroll ? .scroll : .move
        case .state, .list, .select, .closeTab: break
        }

        // A navigation may outlive this call. Always return a usable session
        // and a loading indicator instead of silently repeating a click.
        if op != .state && op != .list { try? await Task.sleep(for: .milliseconds(60)) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while (view.isLoading || navigating) && ContinuousClock.now < deadline && self.view === view && !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard self.view === view, !Task.isCancelled else { throw BrowserError.tabNotFound }
        var fields: [String: JSONValue] = ["loading":.bool(view.isLoading || navigating), "load_failed":.bool(failed),
            "title":.string(String((view.title ?? "").prefix(300))), "url":.string(view.url?.absoluteString ?? ""),
            "back":.bool(view.backForwardList.backItem?.url.absoluteString != "about:blank" && view.canGoBack), "forward":.bool(view.canGoForward)]
        if !view.isLoading && !navigating && !failed && op != .list {
            do {
                let data = try await view.callAsyncJavaScript(Self.readScript,
                    arguments: ["nonce":UUID().uuidString], in: nil, contentWorld: .defaultClient)
                if let object = data as? [String:Any] {
                    fields["document"] = JSONValue(any: object)
                } else { fields["needs_state"] = .bool(true) }
            } catch {
                fields["needs_state"] = .bool(true)
            }
        }
        guard self.view === view else { throw BrowserError.tabNotFound }
        // A reply can be followed immediately by an image read. Publish an
        // updated preview after a mutation, independent of the periodic pump.
        if op != .list && op != .state { try? await emitFrame() }
        return BrowserReply(state: .object(fields), point: point, visual: visual)
    }

    // Retain actual elements in WebKit's isolated content world. Never
    // interpolate client text into JavaScript, or accept scripts over MCP.
    private static let readScript = """
    const refs = new Map(), items = [];
    globalThis.cuaRefs = refs;
    const selector = 'button,a[href],input,textarea,select,summary,[role=button],[role=link],[contenteditable]';
    const parent = el => el.parentElement || el.getRootNode().host;
    function unavailable(el) {
        for(let a=el; a; a=parent(a)){
            const s=getComputedStyle(a);
            if(a.inert || s.display==='none' || s.opacity==='0' || s.visibility!=='visible')return true;
        }
        return false;
    }
    function disabled(el) {
        if(el.matches(':disabled'))return true;
        for(let a=el;a;a=parent(a))if(a.getAttribute('aria-disabled')==='true')return true;
        return false;
    }
    const labelFor = el => (el.getAttribute('aria-label') || el.labels?.[0]?.innerText || el.placeholder ||
                             el.title || el.name || el.innerText || '').trim().slice(0,180);
    const editable = el => el.isContentEditable && el.hasAttribute('contenteditable') &&
                            !el.matches('input,select,textarea,button');
    const canWrite = el => (editable(el) || el.localName==='textarea' ||
                           (el.localName==='input' && ['text','email','search','tel','url','number'].includes(el.type))) &&
                           !el.readOnly && el.getAttribute('aria-readonly')!=='true' && !disabled(el) &&
                           !/password|one-time-code|cc-/i.test(el.getAttribute('autocomplete')||'');
    const optionsFor = el => Array.from(el.options,o=>({label:o.label,value:o.value,disabled:o.matches(':disabled'),selected:o.selected}));
    // Walk open shadow roots. A document, element identity and current option
    // snapshot are bound to a one-use reference, including failed mutations.
    const roots=[document];
    let seen=0;
    for(let index=0; index<roots.length && items.length<160 && seen<30000;index++){
      const walk=document.createTreeWalker(roots[index],NodeFilter.SHOW_ELEMENT);
      for(let el; (el=walk.nextNode()) && ++seen<=30000;){
        if(el.shadowRoot)roots.push(el.shadowRoot);
        if(!el.matches(selector))continue;
        const r=el.getBoundingClientRect();
        if(!r.width || !r.height || unavailable(el))continue;
        const ref=nonce+'-'+items.length;
        const type=el.type||'', tag=el.localName, writable=canWrite(el), label=labelFor(el);
        const options=tag==='select' && !el.multiple && el.options.length<=250 ? optionsFor(el) : null;
        refs.set(ref,{el,writable,type,label,labelFor,disabled,unavailable,canWrite,editable,options,optionsFor});
        items.push({ref,tag,type,label,writable,disabled:disabled(el),checked:!!el.checked,
                    ...(options ? {value:el.value,options} : {}),
                    ...(writable ? {value:(editable(el)?el.innerText:el.value).slice(0,2048)} : {})});
        if(items.length===160)break;
      }
    }
    return {text:(document.body?.innerText||'').slice(0,10000),elements:items,scroll_y:window.scrollY,
            limit_reached:items.length===160||seen>=30000};
    """

    private static let inputScript = """
    const refs=globalThis.cuaRefs;
    if(operation==='scroll'&&!ref) {
        refs?.clear();
        window.scrollBy({top:pixels,behavior:'instant'});
        return {x:innerWidth/2,y:innerHeight/2};
    }
    const entry=refs?.get(ref);
    if(!entry)return null;
    refs.clear();
    const {el,writable,type,label,labelFor,disabled,unavailable,canWrite,editable,options,optionsFor}=entry;
    const valid=()=>el.isConnected && el.ownerDocument===document && labelFor(el)===label &&
       (el.type||'')===type && !disabled(el) && !['file','password'].includes(type) && !unavailable(el);
    if(!valid())return null;
    el.scrollIntoView({block:'nearest',inline:'nearest',behavior:'instant'});
    const r=el.getBoundingClientRect();
    const x=(Math.max(0,r.left)+Math.min(innerWidth,r.right))/2;
    const y=(Math.max(0,r.top)+Math.min(innerHeight,r.bottom))/2;
    let hit=document.elementFromPoint(x,y);
    while(hit?.shadowRoot){
        const deeper=hit.shadowRoot.elementFromPoint(x,y);
        if(deeper===hit || !deeper)break;
        hit=deeper;
    }
    if(!hit || !el.contains(hit) || !valid())return null;
    if(operation==='fill') {
        if(!writable || !canWrite(el))return null;
        el.focus({preventScroll:true});
        const input={bubbles:true,composed:true,inputType:'insertReplacementText',data:value};
        if(!el.dispatchEvent(new InputEvent('beforeinput',{...input,cancelable:true})) || !valid() || !canWrite(el))return null;
        if(editable(el))el.textContent=value;
        else el.value=value;
        el.dispatchEvent(new InputEvent('input',input));
        el.dispatchEvent(new Event('change',{bubbles:true}));
    } else if(operation==='choose'){
        if(!options || el.multiple || el.options.length!==options.length ||
           JSON.stringify(optionsFor(el))!==JSON.stringify(options))return null;
        const matches=options.map((o,i)=>({o,i})).filter(({o})=>o.value===value || o.label===value);
        if(matches.length!==1 || matches[0].o.disabled)return null;
        if(el.selectedIndex!==matches[0].i){
            el.selectedIndex=matches[0].i;
            el.dispatchEvent(new Event('input',{bubbles:true,composed:true}));
            el.dispatchEvent(new Event('change',{bubbles:true}));
        }
    } else if(operation==='check'||operation==='uncheck'){
        const desired=operation==='check';
        if(el.localName!=='input'||!(type==='checkbox'||(desired&&type==='radio')))return null;
        if(el.checked!==desired)el.click();
        if(el.checked!==desired)return null;
    } else if(operation==='click')el.click();
    else if(operation==='scroll'){
        let box=el;
        while(box && !(box.scrollHeight>box.clientHeight && /auto|scroll/.test(getComputedStyle(box).overflowY)))
            box=box.parentElement || box.getRootNode().host;
        if(!box)return null;
        box.scrollBy({top:pixels,behavior:'instant'});
    } else {
        const init={clientX:x,clientY:y,bubbles:true,composed:true};
        if(operation==='hover'){
            el.dispatchEvent(new MouseEvent('mouseover',init));
            el.dispatchEvent(new MouseEvent('mouseenter',{...init,bubbles:false,composed:false}));
        }
        el.dispatchEvent(new MouseEvent('mousemove',init));
    }
    return {x,y};
    """
}
