import AppKit
import SwiftUI
import WebKit
import PaperLensCore

/// Launch hooks for checking the UI without a person at the screen (tests and reproductions only).
/// PAPERLENS_UI_PROBE=<output dir>: against a throwaway library (PAPERLENS_ROOT), makes a folder, a memo
/// and a question on the first structured paper, then writes window and reader snapshots there and quits.
/// PAPERLENS_UI_ASK=<agent>: also sends the question to that agent and waits for the answer.
@MainActor
enum DebugHooks {
    static func start() {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["PAPERLENS_UI_PROBE"], !out.isEmpty, env["PAPERLENS_ROOT"] != nil else { return }
        let dir = URL(fileURLWithPath: out, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = AppStore.shared
        func after(_ t: Double, _ work: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + t) { MainActor.assumeIsolated(work) }
        }
        if env["PAPERLENS_UI_TOUR"] == "1" { tour(into: dir, store: store); return }
        if let tool = env["PAPERLENS_UI_MODELS"], !tool.isEmpty { modelsTour(into: dir, claude: tool, store: store); return }
        if let tool = env["PAPERLENS_UI_WAITS"], !tool.isEmpty { waitsTour(into: dir, claude: tool, store: store); return }
        if env["PAPERLENS_UI_SEARCH"] == "1" { searchTour(into: dir, store: store); return }
        if let fakes = env["PAPERLENS_UI_ACCOUNTS"], !fakes.isEmpty { accountsTour(into: dir, fakes: URL(fileURLWithPath: fakes), store: store); return }
        after(1.5) {
            NSApp.windows.first { $0.isVisible && $0.contentView != nil }?.setContentSize(NSSize(width: 1500, height: 900))
            let pick = env["PAPERLENS_UI_PICK"] ?? "\u{0}"
            guard let entry = store.library.first(where: { $0.id.contains(pick) })
                    ?? store.library.first(where: { !store.isWeb($0.id) && !store.hasLayout($0.id) }) ?? store.library.first else {
                NSLog("PLUI no paper"); return
            }
            store.selectedID = entry.id
            store.setMode(env["PAPERLENS_UI_MODE"] == "compare" ? .compare : .translation)
            if let w = env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) {
                NSApp.windows.first { $0.isVisible && $0.contentView != nil }?.setContentSize(NSSize(width: w, height: 900))
            }
            if store.folders.folders.isEmpty {
                let others = store.library.filter { $0.id != entry.id }.prefix(2).map(\.id)
                store.changeFolders { f in
                    f.addFolder(name: "접어 둔 폴더", papers: Array(others.suffix(1)))
                    f.addFolder(name: "Unlearning", papers: [entry.id] + others.prefix(1))
                    if let last = f.folders.last { f.setCollapsed(true, folder: last.id) }
                }
            }
            store.panelVisible = true
        }
        after(4) {
            guard let id = store.selectedID, let doc = store.document(for: id) else { return }
            let done = doc.paper.translatableParagraphs().filter { doc.translation.paragraphs[$0.id]?.status == .done && $0.sentences.count >= 2 }
            guard done.count > 3 else { NSLog("PLUI not enough translated paragraphs"); return }
            let a = done[2], b = done[3]
            func ko(_ p: Paragraph, _ sid: String) -> String {
                let t = doc.translation.paragraphs[p.id]?.sentences.filter { $0.src.contains(sid) }.map(\.ko).joined(separator: " ") ?? ""
                return PaperText.plain(t, inlineMath: doc.paper.inlineMath)
            }
            store.annotate(action: "memo", paragraphID: a.id, sentenceIDs: [a.sentences[0].id], quote: ko(a, a.sentences[0].id))
            if let memo = store.panel.notes.memos.last { store.updateMemo(memo.id, text: "시험 메모입니다. 이 문장은 나중에 다시 볼 것.") }
            store.annotate(action: "ask", paragraphID: b.id, sentenceIDs: [b.sentences[1].id], quote: ko(b, b.sentences[1].id))
            store.panel.input = "이 문장이 무슨 뜻인지 두 문장으로 설명해 줘."
            if let agent = env["PAPERLENS_UI_ASK"].flatMap(AskAgent.init(rawValue:)) {
                store.askAgent = agent
                store.sendQuestion()
            }
            store.reader.scrollToSentence(a.id, [a.sentences[0].id])
            // The reader's own selection menu, driven by the events a person causes.
            after(2) {
                store.reader.webView.callAsyncJavaScript("""
                var s=[...document.querySelectorAll('.pl-ko .pl-s[data-src]')].filter(x=>x.getBoundingClientRect().height>0)[12]; if(!s) return 'no span';
                var r=document.createRange(); r.selectNodeContents(s); var sel=getSelection(); sel.removeAllRanges(); sel.addRange(r);
                s.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));
                await new Promise(d=>setTimeout(d,200));
                var m=document.querySelector('.pl-menu'); if(!m||m.style.display==='none') return 'no menu';
                var rect=m.getBoundingClientRect(); m.querySelector('.pl-menu-ask').click();
                return 'clicked ask; menu '+Math.round(rect.width)+'x'+Math.round(rect.height)+' src='+s.dataset.src;
                """, arguments: [:], in: nil, in: .page) { result in NSLog("PLUI reader select: %@", String(describing: result)) }
            }
        }
        // PAPERLENS_UI_WEBSELECT=1: on a web page paper, select text in a translated sentence and click the menu,
        // through the same events a person causes (the page script -> message handler -> panel).
        if env["PAPERLENS_UI_WEBSELECT"] == "1" {
            after(10) {
                guard let web = webViews().first else { NSLog("PLUI no web view"); return }
                let js = """
                (function(){
                  var hosts=[...document.querySelectorAll('[data-pl-id]')].filter(h=>h.querySelectorAll('.pl-s').length>=2 && h.getBoundingClientRect().height>0);
                  var h=hosts[6]||hosts[0]; if(!h) return 'no host';
                  var s=h.querySelectorAll('.pl-s')[1]; var r=document.createRange(); r.selectNodeContents(s);
                  var sel=getSelection(); sel.removeAllRanges(); sel.addRange(r);
                  s.dispatchEvent(new MouseEvent('mouseup',{bubbles:true}));
                  return new Promise(function(done){ setTimeout(function(){
                    var m=document.getElementById('paperlens-menu'); if(!m||m.style.display==='none'){done('no menu');return;}
                    var b=m.querySelector('button[data-a="memo"]'); var rect=m.getBoundingClientRect();
                    b.click(); done('clicked memo; menu '+Math.round(rect.width)+'x'+Math.round(rect.height)+' id='+h.dataset.plId);
                  },200); });
                })()
                """
                web.callAsyncJavaScript("return await " + js, arguments: [:], in: nil, in: .page) { result in
                    NSLog("PLUI web select: %@", String(describing: result))
                    MainActor.assumeIsolated {
                        if let memo = store.panel.notes.memos.last, memo.text.isEmpty { store.updateMemo(memo.id, text: "웹 페이지에서 고른 문장에 단 메모.") }
                        after(1.5) {
                            web.evaluateJavaScript("JSON.stringify({memo: document.querySelectorAll('.pl-mk-memo').length, ask: document.querySelectorAll('.pl-mk-ask').length})") { v, _ in
                                NSLog("PLUI web marks %@", String(describing: v ?? "nil"))
                            }
                            web.takeSnapshot(with: nil) { image, _ in MainActor.assumeIsolated { if let image { write(image, to: dir.appendingPathComponent("web.png")) } } }
                        }
                    }
                }
            }
        }
        // PAPERLENS_UI_LAYOUT=1: on a layout PDF paper, open the PDF compare view, select text in the translated
        // PDF and press the bar's button; PAPERLENS_UI_WIDTH narrows the window (the sidebar should fold).
        if env["PAPERLENS_UI_LAYOUT"] == "1" {
            after(5) {
                if let w = env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) {
                    NSApp.windows.first { $0.isVisible && $0.contentView != nil }?.setContentSize(NSSize(width: w, height: 900))
                }
                store.panelVisible = false
                store.setMode(.layoutPDF)
                after(1) { store.panelVisible = true }
            }
            after(8) {
                var views: [SentencePDFView] = []
                func walk(_ v: NSView) { if let p = v as? SentencePDFView { views.append(p) }; v.subviews.forEach(walk) }
                NSApp.windows.forEach { if let c = $0.contentView { walk(c) } }
                guard let view = views.first, let doc = view.document else { NSLog("PLUI no pdf view"); return }
                let found = doc.findString("Transformer", withOptions: [])
                guard let word = found.first, let page = word.pages.first else { NSLog("PLUI pdf text not found"); return }
                let line = page.selectionForLine(at: CGPoint(x: word.bounds(for: page).midX, y: word.bounds(for: page).midY)) ?? word
                view.setCurrentSelection(line, animate: false)
                view.go(to: line)
                let b = view.convert(line.bounds(for: page), from: page)
                view.onSelection?(line, NSPoint(x: b.midX, y: b.midY))
                after(0.5) {
                    guard let bar = view.subviews.compactMap({ $0 as? SelectionBar }).first else { NSLog("PLUI pdf no bar (%@)", line.string ?? ""); return }
                    var buttons: [NSButton] = []
                    func find(_ v: NSView) { if let b = v as? NSButton { buttons.append(b) }; v.subviews.forEach(find) }
                    find(bar)
                    NSLog("PLUI pdf bar %.0fx%.0f buttons=%d text=%@", bar.frame.width, bar.frame.height, buttons.count, line.string ?? "")
                    snapshotWindow(to: dir.appendingPathComponent("window-pdf-bar.png"))
                    buttons.first { $0.identifier?.rawValue == "memo" }?.performClick(nil)
                    if let memo = store.panel.notes.memos.last, memo.text.isEmpty { store.updateMemo(memo.id, text: "PDF 대조 화면에서 고른 문장에 단 메모.") }
                    after(1) {
                        let counts = views.map { v in (0..<(v.document?.pageCount ?? 0)).reduce(0) { $0 + (v.document?.page(at: $1)?.annotations.filter { $0.type == "Highlight" }.count ?? 0) } }
                        for (i, v) in views.enumerated() {
                            guard let d = v.document else { continue }
                            for n in 0..<d.pageCount {
                                guard let pg = d.page(at: n), pg.annotations.contains(where: { $0.type == "Highlight" }) else { continue }
                                let b = pg.bounds(for: .mediaBox)
                                write(pg.thumbnail(of: NSSize(width: b.width * 2, height: b.height * 2), for: .mediaBox), to: dir.appendingPathComponent("pdf-\(i)-p\(n).png"))
                                break
                            }
                        }
                        NSLog("PLUI pdf highlights %@ sidebarFolded=%@", String(describing: counts), String(describing: NSApp.windows.first?.contentView.map { _ in "" } ?? ""))
                    }
                }
            }
        }
        // PAPERLENS_UI_FRAMES=1: list the views that touch the edge between the sidebar and the document, title bar included.
        if env["PAPERLENS_UI_FRAMES"] == "1" {
            after(5) {
                guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }), let root = window.contentView?.superview else { return }
                var lines = ["window \(window.frame) key=\(window.isKeyWindow)"]
                func walk(_ v: NSView, _ depth: Int) {
                    if v.isHiddenOrHasHiddenAncestor { return }
                    let r = v.convert(v.bounds, to: nil)
                    if (180...420).contains(r.minX) || (180...420).contains(r.maxX), r.width > 0, depth < 30 {
                        lines.append(String(repeating: " ", count: depth) + "\(type(of: v)) x=\(r.minX) maxX=\(r.maxX) y=\(r.minY) h=\(r.height)")
                    }
                    if !(v is WKWebView) { v.subviews.forEach { walk($0, depth + 1) } }
                }
                walk(root, 0)
                try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("frames.txt"), atomically: true, encoding: .utf8)
                snapshotWindow(to: dir.appendingPathComponent("frames.png"))
            }
        }
        // PAPERLENS_UI_DIAG=1: on a web page paper, list the text blocks that stayed untranslated.
        if env["PAPERLENS_UI_DIAG"] == "1" {
            after(13) {
                guard let web = webViews().first else { NSLog("PLUI no web view"); return }
                let js = """
                var out=[];var seen=new Set();
                document.querySelectorAll('p,li,h1,h2,h3,h4,figcaption,td,th,blockquote,summary,dd,dt,div,span').forEach(function(el){
                  if(el.closest('[data-pl]')||el.querySelector('[data-pl]'))return;
                  var own=[...el.childNodes].filter(n=>n.nodeType===3).map(n=>n.textContent).join(' ').replace(/\\s+/g,' ').trim();
                  if(own.length<25||!/[a-z]{3}/i.test(own)||/[가-힣]/.test(own))return;
                  var r=el.getBoundingClientRect(); if(r.width===0||r.height===0)return;
                  var t=el.innerText.replace(/\\s+/g,' ').trim(); if(seen.has(t))return; seen.add(t);
                  var chain=[];for(var a=el;a&&a!==document.body&&chain.length<5;a=a.parentElement)chain.push(a.tagName.toLowerCase()+(a.className&&typeof a.className==='string'?'.'+a.className.trim().split(/\\s+/).join('.'):''));
                  out.push({tag:el.tagName,chain:chain.join(' < '),y:Math.round(r.top+scrollY),t:t.slice(0,160)});
                });
                return JSON.stringify({stats:window.__paperlens&&window.__paperlens.stats(),n:out.length,out:out.slice(0,60)});
                """
                web.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                    if case .success(let v) = result, let text = v as? String { try? text.write(to: dir.appendingPathComponent("diag.json"), atomically: true, encoding: .utf8) }
                    NSLog("PLUI diag written")
                }
            }
        }
        var waited = 0.0
        func finish() {
            if store.isAsking, waited < 90 { waited += 2; after(2) { finish() }; return }
            if let message = store.panel.conversation?.messages.last, message.role == .assistant, !message.text.isEmpty {
                store.saveAnswerAsMemo(message.id)
            }
            NSLog("PLUI state folders=%d memos=%d conversations=%d messages=%d marks=%@", store.folders.folders.count,
                  store.panel.notes.memos.count, store.panel.notes.conversations.count,
                  store.panel.conversation?.messages.count ?? 0, store.selectedID.map(store.marksJSON(for:)) ?? "")
            snapshotWindow(to: dir.appendingPathComponent("window-ask.png"))
            // Show a highlighted sentence, then take the page pictures.
            store.jump(to: store.panel.notes.memos.compactMap(\.anchor).first)
            after(2) { shots() }
        }
        func shots() {
            store.reader.webView.evaluateJavaScript("JSON.stringify({memo: document.querySelectorAll('.pl-mark-memo').length, ask: document.querySelectorAll('.pl-mark-ask').length, src: document.querySelectorAll('.pl-ko .pl-s[data-src]').length})") { value, _ in
                NSLog("PLUI reader marks %@", String(describing: value ?? "nil"))
            }
            let probe = "(function(){var n=document.querySelector('.pl-mark-memo,.pl-mk-memo,.pl-mark-ask,.pl-mk-ask');if(!n)return 'none';var all=[...document.querySelectorAll('.pl-mark-memo,.pl-mk-memo,.pl-mark-ask,.pl-mk-ask')];return JSON.stringify(all.slice(0,4).map(function(n){var r=n.getBoundingClientRect();return {c:n.className,bg:getComputedStyle(n).backgroundColor,d:getComputedStyle(n).display,y:Math.round(r.top),h:Math.round(r.height),w:Math.round(r.width),t:n.textContent.slice(0,14)}}))+' active='+document.querySelectorAll('.pl-mark-active,.pl-mk-active').length+' iw='+innerWidth+' adopted='+document.adoptedStyleSheets.length+' sheets='+document.styleSheets.length+' ih='+innerHeight})()"
            store.reader.webView.evaluateJavaScript(probe) { v, _ in NSLog("PLUI reader probe %@", String(describing: v ?? "nil")) }
            webViews().forEach { w in w.evaluateJavaScript(probe) { v, _ in NSLog("PLUI web probe %@", String(describing: v ?? "nil")) } }
            NSLog("PLUI webviews %d", webViews().count)
            webViews().first?.takeSnapshot(with: nil) { image, _ in MainActor.assumeIsolated { if let image { write(image, to: dir.appendingPathComponent("web-mark.png")) } } }
            store.reader.webView.takeSnapshot(with: nil) { image, _ in
                MainActor.assumeIsolated {
                    if let image { write(image, to: dir.appendingPathComponent("reader.png")) }
                    store.panel.tab = .memo
                    after(1.5) {
                        snapshotWindow(to: dir.appendingPathComponent("window-memo.png"))
                        NSLog("PLUI done")
                        exit(0)
                    }
                }
            }
        }
        after(env["PAPERLENS_UI_WEBSELECT"] == "1" || env["PAPERLENS_UI_LAYOUT"] == "1" || env["PAPERLENS_UI_DIAG"] == "1" ? 16 : 8) { finish() }
    }

    // MARK: Tour

    /// PAPERLENS_UI_TOUR=1: walks through the main screens in light and dark, saves the window as the screen shows
    /// it, and checks that the controls drawn in the title bar area receive clicks. PAPERLENS_UI_WIDTH sets the width.
    private static func tour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        let width = env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1500
        let themes = (env["PAPERLENS_UI_THEME"] ?? "light,dark").split(separator: ",").map(String.init)
        let pdf = store.library.first { store.hasLayout($0.id) && store.translatedPDFURL(for: $0.id) != nil }?.id
        let arxiv = store.library.first { !store.isWeb($0.id) && !store.hasLayout($0.id) }?.id ?? pdf
        let web = (store.library.first { store.isWeb($0.id) && (store.noteCounts[$0.id]?.questions ?? 0) > 0 } ?? store.library.first { store.isWeb($0.id) })?.id
        func show(_ id: String?, _ mode: ReaderMode, side: Bool, panel: Bool, tab: PanelModel.Tab = .memo) {
            store.selectedID = id
            if id != nil { store.setMode(mode) }
            store.panelVisible = panel
            store.sidebarVisible = side
            store.panel.tab = tab
            if tab == .memo, let memo = store.panel.notes.memos.first(where: { $0.anchor != nil }) { store.openMemo(memo) }
            if tab == .ask, let c = store.panel.notes.conversations.last { store.showConversation(c.id) }
        }
        let steps: [(String, Double, () -> Void)] = [
            ("empty", 1.5, { show(nil, .translation, side: true, panel: false) }),
            ("read", 3, { show(arxiv, .translation, side: true, panel: true) }),
            ("compare", 3, { show(arxiv, .compare, side: true, panel: true) }),
            ("ask", 2, { show(arxiv, .translation, side: true, panel: true, tab: .ask) }),
            ("folded", 2, { show(arxiv, .compare, side: false, panel: false) }),
            ("find", 1.5, { store.openFind(); store.findQuery = "모델"; store.find() }),
            ("pdf", 3.5, { store.closeFind(); show(pdf, .layoutPDF, side: true, panel: false) }),
            ("beside", 3, { show(arxiv, .translation, side: true, panel: false); store.pdfPanelVisible = true }),
            ("busy", 3, { show(arxiv, .translation, side: true, panel: false); store.translateSelected() }),
            ("add", 1.5, { store.showAddSheet = true }),
            ("web", 9, { store.showAddSheet = false; store.cancelSelected(); show(web, .compare, side: true, panel: false) }),
            ("webask", 9, { show(web, .translation, side: true, panel: true, tab: .ask) }),
        ].filter { step in env["PAPERLENS_UI_STEPS"].map { $0.split(separator: ",").contains(Substring(step.0)) } ?? true }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            window.setContentSize(NSSize(width: width, height: 900))
            for theme in themes {
                store.settings.theme = theme
                store.applyTheme()
                for (name, wait, run) in steps {
                    run()
                    try? await Task.sleep(for: .seconds(wait))
                    let url = dir.appendingPathComponent("tour-\(name)-\(theme).png")
                    if !captureWindow(window, to: url) { snapshotWindow(to: url) }
                    if let sheet = window.attachedSheet { _ = captureWindow(sheet, to: dir.appendingPathComponent("tour-\(name)-\(theme)-sheet.png")) }
                }
            }
            let clicks = await click(in: window, store: store)
            try? (hits(in: window) + "\n" + clicks).write(to: dir.appendingPathComponent("hits.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_ACCOUNTS=<dir>: signing in from the app, against stand-in tools in that folder (first on PATH and
    /// in the settings' paths): a file `in-<tool>` there means signed in, creating `go-<tool>` ends a waiting sign-in.
    private static func accountsTour(into dir: URL, fakes: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let fm = FileManager.default
        func set(_ name: String, _ on: Bool, _ text: String = "") {
            let f = fakes.appendingPathComponent(name)
            if on { try? text.write(to: f, atomically: true, encoding: .utf8) } else { try? fm.removeItem(at: f) }
        }
        var lines: [String] = []
        func note(_ what: String) {
            let s = CLIAccount.allCases.map { "\($0.rawValue)=\(store.accounts.status[$0]?.signedIn.map(String.init) ?? "?")" }.joined(separator: " ")
            lines.append("\(what): \(s) signingIn=\(store.accounts.signingIn.map(\.rawValue)) refused=\(store.accounts.refused.map(\.rawValue)) problem=\(store.accounts.problem.map { "\($0.key.rawValue): \($0.value)" }) sheet=\(window.attachedSheet != nil) translating=\(store.isTranslatingSelected) message=\(store.statusMessage ?? "-")")
        }
        func shot(_ name: String) {
            if let sheet = window.attachedSheet { _ = captureWindow(sheet, to: dir.appendingPathComponent("acc-\(name)-sheet.png")) }
            _ = captureWindow(window, to: dir.appendingPathComponent("acc-\(name).png"))
            note(name)
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        Task { @MainActor in
            for (name, on) in [("in-claude", false), ("in-codex", true), ("in-agy", false), ("go-claude", false), ("go-codex", false), ("fail-codex", false)] { set(name, on) }
            store.settings.providerID = "claude-cli"
            store.settings.claudePath = fakes.appendingPathComponent("claude").path
            store.settings.codexPath = fakes.appendingPathComponent("codex").path
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"
            store.applyTheme()
            await wait(1.5)
            window.setContentSize(NSSize(width: 1300, height: 860))
            store.selectedID = store.library.first { !store.isWeb($0.id) && $0.done == 0 }?.id
            store.setMode(.translation)
            await wait(2); store.translateSelected(); await wait(3); shot("stopped")
            store.openAccounts(signIn: .claude); await wait(2); shot("waiting")
            store.accounts.signIn(.claude); await wait(2); note("opened again")
            store.accounts.cancel(.claude); await wait(2); shot("cancelled")
            store.showAccounts = false; await wait(1)
            // The button in the status line, by mouse.
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); await wait(0.5)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 637, y: window.frame.height - 28), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(1.5); note("clicked 로그인"); set("go-claude", true); await wait(2); shot("done")
            await wait(5); shot("after")
            store.translateSelected(); await wait(2); note("translating again"); store.cancelSelected(); await wait(1)
            store.panelVisible = true
            store.panel.tab = .ask
            store.settings.askAgent = "antigravity"
            store.panel.input = "이 논문의 핵심은?"
            store.sendQuestion(); await wait(3); shot("ask")
            note("question given back: \(store.panel.input)")
            store.openAccounts(signIn: .gemini); await wait(1.5); set("go-agy", true); await wait(3); shot("asked")
            store.panelVisible = false
            store.openAccounts(); await wait(1.5); shot("all")
            let timer = Timer(timeInterval: 1.5, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let v = NSApp.modalWindow?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("acc-confirm.png"))
                    }
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                }
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            store.accounts.signInAsked(.gpt); await wait(0.5); note("gpt asked, 취소")
            store.accounts.signIn(.gpt); await wait(1.5); store.accounts.cancel(.gpt); await wait(1.5); note("gpt cancelled")
            set("fail-codex", true); store.accounts.signIn(.gpt); await wait(1.5); shot("failed"); set("fail-codex", false)
            set("in-claude", true, ISO8601DateFormatter().string(from: Date().addingTimeInterval(86400))); store.accounts.refresh(); await wait(1.5); shot("soon")
            store.showAccounts = false; await wait(1)
            store.showSetup = true; await wait(2); shot("setup"); store.showSetup = false; await wait(1)
            let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
            settings.contentView = NSHostingView(rootView: SettingsView().environmentObject(store))
            settings.isReleasedWhenClosed = false
            settings.makeKeyAndOrderFront(nil); await wait(2)
            _ = captureWindow(settings, to: dir.appendingPathComponent("acc-settings.png")); note("settings")
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("accounts.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_SEARCH=1: types into the search field (Korean the way an input method does), walks the results with
    /// the keys, opens places in an arXiv paper, a PDF and a web page, and notes in search.txt what each step led to.
    private static func searchTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let search = store.search
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func note(_ what: String) {
            lines.append("\(what): text='\(search.text)' scope=\(search.scope) content=\(search.content?.papers.count ?? -1) names=\(search.names?.papers.count ?? -1) cursor=\(search.cursor ?? "-") selected=\(store.selectedEntry?.title.prefix(40) ?? "-") mode=\(store.readerMode) focus=\(window.firstResponder.map { String(describing: type(of: $0)) } ?? "-")")
        }
        func shot(_ name: String) async { await wait(0.6); _ = captureWindow(window, to: dir.appendingPathComponent("search-\(name).png")); note(name) }
        func key(_ code: UInt16, _ characters: String) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(0.25)
        }
        func press(_ x: CGFloat, _ y: CGFloat) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: window.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(0.5)
        }
        func active(_ web: WKWebView?, _ mark: String) async {
            let js = "(function(){var n=document.querySelector('\(mark)');if(!n)return 'none';var r=n.getBoundingClientRect();return Math.round(r.top)+' of '+innerHeight+': '+n.textContent.slice(0,80)})()"
            let v = try? await web?.evaluateJavaScript(js)
            lines.append("   shown at \(v ?? "nil")")
        }
        func pdfPlace() {
            var views: [SentencePDFView] = []
            func walk(_ v: NSView) { if let p = v as? SentencePDFView { views.append(p) }; v.subviews.forEach(walk) }
            if let c = window.contentView { walk(c) }
            for v in views {
                guard let doc = v.document else { continue }
                for n in 0..<doc.pageCount {
                    guard let page = doc.page(at: n), let a = page.annotations.first(where: { $0.type == "Highlight" }) else { continue }
                    let r = v.convert(a.bounds, from: page)
                    lines.append("   pdf page \(n + 1) at \(Int(r.midY)) of \(Int(v.bounds.height)): \((page.selection(for: a.bounds)?.string ?? "").prefix(60))")
                    break
                }
            }
        }
        Task { @MainActor in
            store.settings.setupDone = true; store.showSetup = false
            store.settings.theme = "light"; store.applyTheme()
            await wait(2)
            window.setContentSize(NSSize(width: 1300, height: 860))
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
            await shot("start")
            store.sidebarVisible = false; await wait(0.6)
            store.openSearch(); await shot("focused")
            guard let editor = window.firstResponder as? NSTextView else { lines.append("no field editor"); finish(); return }
            for s in ["ㅇ", "어", "언", "언ㄹ", "언러", "언런", "언러니", "언러닝"] {
                editor.setMarkedText(s, selectedRange: NSRange(location: s.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
                await wait(0.35); note("typing \(s) (marked \(editor.hasMarkedText()))")
            }
            editor.insertText("언러닝", replacementRange: NSRange(location: NSNotFound, length: 0))
            await shot("korean")
            // Typed fast, a letter every 20ms, while answers keep coming in.
            search.text = ""; await wait(0.3)
            for s in "attention head".map(String.init) { editor.insertText(s, replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.02) }
            await wait(0.4); note("typed fast")
            search.text = ""; await wait(0.3)
            for s in ["ㄴ", "뉴", "뉼", "뉴러", "뉴런", "뉴런ㄱ", "뉴런가", "뉴런간"] { editor.setMarkedText(s, selectedRange: NSRange(location: s.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.03) }
            await wait(0.4); note("korean fast, field '\(editor.string)'")
            await key(53, "\u{1B}"); note("escape")
            editor.insertText("언러닝", replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.5)
            await key(125, "\u{F701}"); await key(125, "\u{F701}"); note("down down")
            await key(126, "\u{F700}"); note("up")
            await key(36, "\r"); await shot("opened")
            search.scope = .names; await shot("names"); await key(125, "\u{F701}"); await key(36, "\r"); await wait(1); note("names opened")
            search.scope = .content
            if let m = search.results?.papers.first { search.unfolded.insert(m.id) }
            await shot("unfolded")
            if let p = ProcessInfo.processInfo.environment["PAPERLENS_UI_CLICKS"] {
                for pair in p.split(separator: ";") {
                    let xy = pair.split(separator: ",").compactMap { Double($0) }
                    if xy.count == 2 { await press(xy[0], xy[1]); await shot("click-\(Int(xy[0]))-\(Int(xy[1]))"); await wait(1.5); await active(store.reader.webView, ".pl-mark-active") }
                }
                NSApp.activate(ignoringOtherApps: true); store.openSearch(); await wait(0.4)
            }
            await key(53, "\u{1B}"); await shot("escape")
            // Asked for again while the keyboard is in the field, and cleared with the button: both keep on listening.
            editor.insertText("head", replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.4)
            store.openSearch(); await wait(0.4); note("asked again, chosen '\((editor.string as NSString).substring(with: editor.selectedRange()))'")
            await press(243, 75); await shot("cleared")
            editor.setMarkedText("언런", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.4); note("typing after clearing")
            editor.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.4)
            // The kind of search can be chosen before typing; leaving the field sets it back.
            await press(95, 114); await shot("chosen-first")
            editor.setMarkedText("언", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.4); note("typing after choosing")
            await press(40, 114); await press(95, 114); note("there and back"); search.text = ""; await wait(0.3)
            editor.insertText("Gurnee", replacementRange: NSRange(location: NSNotFound, length: 0)); await shot("author")
            await key(53, "\u{1B}"); note("escape once"); NSApp.activate(ignoringOtherApps: true); window.makeKey(); await wait(0.4); await key(53, "\u{1B}"); await wait(0.4); note("escape twice")
            for (name, text, pick) in [("arxiv", "catastrophic", "html"), ("arxiv2", "Jacobian lens", "html"), ("pdf", "refusal", "pdf"), ("pdf2", "subspace", "pdf"), ("web", "bilinear", "web"), ("web2", "wmdp", "web"), ("web3", "fine-tuning", "web")] {
                search.text = text; await wait(0.6)
                let kind: (String) -> Bool = { pick == "web" ? store.isWeb($0) : pick == "pdf" ? store.hasLayout($0) : !store.isWeb($0) && !store.hasLayout($0) }
                guard let m = search.results?.papers.first(where: { kind($0.id) && $0.hits.count > 2 }) else { note("\(name): nothing"); continue }
                let hit = m.hits[m.hits.count / 2]
                search.unfolded.insert(m.id); search.cursor = m.id + " " + hit.id
                if name == "arxiv2" { store.setMode(.compare) }
                store.open(m, at: hit); await wait(pick == "web" ? 12 : 3); await shot(name)
                lines.append("   wanted \(hit.id) \(hit.sentenceIDs): \(hit.text.prefix(80))")
                if pick == "web", let left = try? await webViews().first?.evaluateJavaScript("(function(){var u=JSON.parse(__paperlens.extract()).units;return __paperlens.stats()+' left '+u.length+': '+u.map(x=>x.key.slice(0,70)).join(' | ')})()") as? String { lines.append("   page \(left)") }
                if pick == "pdf" { pdfPlace() } else { await active(pick == "web" ? webViews().first : store.reader.webView, pick == "web" ? ".pl-mk-active" : ".pl-mark-active") }
            }
            if let id = store.selectedID, let p = store.document(for: id)?.paper.translatableParagraphs().dropFirst(8).first {
                store.annotate(action: "memo", paragraphID: p.id, sentenceIDs: [p.sentences[0].id], quote: "")
                if let memo = store.panel.notes.memos.last { store.updateMemo(memo.id, text: "졸업논문 5장에 인용하기") }
                store.panelVisible = false
                store.selectedID = store.library.first?.id
                search.text = "졸업논문"; await shot("memo")
                if let m = search.results?.papers.first { store.open(m); await wait(8); await shot("memo-opened") }
                store.panelVisible = false
            }
            search.text = "없는말"; await shot("none")
            search.text = "attention head"; store.settings.theme = "dark"; store.applyTheme(); await wait(1); await shot("dark")
            search.text = ""; await shot("dark-list")
            finish()
        }
        func finish() {
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("search.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_WAITS=<stand-in claude>: translates every paper of the throwaway library while the stand-in
    /// (told what to do through `<path>.mode`) works, reports a used-up limit, is busy, or refuses everything.
    private static func waitsTour(into dir: URL, claude: String, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        var lines: [String] = []
        func mode(_ m: String) { try? m.write(toFile: claude + ".mode", atomically: true, encoding: .utf8) }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) {
            _ = captureWindow(window, to: dir.appendingPathComponent("waits-\(name).png"))
            lines.append("## \(name): pause=\(store.callPause.map(AppStore.waitText) ?? "-") message=\(store.statusMessage ?? "-")")
            lines += store.library.map { "  \($0.id): \(store.rowNote($0) ?? $0.progressText)" }
        }
        Task { @MainActor in
            store.settings.vaultPath = ""
            store.settings.autoExport = false
            store.settings.providerID = "claude-cli"
            store.settings.claudeModel = "opus"
            store.settings.claudePath = claude
            store.settings.concurrency = 3
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"
            store.applyTheme()
            mode("ok")
            store.settings.setupDone = true; store.showSetup = false
            await wait(1.5)
            window.setContentSize(NSSize(width: ProcessInfo.processInfo.environment["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1300, height: 860))
            let ids = store.library.map(\.id)
            store.selectedID = ids.first
            store.setMode(.translation)
            await wait(1)
            for id in ids { store.translate(id) }
            await wait(2.5); shot("line"); await wait(5)
            mode("limit"); await wait(4); shot("limit")
            mode("ok"); store.tryCallsNow(); await wait(5); shot("resumed")
            mode("busy"); await wait(4); shot("busy")
            mode("refuse"); store.tryCallsNow(); await wait(9); store.statusMessage = nil; await wait(0.5); shot("stopped")
            let failed = store.library.first { $0.failed > 0 }?.id ?? ids[0]
            store.selectedID = failed; await wait(1.5)
            store.reader.webView.evaluateJavaScript("var r=document.querySelector('.pl-st-failed'); if(r) r.scrollIntoView({block:'center'}); r ? r.innerText.slice(0,400) : 'none'") { v, _ in lines.append("failed row: \(v ?? "nil")") }
            await wait(1); shot("reason")
            // The "실패 이유" button, by mouse (its place in a window 1300 wide).
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil); await wait(0.5)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: 649, y: window.frame.height - 28), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            await wait(1)
            let popover = window.childWindows?.first
            lines.append("button opened: \(popover.map { "\(type(of: $0)) \($0.frame.size)" } ?? "nothing")")
            if let popover { _ = captureWindow(popover, to: dir.appendingPathComponent("waits-popover.png")); popover.close() }
            mode("ok")
            for id in ids { store.translate(id) }
            for _ in 0..<240 { await wait(0.5); if store.activeTaskIDs.isEmpty { break } }
            await wait(1); shot("done")
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("waits.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_MODELS=<path of a claude, or "real">: writes what the model menus offer and pictures of the settings.
    /// With `<path>.next` beside it, that file then takes its place, as an update would while the app is open.
    private static func modelsTour(into dir: URL, claude: String, store: AppStore) {
        var lines: [String] = []
        @MainActor func items(_ menu: NSMenu, _ indent: String = "  ") -> [String] {
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.flatMap { i -> [String] in
                i.isSeparatorItem ? [indent + "---"] : [indent + (i.state == .on ? "* " : "") + i.title] + (i.submenu.map { items($0, indent + "    ") } ?? [])
            }
        }
        func note(_ what: String) {
            lines.append("## \(what): \(store.engineLabel) problems=\(store.modelProblems.map { "\($0.key.rawValue): \($0.value)" })")
            lines += items(NSHostingMenu(rootView: EngineMenu().environmentObject(store)))
        }
        func ready() async {
            for _ in 0..<60 { try? await Task.sleep(for: .seconds(0.25)); if store.readingModels.isEmpty { return } }
        }
        Task { @MainActor in
            store.settings.claudePath = claude == "real" ? "" : claude
            store.settings.codexPath = ""
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"
            store.applyTheme()
            store.refreshModels(force: true); await ready(); store.refreshModels(force: true); await ready()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 900), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: SettingsView().environmentObject(store))
            window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            @MainActor func shot(_ name: String, bottom: Bool = false) async {
                await ready(); try? await Task.sleep(for: .seconds(1))
                func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
                let all = window.contentView.map(views) ?? []
                if let scroll = all.compactMap({ $0 as? NSScrollView }).first, let doc = scroll.documentView {
                    doc.scroll(NSPoint(x: 0, y: bottom ? doc.frame.height : 0)); try? await Task.sleep(for: .seconds(0.6))
                }
                _ = captureWindow(window, to: dir.appendingPathComponent("models-\(name).png"))
                note(name)
                for p in all.compactMap({ $0 as? NSPopUpButton }) {
                    guard let menu = p.menu else { continue }
                    let entries: [String] = items(menu, "")
                    lines.append("  popup \(p.titleOfSelectedItem ?? "-"): " + entries.joined(separator: " | "))
                }
            }
            store.settings.providerID = "claude-cli"
            for m in ["opus", "claude-opus-5-6", ""] { store.settings.claudeModel = m; await shot("claude-\(m.isEmpty ? "none" : m)") }
            store.settings.claudeModel = "opus"
            store.settings.providerID = "codex-cli"; store.settings.codexModel = ""; store.settings.codexEffort = "low"; await shot("codex")
            await shot("ask", bottom: true)
            store.settings.providerID = "claude-cli"
            let next = claude + ".next"
            if FileManager.default.fileExists(atPath: next) {
                store.refreshModels(); lines.append("nothing changed: asking \(store.readingModels.count)")
                _ = rename(next, claude)
                NSApp.delegate?.applicationDidBecomeActive?(Notification(name: NSApplication.didBecomeActiveNotification))
                lines.append("tool replaced: asking \(store.readingModels.map(\.rawValue))")
                await shot("updated")
            }
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("models.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// Presses the controls in the bar with mouse events and notes what changed.
    private static func click(in window: NSWindow, store: AppStore) async -> String {
        func press(_ x: CGFloat, _ y: CGFloat) async {
            let at = NSPoint(x: x, y: window.frame.height - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            }
            try? await Task.sleep(for: .seconds(0.9))
        }
        var out: [String] = []
        func note(_ what: String) { out.append("\(what): mode=\(store.readerMode) sidebar=\(store.sidebarVisible) panel=\(store.panelVisible)") }
        // Lists ignore the first click into a window that is not in front.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        store.sidebarVisible = true; store.panelVisible = false; store.setMode(.translation)
        try? await Task.sleep(for: .seconds(0.8))
        note("start active=\(NSApp.isActive) key=\(window.isKeyWindow)")
        await press(272 + 85, 33); note("tab 대조")
        await press(272 + 33, 33); note("tab 번역")
        await press(window.frame.width - 30, 28); note("panel button")
        await press(window.frame.width - 30, 28); note("panel button")
        await press(242, 28); note("sidebar button")
        await press(108, 28); note("sidebar button")
        if store.selectedEntry?.done == 0 {
            let before = store.isTranslatingSelected
            await press(535, 28); out.append("translate button: translating \(before) -> \(store.isTranslatingSelected)")
        }
        // The list: fold the first folder by its row, pick the paper under it, then widen the column.
        var outline: NSOutlineView?
        func find(_ v: NSView) { if let o = v as? NSOutlineView { outline = o }; v.subviews.forEach(find) }
        if let c = window.contentView { find(c) }
        func center(_ row: Int) -> NSPoint {
            guard let outline else { return .zero }
            let r = outline.convert(outline.rect(ofRow: row), to: nil)
            return NSPoint(x: r.midX, y: window.frame.height - r.midY)
        }
        if let row = (0..<(outline?.numberOfRows ?? 0)).first(where: { (outline?.item(atRow: $0) as? SidebarOutline.Node)?.isFolder == true }) {
            func folded() -> String { store.folders.folders.first.map { "\($0.name) collapsed=\($0.collapsed) rows=\(outline?.numberOfRows ?? 0)" } ?? "-" }
            let c = center(row), hit = window.contentView?.superview?.hitTest(NSPoint(x: c.x, y: window.frame.height - c.y))
            var chain: [String] = [], v = hit as NSResponder?
            while let r = v, chain.count < 9 { chain.append(String(describing: type(of: r)).prefix(40) + ""); v = r.nextResponder }
            out.append("row \(row) at \(c) hit " + chain.joined(separator: " > "))
            out.append("folder: " + folded())
            await press(center(row).x, center(row).y); out.append("folder click: " + folded())
            await press(center(row).x, center(row).y); out.append("folder click: " + folded())
            out.append("selected row after folder clicks: \(outline?.selectedRow ?? -2) active=\(NSApp.isActive)")
            await press(center(row + 1).x, center(row + 1).y); out.append("paper click: selected=\(store.selectedEntry?.title ?? "-")")
        }
        let y = window.frame.height - 400
        for (type, x) in [(NSEvent.EventType.leftMouseDown, 267.0), (.leftMouseDragged, 280), (.leftMouseDragged, 300), (.leftMouseDragged, 317), (.leftMouseUp, 317)] {
            if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
            try? await Task.sleep(for: .seconds(0.1))
        }
        out.append("sidebar width after drag: \(AppSettings.defaults.double(forKey: "paperlens.sidebarWidth"))")
        AppSettings.defaults.removeObject(forKey: "paperlens.sidebarWidth")
        return out.joined(separator: "\n")
    }

    /// What a click at each point of the bar reaches, every 20pt.
    private static func hits(in window: NSWindow) -> String {
        guard let frame = window.contentView?.superview else { return "" }
        var lines = ["size \(frame.bounds.size)"]
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let b = window.standardWindowButton(kind) { lines.append("button \(b.convert(b.bounds, to: nil))") }
        }
        for y in [12.0, 28, 46, 60] {
            var last = "", row = "y=\(y):"
            for x in stride(from: 4.0, to: frame.bounds.width, by: 8) {
                let v = frame.hitTest(NSPoint(x: x, y: frame.bounds.height - y))
                let name = v.map { String(describing: type(of: $0)).prefix(38) + "" } ?? "nil"
                if name != last { row += " \(Int(x))=\(name)"; last = name }
            }
            lines.append(row)
        }
        return lines.joined(separator: "\n")
    }

    /// The window as composited on the screen. An app may read its own windows without the recording permission.
    private static func captureWindow(_ window: NSWindow, to url: URL) -> Bool {
        typealias Create = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return false }
        let create = unsafeBitCast(symbol, to: Create.self)
        guard let image = create(.null, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue(), image.width > 10 else { return false }
        return (try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)) != nil
    }

    static func webViews() -> [WKWebView] {
        var out: [WKWebView] = []
        func walk(_ v: NSView) { if let w = v as? WKWebView, w !== AppStore.shared.reader.webView { out.append(w) }; v.subviews.forEach(walk) }
        NSApp.windows.forEach { if let c = $0.contentView { walk(c) } }
        return out
    }

    static func snapshotWindow(to url: URL) {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func write(_ image: NSImage, to url: URL) {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
