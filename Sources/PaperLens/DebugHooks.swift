import AppKit
import AVFoundation
import PDFKit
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
        if env["PAPERLENS_UI_SETTINGS"] == "1", env["PAPERLENS_UI_QUIT"] == nil { settingsTour(into: dir, store: store); return }
        if let claude = env["PAPERLENS_UI_FILES"], !claude.isEmpty { filesTour(into: dir, claude: claude, store: store); return }
        if env["PAPERLENS_UI_IMAGES"] == "1" { imagesTour(into: dir, store: store); return }
        if env["PAPERLENS_UI_FIGURES"] == "1" { figuresTour(into: dir, store: store); return }
        if env["PAPERLENS_UI_BOOKMARK"] == "1" { bookmarkTour(into: dir, store: store); return }
        if env["PAPERLENS_UI_MARKS"] == "1" { marksTour(into: dir, store: store); return }
        if env["PAPERLENS_UI_SCROLL"] == "1" { scrollTour(into: dir, store: store); return }
        // PAPERLENS_UI_QUIT=20: looks for updates as at an ordinary launch, and quits in the ordinary way after so many seconds.
        if let seconds = env["PAPERLENS_UI_QUIT"].flatMap(Double.init) {
            store.settings.setupDone = true; store.showSetup = false
            UpdateChecker.start()
            if env["PAPERLENS_UI_SETTINGS"] != nil { store.openSettings() }
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                NSLog("PaperLens quit test: waiting %@", UpdateChecker.state.waiting?.version ?? "nothing")
                if let w = store.settingsWindow.window { _ = captureWindow(w, to: dir.appendingPathComponent("quit-settings.png")) }
                if env["PAPERLENS_UI_DO"] == "restart" { UpdateChecker.restartIntoWaiting() } else { NSApp.terminate(nil) }
            }
            NSLog("PaperLens quit test: said %@", store.statusMessage ?? "nothing")
            return
        }
        if let claude = env["PAPERLENS_UI_FILM"] { filmTour(into: dir, claude: claude, store: store); return }
        if let claude = env["PAPERLENS_UI_CHAT"] { chatTour(into: dir, claude: claude, store: store); return }
        if let claude = env["PAPERLENS_UI_ASKCHOICE"] { askTour(into: dir, claude: claude, store: store); return }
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
                            web.evaluateJavaScript("JSON.stringify({memo: document.querySelectorAll('[data-pl-mk~=memo]').length, ask: document.querySelectorAll('[data-pl-mk~=ask]').length})") { v, _ in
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
                view.onSelection?(line, NSPoint(x: b.minX, y: b.midY), NSPoint(x: b.maxX, y: b.midY))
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
                        let counts = views.map { v in (0..<(v.document?.pageCount ?? 0)).reduce(0) { $0 + (v.document?.page(at: $1)?.annotations.filter { $0 is WordMark }.count ?? 0) } }
                        for (i, v) in views.enumerated() {
                            guard let d = v.document else { continue }
                            for n in 0..<d.pageCount {
                                guard let pg = d.page(at: n), pg.annotations.contains(where: { $0 is WordMark }) else { continue }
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
            store.reader.webView.evaluateJavaScript("JSON.stringify({memo: document.querySelectorAll('[data-pl-mk~=memo]').length, ask: document.querySelectorAll('[data-pl-mk~=ask]').length, src: document.querySelectorAll('.pl-ko .pl-s[data-src]').length})") { value, _ in
                NSLog("PLUI reader marks %@", String(describing: value ?? "nil"))
            }
            let probe = "(function(){var n=document.querySelector('[data-pl-mk]');if(!n)return 'none';var all=[...document.querySelectorAll('[data-pl-mk]')];return JSON.stringify(all.slice(0,4).map(function(n){var r=n.getBoundingClientRect();return {c:n.className,bg:getComputedStyle(n).backgroundColor,d:getComputedStyle(n).display,y:Math.round(r.top),h:Math.round(r.height),w:Math.round(r.width),t:n.textContent.slice(0,14)}}))+' active='+document.querySelectorAll('.pl-mk-on').length+' iw='+innerWidth+' adopted='+document.adoptedStyleSheets.length+' sheets='+document.styleSheets.length+' ih='+innerHeight})()"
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

    /// PAPERLENS_UI_IMAGES=1 (+ PAPERLENS_UI_PICK): a paper with missing figures, before and after they are downloaded
    /// at launch. If they were asked for today already, presses "다시 받기" in the text instead.
    private static func imagesTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        var lines: [String] = []
        func note(_ name: String) async {
            let js = """
            (function () { const m = [...document.querySelectorAll('.pl-img-missing')], i = [...document.querySelectorAll('.pl-img-btn img')];
              return m.length + ' missing "' + (m[0] ? m[0].textContent : '') + '", ' + i.filter(x => x.naturalWidth > 0).length + ' of ' + i.length + ' pictures drawn'; })()
            """
            let state = (try? await store.reader.webView.evaluateJavaScript(js)) as? String ?? "?"
            lines.append("\(name): \(state); on disk missing=\(store.selectedID.map { store.hasMissingImages($0) } ?? false) message=\(store.statusMessage ?? "-")")
            _ = captureWindow(window, to: dir.appendingPathComponent("images-\(name).png"))
        }
        func js(_ code: String) async { _ = try? await store.reader.webView.evaluateJavaScript(code + "; true") }
        Task { @MainActor in
            window.setContentSize(NSSize(width: 1300, height: 860))
            let pick = ProcessInfo.processInfo.environment["PAPERLENS_UI_PICK"] ?? ""
            store.selectedID = store.library.first { store.hasMissingImages($0.id) && $0.id.contains(pick) }?.id
            store.setMode(.translation)
            try? await Task.sleep(for: .seconds(2.5))
            await js("document.querySelector('.pl-img-missing')?.scrollIntoView({ block: 'center' })")
            try? await Task.sleep(for: .seconds(0.4))
            await note("before")
            if let id = store.selectedID, store.imageTasks[id] == nil { await js("document.querySelector('.pl-img-missing')?.click()") }
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(0.1))
                if let id = store.selectedID, store.imageTasks[id] != nil { break }
            }
            await note("coming")
            while let id = store.selectedID, store.imageTasks[id] != nil { try? await Task.sleep(for: .seconds(0.1)) }
            try? await Task.sleep(for: .seconds(1.5))
            await note("after")
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("images.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_FIGURES=1: the figure viewer by mouse, keys and trackpad (+ PAPERLENS_UI_PICK for the paper,
    /// PAPERLENS_UI_THEME; for web pages and layout PDFs PAPERLENS_UI_PICTURE=<nth>, PAPERLENS_UI_SIDE=0|1), on a clipboard of its own. Writes figures.txt, pictures of the windows, and
    /// with PAPERLENS_UI_DRAWINGS=<n> the drawings of the first n figures as the PNG a copy would give, and as PDF.
    private static func figuresTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        var lines: [String] = [] {
            didSet { try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("figures.txt"), atomically: true, encoding: .utf8) }
        }
        let board = NSPasteboard(name: NSPasteboard.Name("paperlens.test.\(getpid())"))
        FigureViewer.clipboard = board
        var viewer: FigureViewer { store.figures }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func state(_ v: FigureViewer) async -> String {
            let js = "(() => { const s = Viewer.state(); return `${s.at + 1}/${s.count} \"${s.title}\" ${Math.round(s.scale * 1000) / 10}% at ${Math.round(s.x)},${Math.round(s.y)} of ${Math.round(s.w)}x${Math.round(s.h)} fitted=${s.fitted} caption=${s.captionShown} ${s.caption.length} chars copy=\"${document.getElementById('copy').textContent}\" toast=\"${document.getElementById('toast').hidden ? '' : document.getElementById('toast').textContent}\"`; })()"
            return (try? await v.webView.evaluateJavaScript(js)) as? String ?? "?"
        }
        func note(_ what: String, _ v: FigureViewer? = nil) async {
            let v = v ?? viewer
            lines.append("\(what): open=\(v.isOpen) \(await state(v)) | windows=\(viewer.windows.count) tools=\(Int(v.toolsWidth)) front=\(NSApp.keyWindow?.title.prefix(40) ?? "-") focus=\(NSApp.keyWindow?.firstResponder.map { String(describing: type(of: $0)) } ?? "-")")
        }
        func shot(_ name: String, _ w: NSWindow? = nil) { _ = captureWindow(w ?? window, to: dir.appendingPathComponent("fig-\(name).png")) }
        // PAPERLENS_UI_QUIET=1: the window stays behind the apps in use, and events go to its views directly.
        let quiet = env["PAPERLENS_UI_QUIET"] == "1"
        var pressed: NSView?
        func send(_ e: NSEvent, to w: NSWindow) {
            guard quiet else { NSApp.postEvent(e, atStart: false); return }
            switch e.type {
            case .keyDown:
                if e.modifierFlags.contains(.command), w.performKeyEquivalent(with: e) || NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
                w.firstResponder?.keyDown(with: e)
            case .keyUp: w.firstResponder?.keyUp(with: e)
            case .leftMouseDown:
                pressed = w.contentView?.superview?.hitTest(e.locationInWindow)
                // A PDF view follows the mouse inside mouseDown until it finds the release waiting.
                if pressed.map({ String(describing: Swift.type(of: $0)).hasPrefix("PDF") }) == true,
                   let up = NSEvent.mouseEvent(with: .leftMouseUp, location: e.locationInWindow, modifierFlags: [], timestamp: e.timestamp + 0.05, windowNumber: w.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: e.clickCount, pressure: 0) { NSApp.postEvent(up, atStart: false) }
                pressed?.mouseDown(with: e)
            case .leftMouseDragged: pressed?.mouseDragged(with: e)
            case .leftMouseUp: pressed?.mouseUp(with: e)
            case .rightMouseDown: w.contentView?.superview?.hitTest(e.locationInWindow)?.rightMouseDown(with: e)
            case .rightMouseUp: w.contentView?.superview?.hitTest(e.locationInWindow)?.rightMouseUp(with: e)
            default: break
            }
        }
        func key(_ chars: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = [], in w: NSWindow? = nil) async {
            let w = w ?? window
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                            context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { send(e, to: w) }
            }
            await wait(0.45)
        }
        func mouse(_ steps: [(NSEvent.EventType, CGFloat, CGFloat)], clicks: Int = 1, in w: NSWindow? = nil) async {
            let w = w ?? window
            for (type, x, y) in steps {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: w.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) { send(e, to: w) }
                await wait(0.03)
            }
            await wait(0.4)
        }
        // Why a click may not arrive: another app in front, the person at the desk using the mouse, or a view on top.
        func condition(_ p: NSPoint, _ w: NSWindow) -> String {
            let hand = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
            let view = w.contentView?.superview?.hitTest(p).map { String(describing: type(of: $0)) } ?? "nothing"
            return String(format: "active=\(NSApp.isActive) key=\(w.isKeyWindow) on \(view), last real input %.1f s ago", hand)
        }
        func press(_ x: CGFloat, _ y: CGFloat, in w: NSWindow? = nil) async {
            lines.append("  press: " + condition(NSPoint(x: x, y: (w ?? window).frame.height - y), w ?? window))
            await mouse([(.leftMouseDown, x, y), (.leftMouseUp, x, y)], in: w)
        }
        func button(_ id: String, _ v: FigureViewer? = nil) async {
            let v = v ?? viewer
            let r = (try? await v.webView.evaluateJavaScript("(() => { const r = document.getElementById('\(id)').getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()")) as? [Double] ?? [0, 0]
            await press(r[0], r[1], in: v.webView.window)
        }
        // Trackpad events cannot be made with NSEvent: a scroll with CGEvent, a pinch with its raw fields.
        func scroll(_ dx: Int32, _ dy: Int32, _ x: CGFloat, _ y: CGFloat) {
            guard let c = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
            let p = window.convertPoint(toScreen: NSPoint(x: x, y: window.frame.height - y))
            c.location = CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.height ?? 0) - p.y)
            if let e = NSEvent(cgEvent: c) { viewer.webView.scrollWheel(with: e) }
        }
        func pinch(_ amount: Double) -> String {
            guard let c = CGEvent(source: nil), let type = CGEventType(rawValue: 29), let kind = CGEventField(rawValue: 110), let value = CGEventField(rawValue: 113) else { return "no event" }
            c.type = type
            c.setIntegerValueField(kind, value: 8)
            c.setDoubleValueField(value, value: amount)
            guard let e = NSEvent(cgEvent: c), e.type == .magnify else { return "not a magnify event" }
            viewer.webView.magnify(with: e)
            return "magnification \(e.magnification)"
        }
        Task { @MainActor in
            store.settings.theme = env["PAPERLENS_UI_THEME"] ?? "light"
            store.applyTheme()
            window.setContentSize(NSSize(width: 1300, height: 860))
            let pick = env["PAPERLENS_UI_PICK"] ?? ""
            store.selectedID = store.library.first { $0.id.contains(pick) && (store.document(for: $0.id)?.paper.figures.isEmpty == false || store.isWeb($0.id) || store.layoutModel(for: $0.id) != nil) }?.id
            let id = store.selectedID ?? "", isWeb = store.isWeb(id), isLayout = store.layoutModel(for: id) != nil
            store.setMode(env["PAPERLENS_UI_MODE"].flatMap(ReaderMode.init(rawValue:)) ?? (isLayout ? .layoutPDF : .translation))
            await wait(isWeb ? 9 : isLayout ? 5 : 2.5)
            // Keys and clicks only reach a window in front.
            for _ in 0..<40 where !quiet && !(NSApp.isActive && window.isKeyWindow) {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                await wait(0.5)
            }
            lines.append("in front: \(NSApp.isActive && window.isKeyWindow)")
            let reader = store.reader.webView
            // Web pages and layout PDFs: which picture to click, and in compare mode on which side.
            let nth = Int(env["PAPERLENS_UI_PICTURE"] ?? "") ?? 0, side = Int(env["PAPERLENS_UI_SIDE"] ?? "") ?? 0
            func all<T: NSView>(_ type: T.Type, in v: NSView?) -> [T] { (v as? T).map { [$0] } ?? (v?.subviews ?? []).flatMap { all(type, in: $0) } }
            @MainActor func spot() async -> NSPoint {
                if isWeb {
                    let pages = all(PageWebView.self, in: window.contentView)
                    guard pages.indices.contains(side) else { lines.append("no page"); return .zero }
                    let js = """
                    (() => { const big = [...document.querySelectorAll('img, svg')].filter(e => { const r = e.getBoundingClientRect(); return r.width >= 120 && r.height >= 60 && !e.closest('a, nav, footer, button') && (e.tagName === 'IMG' || e.closest('figure')); });
                      const e = big[\(nth)]; if (!e) return [0, 0]; e.scrollIntoView({ block: 'center', behavior: 'instant' }); const r = e.getBoundingClientRect(); return [r.left + r.width * 0.5, r.top + r.height * 0.4]; })()
                    """
                    let r = (try? await pages[side].evaluateJavaScript(js)) as? [Double] ?? [0, 0]
                    await wait(0.6)
                    return pages[side].convert(NSPoint(x: r[0], y: r[1]), to: nil)
                }
                let views = all(SentencePDFView.self, in: window.contentView)
                guard views.indices.contains(side), let url = store.selectedPDFURL, let pdf = PDFDocument(url: url), let model = store.layoutModel(for: id) else { lines.append("no pdf"); return .zero }
                let found = LayoutFigures.find(in: model, pdf: pdf)
                guard found.indices.contains(nth), let page = views[side].document?.page(at: found[nth].page) else { return .zero }
                views[side].go(to: found[nth].rect.insetBy(dx: 0, dy: -60), on: page)
                await wait(0.6)
                return views[side].convert(views[side].convert(CGPoint(x: found[nth].rect.midX, y: found[nth].rect.midY), from: page), to: nil)
            }
            @MainActor func openFirst(_ n: Int = 0) async {
                if !isWeb, !isLayout { _ = try? await reader.evaluateJavaScript("(() => { const b = document.querySelectorAll('.pl-img-btn')[\(n)]; b.scrollIntoView({ block: 'center' }); })(); true") }
                await wait(0.5)
                let r = (try? await reader.evaluateJavaScript("(() => { const r = document.querySelectorAll('.pl-img-btn')[\(n)].getBoundingClientRect(); return [r.left + r.width / 2, r.top + r.height / 2]; })()")) as? [Double] ?? [0, 0]
                let p = isWeb || isLayout ? await spot() : reader.convert(NSPoint(x: r[0], y: r[1]), to: nil)
                if isWeb || isLayout { shot("0-page") }
                lines.append("  press: " + condition(p, window))
                let from = Date()
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { send(e, to: window) }
                }
                for _ in 0..<300 {
                    await wait(0.01)
                    if viewer.isOpen, (try? await viewer.webView.evaluateJavaScript("!!window.Viewer && Viewer.state().w > 0")) as? Bool == true { break }
                }
                lines.append(String(format: "picture on screen %.0f ms after the click", Date().timeIntervalSince(from) * 1000))
                await wait(0.5)
            }
            // The bar's buttons must stay clickable when the window changes its width under an open picture.
            window.setContentSize(NSSize(width: 1490, height: 860)); await openFirst(); window.setContentSize(NSSize(width: 1300, height: 860)); await button("in")
            await note("zoom in after a narrower window"); await key("\u{1b}", 53)
            await openFirst(); await note("click on the first picture"); shot("1-open")
            await key("\u{F703}", 124); await note("right"); shot("2-next")
            await key("\u{F703}", 124); await key("\u{F702}", 123); await key("\u{F702}", 123); await note("right, left, left")
            await key("=", 24, .command); await key("=", 24, .command); await key("=", 24, .command); await note("cmd + three times"); shot("3-zoomed")
            lines.append("reader font size after cmd +: \(store.settings.fontSize)")
            await mouse([(.leftMouseDown, 650, 400), (.leftMouseDragged, 700, 430), (.leftMouseDragged, 800, 500), (.leftMouseUp, 800, 500)]); await note("dragged by 150,100")
            scroll(-40, -60, 650, 400); await wait(0.4); await note("two fingers")
            await key("0", 29, .command); await note("cmd 0")
            await mouse([(.leftMouseDown, 500, 400), (.leftMouseUp, 500, 400)]); await mouse([(.leftMouseDown, 500, 400), (.leftMouseUp, 500, 400)], clicks: 2); await note("double click")
            await mouse([(.leftMouseDown, 500, 400), (.leftMouseUp, 500, 400)]); await mouse([(.leftMouseDown, 500, 400), (.leftMouseUp, 500, 400)], clicks: 2); await note("double click again")
            lines.append("pinch: " + pinch(0.5)); await wait(0.4); await note("pinched")
            await key("0", 29, .command)
            scroll(-90, 0, 650, 400); await wait(0.5); await note("swiped")
            await key("c", 8, .command); await wait(2.5); await note("cmd C")
            @MainActor func pasted() -> String {
                guard let png = board.data(forType: .png), let rep = NSBitmapImageRep(data: png) else { return "nothing" }
                return "png \(rep.pixelsWide)x\(rep.pixelsHigh) \(png.count / 1024) KB size \(rep.size), tiff \((board.data(forType: .tiff)?.count ?? 0) / 1024) KB"
            }
            lines.append("clipboard: " + pasted())
            board.clearContents(); await button("copy"); await wait(2.5); lines.append("clipboard by button: " + pasted())
            await button("in"); await note("zoom in button"); await button("fit"); await note("fit button"); await button("pct"); await note("percent button"); await button("fit")
            _ = try? await viewer.webView.evaluateJavaScript("document.querySelector('#cap button')?.click(); true"); await wait(0.3); await note("original caption"); shot("4-original")
            _ = try? await viewer.webView.evaluateJavaScript("document.querySelector('#cap button')?.click(); true")
            // A menu keeps its own event loop: look at it and dismiss it from a timer.
            let timer = Timer(timeInterval: 1.2, repeats: false) { _ in
                MainActor.assumeIsolated {
                    lines.append("menu: " + (viewer.shownMenu?.items.map { $0.isSeparatorItem ? "-" : $0.title }.joined(separator: " | ") ?? "none"))
                    if let i = viewer.shownMenu?.items.firstIndex(where: { $0.title == "설명 복사" }) { viewer.shownMenu?.performActionForItem(at: i) }
                    viewer.shownMenu?.cancelTracking()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            await mouse([(.rightMouseDown, 650, 300), (.rightMouseUp, 650, 300)]); await wait(1.4)
            lines.append("caption copied: " + (board.string(forType: .string)?.prefix(160) ?? "nothing"))
            await key("s", 1, .command); await wait(1); lines.append("cmd S: sheet=\(window.attachedSheet.map { String(describing: type(of: $0)) } ?? "none")")
            if let panel = window.attachedSheet as? NSSavePanel {
                lines.append("save panel: \(panel.nameFieldStringValue) types \(panel.allowedContentTypes.map(\.identifier))")
                _ = captureWindow(panel, to: dir.appendingPathComponent("fig-save.png"))
                window.endSheet(panel, returnCode: .cancel)
            }
            await wait(0.6)
            await key("\u{1b}", 53); await note("esc"); shot("5-closed")
            await openFirst(); await key("w", 13, .command); await note("cmd W"); lines.append("window still open: \(window.isVisible)")
            await openFirst()
            await press(60, 700); await note("click beside the picture")
            await key("f", 3, .command); await wait(0.5); lines.append("cmd F in the text: find bar=\(store.findVisible)"); store.closeFind(); await wait(0.3)
            await openFirst(); await key("f", 3, .command); await wait(0.5); await note("cmd F"); lines.append("find bar: \(store.findVisible)"); store.closeFind()
            await openFirst(1); await button("detach"); await wait(1)
            if let w = viewer.windows.first {
                await note("detached", w.viewer); lines.append("window \(w.window.frame.size) level=\(w.window.level.rawValue) active=\(NSApp.isActive) title=\(w.window.title)")
                shot("6-window", w.window)
                await key("\u{F703}", 124, in: w.window); await note("right in the window", w.viewer)
                await button("in", w.viewer); await note("zoom in the window", w.viewer); shot("7-window", w.window)
                w.window.setContentSize(NSSize(width: 520, height: 420)); await wait(0.5); await button("fit", w.viewer); shot("8-window-small", w.window)
                window.makeKeyAndOrderFront(nil); await wait(0.3)
                await openFirst(0); await button("detach"); await wait(0.8); await note("a second window", viewer.windows.last?.viewer)
                if let second = viewer.windows.last { await key("w", 13, .command, in: second.window) }
                lines.append("after cmd W in the second: \(viewer.windows.count) window(s)")
                w.window.makeKeyAndOrderFront(nil); await wait(0.3); await key("\u{1b}", 53, in: w.window); lines.append("after esc in the first: \(viewer.windows.count) window(s)")
            }
            if isWeb {
                // The page's own menu, with the picture under the pointer.
                let p = await spot()
                let seen = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                    nonisolated(unsafe) let menu = n.object as? NSMenu
                    // The view adds its item just after this notification.
                    let look = Timer(timeInterval: 0.2, repeats: false) { _ in
                        MainActor.assumeIsolated {
                            lines.append("menu of the page: " + (menu?.items.map { $0.isSeparatorItem ? "-" : $0.title }.joined(separator: " | ") ?? "none"))
                            menu?.cancelTracking()
                            if menu?.items.first?.title == "그림 크게 보기" { menu?.performActionForItem(at: 0) }
                        }
                    }
                    RunLoop.main.add(look, forMode: .common)
                }
                await mouse([(.rightMouseDown, p.x, window.frame.height - p.y), (.rightMouseUp, p.x, window.frame.height - p.y)]); await wait(1.5)
                NotificationCenter.default.removeObserver(seen)
                await note("by the page's menu"); await key("\u{1b}", 53)
            }
            window.setContentSize(NSSize(width: 940, height: 560)); await wait(0.4)
            await openFirst(); shot("9-small"); await key("\u{1b}", 53)
            // What a copy of the drawings gives.
            if let id = store.selectedID, let entry = store.entry(id), let doc = store.document(for: id), let page = store.readerDirectory {
                let folder = store.directory(for: entry)
                let source = FigureSource(id: id, document: doc.figuresOnly(in: folder), directory: folder, reader: page, root: store.rootDirectory)
                for f in source.document.paper.figures.prefix(Int(env["PAPERLENS_UI_DRAWINGS"] ?? "") ?? 0) {
                    for path in f.images.prefix(2) where path.hasSuffix(".svg") {
                        let from = Date(), p = FigurePick(figure: f.id, path: path), name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                        do {
                            for ending in ["png", "pdf"] { try await FigureViewer.write(source, p, to: dir.appendingPathComponent("copy-\(name).\(ending)")) }
                            lines.append(String(format: "%@: \"%@\" png and pdf in %.0f ms", path, source.name(p), Date().timeIntervalSince(from) * 1000))
                        } catch { lines.append("\(path): \(error.localizedDescription)") }
                    }
                }
            }
            exit(0)
        }
    }

    /// PAPERLENS_UI_BOOKMARK=1: the line "여기까지 읽음" by mouse and keys (+ PAPERLENS_UI_PICK, _THEME, _MODE, _WIDTH), with the
    /// window behind the apps in use. Writes bookmark.txt and pictures of the window.
    private static func bookmarkTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        var lines: [String] = [] {
            didSet { try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("bookmark.txt"), atomically: true, encoding: .utf8) }
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        @MainActor func shot(_ name: String) async {
            _ = captureWindow(window, to: dir.appendingPathComponent("bm-\(name).png"))
            // Pages behind other windows are not always painted: their own pictures, too.
            guard store.readerMode != .layoutPDF, let id = store.selectedID else { return }
            for (i, w) in (store.isWeb(id) ? all(PageWebView.self, in: window.contentView) as [WKWebView] : [store.reader.webView]).enumerated() {
                // The first picture makes WebKit draw a frame, which is when a page hears that its layout changed.
                _ = try? await w.takeSnapshot(configuration: nil); await wait(0.25)
                if let image = try? await w.takeSnapshot(configuration: nil) { write(image, to: dir.appendingPathComponent("page-\(name)-\(i).png")) }
            }
        }
        func all<T: NSView>(_ type: T.Type, in v: NSView?) -> [T] { (v as? T).map { [$0] } ?? (v?.subviews ?? []).flatMap { all(type, in: $0) } }
        func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        @MainActor func command(_ flags: NSEvent.ModifierFlags = []) async {
            // As the keyboard makes it: AppKit works out the characters itself.
            let source = CGEvent(keyboardEventSource: nil, virtualKey: 2, keyDown: true)
            source?.flags = flags.contains(.shift) ? [.maskCommand, .maskShift] : .maskCommand
            if let e = source.flatMap({ NSEvent(cgEvent: $0) }) {
                NSApp.mainMenu?.items.compactMap(\.submenu).forEach { $0.delegate?.menuNeedsUpdate?($0) }
                lines.append("  key taken: \(NSApp.mainMenu?.performKeyEquivalent(with: e) == true)")
            }
            await wait(0.6)
        }
        Task { @MainActor in
            store.settings.theme = env["PAPERLENS_UI_THEME"] ?? "light"
            store.settings.setupDone = true; store.showSetup = false
            store.applyTheme()
            window.setContentSize(NSSize(width: env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1300, height: 860))
            store.selectedID = store.library.first { $0.id.contains(env["PAPERLENS_UI_PICK"] ?? "") }?.id
            let id = store.selectedID ?? "", isWeb = store.isWeb(id)
            var isLayout: Bool { store.readerMode == .layoutPDF }
            if let mode = env["PAPERLENS_UI_MODE"].flatMap(ReaderMode.init(rawValue:)) { store.setMode(mode) }
            @MainActor func page() -> WKWebView? { isWeb ? all(PageWebView.self, in: window.contentView).first : store.reader.webView }
            @MainActor func note(_ what: String) async {
                let b = store.bookmarks[id]
                var seen = "-"
                if isLayout, let v = all(SentencePDFView.self, in: window.contentView).first, let doc = v.document {
                    let own = (0..<doc.pageCount).map { i in (i, doc.page(at: i)?.annotations.filter { $0 is ReadingLine }.count ?? 0) }.filter { $0.1 > 0 }
                    seen = "lines \(own) veils \((0..<doc.pageCount).filter { doc.page(at: $0)?.annotations.contains { $0 is ReadVeil } == true }.count) at page \(v.currentPage.map { doc.index(for: $0) } ?? -1)"
                } else {
                    let js = "(() => { const l = document.querySelector('.pl-line, #paperlens-line'), g = document.querySelector('.pl-ghost, #paperlens-ghost'), r = l && l.getBoundingClientRect(); return `line ${l ? l.innerText.replace(/\\s+/g, ' ') + ' y=' + Math.round(r.top) + ' x=' + Math.round(r.left) + '+' + Math.round(r.width) : 'none'} ghost=${!!g && getComputedStyle(g).display !== 'none'} read=${document.querySelectorAll('.pl-read, [data-pl-read]').length} at ${[...new Set([...document.querySelectorAll('.pl-read, [data-pl-read]')].map(e => getComputedStyle(e).opacity))].join('/')} scroll=${Math.round(scrollY)} overflow=${document.documentElement.scrollWidth - innerWidth}`; })()"
                    seen = (try? await page()?.evaluateJavaScript(js)) as? String ?? "?"
                }
                lines.append("\(what): \(b.map { "\($0.anchor.paragraphID) \($0.percent)% \"\($0.section ?? "-")\" \($0.when())" } ?? "no bookmark") | \(seen)")
            }
            /// The space under the nth of the paragraphs that have one, in the window.
            @MainActor func space(_ n: Int, scroll: Bool = true) async -> (NSPoint, NSView)? {
                if isLayout {
                    guard let model = store.layoutModel(for: id), let v = all(SentencePDFView.self, in: window.contentView).first else { return nil }
                    let ends = LayoutEnds(model, title: "").ends
                    guard ends.indices.contains(n), let p = v.document?.page(at: ends[n].page) else { return nil }
                    if scroll { v.go(to: CGRect(x: ends[n].left, y: ends[n].y - 100, width: 10, height: 250), on: p); await wait(0.6) }
                    return (v.convert(v.convert(CGPoint(x: (ends[n].left + ends[n].right) / 2, y: ends[n].y), from: p), to: nil), v)
                }
                guard let w = page() else { return nil }
                let js = """
                (() => { const all = [...document.querySelectorAll('.pl-k-p[data-pid], p[data-pl-id]')].filter(e => e.nextElementSibling && e.getBoundingClientRect().height > 40), e = all[Math.min(\(n), all.length - 1)];
                  if (!e) return null; if (\(scroll)) window.scrollTo({ top: scrollY + e.getBoundingClientRect().bottom - innerHeight * 0.5, behavior: 'instant' });
                  const r = e.getBoundingClientRect(), q = e.nextElementSibling.getBoundingClientRect(); return [r.left + Math.min(200, r.width / 2), r.bottom + Math.min(12, (q.top - r.bottom) / 2)]; })()
                """
                guard let r = (try? await w.evaluateJavaScript(js)) as? [Double] else { return nil }
                await wait(0.4)
                return (w.convert(NSPoint(x: r[0], y: r[1]), to: nil), w)
            }
            @MainActor func move(_ at: (NSPoint, NSView)) async {
                if let w = at.1 as? WKWebView {
                    // A page in a window behind others gets no pointer: the same event by script.
                    let p = w.convert(at.0, from: nil)
                    _ = try? await w.evaluateJavaScript("(() => { const x = \(p.x), y = \(p.y); document.elementFromPoint(x, y).dispatchEvent(new MouseEvent('mousemove', { bubbles: true, clientX: x, clientY: y })); return true; })()")
                } else if let e = event(.mouseMoved, at.0) { at.1.mouseMoved(with: e) }
                await wait(0.5)
            }
            @MainActor func click(_ at: (NSPoint, NSView)) async {
                if at.1 is SentencePDFView, let up = event(.leftMouseUp, at.0) { NSApp.postEvent(up, atStart: false) }
                if let e = event(.leftMouseDown, at.0) { at.1.mouseDown(with: e) }
                if !(at.1 is SentencePDFView), let e = event(.leftMouseUp, at.0) { at.1.mouseUp(with: e) }
                await wait(0.8)
            }
            /// Until the page is there. Behind other windows WebKit draws no frames: what waits for one goes at once.
            @MainActor func ready() async {
                guard !isLayout else { await wait(2); return }
                for _ in 0..<60 {
                    await wait(0.2)
                    let pages: [WKWebView] = isWeb ? all(PageWebView.self, in: window.contentView) : [store.reader.webView]
                    var up = !pages.isEmpty
                    for w in pages {
                        let js = """
                        (() => { if (!window.__still) { window.__still = true; const to = window.scrollTo.bind(window); window.scrollTo = (a, b) => typeof a === 'object' ? to({ ...a, behavior: 'instant' }) : to(a, b); window.requestAnimationFrame = f => setTimeout(f, 0);
                          const sheet = new CSSStyleSheet(); sheet.replaceSync('.pl-line { animation: none !important; }'); document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; }
                          return document.querySelectorAll('[data-pl-id], .pl-row[data-pid]').length > 5; })()
                        """
                        let there = (try? await w.evaluateJavaScript(js)) as? Bool
                        if there != true { up = false }
                    }
                    if up { break }
                }
                await wait(isWeb ? 1.2 : 0.8)
            }
            // A PDF may be written anew after it is opened.
            if isLayout { await wait(0.5); for _ in 0..<40 where store.renderingIDs.contains(id) { await wait(0.25) }; await wait(1.3) }
            await ready(); await note("opened"); await shot("0-open")
            let nth = Int(env["PAPERLENS_UI_PICTURE"] ?? "") ?? 9
            guard let a = await space(nth) else { lines.append("no space"); exit(0) }
            await move(a); await note("pointer between paragraphs"); await shot("1-hover")
            await click(a); await note("clicked there"); await shot("2-line")
            if let b = await space(nth + 6) { await move(b); await click(b); await note("clicked further down"); await shot("3-moved") }
            await command(); await note("cmd D"); await shot("4-key")
            if !isLayout { _ = try? await page()?.evaluateJavaScript("window.scrollBy({ top: 900, behavior: 'instant' }); true"); await wait(0.3) }
            await command(); await note("cmd D further down")
            if store.bookmarks[id] == nil { await command(); await note("cmd D once more") }
            // Away and back: the paper opens at the line.
            let other = store.library.first { $0.id != id && !store.isWeb($0.id) }?.id
            store.selectedID = other; await wait(1.2); await shot("5-other")
            store.selectedID = id; await ready(); await note("opened again"); await shot("6-back")
            if !isLayout {
                store.setMode(.compare); await ready(); await note("compare"); await shot("7-compare")
                if isWeb {
                    for (i, w) in all(PageWebView.self, in: window.contentView).enumerated() {
                        let v = (try? await w.evaluateJavaScript("(() => { const l = document.getElementById('paperlens-line'); return `pane line y=${l ? Math.round(l.getBoundingClientRect().top) : 'none'} scroll=${Math.round(scrollY)}`; })()")) as? String ?? "?"
                        lines.append("  \(i): \(v)")
                    }
                    store.setMode(.original); await wait(1.5); await note("original page"); await shot("8-original")
                }
                store.setMode(.translation); await wait(1)
            }
            _ = try? await page()?.evaluateJavaScript("window.scrollTo(0, 0); true"); await wait(0.5)
            await command(.shift); await wait(1); await note("back to the line")
            // A click on the line takes it away.
            if isLayout, let b = store.bookmarks[id], let model = store.layoutModel(for: id), let v = all(SentencePDFView.self, in: window.contentView).first,
               let e = LayoutEnds(model, title: "").end(of: b.anchor.paragraphID), let p = v.document?.page(at: e.page) {
                await click((v.convert(v.convert(CGPoint(x: e.left + 20, y: e.y), from: p), to: nil), v))
            } else if let w = page(), let r = (try? await w.evaluateJavaScript("(() => { const r = document.querySelector('.pl-line, #paperlens-line').getBoundingClientRect(); return [r.left + 60, r.top + 11]; })()")) as? [Double] {
                await click((w.convert(NSPoint(x: r[0], y: r[1]), to: nil), w))
            }
            await note("clicked the line"); await shot("9-gone")
            lines.append("notes.json: \(store.entry(id).flatMap { try? String(contentsOf: store.directory(for: $0).appendingPathComponent("notes.json"), encoding: .utf8) }?.prefix(300) ?? "no file")")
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
            let window = store.settingsWindow.window ?? window
            // Nothing of an app that stays out of sight is on the screen to be copied: let the window draw itself.
            if !captureWindow(window, to: dir.appendingPathComponent("acc-\(name).png")), let v = window.contentView?.superview, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("acc-\(name).png"))
            }
            note(name)
        }
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        Task { @MainActor in
            for (name, on) in [("in-claude", false), ("in-codex", true), ("in-agy", false), ("go-claude", false), ("go-codex", false), ("fail-codex", false)] { set(name, on) }
            // Never in front of what the person is doing.
            NSApp.setActivationPolicy(.prohibited)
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
            store.settingsWindow.close(); await wait(1)
            store.openAccounts(signIn: .claude)
            await wait(1.5); note("signing in from the status line"); set("go-claude", true); await wait(2); shot("done")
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
            store.settingsWindow.close(); await wait(1)
            store.showSetup = true; await wait(2); shot("setup"); store.showSetup = false; await wait(1)
            store.openSettings(.agent); await wait(2); shot("settings")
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
                    guard let page = doc.page(at: n), let a = page.annotations.first(where: { $0 is WordMark }) else { continue }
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
                    if xy.count == 2 { await press(xy[0], xy[1]); await shot("click-\(Int(xy[0]))-\(Int(xy[1]))"); await wait(1.5); await active(store.reader.webView, ".pl-mk-on, .pl-found") }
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
                if pick == "pdf" { pdfPlace() } else { await active(pick == "web" ? webViews().first : store.reader.webView, ".pl-mk-on, .pl-found") }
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

    /// PAPERLENS_UI_MARKS=1 (+ PAPERLENS_UI_PICK, PAPERLENS_UI_THEME, PAPERLENS_UI_WIDTH): side by side, drags over some words
    /// on the left and on the right, makes a memo and a question of them, and writes down which words are coloured.
    /// The events go straight to the views, so the window can stay behind others. A page then only takes the first
    /// press or drag: PAPERLENS_UI_DO=left | right | click (on a memo that is there already) does one of them;
    /// overlap adds a question on some of the memo's words and clicks on them; follow adds what it selects to a
    /// conversation, sends that (settings: a stand-in claude), and opens it again from the coloured words.
    private static func marksTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) { _ = captureWindow(window, to: dir.appendingPathComponent("marks-\(name).png")) }
        func all<T: NSView>(_ type: T.Type, in v: NSView?) -> [T] { (v as? T).map { [$0] } ?? (v?.subviews ?? []).flatMap { all(type, in: $0) } }
        func event(_ type: NSEvent.EventType, _ p: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        Task { @MainActor in
            store.settings.theme = env["PAPERLENS_UI_THEME"] ?? "light"
            store.settings.setupDone = true; store.showSetup = false
            store.applyTheme()
            window.setContentSize(NSSize(width: env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1300, height: 860))
            store.sidebarVisible = false
            store.setReaderFont(env["PAPERLENS_UI_FONT"] ?? "serif")
            // Drawn although the window is behind others.
            func draw(_ w: WKWebView) { if w.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) { w.setValue(false, forKey: "windowOcclusionDetectionEnabled") } }
            draw(store.reader.webView)
            store.selectedID = store.library.first { $0.id.contains(env["PAPERLENS_UI_PICK"] ?? "") }?.id
            let id = store.selectedID ?? "", isWeb = store.isWeb(id), isPDF = store.hasLayout(id)
            store.setMode(isPDF ? .layoutPDF : env["PAPERLENS_UI_MODE"] == "translation" ? .translation : .compare)
            if isWeb { await wait(1); all(PageWebView.self, in: window.contentView).forEach(draw) }
            await wait(isWeb ? 13 : 4)
            if isPDF { for _ in 0..<40 where store.layoutIndex(for: id)?.knowsWords != true { await wait(0.5) }; await wait(1) }
            shot("0-open")
            @MainActor func pages() -> [WKWebView] { isWeb ? all(PageWebView.self, in: window.contentView) : [store.reader.webView] }
            /// What is coloured on the two sides.
            @MainActor func note(_ what: String) async {
                var seen: [String] = []
                if isPDF {
                    for v in all(SentencePDFView.self, in: window.contentView) {
                        guard let doc = v.document else { continue }
                        seen.append((0..<doc.pageCount).flatMap { n in (doc.page(at: n)?.annotations.compactMap { $0 as? WordMark } ?? []).map { "p\(n + 1) \($0.look) \(Int($0.words.minX))-\(Int($0.words.maxX)),\(Int($0.words.minY))" } }.joined(separator: " | "))
                    }
                } else {
                    let js = "JSON.stringify([...document.querySelectorAll('[data-pl-mk],.pl-far')].slice(0,12).map(n=>(n.dataset.plMk||'line')+(n.matches('.pl-mk-on,.pl-far-on')?'*':'')+(n.closest('.pl-src')?' src':'')+' '+n.textContent.slice(0,60)))"
                    for w in pages() { seen.append((try? await w.evaluateJavaScript(js)) as? String ?? "?") }
                }
                lines.append("\(what): memos \(store.panel.notes.memos.count)\n   left  \(seen.first ?? "-")\n   right \(seen.dropFirst().first ?? "-")")
            }
            /// Presses at one point, drags to the other, and takes the item of the menu.
            @MainActor func drag(_ a: NSPoint, _ b: NSPoint, on v: NSView, take: String) async {
                if let pdf = v as? SentencePDFView {
                    // It follows the mouse inside mouseDown: what comes next has to be waiting.
                    let steps = (1...8).map { NSPoint(x: a.x + (b.x - a.x) * CGFloat($0) / 8, y: a.y + (b.y - a.y) * CGFloat($0) / 8) }
                    for p in steps { event(.leftMouseDragged, p).map { NSApp.postEvent($0, atStart: false) } }
                    event(.leftMouseUp, b).map { NSApp.postEvent($0, atStart: false) }
                    event(.leftMouseDown, a).map { pdf.mouseDown(with: $0) }
                    await wait(0.6)
                    lines.append("  PDF selected: \((pdf.currentSelection?.string ?? "-").replacingOccurrences(of: "\n", with: " / ").prefix(160))")
                    shot("\(take)-menu")
                    if env["PAPERLENS_UI_DO"] == "overlap" {   // the pencil lines go along with another zoom
                        pdf.scaleFactor *= 1.5; await wait(0.6); shot("\(take)-zoomed")
                        pdf.autoScales = true; await wait(0.6); shot("\(take)-back")
                    }
                    guard let bar = pdf.subviews.compactMap({ $0 as? SelectionBar }).first else { lines.append("  no menu"); return }
                    all(NSButton.self, in: bar).first { $0.identifier?.rawValue == take }?.performClick(nil)
                } else {
                    window.makeFirstResponder(v); await wait(0.2)
                    event(.leftMouseDown, a).map { v.mouseDown(with: $0) }
                    for i in 1...8 { event(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * CGFloat(i) / 8, y: a.y + (b.y - a.y) * CGFloat(i) / 8)).map { v.mouseDragged(with: $0) }; await wait(0.03) }
                    event(.leftMouseUp, b).map { v.mouseUp(with: $0) }
                    await wait(0.6)
                    shot("\(take)-menu")
                    let js = "(()=>{const t=getSelection().toString(), m=document.querySelector('.pl-menu,#paperlens-menu'); if(!m||getComputedStyle(m).display==='none')return t+' | no menu'; m.querySelector('.pl-menu-\(take),[data-a=\(take)]').click(); return t})()"
                    lines.append("  selected: \((try? await (v as? WKWebView)?.evaluateJavaScript(js)) as? String ?? "?")")
                }
                await wait(0.8)
            }
            /// Two points around words of the nth good paragraph, in the window.
            @MainActor func words(_ n: Int, right: Bool) async -> (NSPoint, NSPoint, NSView)? {
                if isPDF {
                    let views = all(SentencePDFView.self, in: window.contentView)
                    guard let index = store.layoutIndex(for: id), views.count == 2 else { return nil }
                    let v = views[right ? 1 : 0]
                    let targets = index.targets.filter { $0.rects.count >= 2 && ($0.lines?.first?.text.count ?? 0) > 12 }
                    guard targets.count > n else { return nil }
                    let t = targets[n], rects = right ? index.sources.first { $0.id == t.src.first }?.rects ?? [] : t.rects
                    guard rects.count >= 2, let p = v.document?.page(at: rects[0].page) else { return nil }
                    v.go(to: rects[0].rect.insetBy(dx: 0, dy: -120), on: p); await wait(0.6)
                    let one = rects[0].rect, two = rects[1].rect
                    func at(_ q: CGPoint) -> NSPoint { v.convert(v.convert(q, from: p), to: nil) }
                    return (at(CGPoint(x: one.minX + one.width * 0.4, y: one.midY)), at(CGPoint(x: two.minX + two.width * 0.5, y: two.midY)), v)
                }
                let ws = pages()
                guard let w = isWeb ? ws.dropFirst(right ? 1 : 0).first : ws.first else { return nil }
                let js = """
                (()=>{ const cells=\(isWeb ? "[...document.querySelectorAll('p[data-pl-id]')]" : "[...document.querySelectorAll('.pl-k-p .\(right ? "pl-src" : "pl-ko") .pl-text')]").filter(e=>e.textContent.length>180&&e.getBoundingClientRect().height>40);
                  const e=cells[Math.min(\(n),cells.length-1)]; if(!e)return null; window.scrollTo({top:scrollY+e.getBoundingClientRect().top-260,behavior:'instant'});
                  const w=document.createTreeWalker(e,4),texts=[];while(w.nextNode())if(w.currentNode.data.trim().length>30&&!w.currentNode.parentElement.closest('.pl-math,a'))texts.push(w.currentNode);
                  const t=texts[0],spot=(i,end)=>{const r=document.createRange();r.setStart(t,i);r.setEnd(t,i+1);const b=r.getBoundingClientRect();return [end?b.right-1:b.left+1,b.top+b.height/2]};
                  return [...spot(6,false),...spot(24,true)] })()
                """
                guard let r = (try? await w.evaluateJavaScript(js)) as? [Double] else { return nil }
                await wait(0.5)
                return (w.convert(NSPoint(x: r[0], y: r[1]), to: nil), w.convert(NSPoint(x: r[2], y: r[3]), to: nil), w)
            }
            store.panelVisible = false
            let only = env["PAPERLENS_UI_DO"]
            let markSpot = "(()=>{const e=document.querySelector('[data-pl-mk=\"memo ask\"]')||document.querySelector('[data-pl-mk]');if(!e)return null;window.scrollTo({top:scrollY+e.getBoundingClientRect().top-260,behavior:'instant'});const r=e.getClientRects()[0];return [r.left+r.width/2,r.top+r.height/2]})()"
            await note("opened")
            if only == "click", let w = pages().first {
                guard let r = (try? await w.evaluateJavaScript(markSpot)) as? [Double] else { lines.append("no marks"); finish(); return }
                await wait(0.4)
                let p = w.convert(NSPoint(x: r[0], y: r[1]), to: nil)
                event(.leftMouseDown, p).map { w.mouseDown(with: $0) }; event(.leftMouseUp, p).map { w.mouseUp(with: $0) }
                await wait(1)
                lines.append("clicked the words: panel \(store.panelVisible), memo \(store.panel.notes.memos.first { $0.id == store.panel.activeMemoID }?.text ?? "none")")
                let now = (try? await w.evaluateJavaScript("Math.round(document.querySelector('[data-pl-mk]').getBoundingClientRect().top)")) as? Int
                lines.append("the words were 260 below the top, now \(now ?? -1)")
                shot("clicked")
                // A web page behind other windows is not in the picture of the window.
                if isWeb { for (i, page) in pages().enumerated() { if let image = try? await page.takeSnapshot(configuration: nil) { write(image, to: dir.appendingPathComponent("marks-clicked-\(i).png")) } } }
                finish(); return
            }
            if only == "follow" {
                store.showSetup = false
                let good = (store.document(for: id)?.paper.translatableParagraphs() ?? []).filter { $0.sentences.count > 2 }
                guard let doc = store.document(for: id), good.count > 6 else { lines.append("too short"); finish(); return }
                func place(_ n: Int, _ s: Int) -> NoteAnchor? {
                    let p = good[n], s = p.sentences[s]
                    return NoteAnchor(paper: doc.paper, paragraphID: p.id, sentenceIDs: [s.id], quote: PaperText.plain(s.text, inlineMath: doc.paper.inlineMath))
                }
                var c = Conversation(anchor: place(0, 1))
                let answer = Array(repeating: "문장 안의 단어 자리를 말합니다. 단어마다 앞뒤의 다른 단어를 보고 값을 정한다는 뜻입니다.", count: 9).joined(separator: "\n\n")
                c.messages = [ChatMessage(role: .user, text: "이게 무슨 뜻이야?", agent: "claude"), ChatMessage(role: .assistant, text: answer, agent: "claude", model: "Opus 5.6", effort: "high")]
                c.sessionAgent = "claude"; c.sessionID = "S1"
                store.changeNotes(id) { $0.conversations = [c] }
                lines.append("panel closed: follow \(store.followUp)")
                store.panel.tab = .memo; store.panelVisible = true; lines.append("notes tab: follow \(store.followUp)")
                store.showConversation(c.id); lines.append("conversation: follow \(store.followUp)")
                await wait(1.5)
                guard let left = await words(2, right: false) else { lines.append("no words on the left"); finish(); return }
                await drag(left.0, left.1, on: left.2, take: "follow")
                lines.append("attached: \(store.panel.attached.map(\.quote))")
                shot("f1-one")
                let more = good[5]
                store.annotate(action: "follow", paragraphID: more.id, sentenceIDs: [more.sentences[0].id], quote: PaperText.plain(more.sentences[0].text, inlineMath: doc.paper.inlineMath))
                store.annotate(action: "follow", paragraphID: more.id, sentenceIDs: [more.sentences[0].id], quote: PaperText.plain(more.sentences[0].text, inlineMath: doc.paper.inlineMath))
                store.panel.input = "이 두 부분은 아까 말한 것과 어떻게 이어져?"
                lines.append("attached, the same one twice: \(store.panel.attached.count)")
                await wait(0.8); shot("f2-two")
                store.sendQuestion(); lines.append("after sending: attached \(store.panel.attached.count)")
                while store.isAsking { await wait(0.3) }
                await wait(0.8); await note("sent"); shot("f3-sent")
                func chat(_ js: String) async -> String { (try? await store.chat.webView.callAsyncJavaScript(js, contentWorld: .page)).flatMap { $0.map { "\($0)" } } ?? "nil" }
                lines.append("chips: " + (await chat("return JSON.stringify([...document.querySelectorAll('.chip')].map(c=>c.textContent.slice(0,30)+' '+Math.round(c.getBoundingClientRect().width)))")))
                _ = await chat("document.querySelectorAll('.chip')[0].click()"); await wait(1.4); await note("clicked the first chip"); shot("f4-chip")
                // From the text back to that question.
                store.startQuestion(anchor: nil); await wait(0.8); lines.append("new question: follow \(store.followUp)")
                if let mark = store.marks(for: id).first(where: { $0.id.contains("/") }) { store.openMarks([mark.token]) }
                await wait(1)
                lines.append("opened from the words: the question is \(await chat("return Math.round(document.querySelector('.asked').getBoundingClientRect().top)")) below the top, scrolled \(await chat("return Math.round(document.scrollingElement.scrollTop)"))")
                shot("f5-back")
                // Another agent: the conversation is written out for it.
                store.changeNotes(id) { $0.conversations[0].sessionID = nil }
                store.panel.input = "그럼 처음 질문으로 돌아가면?"; store.sendQuestion()
                while store.isAsking { await wait(0.3) }
                store.saveAnswerAsMemo(store.panel.conversation?.messages[3].id ?? "")
                lines.append("kept answer is about: \(store.panel.notes.memos.last?.anchor?.quote.prefix(40) ?? "-")")
                for n in 0..<7 { if let a = place(n, 2) { store.attach(a) } }
                store.settings.theme = "dark"; store.applyTheme(); await wait(1); shot("f6-many-dark")
                finish(); return
            }
            if only == "right" {
                guard let other = await words(3, right: true) else { lines.append("no words on the right"); finish(); return }
                await drag(other.0, other.1, on: other.2, take: "ask")
                store.panel.input = "이게 무슨 뜻이야?"
                lines.append("  question about: \(store.panel.draftAnchor?.quote ?? "-") | \(store.panel.draftAnchor?.pieces.map { "\($0)" } ?? "no pieces")")
                shot("asked"); finish(); return
            }
            guard let left = await words(2, right: false) else { lines.append("no words on the left"); finish(); return }
            await drag(left.0, left.1, on: left.2, take: "memo")
            if let memo = store.panel.notes.memos.last { store.updateMemo(memo.id, text: "왼쪽(번역)에서 고른 말"); lines.append("  kept: \(memo.anchor?.quote ?? "-") | \(memo.anchor?.pieces.map { $0.map { "\($0.paragraphID) \($0.side?.rawValue ?? "-") …\($0.before)" }.joined(separator: ", ") } ?? "no pieces")") }
            await note("memo on the left"); shot("1-left")
            if only == "overlap" {
                // A question on the second half of the memo's words; then two clicks on what both have.
                guard let anchor = store.panel.notes.memos.last?.anchor, let piece = anchor.pieces?.first else { lines.append("no pieces"); finish(); return }
                var half = piece
                half.text = String(piece.text.dropFirst(piece.text.count / 2)); half.before = String((piece.before + piece.text.prefix(piece.text.count / 2)).suffix(24))
                var asked = anchor
                asked.pieces = [half]; asked.quote = half.text
                store.changeNotes(id) { $0.conversations.append(Conversation(anchor: asked, messages: [ChatMessage(role: .user, text: "이게 무슨 뜻이야?", agent: "claude")])) }
                store.panelVisible = false
                await wait(1); await note("question on the same words"); shot("overlap")
                guard let v = left.2 as? SentencePDFView else {
                    guard let w = left.2 as? WKWebView else { finish(); return }
                    for _ in 1...3 {
                        guard let r = (try? await w.evaluateJavaScript("(()=>{const r=document.querySelector('[data-pl-mk=\"memo ask\"]').getClientRects()[0];return [r.left+r.width/2,r.top+r.height/2]})()")) as? [Double] else { lines.append("nothing shared"); break }
                        let p = w.convert(NSPoint(x: r[0], y: r[1]), to: nil)
                        event(.leftMouseDown, p).map { w.mouseDown(with: $0) }; event(.leftMouseUp, p).map { w.mouseUp(with: $0) }
                        await wait(1.2); await note("clicked: \(store.panel.tab)")
                    }
                    shot("overlap-clicked"); finish(); return
                }
                for _ in 1...3 {
                    let bands = (v.document?.page(at: v.document?.index(for: v.currentPage ?? PDFPage()) ?? 0)?.annotations ?? []).compactMap { $0 as? WordMark }
                    guard let b = bands.first(where: { $0.band?.part == .upper }), let page = b.page else { lines.append("nothing shared"); break }
                    let p = v.convert(v.convert(CGPoint(x: b.words.midX, y: b.words.midY), from: page), to: nil)
                    event(.leftMouseUp, p).map { NSApp.postEvent($0, atStart: false) }
                    event(.leftMouseDown, p).map { v.mouseDown(with: $0) }
                    await wait(1.2); await note("clicked: \(store.panel.tab)")
                }
                shot("overlap-clicked"); finish(); return
            }
            store.panelVisible = false; await wait(0.6)
            guard let other = await words(3, right: true) else { lines.append("no words on the right"); finish(); return }
            await drag(other.0, other.1, on: other.2, take: "memo")
            if let memo = store.panel.notes.memos.last { store.updateMemo(memo.id, text: "오른쪽(원본)에서 고른 말"); lines.append("  kept: \(memo.anchor?.quote ?? "-") | \(memo.anchor?.pieces.map { $0.map { "\($0.paragraphID) \($0.side?.rawValue ?? "-") …\($0.before)" }.joined(separator: ", ") } ?? "no pieces")") }
            await note("memo on the right"); shot("2-right")
            if let memo = store.panel.notes.memos.dropLast().last { store.openMemo(memo) }
            await wait(1.6); await note("opened from the panel"); shot("3-opened")
            store.panel.activeMemoID = nil; store.panelVisible = false; await wait(0.6)
            // A click on the coloured words opens the memo.
            if var left = await words(2, right: false) {
                // The marks cut the text into pieces: on the page the mark itself says where it is.
                if let w = left.2 as? WKWebView, let r = (try? await w.evaluateJavaScript(markSpot)) as? [Double] { await wait(0.4); left.0 = w.convert(NSPoint(x: r[0], y: r[1]), to: nil) }
                let p = NSPoint(x: left.0.x + (left.2 is WKWebView ? 0 : 14), y: left.0.y)
                if let pdf = left.2 as? SentencePDFView {
                    event(.leftMouseUp, p).map { NSApp.postEvent($0, atStart: false) }
                    event(.leftMouseDown, p).map { pdf.mouseDown(with: $0) }
                } else { window.makeFirstResponder(left.2); await wait(0.2); event(.leftMouseDown, p).map { left.2.mouseDown(with: $0) }; event(.leftMouseUp, p).map { left.2.mouseUp(with: $0) } }
                await wait(0.8)
                lines.append("clicked the words: panel \(store.panelVisible), memo \(store.panel.notes.memos.first { $0.id == store.panel.activeMemoID }?.text ?? "none")")
            }
            if !isWeb, !isPDF {
                store.panelVisible = false
                store.setMode(.translation); await wait(1.2); await note("translation alone"); shot("4-alone")
                store.setMode(.compare); await wait(0.22); shot("5-opening"); await wait(0.8)
                store.setReaderFont("sans"); await wait(0.5); shot("6-sans"); store.setReaderFont("serif")
            }
            // The paper is opened anew.
            let other2 = store.library.first { $0.id != id }?.id
            store.selectedID = other2; await wait(2); store.selectedID = id; if !isWeb { store.setMode(isPDF ? .layoutPDF : .compare) }
            await wait(isWeb ? 14 : 3); await note("opened anew")
            finish()
        }
        func finish() {
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("marks.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_ASKCHOICE=<stand-in claude>: opens the card with models and effort, writes down what it offers,
    /// picks by mouse and by keys, and asks the stand-in, which writes down how it was called. The other tools only list their models.
    private static func askTour(into dir: URL, claude: String, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) { _ = captureWindow(window, to: dir.appendingPathComponent("ask-\(name).png")) }
        func note(_ what: String) {
            lines.append("\(what): \(store.askAgent.displayName) | \(store.askModelName(store.askAgent)) [\(store.askModel(of: store.askAgent))] | \(store.askEffortToSend(store.askAgent) ?? "-")")
        }
        func card() -> NSRect? {
            func find(_ v: NSView) -> NSView? { v is PickerEvents.Catcher ? v : v.subviews.lazy.compactMap(find).first }
            return window.contentView.flatMap(find).map { $0.convert($0.bounds, to: nil) }
        }
        /// A click by mouse at a place in the window counted from the top left.
        func click(_ x: CGFloat, _ y: CGFloat) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: (window.contentView?.frame.height ?? 0) - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.sendEvent(e) }
            }
            await wait(0.35)
        }
        func clickChip() async { let f = store.panel.chipFrame; await click(f.midX, f.midY) }
        /// In the card: `x`, `y` from its top left corner.
        func clickCard(_ x: CGFloat, _ y: CGFloat) async {
            guard let c = card() else { lines.append("the card is not open"); return }
            await click((x < 0 ? c.maxX : c.minX) + x, (window.contentView?.frame.height ?? 0) - c.maxY + y)
        }
        func key(_ code: UInt16) async {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
            await wait(0.25)
        }
        func type(_ text: String) async { (window.firstResponder as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)); await wait(0.35) }
        Task { @MainActor in
            store.settings.vaultPath = ""; store.settings.claudePath = claude; store.settings.setupDone = true; store.showSetup = false
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"; store.applyTheme()
            window.setContentSize(NSSize(width: 1300, height: 860)); store.sidebarVisible = false
            store.selectedID = store.library.first?.id
            store.refreshModels(force: true)
            await wait(1); store.panelVisible = true; store.startQuestion(anchor: nil)
            for _ in 0..<40 where !store.readingModels.isEmpty { await wait(0.5) }
            await wait(1); note("start"); shot("0-start")
            for agent in AskAgent.allCases {
                lines += ["\(agent.displayName):"] + store.askSections(agent).flatMap { g in ["  [\(g.title ?? "-")]"] + g.items.map { "    " + $0.label } }
            }
            await clickChip(); shot("1-card"); lines.append("open: \(store.panel.choosing), keyboard: \(window.firstResponder.map { "\(Swift.type(of: $0))" } ?? "-")")
            await clickCard(100, 37 + 5 + 30 * 3 + 15); note("fourth row"); await clickCard(-40, 37 + 5 + 30 * 4 + 15); note("fifth level"); shot("2-picked")
            await clickCard(22, 5 + 17 + 38); note("second tool"); shot("3-codex"); await clickCard(22, 5 + 17 + 76); note("third tool"); shot("4-antigravity")
            await clickCard(-40, 37 + 5 + 15); note("first level there")
            await clickCard(110, 18); await type("5.5"); shot("5-search"); await key(125); await key(36); note("second match, by keys"); lines.append("open: \(store.panel.choosing)")
            await clickChip(); await type("made-up-9"); shot("6-unknown"); await key(53); lines.append("after esc open: \(store.panel.choosing)"); note("esc")
            await clickChip(); lines.append("open: \(store.panel.choosing)"); await clickChip(); lines.append("chip again: \(store.panel.choosing)")
            await clickChip(); await click(300, 500); lines.append("click in the paper: \(store.panel.choosing)")
            store.chooseToAsk(.claude, model: "claude-mythos-5-2"); store.chooseAskEffort("xhigh", of: .claude)
            store.panel.input = "이 논문의 핵심은?"; store.sendQuestion(); await wait(0.7); shot("7-busy"); while store.isAsking { await wait(0.3) }; await wait(0.5); shot("8-answered")
            store.chooseToAsk(.claude, model: "claude-haiku-4-5-20251001"); note("no levels"); await clickChip(); shot("9-no-levels"); await key(53)
            store.panel.input = "한 번 더"; store.sendQuestion(); while store.isAsking { await wait(0.3) }
            AppSettings.defaults.set(290.0, forKey: "paperlens.panelWidth"); store.chooseToAsk(.codex, model: ""); await wait(0.8); await clickChip(); await wait(0.3); shot("10-narrow"); await key(53)
            store.chooseToAsk(.claude, model: ""); store.chooseAskEffort("", of: .claude); note("back"); AppSettings.defaults.set(368.0, forKey: "paperlens.panelWidth")
            lines.append("kept: " + store.panel.notes.conversations.flatMap(\.messages).map { "\($0.role.rawValue) \($0.model ?? "-") \($0.effort ?? "-") \($0.text.prefix(30)) \($0.error ?? "")" }.joined(separator: " / "))
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("ask.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_FILM=<stand-in claude that answers with a storyboard, or "real">: a summary video from the button to the
    /// picture that plays, and how long the app stands still meanwhile. PAPERLENS_UI_PICK=<paper>, PAPERLENS_UI_VOICE=<voice id>.
    /// PAPERLENS_UI_DO=sample (the voice's "들어 보기"), cancel (while
    /// the voice reads), quit (the same, by ending the app), delete (the paper goes) or close (the panel is closed meanwhile),
    /// closewindow (ends the app by its window, to see it start again), nouv (uv is missing: the command and the button that copies it), tabs (the width of the panel on every tab).
    /// The window stays off the screen.
    private static func filmTour(into dir: URL, claude: String, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        var lines: [String] = [], stage = "start", stands: [String: Double] = [:], beat = Date()
        let began = Date()
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) { _ = captureWindow(window, to: dir.appendingPathComponent("film-\(name).png")) }
        func note(_ what: String) {
            lines.append(String(format: "%6.1f  ", -began.timeIntervalSinceNow) + what)
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("film.txt"), atomically: true, encoding: .utf8)
        }
        let clock = Timer(timeInterval: 0.005, repeats: true) { _ in
            MainActor.assumeIsolated {
                let gap = -beat.timeIntervalSinceNow
                beat = Date()
                stands[stage] = max(stands[stage] ?? 0, gap)
                if gap > 0.15 { note(String(format: "stood still for %.0f ms", gap * 1000)) }
            }
        }
        RunLoop.main.add(clock, forMode: .common)
        func key(_ code: UInt16) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) { NSApp.postEvent(e, atStart: false) }
        }
        Task { @MainActor in
            if claude != "real" { store.settings.claudePath = claude }
            // No copy of the test paper goes to a folder or a vault.
            store.settings.keepFiles = "app"; store.settings.autoExport = false; store.settings.vaultPath = ""; store.settings.setupDone = true; store.showSetup = false
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"; store.applyTheme()
            window.setContentSize(NSSize(width: 1360, height: 880))
            window.setFrameOrigin(NSPoint(x: (NSScreen.screens.map(\.frame.maxX).max() ?? 4000) + 200, y: 100))
            store.selectedID = (store.library.first { $0.id.contains(ProcessInfo.processInfo.environment["PAPERLENS_UI_PICK"] ?? "") } ?? store.library.first)?.id
            let what = ProcessInfo.processInfo.environment["PAPERLENS_UI_DO"] ?? ""
            await wait(2); shot("0-button")
            if what == "closewindow" { note("closes the window"); window.performClose(nil); return }
            guard let id = store.selectedID else { note("no paper"); exit(1) }
            store.toggleFilm(); await wait(0.8); if let v = ProcessInfo.processInfo.environment["PAPERLENS_UI_VOICE"] { store.settings.filmVoice = v; await wait(0.4) }
            note("panel \(store.panelVisible && store.panel.tab == .film ? "open" : "closed"), voice \(store.filmVoice.id), needs \(store.needs(of: store.filmVoice) ?? "nothing")"); shot("1-panel")
            if what == "nouv" {
                let board = NSPasteboard(name: NSPasteboard.Name("paperlens.test.\(getpid())"))
                FigureViewer.clipboard = board
                store.films.show(.init(Narrator.Failure.noUV), for: id); await wait(0.6); shot("nouv")
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {   // the button, at the right end of the row
                    if let e = NSEvent.mouseEvent(with: type, location: NSPoint(x: window.frame.width - 70, y: window.frame.height - 202), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(e, atStart: false) }
                }
                await wait(0.5); shot("nouv-copied")
                note("clipboard '\(board.string(forType: .string) ?? "-")'"); await wait(1.8); shot("nouv-after")
                board.releaseGlobally(); exit(0)
            }
            if what == "tabs" {   // the panel keeps its width: where the text ends on every tab, at several widths
                store.settings.targetLanguage = "ko"
                for size in [1360.0, 1100] {
                    window.setContentSize(NSSize(width: size, height: 880))
                    for width in [290.0, 368, 760] {
                        AppSettings.defaults.set(width, forKey: "paperlens.panelWidth")
                        var ends: [String] = []
                        for tab in [PanelModel.Tab.memo, .ask, .film, .memo, .film, .ask] {
                            store.panel.tab = tab; await wait(0.12)
                            let early = Int(store.reader.webView.convert(store.reader.webView.bounds, to: nil).maxX); await wait(0.5)
                            let r = store.reader.webView.convert(store.reader.webView.bounds, to: nil)
                            ends.append("\(early)/\(Int(r.minX))-\(Int(r.maxX))")
                            if ends.count <= 3 { shot("tabs-\(Int(size))-\(Int(width))-\(tab)") }
                        }
                        store.panel.tab = .film; store.films.remaking = id; await wait(0.6); shot("tabs-\(Int(size))-\(Int(width))-choices"); store.films.remaking = nil
                        note("window \(Int(size)), panel \(Int(width)), library \(store.sidebarVisible ? "open" : "folded"): \(Set(ends).count == 1 ? "same" : "MOVES") \(ends.joined(separator: " "))")
                    }
                }
                exit(0)
            }
            if what == "sample" {
                store.playSample(of: store.filmVoice)
                var seen = ""
                for _ in 0..<1200 {
                    let now = store.films.sample.map { $0.playing ? "playing" : "\($0.step.map { "\($0)" } ?? "-")" } ?? (store.films.sampleTrouble?.text ?? "idle")
                    let kind = String(now.prefix { $0 != "(" })
                    if kind != seen { seen = kind; note(now); shot("sample-" + kind.filter(\.isLetter).prefix(20)) }
                    if store.films.sample?.playing == true || store.films.sampleTrouble != nil { break }
                    await wait(0.25)
                }
                await wait(1.5); note("sample \(store.films.sample?.playing == true ? "playing, " + String(format: "%.1f s", store.films.speaker?.duration ?? 0) : "not playing")"); shot("sample-end")
                exit(0)
            }
            if store.films.film == nil || ProcessInfo.processInfo.environment["PAPERLENS_UI_FILM_AGAIN"] == "1" { store.makeFilm(id); await wait(0.5) }
            while let job = store.films.job {
                let name = String("\(job.step)".prefix { $0 != "(" }) + ("\(job.step)".contains("speaking") ? " speaking" : "")
                if name != stage { stage = name; note("\(job.step)"); await wait(1.2); shot("2-" + name.replacingOccurrences(of: " ", with: "-")) }
                if case .voice(.speaking(let n, _)) = job.step, n >= 2, !what.isEmpty {
                    switch what {
                    case "cancel": store.films.cancel()
                    case "quit": note("quits"); NSApp.terminate(nil); return
                    case "delete": store.remove(id)
                    default: if store.panelVisible { store.panelVisible = false; note("closed the panel"); await wait(0.5); shot("2-closed") }
                    }
                    if what == "cancel" || what == "delete" {
                        await wait(4)
                        note("\(what): job \(store.films.job == nil ? "gone" : "still there"), message \(store.statusMessage ?? "-")")
                        exit(0)
                    }
                }
                await wait(0.1)
            }
            stage = "playing"
            if what == "close" { await wait(0.5); note("done behind the paper: \(store.statusMessage ?? "-"), new \(store.films.fresh.contains(id))"); shot("2-ready"); store.toggleFilm(); await wait(0.3) }
            guard let film = store.films.film else { note("no video: \(store.films.trouble[id]?.text ?? "-")"); shot("3-failed"); exit(1) }
            note(String(format: "made: %.1f s, %d scenes, %d lines, %@", film.seconds, film.storyboard.scenes.count, film.storyboard.spoken.count, film.model ?? "-"))
            store.films.player.play(); await wait(2.5)
            let a = store.films.player.currentTime().seconds; await wait(1); let b = store.films.player.currentTime().seconds
            note(String(format: "plays: %.2f -> %.2f", a, b)); shot("3-playing")
            await store.films.player.seek(to: CMTime(seconds: film.seconds * 0.4, preferredTimescale: 600)); await wait(2.2)
            note(String(format: "sought to %.0f%%: %.1f s", 40.0, store.films.player.currentTime().seconds)); shot("4-later")
            store.films.enlarge(true); await wait(1); shot("5-large"); key(49); await wait(0.5); note("large, space: \(store.films.player.timeControlStatus == .paused ? "paused" : "still playing")")
            key(53); await wait(0.6); note("esc: \(store.films.isLarge ? "still large" : "beside the text again")")
            store.panel.tab = .memo; await wait(0.6); shot("6-memo"); store.films.player.play(); store.toggleFilm(); await wait(0.6)
            store.toggleFilm(); await wait(0.6); note("button again: panel \(store.panelVisible ? "open" : "closed"), \(store.films.player.timeControlStatus == .paused ? "paused" : "still playing")"); shot("7-closed")
            note("longest standstill: " + stands.sorted { $0.key < $1.key }.map { String(format: "%@ %.0f ms", $0.key, $0.value * 1000) }.joined(separator: ", "))
            exit(0)
        }
    }

    /// PAPERLENS_UI_CHAT=<stand-in claude that streams a long answer>: how answers are drawn, kept as memos, and edited.
    private static func chatTour(into dir: URL, claude: String, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) { _ = captureWindow(window, to: dir.appendingPathComponent("chat-\(name).png")) }
        func js(_ code: String) async -> String { (try? await store.chat.webView.callAsyncJavaScript(code, contentWorld: .page)).flatMap { $0.map { "\($0)" } } ?? "nil" }
        func state(_ what: String) async {
            lines.append(what + ": " + (await js("var e=document.scrollingElement; return JSON.stringify({top:Math.round(e.scrollTop),height:e.scrollHeight,window:innerHeight,wide:e.scrollWidth-innerWidth,answers:document.querySelectorAll('.md').length,formulas:document.querySelectorAll('.md .katex').length,raw:(document.querySelector('.md')||{innerText:''}).innerText.includes('**'),tables:document.querySelectorAll('.md table').length,buttons:[...document.querySelectorAll('.btn')].map(b=>b.textContent+(b.disabled?' (off)':'')),busy:(document.querySelector('.busy')||{}).textContent||''})")))
        }
        Task { @MainActor in
            store.settings.vaultPath = ""; store.settings.claudePath = claude; store.settings.setupDone = true; store.showSetup = false
            store.settings.theme = ProcessInfo.processInfo.environment["PAPERLENS_UI_THEME"] ?? "light"; store.applyTheme()
            window.setContentSize(NSSize(width: 1300, height: 900)); store.sidebarVisible = false
            store.chooseToAsk(.claude, model: "")
            store.selectedID = store.library.first { $0.id.contains(ProcessInfo.processInfo.environment["PAPERLENS_UI_PICK"] ?? "") }?.id
            await wait(1.5)
            guard let id = store.selectedID, let doc = store.document(for: id), let p = doc.paper.translatableParagraphs().first(where: { $0.sentences.count > 2 }) else { exit(1) }
            store.annotate(action: "ask", paragraphID: p.id, sentenceIDs: [p.sentences[1].id], quote: PaperText.plain(p.sentences[1].text, inlineMath: doc.paper.inlineMath))
            await wait(1); shot("0-new"); await state("new")
            store.panel.input = "이 논문에서 제일 중요한 실험이 뭐고, 그 결과를 얼마나 믿을 수 있어?"; store.sendQuestion()
            await wait(0.8); shot("1-waiting"); await state("waiting")
            await wait(2); shot("2-arriving"); await state("arriving")
            _ = await js("document.scrollingElement.scrollTop = 0"); await wait(0.8); await state("reader scrolled up while it arrives")
            while store.isAsking { await wait(0.3) }
            await wait(0.6); await state("done"); shot("3-top")
            _ = await js("document.querySelector('.md table').scrollIntoView({block:'center'})"); await wait(0.4); shot("4-table")
            _ = await js("scrollTo(0, document.scrollingElement.scrollHeight)"); await wait(0.4); shot("5-end")
            lines.append("selection: " + (await js("var r=document.createRange(); r.selectNodeContents(document.querySelector('.md p')); getSelection().removeAllRanges(); getSelection().addRange(r); return getSelection().toString().length")))
            _ = await js("[...document.querySelectorAll('.btn')].find(b=>b.textContent==='메모로 저장').click()"); await wait(0.6)
            await state("saved"); lines.append("selection after: " + (await js("return getSelection().toString().length")))
            lines.append("memos: \(store.panel.notes.memos.count)")
            _ = await js("document.querySelector('.quote').click()"); await wait(1); shot("6-quote")
            store.panel.tab = .memo; await wait(0.8); shot("7-memo")
            AppSettings.defaults.set(290.0, forKey: "paperlens.panelWidth"); store.panel.tab = .ask; await wait(1); await state("narrow, back on the tab"); shot("8-narrow")
            AppSettings.defaults.set(368.0, forKey: "paperlens.panelWidth")
            store.panel.input = "짧은 질문 하나 더"; store.sendQuestion(); await wait(1.6); await state("second"); store.stopAsking(); await wait(0.8); await state("stopped"); shot("9-stopped")
            store.chat.webView.reload(); await wait(1); await state("page loaded again")
            store.startQuestion(anchor: nil); await wait(0.5); await state("whole paper"); shot("10-whole")
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("chat.txt"), atomically: true, encoding: .utf8)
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

    /// PAPERLENS_UI_SETTINGS=1: the settings, the first-run screen and the main window in each of the app's languages.
    private static func settingsTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func shot(_ name: String) {
            _ = captureWindow(store.settingsWindow.window ?? window.attachedSheet ?? window, to: dir.appendingPathComponent("set-\(name).png"))
            func titles(_ menu: NSMenu) -> [String] { menu.items.flatMap { i -> [String] in i.isSeparatorItem ? [] : [i.title + (i.submenu == nil ? "" : ": " + titles(i.submenu!).joined(separator: ", "))] } }
            lines.append("## \(name): ui=\(store.settings.uiLanguage) to=\(store.settings.targetLanguage) keep=\(store.settings.keepFiles) settings=\(store.settingsWindow.isOpen)")
            if name.hasPrefix("main") { lines += NSApp.mainMenu.map(titles) ?? [] }
        }
        Task { @MainActor in
            store.settings.setupDone = true; store.showSetup = false
            store.settings.theme = env["PAPERLENS_UI_THEME"] ?? "light"
            store.applyTheme()
            await wait(1.5)
            window.setContentSize(NSSize(width: env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1200, height: 860))
            store.selectedID = store.library.first { !store.isWeb($0.id) && !store.hasLayout($0.id) }?.id
            for lang in UILanguage.allCases {
                let l = lang.rawValue
                store.settings.uiLanguage = l
                store.settingsWindow.close(); store.panelVisible = true
                await wait(4)
                for m in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] { m.delegate?.menuNeedsUpdate?(m) }
                await wait(0.3); shot("main-\(l)")
                let state = try? await store.reader.webView.evaluateJavaScript("[document.documentElement.lang, document.querySelectorAll('.pl-ko').length, document.visibilityState, document.body.scrollHeight, (document.querySelector('.pl-ko')||{}).lang].join(' ')")
                lines.append("reader: \(state ?? "none")")
                if let image = try? await store.reader.webView.takeSnapshot(configuration: nil) { write(image, to: dir.appendingPathComponent("set-reader-\(l).png")) }
                store.panelVisible = false; store.showSetup = true; await wait(1.5); shot("setup-\(l)"); store.showSetup = false; await wait(0.8)
                store.settings.keepFiles = "folder"
                store.openSettings(.translation); await wait(2.5); shot("1-translation-\(l)")
                store.accounts.refused.insert(.claude)
                store.openSettings(.agent); await wait(1); shot("2-agent-\(l)")
                store.accounts.refused.remove(.claude)
                store.openSettings(.display); await wait(1); shot("3-display-\(l)")
                store.setFontSize(28); store.settings.targetLanguage = "ja"; await wait(0.4); shot("3-display-28-\(l)")
                store.setFontSize(17); store.setReaderFont("sans"); store.settings.targetLanguage = "de"; await wait(0.4); shot("3-display-de-\(l)")
                store.setReaderFont("serif"); store.settings.targetLanguage = "ko"
                store.openSettings(.files); await wait(1); shot("4-files-\(l)")
                store.settings.keepFiles = "obsidian"; await wait(0.5); shot("4-files-obsidian-\(l)")
                store.settings.keepFiles = "folder"
                store.openSettings(.advanced); await wait(1.5); shot("5-advanced-\(l)")
            }
            // The window itself: beside the paper, which can be used meanwhile; closed by esc, by its button, and along with the app's window.
            let settings = store.settingsWindow
            func size() async -> String { "\((try? await store.reader.webView.evaluateJavaScript("getComputedStyle(document.querySelector('.pl-row .pl-ko')).fontSize")) ?? "?")" }
            settings.close(); await wait(0.5); lines.append("closed: open=\(settings.isOpen)")
            store.openSettings(.display); await wait(1.2)
            guard let own = settings.window else { exit(1) }
            let before = await size()
            store.setFontSize(24); await wait(0.6); lines.append("text size with the settings open: \(before) -> \(await size()), main window visible \(window.isVisible)")
            store.setMode(.compare); await wait(0.6); lines.append("mode changed: open=\(settings.isOpen) mode=\(store.readerMode)")
            store.selectedID = store.library.last?.id; await wait(1.5); lines.append("another paper: open=\(settings.isOpen)")
            store.openSettings(); lines.append("opened again: the same window \(settings.window === own)")
            let all = window.frame.union(own.frame), both = NSImage(size: all.size)
            for (n, w) in [window, own].enumerated() {
                let file = dir.appendingPathComponent("set-both-\(n).png")
                _ = captureWindow(w, to: file)
                both.lockFocus(); NSImage(contentsOf: file)?.draw(in: w.frame.offsetBy(dx: -all.minX, dy: -all.minY)); both.unlockFocus()
            }
            write(both, to: dir.appendingPathComponent("set-both.png"))
            own.setFrame(own.frame.offsetBy(dx: 60, dy: -30), display: true); let moved = own.frame
            if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: own.windowNumber, context: nil,
                                          characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) { lines.append("esc taken: \(own.performKeyEquivalent(with: esc))") }
            await wait(0.5); lines.append("after esc: open=\(settings.isOpen)")
            store.openSettings(); await wait(0.8); lines.append("back where it was: \(settings.window?.frame == moved)")
            settings.window?.performClose(nil); await wait(0.5); lines.append("after its button: open=\(settings.isOpen)")
            store.openSettings(); await wait(0.5)
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("settings.txt"), atomically: true, encoding: .utf8)
            window.close(); await wait(3)
            // Still here: the settings kept the app running.
            lines.append("the app is still running after its window closed, settings open=\(settings.isOpen)")
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("settings.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_FILES=<path of a stand-in claude>: saves papers to the plain folder, changes the sidebar's folders,
    /// then translates a paper again into Japanese through the dialog. Writes what stands in the folder after each step.
    private static func filesTour(into dir: URL, claude: String, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }), let root = store.settings.plainFolder else { return }
        var lines: [String] = []
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func note(_ what: String) {
            let all = (FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String] ?? []).filter { $0.components(separatedBy: "/").count < 4 && !$0.contains("/figures/") }.sorted()
            lines.append("## \(what): \(store.statusMessage ?? "")\n  " + all.joined(separator: "\n  "))
            lines.append("  remembered: \(store.library.compactMap(\.filesPath))")
        }
        Task { @MainActor in
            store.settings.claudePath = claude; store.settings.setupDone = true; store.showSetup = false
            await wait(1.5)
            window.setContentSize(NSSize(width: 1200, height: 860))
            for e in store.library { store.selectedID = e.id; await wait(1); store.saveSelected(); note("saved \(e.id)") }
            guard let paper = store.library.first(where: { !store.isWeb($0.id) && !store.hasLayout($0.id) })?.id else { return }
            store.selectedID = paper; await wait(2)
            _ = captureWindow(window, to: dir.appendingPathComponent("files-saved.png"))
            store.changeFolders { $0.addFolder(name: "Attention/Heads", papers: [paper]) }; note("into a new folder")
            store.changeFolders { f in f.rename(f.folders[0].id, to: "Circuits") }; note("folder renamed")
            store.changeFolders { f in f.removeFolder(f.folders[0].id) }; note("folder removed")
            let press = Timer(timeInterval: 1.5, repeats: false) { _ in
                MainActor.assumeIsolated {
                    guard let alert = NSApp.modalWindow, let content = alert.contentView else { return }
                    func find<T: NSView>(_ v: NSView, _ type: T.Type) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap { find($0, type) } }
                    if let choice = find(content, NSPopUpButton.self).first { lines.append("languages: \(choice.itemTitles), now \(choice.titleOfSelectedItem ?? "")"); choice.selectItem(at: 1) }
                    alert.orderFrontRegardless(); alert.displayIfNeeded()
                    if !captureWindow(alert, to: dir.appendingPathComponent("files-again.png")), let frame = content.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                        frame.cacheDisplay(in: frame.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("files-again.png"))
                    }
                    lines.append("dialog: \(find(content, NSTextField.self).map(\.stringValue)) \(find(content, NSButton.self).map(\.title))")
                    NSApp.stopModal(withCode: .alertFirstButtonReturn)
                }
            }
            RunLoop.main.add(press, forMode: .modalPanel)
            store.retranslateSelected()
            for _ in 0..<120 { await wait(0.5); if !store.isTranslatingSelected { break } }
            await wait(2); note("translated again")
            lines.append("language: \(store.document(for: paper)?.translation.targetLanguage ?? "") \(store.selectedEntry.map { "\($0.done)/\($0.total) failed \($0.failed)" } ?? "")")
            _ = captureWindow(window, to: dir.appendingPathComponent("files-japanese.png"))
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("files.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
    }

    /// PAPERLENS_UI_MODELS=<path of a claude, or "real">: writes what the model menus offer and pictures of the settings.
    /// With `<path>.next` beside it, that file then takes its place, as an update would while the app is open.
    private static func modelsTour(into dir: URL, claude: String, store: AppStore) {
        var lines: [String] = []
        func note(_ what: String) {
            lines.append("## \(what): \(store.engineLabel) problems=\(store.modelProblems.map { "\($0.key.rawValue): \($0.value)" })")
            func add(_ name: String, _ sections: [ModelSection], _ chosen: String) {
                lines.append("  \(name): " + sections.map { ($0.title.map { "[\($0)] " } ?? "") + $0.items.map { ($0.id == chosen ? "* " : "") + $0.label }.joined(separator: " | ") }.joined(separator: " || "))
            }
            add("claude", ModelSection.byName(store.modelLists[.claude], chosen: store.settings.claudeModel, tool: "Claude", allowsDefault: false), store.settings.claudeModel)
            add("codex", ModelSection.byName(store.modelLists[.gpt], chosen: store.settings.codexModel, tool: "Codex"), store.settings.codexModel)
            for a in AskAgent.allCases { add("ask \(a.rawValue)", store.askSections(a), store.askModel(of: a)) }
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
            guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
            store.settings.setupDone = true; store.showSetup = false
            window.setContentSize(NSSize(width: 1100, height: 900))
            @MainActor func shot(_ name: String, _ section: SettingsSection = .translation) async {
                store.openSettings(section)
                await ready(); try? await Task.sleep(for: .seconds(1))
                _ = captureWindow(store.settingsWindow.window ?? window, to: dir.appendingPathComponent("models-\(name).png"))
                note(name)
            }
            store.settings.providerID = "claude-cli"
            for m in ["opus", "claude-opus-5-6", ""] { store.settings.claudeModel = m; await shot("claude-\(m.isEmpty ? "none" : m)") }
            store.settings.claudeModel = "opus"
            store.settings.providerID = "codex-cli"; store.settings.codexModel = ""; store.settings.codexEffort = "low"; await shot("codex")
            await shot("ask", .agent)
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

    /// PAPERLENS_UI_SCROLL=1: a PDF or a web page (PAPERLENS_UI_PICK) with the original beside it. Scrolls, zooms, clicks and
    /// changes the window, and writes where both panes are. `-AppleShowScrollBars Always` shows the bars that take up room.
    private static func scrollTour(into dir: URL, store: AppStore) {
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.styleMask.contains(.titled) }) else { return }
        let env = ProcessInfo.processInfo.environment
        var lines = ["bars take \(NSScroller.room)"]
        func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
        func all<T: NSView>(_ type: T.Type, in v: NSView?) -> [T] { (v as? T).map { [$0] } ?? (v?.subviews ?? []).flatMap { all(type, in: $0) } }
        func shot(_ name: String) { _ = captureWindow(window, to: dir.appendingPathComponent("scroll-\(name).png")) }
        /// Two fingers on the trackpad.
        func wheel(_ v: NSView, _ dy: Int32) {
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -dy, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)).map((v as? PDFView)?.documentView?.enclosingScrollView?.scrollWheel ?? v.scrollWheel)
        }
        Task { @MainActor in
            store.settings.setupDone = true; store.showSetup = false
            window.setContentSize(NSSize(width: env["PAPERLENS_UI_WIDTH"].flatMap(Double.init) ?? 1300, height: 860))
            store.selectedID = store.library.first { $0.id.contains(env["PAPERLENS_UI_PICK"] ?? "") }?.id
            let id = store.selectedID ?? ""
            if store.isWeb(id) {
                store.setMode(.compare)
                await wait(1)
                // Drawn, and scrolled, although the window is behind others.
                for w in all(PageWebView.self, in: window.contentView) where w.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) { w.setValue(false, forKey: "windowOcclusionDetectionEnabled"); w.isHidden = true; w.isHidden = false }
                await wait(13)
                @MainActor func note(_ what: String) async {
                    var seen: [String] = []
                    for w in all(PageWebView.self, in: window.contentView) {
                        let js = "`y ${Math.round(scrollY)} at ${JSON.stringify(window.__paperlens.anchor())} page ${document.documentElement.clientWidth} bar ${innerWidth - document.documentElement.clientWidth} bare ${document.documentElement.hasAttribute('data-pl-bare')}`"
                        seen.append("\(Int(w.frame.width)) wide, " + ((try? await w.evaluateJavaScript(js)) as? String ?? "?"))
                    }
                    lines.append(what + ":\n   " + seen.joined(separator: "\n   "))
                }
                await note("open"); shot("web-0")
                let panes = all(PageWebView.self, in: window.contentView)
                for w in panes { _ = try? await w.evaluateJavaScript("window.__n = 0; (function f() { window.__n++; requestAnimationFrame(f) })(); true") }
                await wait(1)
                for w in panes { lines.append("frames in a second: \((try? await w.evaluateJavaScript("window.__n + ' ' + document.visibilityState")) ?? "?")") }
                _ = try? await panes.first?.evaluateJavaScript("scrollTo(0, 2400); true"); await wait(1.2); await note("left scrolled"); shot("web-1")
                _ = try? await panes.last?.evaluateJavaScript("scrollBy(0, 1500); true"); await wait(1.2); await note("right scrolled"); shot("web-2")
                store.setMode(.translation); await wait(1.5); await note("translation alone"); shot("web-3")
            } else {
                store.setMode(.layoutPDF)
                await wait(4)
                let views = all(SentencePDFView.self, in: window.contentView)
                guard views.count == 2 else { lines.append("no PDF panes"); try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("scroll.txt"), atomically: true, encoding: .utf8); return NSApp.terminate(nil) }
                let left = views[0], right = views[1]
                @MainActor func middle(_ v: PDFView) -> String {
                    let c = NSPoint(x: v.bounds.midX, y: v.bounds.midY)
                    guard let p = v.page(for: c, nearest: true), let s = v.documentView?.enclosingScrollView else { return "?" }
                    return String(format: "p%d y%.1f zoom %.4f bar %@", (v.document?.index(for: p) ?? 0) + 1, v.convert(c, to: p).y, v.scaleFactor, s.hasVerticalScroller ? "yes" : "no") + " view \(Int(v.frame.width)) clip \(Int(s.contentView.frame.width)) scroller \(s.verticalScroller.map { "\(Int($0.frame.width)) hidden \($0.isHidden)" } ?? "-")"
                }
                @MainActor func note(_ what: String) { lines.append("\(what): left \(middle(left)) | right \(middle(right))") }
                note("open"); shot("pdf-0")
                for _ in 0..<12 { wheel(left, 90); await wait(0.03) }; await wait(0.5); note("left scrolled"); shot("pdf-1")
                for _ in 0..<20 { wheel(right, 120); await wait(0.03) }; await wait(0.5); note("right scrolled"); shot("pdf-2")
                left.scaleFactor *= 1.4; await wait(0.5); note("left zoomed")
                for _ in 0..<10 { wheel(left, 90); await wait(0.03) }; await wait(0.5); note("left scrolled, zoomed"); shot("pdf-3")
                left.autoScales = true; await wait(0.5); note("left back")
                window.setContentSize(NSSize(width: 1000, height: 760)); await wait(0.8); note("window smaller")
                for _ in 0..<5 { wheel(right, 60); await wait(0.03) }; await wait(0.5); note("right scrolled"); shot("pdf-4")
                store.renderTranslatedPDF(id); await wait(4); note("PDF written anew")
                for i in 0..<200 { wheel(i < 100 ? right : left, 900) }; await wait(0.6); note("at the end"); shot("pdf-5")
                if let d = left.document, let word = d.findString(env["PAPERLENS_UI_WORD"] ?? "모델", withOptions: []).dropFirst(3).first, let p = word.pages.first {
                    store.findQuery = word.string ?? ""; store.find(); await wait(0.8); note("found '\(word.string ?? "")' on p\(d.index(for: p) + 1) and later"); shot("pdf-6")
                }
                if let d = left.document, let line = d.page(at: 1)?.selectionForLine(at: CGPoint(x: 200, y: 400)), let p = line.pages.first {
                    left.go(to: CGRect(x: 10, y: 300, width: 10, height: 200), on: p); await wait(0.5); note("before the click")
                    let b = line.bounds(for: p); left.onClick?(p, CGPoint(x: b.midX, y: b.midY)); await wait(0.5); note("after the click"); shot("pdf-7")
                }
            }
            try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("scroll.txt"), atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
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
