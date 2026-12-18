import AppKit
import Foundation

let home = ProcessInfo.processInfo.environment["DSH_OVERLAY_HOME"]
    ?? NSString(string: "~/Library/Application Support/dsh-session-overlay").expandingTildeInPath
let statePath = home + "/state.json"
let posPath = home + "/overlay-pos.json"
let actionPath = home + "/action.json"
let resultPath = home + "/action-result.json"
let refreshFlag = home + "/refresh.flag"
let configPath = home + "/overlay-config.json"

let DEFAULT_W: CGFloat = 380
let HEADER_H: CGFloat = 24
let ROW_H: CGFloat = 50
let WIDTH_PRESETS: [CGFloat] = [300, 380, 480]
let EDGE_COLLAPSE_PT: CGFloat = 24

func loadJSON(_ path: String) -> [String: Any]? {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
    return o
}
func saveJSON(_ obj: [String: Any], _ path: String) {
    if let d = try? JSONSerialization.data(withJSONObject: obj) { try? d.write(to: URL(fileURLWithPath: path)) }
}
func fmtTok(_ v: Any?) -> String {
    let n = (v as? NSNumber)?.intValue ?? 0
    return n >= 1000 ? String(format: "%.1fk", Double(n) / 1000.0) : String(n)
}
func fmtRun(_ v: Any?) -> String {
    let s = max(0, (v as? NSNumber)?.intValue ?? 0)
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    return String(format: "%dh%02dm", s / 3600, (s / 60) % 60)
}
let STATE_TEXT: [String: String] = ["running": "执行中", "waiting": "等待确认", "error": "异常", "idle": "空闲"]
func stateColor(_ st: String) -> NSColor {
    switch st {
    case "running": return NSColor(calibratedRed: 0.47, green: 0.84, blue: 0.63, alpha: 1)
    case "waiting": return NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1)
    case "error": return NSColor(calibratedRed: 0.90, green: 0.48, blue: 0.48, alpha: 1)
    default: return NSColor(calibratedRed: 0.62, green: 0.70, blue: 0.80, alpha: 1)
    }
}

class OptionButton: NSButton {
    var sessionId = ""
    var callId = ""
    var questionId = ""
    var label = ""
    var multi = false
    var immediate = false
    var selected = false
    var pendingKey = ""
}
class SubmitButton: NSButton {
    var sessionId = ""
    var callId = ""
    var questionIds: [String] = []
    var pendingKey = ""
}
class SessionRowView: NSStackView {
    var sessionId = ""
    var sessionTitle = ""
    override var mouseDownCanMoveWindow: Bool { return true }
}
class ApprovalButton: NSButton {
    var key = ""
    var outcome = ""
    var sessionId = ""
    var ui = "A"
    var requestId = ""
    var optionId = ""
}
class DragView: NSView {
    var controller: Controller?
    override var mouseDownCanMoveWindow: Bool { return true }
}
class DragStack: NSStackView {
    override var mouseDownCanMoveWindow: Bool { return true }
}
class DragLabel: NSTextField {
    override var mouseDownCanMoveWindow: Bool { return true }
}
class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { return true }
}

class Controller: NSObject {
    let app = NSApplication.shared
    var win: NSWindow!
    var host: DragView!
    var stack: NSStackView!
    var stackWidthConstraint: NSLayoutConstraint!
    var builtSig = ""
    var metaLabels: [String: NSTextField] = [:]
    var selections: [String: Set<String>] = [:]
    var W: CGFloat = DEFAULT_W
    var anchor = "topRight"          // topRight | topLeft | bottomRight | bottomLeft | free
    var lockPosition = false
    var style = "border"             // border | transparent | plain
    var blurView: NSVisualEffectView?
    var edgeCollapse = true
    var collapsed = false
    var expandedH: CGFloat = HEADER_H
    var dragOrigin: NSPoint = .zero
    var dragStart: NSPoint = .zero
    var dragging = false
    var didDrag = false              // 本次按下是否真的拖动过（>8pt），区分点击/拖动
    var isRepositioning = false
    var readyForMove = false
    var pendingRow: SessionRowView?
    var pressPoint: NSPoint = .zero
    var tickCount = 0
    var runStart: [String: Date] = [:]   // 运行时长本地计时：sessionId -> 本轮开始 running 的时间
    // 已为哪些审批自动展开过：避免用户手动收起后，同一审批反复强制展开
    var autoExpandedFor = Set<String>()
    var expanded = false                 // 列表展开态：临时态，不写入配置
    var preExpandOrigin: NSPoint?        // 列表展开前的窗口原点，收起时恢复

    func key(_ sid: String, _ callId: String, _ qid: String) -> String { "\(sid)|\(callId)|\(qid)" }

    func build() {
        app.setActivationPolicy(.accessory)
        loadConfig()
        win = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: HEADER_H),
                        styleMask: .borderless, backing: .buffered, defer: false)
        win.level = .floating
        win.isOpaque = false
        win.hasShadow = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary]
        win.isMovableByWindowBackground = true
        win.delegate = self

        host = DragView(frame: NSRect(x: 0, y: 0, width: W, height: HEADER_H))
        host.controller = self
        stack = DragStack()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        // 透明主题的背景模糊层：垫在 stack 底下，由 applyStyle 按主题显隐
        let blur = NSVisualEffectView(frame: host.bounds)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        blur.isHidden = true
        host.addSubview(blur)
        blurView = blur
        host.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            stack.topAnchor.constraint(equalTo: host.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: W),
        ])
        stackWidthConstraint = stack.constraints.first { $0.firstAttribute == .width }
        win.contentView = host
        applyStyle()

        isRepositioning = true
        if let pos = loadJSON(posPath), let x = pos["x"] as? Double, let y = pos["y"] as? Double, anchor == "free" {
            // 仅 free 模式恢复上次坐标；固定模式以 config.anchor 为准
            win.setFrameOrigin(NSPoint(x: x, y: y))
        } else if let scr = NSScreen.main {
            let f = scr.visibleFrame
            win.setFrameOrigin(anchorOrigin(anchor, in: f, height: HEADER_H))
        }
        isRepositioning = false
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        app.delegate = self
    }

    func anchorOrigin(_ a: String, in f: NSRect, height h: CGFloat) -> NSPoint {
        switch a {
        case "topLeft":    return NSPoint(x: f.minX + 16, y: f.maxY - h - 8)
        case "bottomRight":return NSPoint(x: f.maxX - W - 16, y: f.minY + 8)
        case "bottomLeft": return NSPoint(x: f.minX + 16, y: f.minY + 8)
        case "free":       return NSPoint(x: f.maxX - W - 16, y: f.maxY - h - 8)
        default:           return NSPoint(x: f.maxX - W - 16, y: f.maxY - h - 8) // topRight
        }
    }

    func loadConfig() {
        var cfg: [String: Any] = [
            "width": Double(DEFAULT_W), "anchor": "topRight", "lockPosition": false,
            "style": "border", "edgeCollapse": true, "collapsed": false
        ]
        if let d = loadJSON(configPath) { for (k, v) in d { cfg[k] = v } }
        let w = CGFloat((cfg["width"] as? NSNumber)?.doubleValue ?? Double(DEFAULT_W))
        W = max(260, min(560, w))
        anchor = (cfg["anchor"] as? String) ?? "topRight"
        lockPosition = (cfg["lockPosition"] as? Bool) ?? false
        win?.isMovableByWindowBackground = !lockPosition
        style = (cfg["style"] as? String) ?? "border"
        edgeCollapse = (cfg["edgeCollapse"] as? Bool) ?? true
        collapsed = (cfg["collapsed"] as? Bool) ?? false
    }

    var configSig = ""
    func checkConfigChange() {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: configPath)) else { return }
        let sig = String(data: d, encoding: .utf8) ?? ""
        guard sig != configSig else { return }
        let first = configSig.isEmpty
        configSig = sig
        if first { loadConfig(); return }
        let oldW = W, oldStyle = style, oldCollapsed = collapsed, oldAnchor = anchor
        loadConfig(); applyStyle()
        if W != oldW || style != oldStyle || collapsed != oldCollapsed || anchor != oldAnchor || lockPosition {
            rebuild(force: true)
        } else { builtSig = "" }
    }

    func saveConfig() {
        saveJSON(["width": Double(W), "anchor": anchor, "lockPosition": lockPosition,
                  "style": style, "edgeCollapse": edgeCollapse, "collapsed": collapsed], configPath)
        // 同步 configSig，避免下一拍 checkConfigChange 把「自己刚写的配置」当成外部改动
        // 而二次 rebuild(force:true)（无 keepPosition）导致固定/展开时跳边角。
        if let d = try? Data(contentsOf: URL(fileURLWithPath: configPath)) {
            configSig = String(data: d, encoding: .utf8) ?? ""
        }
    }

    @objc func cycleWidth() {
        let cur = W
        let next = WIDTH_PRESETS.first { $0 > cur + 1 } ?? WIDTH_PRESETS[0]
        W = next
        saveConfig()
        // 尺寸切换只改宽度，保留当前位置；否则会重新锚定跳回边角。
        rebuild(force: true, keepPosition: true)
    }

    func applyStyle() {
        guard let h = host else { return }
        stackWidthConstraint?.constant = W
        h.wantsLayer = true
        let baseColor = NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.93)
        blurView?.isHidden = (style != "transparent")
        if style == "transparent" {
            // 透明版：圆角 + 12% 白边 + 截图同款深灰半透明底（#2B2B2B）+ 轻毛玻璃
            blurView?.alphaValue = 0.3
            h.layer?.cornerRadius = 12
            h.layer?.borderWidth = 1
            h.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
            h.layer?.backgroundColor = NSColor(calibratedWhite: 40.0 / 255.0, alpha: 0.72).cgColor
            h.layer?.masksToBounds = true
            win.backgroundColor = .clear
        } else if style == "border" {
            // 细边框 + 圆角 + 底色填充
            h.layer?.cornerRadius = 12
            h.layer?.borderWidth = 1
            h.layer?.borderColor = NSColor(white: 1, alpha: 0.12).cgColor
            h.layer?.backgroundColor = baseColor.cgColor
            h.layer?.masksToBounds = true
            win.backgroundColor = .clear
        } else {
            // plain：无圆角无边框
            h.layer?.cornerRadius = 0
            h.layer?.borderWidth = 0
            h.layer?.backgroundColor = nil
            h.layer?.masksToBounds = false
            win.backgroundColor = baseColor
        }
    }

    @objc func toggleCollapse() {
        collapsed = !collapsed
        expanded = false
        preExpandOrigin = nil
        saveConfig()
        rebuild(force: true, keepPosition: true)
    }

    @objc func toggleExpanded() {
        guard !collapsed else { return }
        if !expanded { preExpandOrigin = win.frame.origin }
        let topY = win.frame.maxY
        expanded.toggle()
        rebuild(force: true, keepPosition: true)
        isRepositioning = true
        if expanded {
            win.setFrameOrigin(expandOrigin(topY: topY, height: win.frame.height))
        } else {
            if let o = preExpandOrigin { win.setFrameOrigin(o) }
            preExpandOrigin = nil
        }
        isRepositioning = false
    }

    /// 展开态定位：顶边固定、向下生长；只有当新底边会掉出「顶边所在屏幕」的可见区时，
    /// 才改为底边贴该屏可见区底部、向上生长。任何情况下都不把窗口挪到另一块屏幕。
    func expandOrigin(topY: CGFloat, height h: CGFloat) -> NSPoint {
        let x = win.frame.origin.x
        var y = topY - h
        let screens = NSScreen.screens
        // 顶边所在屏幕优先；顶边落在屏幕缝隙时，取与窗口交集面积最大的那块。
        let topPoint = NSPoint(x: x + W / 2, y: topY - 1)
        func overlap(_ s: NSScreen) -> CGFloat {
            let r = s.visibleFrame.intersection(win.frame)
            if r.isNull || r.isEmpty { return 0 }
            return r.width * r.height
        }
        let owner = screens.first { $0.visibleFrame.contains(topPoint) }
            ?? screens.max(by: { overlap($0) < overlap($1) })
        if let f = owner?.visibleFrame {
            if y < f.minY + 2 {
                // 向下生长会掉出该屏可见区：底边贴底，改为向上生长
                y = f.minY + 2
            }
            if y + h > f.maxY - 2 {
                // 窗口比可见区还高（多行 + 审批卡）：兜底夹回屏内
                y = max(f.minY + 2, f.maxY - h - 2)
            }
        }
        return NSPoint(x: x, y: y)
    }

    @objc func toggleLock() {
        lockPosition = !lockPosition
        win.isMovableByWindowBackground = !lockPosition
        saveConfig()
        rebuild(force: true, keepPosition: true)
    }

    @objc func cycleStyle() {
        let order = ["border", "transparent", "plain"]
        let idx = order.firstIndex(of: style) ?? 0
        style = order[(idx + 1) % order.count]
        saveConfig()
        applyStyle()
        // 主题切换也会影响 rebuild，同样保留当前位置，不重新锚定到边角。
        rebuild(force: true, keepPosition: true)
    }

    func headerButton(_ title: String, _ action: Selector, highlight: Bool = false) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.font = NSFont.systemFont(ofSize: 12)
        b.contentTintColor = NSColor(calibratedWhite: 0.85, alpha: 1)
        b.widthAnchor.constraint(equalToConstant: 24).isActive = true
        return b
    }

    /// 列表提示行按钮（「还有 N 个会话未显示 · 点击展开」/「收起（共 N 个会话）」）：
    /// 无边框、左对齐，正文视觉重量与原先的提示标签一致。
    func hintButton(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.isBordered = false
        b.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        b.contentTintColor = NSColor(calibratedWhite: 0.6, alpha: 1)
        b.alignment = .left
        b.widthAnchor.constraint(lessThanOrEqualToConstant: W - 24).isActive = true
        return b
    }

    func signalRefresh() {
        try? Data().write(to: URL(fileURLWithPath: refreshFlag))
    }

    @objc func optionClicked(_ sender: OptionButton) {
        let k = key(sender.sessionId, sender.callId, sender.questionId)
        var set = selections[k] ?? []
        if sender.multi {
            if set.contains(sender.label) { set.remove(sender.label) } else { set.insert(sender.label) }
        } else {
            set = [sender.label]
        }
        selections[k] = set
        if sender.immediate && !sender.multi {
            send(sender.sessionId, sender.callId, [(sender.questionId, [sender.label])], sender.pendingKey)
            signalRefresh()
        } else {
            builtSig = ""
        }
    }

    @objc func approvalClicked(_ sender: ApprovalButton) {
        var obj: [String: Any]
        if sender.ui == "B" {
            // B 类（NTR）：走 /acp/permission/respond RPC，请求 id 从 key 反推（key = "acp:"+requestId）
            let rid = sender.key.hasPrefix("acp:") ? String(sender.key.dropFirst(4)) : sender.requestId
            obj = ["type": "acp", "requestId": rid,
                   "optionId": sender.optionId,
                   "at": Date().timeIntervalSince1970 * 1000]
        } else {
            // A 类（DSH 原生）：PendingApproval.answer
            obj = ["type": "approval", "key": sender.key,
                   "decision": sender.outcome == "allowed-once" ? "allowed-once" : "rejected",
                   "at": Date().timeIntervalSince1970 * 1000]
        }
        saveJSON(obj, actionPath)
        builtSig = ""
        sender.isEnabled = false
        sender.title = "已发送"
        signalRefresh()
    }

    @objc func submitClicked(_ sender: SubmitButton) {
        var answers: [(String, [String])] = []
        for qid in sender.questionIds {
            let k = key(sender.sessionId, sender.callId, qid)
            let sel = Array(selections[k] ?? []).sorted()
            if sel.isEmpty { return }
            answers.append((qid, sel))
        }
        send(sender.sessionId, sender.callId, answers, sender.pendingKey)
        signalRefresh()
    }

    func send(_ sid: String, _ callId: String, _ answers: [(String, [String])], _ key: String = "") {
        let arr: [[String: Any]] = answers.map { ["id": $0.0, "selected": $0.1] }
        saveJSON(["type": "answer", "key": key, "agentId": sid, "callId": callId,
                  "at": Date().timeIntervalSince1970 * 1000,
                  "answer": ["answers": arr]], actionPath)
        builtSig = ""
        updateSoon()
    }

    func updateSoon() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.rebuild(force: true, keepPosition: true) } }

    func clear() {
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        metaLabels.removeAll()
    }

    func addLabel(_ text: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, maxWidth: CGFloat? = nil, lines: Int = 1) -> NSTextField {
        let l = DragLabel()
        l.stringValue = text
        l.isEditable = false
        l.isSelectable = false
        l.isBezeled = false
        l.isBordered = false
        l.drawsBackground = false
        l.font = NSFont.systemFont(ofSize: size, weight: weight)
        l.textColor = color
        l.lineBreakMode = .byTruncatingTail
        l.maximumNumberOfLines = lines
        if let mw = maxWidth {
            l.preferredMaxLayoutWidth = mw
            l.widthAnchor.constraint(lessThanOrEqualToConstant: mw).isActive = true
            l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        return l
    }

    func styleOption(_ b: OptionButton) {
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = (b.selected ? NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
                                                : NSColor(calibratedRed: 0.18, green: 0.23, blue: 0.31, alpha: 1)).cgColor
        b.layer?.cornerRadius = 6
        b.contentTintColor = NSColor(calibratedWhite: 0.96, alpha: 1)
        b.font = NSFont.systemFont(ofSize: 11)
        b.alignment = .left
        b.heightAnchor.constraint(equalToConstant: 24).isActive = true
        b.widthAnchor.constraint(lessThanOrEqualToConstant: W - 24).isActive = true
    }

    func metaText(_ s: [String: Any]) -> String {
        let stt = s["state"] as? String ?? "idle"
        let src = s["source"] as? String ?? ""
        let rawModel = (s["model"] as? String ?? "").isEmpty ? "未知模型" : (s["model"] as? String ?? "")
        let head = rawModel.components(separatedBy: "@").first ?? rawModel
        let baseModel = head.isEmpty ? rawModel : head
        let model = baseModel.count > 14 ? String(baseModel.prefix(13)) + "…" : baseModel
        let mt = src == "heartbeat" ? "心跳源（RPC 未连）" : model
        var parts: [String] = [mt, STATE_TEXT[stt] ?? stt]
        if let sid = s["id"] as? String, (s["running"] as? Bool ?? false), let start = runStart[sid] {
            // 不足 1 秒不显示，避免出现「运行 0s」这种看起来像假数据的读数。
            let secs = Int(Date().timeIntervalSince(start))
            if secs >= 1 { parts.append("运行 \(fmtRun(secs))") }
        }
        if src != "heartbeat" {
            parts.append("seq \(s["seq"] as? Int ?? 0)")
            parts.append("\(fmtTok(s["tokens"])) tok")
        }
        return parts.joined(separator: " · ")
    }

    // 「主会话/独立行」判定：parentId 为空、父不在本次列表、或父本身不是主会话
    // （多层子会话按独立行处理，绝不丢行）。depth 上限兜底防 parentId 成环。
    func isPrimarySession(_ s: [String: Any], byId: [String: [String: Any]], depth: Int = 0) -> Bool {
        let pid = s["parentId"] as? String ?? ""
        if pid.isEmpty { return true }
        guard let p = byId[pid] else { return true }
        if depth >= 8 { return true }
        return !isPrimarySession(p, byId: byId, depth: depth + 1)
    }

    func sessionsById(_ sessions: [[String: Any]]) -> [String: [String: Any]] {
        var m: [String: [String: Any]] = [:]
        for s in sessions { if let id = s["id"] as? String { m[id] = s } }
        return m
    }

    // 分组排序：主会话（parentId 为空，或父会话不在本次列表里）按 running 优先 →
    // updatedAt 倒序 → id 升序；每个主会话后面紧跟它的子会话（按 spawnAt 升序，
    // 缺失/非数值时回退 updatedAt 升序 → id 升序，有 spawnAt 的排在前面）。
    func orderedSessions(_ sessions: [[String: Any]]) -> [[String: Any]] {
        let byId = sessionsById(sessions)
        func parentId(_ s: [String: Any]) -> String { s["parentId"] as? String ?? "" }
        func isPrimary(_ s: [String: Any]) -> Bool { isPrimarySession(s, byId: byId) }
        func spawnAt(_ s: [String: Any]) -> Double? {
            guard let n = s["spawnAt"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
            return n.doubleValue
        }
        let primary = sessions.filter(isPrimary).sorted { a, b in
            let ar = a["running"] as? Bool ?? false
            let br = b["running"] as? Bool ?? false
            if ar != br { return ar }
            let au = (a["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            let bu = (b["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            if au != bu { return au > bu }
            return (a["id"] as? String ?? "") < (b["id"] as? String ?? "")
        }
        var childrenByParent: [String: [[String: Any]]] = [:]
        for s in sessions where !isPrimary(s) {
            childrenByParent[parentId(s), default: []].append(s)
        }
        var ordered: [[String: Any]] = []
        for p in primary {
            ordered.append(p)
            let children = (childrenByParent[p["id"] as? String ?? ""] ?? []).sorted { a, b in
                let asAt = spawnAt(a)
                let bsAt = spawnAt(b)
                if let x = asAt, let y = bsAt {
                    if x != y { return x < y }
                } else if asAt != nil {
                    return true
                } else if bsAt != nil {
                    return false
                }
                let au = (a["updatedAt"] as? NSNumber)?.doubleValue ?? 0
                let bu = (b["updatedAt"] as? NSNumber)?.doubleValue ?? 0
                if au != bu { return au < bu }
                return (a["id"] as? String ?? "") < (b["id"] as? String ?? "")
            }
            ordered.append(contentsOf: children)
        }
        return ordered
    }

    // 默认只显示最近 4 个主会话（含父不在列表里的子会话）；分组子会话只在展开态显示。
    func displaySessions(_ sessions: [[String: Any]]) -> [[String: Any]] {
        let ordered = orderedSessions(sessions)
        if expanded { return ordered }
        let byId = sessionsById(sessions)
        return Array(ordered.filter { isPrimarySession($0, byId: byId) }.prefix(4))
    }

    func structSig(_ sessions: [[String: Any]], _ offline: Bool, _ approvals: [[String: Any]]) -> String {
        var p: [String] = [offline ? "off" : "on"]
        p.append("exp:\(expanded)")
        // 把展示顺序纳入签名：仅当「选中的 4 个会话或其顺序」变化时才重建，
        // 避免 updatedAt 每次心跳变化都触发 rebuild。
        p.append("ord:" + displaySessions(sessions).map { $0["id"] as? String ?? "" }.joined(separator: ","))
        for a in approvals {
            let opts = (a["options"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ",")
            let optIds = (a["options"] as? [[String: Any]] ?? []).compactMap { $0["optionId"] as? String }.joined(separator: ",")
            p.append("apr:\(a["key"] ?? "")|\(a["sessionId"] ?? "")|\(a["ui"] ?? "")|\(a["toolName"] ?? "")|\(a["reason"] ?? "")|\(a["displayReason"] ?? "")|\(a["answered"] ?? false)|\(opts)|\(optIds)")
        }
        for s in sessions {
            p.append("\(s["id"] ?? "")|\(s["state"] ?? "")|\(s["title"] ?? "")|\(s["model"] ?? "")|\(s["source"] ?? "")|\(s["running"] ?? false)|\(s["parentId"] ?? "")|\(s["parentTitle"] ?? "")|\(s["agentName"] ?? "")|\(s["origin"] ?? "")")
            for q in (s["questions"] as? [[String: Any]] ?? []) {
                let opts = (q["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }.joined(separator: ",")
                p.append("q:\(q["callId"] ?? "")|\(q["id"] ?? "")|\(q["state"] ?? "")|\(q["multiSelect"] ?? false)|\(q["question"] ?? "")|\(opts)")
                let k = key(s["id"] as? String ?? "", q["callId"] as? String ?? "", q["id"] as? String ?? "")
                p.append("sel:\(Array(selections[k] ?? []).sorted().joined(separator: ","))")
            }
        }
        if let r = loadJSON(resultPath), let at = r["at"] as? Double, Date().timeIntervalSince1970 - at / 1000 < 8 {
            p.append("res:\(r["ok"] ?? false)|\(r["message"] ?? "")")
        }
        return p.joined(separator: "##")
    }

    func jump(to sid: String, title: String) {
        let logPath = home + "/jump-plugin.log"
        let line = "OVERLAY CLICK -> \(sid) (\(title))\n"
        if let h = FileHandle(forWritingAtPath: logPath) {
            try? h.seek(toOffset: UInt64(h.seekToEnd()))
            try? h.write(contentsOf: line.data(using: .utf8) ?? Data())
            try? h.close()
        } else { try? line.write(toFile: logPath, atomically: true, encoding: .utf8) }
        DshSessionJumper.jump(to: sid, title: title)
    }

    func installDragMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self = self, event.window === self.win else { return event }
            if event.type == .leftMouseDown {
                let pt = self.host.convert(event.locationInWindow, from: nil)
                var v = self.host.hitTest(pt)
                self.pendingRow = nil
                while let cur = v {
                    if cur is NSButton { return event }
                    if let row = cur as? SessionRowView { self.pendingRow = row }
                    v = cur.superview
                }
                self.dragging = true
                self.didDrag = false
                self.pressPoint = NSEvent.mouseLocation
                self.dragStart = self.pressPoint
                self.dragOrigin = self.win.frame.origin
                return nil
            }
            if self.dragging && event.type == .leftMouseDragged {
                if self.lockPosition { return nil }
                let p = NSEvent.mouseLocation
                if hypot(p.x - self.pressPoint.x, p.y - self.pressPoint.y) > 8 {
                    self.pendingRow = nil
                    self.didDrag = true
                }
                self.isRepositioning = true
                self.win.setFrameOrigin(NSPoint(x: self.dragOrigin.x + p.x - self.dragStart.x,
                                                y: self.dragOrigin.y + p.y - self.dragStart.y))
                self.isRepositioning = false
                return nil
            }
            if self.dragging && event.type == .leftMouseUp {
                if let row = self.pendingRow, !row.sessionId.isEmpty {
                    self.jump(to: row.sessionId, title: row.sessionTitle)
                } else if event.clickCount >= 2 && !self.didDrag {
                    // 双击窗口空白处展开/收起，与 ▾/▸ 按钮同一套逻辑（keepPosition 不跳边角）
                    self.toggleCollapse()
                }
                self.pendingRow = nil
                self.dragging = false
                // 只有真实拖动（>8pt）才改 anchor / 贴边收起 / 记忆位置。
                // 单击会话行（didDrag=false）只跳转，窗口留在原地、不收起、不跳边角。
                if !self.lockPosition && self.didDrag {
                    self.anchor = "free"
                    // 展开态下用户拖动过：收起时留在拖到的位置，而不是跳回展开前的原点。
                    if self.expanded { self.preExpandOrigin = self.win.frame.origin }
                    self.savePos()
                }
                return nil
            }
            return event
        }
    }

    func savePos() {
        saveJSON(["x": Double(win.frame.origin.x), "y": Double(win.frame.origin.y), "anchor": anchor], posPath)
    }

    func styleApprovalButton(_ b: ApprovalButton, allow: Bool) {
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = (allow
            ? NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
            : NSColor(calibratedRed: 0.45, green: 0.22, blue: 0.22, alpha: 1)).cgColor
        b.layer?.cornerRadius = 6
        b.contentTintColor = NSColor(calibratedWhite: 0.96, alpha: 1)
        b.font = NSFont.systemFont(ofSize: 11)
        b.heightAnchor.constraint(equalToConstant: 24).isActive = true
        b.widthAnchor.constraint(lessThanOrEqualToConstant: 90).isActive = true
    }

    /// 渲染一组审批卡片到 stack，返回新增高度。
    /// 按 sessionId 分组后放到所属会话行旁边，避免统一置顶让人误以为是第一个会话的审批。
    /// 估算文本在给定宽度下的行数（上限 cap），用于审批理由自适应高度。
    func approxLines(_ text: String, size: CGFloat, width: CGFloat, cap: Int) -> Int {
        let font = NSFont.systemFont(ofSize: size, weight: .regular)
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font], context: nil)
        let lh = max(1, font.ascender - font.descender + font.leading)
        return max(1, min(cap, Int(ceil(rect.height / lh))))
    }

    func renderApprovalCards(_ list: [[String: Any]], into stack: NSStackView) -> CGFloat {
        var added: CGFloat = 0
        for a in list.prefix(2) {
            let ui = a["ui"] as? String ?? "A"
            let tool = (a["toolName"] as? String ?? "工具").trimmingCharacters(in: .whitespacesAndNewlines)
            let reasonText = (a["displayReason"] as? String ?? a["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let answered = a["answered"] as? Bool ?? false
            let badge = answered ? "✓ 已处理" : (ui == "B" ? "🔧 工具审批" : "⚠ 权限确认")
            stack.addArrangedSubview(addLabel(badge + " · " + tool, size: 11, weight: .semibold,
                                              color: NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1), maxWidth: W - 24))
            added += 24
            if !reasonText.isEmpty {
                // 行数按内容自适应（上限 8 行），避免长审批理由被截成省略号看不到
                let cap = 8
                let n = approxLines(reasonText, size: 10, width: W - 24, cap: cap)
                let rl = addLabel(reasonText, size: 10, weight: .regular,
                                  color: NSColor(calibratedWhite: 0.88, alpha: 1), maxWidth: W - 24, lines: n)
                rl.maximumNumberOfLines = n
                rl.lineBreakMode = .byWordWrapping
                stack.addArrangedSubview(rl)
                added += CGFloat(n) * 14 + 8
            }
            let btnRow = NSStackView()
            btnRow.orientation = .horizontal
            btnRow.spacing = 8
            if ui == "B" {
                for o in (a["options"] as? [[String: Any]] ?? []).prefix(3) {
                    let b = ApprovalButton(title: (o["name"] as? String ?? "Allow"), target: self, action: #selector(approvalClicked(_:)))
                    b.ui = "B"; b.key = a["key"] as? String ?? ""; b.requestId = a["requestId"] as? String ?? ""; b.optionId = o["optionId"] as? String ?? ""
                    styleApprovalButton(b, allow: true); b.isEnabled = !answered; btnRow.addArrangedSubview(b)
                }
                let c = ApprovalButton(title: "取消", target: self, action: #selector(approvalClicked(_:)))
                c.ui = "B"; c.key = a["key"] as? String ?? ""; c.requestId = a["requestId"] as? String ?? ""
                styleApprovalButton(c, allow: false); c.isEnabled = !answered; btnRow.addArrangedSubview(c)
            } else {
                for (label, outcome) in [("允许一次", "allowed-once"), ("拒绝", "rejected")] {
                    let b = ApprovalButton(title: label, target: self, action: #selector(approvalClicked(_:)))
                    b.ui = "A"; b.key = a["key"] as? String ?? ""; b.outcome = outcome
                    styleApprovalButton(b, allow: outcome == "allowed-once"); b.isEnabled = !answered; btnRow.addArrangedSubview(b)
                }
            }
            stack.addArrangedSubview(btnRow)
            added += 30
        }
        return added
    }

    func rebuild(force: Bool = false, keepPosition: Bool = false) {
        guard let st = loadJSON(statePath) else { return }
        let sessions = st["sessions"] as? [[String: Any]] ?? []
        let offline = st["offline"] as? Bool ?? false
        let approvals = st["approvals"] as? [[String: Any]] ?? []
        let shownSessions = displaySessions(sessions)
        let sig = structSig(sessions, offline, approvals)
        if !force && sig == builtSig { return }
        builtSig = sig
        clear()

        let runningCount = sessions.filter { $0["running"] as? Bool ?? false }.count
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        header.addArrangedSubview(addLabel(offline ? "DSH · 未连接" : (runningCount > 0 ? "DSH · \(runningCount) 个运行中" : "DSH · 空闲"),
                                          size: 12, weight: .semibold,
                                          color: offline ? stateColor("error") : NSColor(calibratedWhite: 0.95, alpha: 1)))
        header.addArrangedSubview(headerButton(lockPosition ? "🔒" : "🔓", #selector(toggleLock)))
        header.addArrangedSubview(headerButton("◐", #selector(cycleStyle)))
        header.addArrangedSubview(headerButton("⇔", #selector(cycleWidth)))
        header.addArrangedSubview(headerButton(collapsed ? "▸" : "▾", #selector(toggleCollapse)))
        stack.addArrangedSubview(header)
        var shown = 0
        let limit = expanded ? sessions.count : 4

        if !collapsed {
        // 审批按所属会话分组：卡片紧贴对应会话行，不再统一堆在最上方。
        // sessionId 缺失或对应会话未进入展示列表时，仍置顶兜底，避免漏显。
        let shownIds = Set(shownSessions.compactMap { $0["id"] as? String })
        var approvalsBySid: [String: [[String: Any]]] = [:]
        var orphanApprovals: [[String: Any]] = []
        for a in approvals {
            let sid = a["sessionId"] as? String ?? ""
            if sid.isEmpty || !shownIds.contains(sid) {
                orphanApprovals.append(a)
            } else {
                approvalsBySid[sid, default: []].append(a)
            }
        }
        _ = renderApprovalCards(orphanApprovals, into: stack)
        let byId = sessionsById(sessions)

        for s in shownSessions {
            let sid = s["id"] as? String ?? ""
            // 该会话的审批卡片放在会话信息行上方，位置与所属会话一致。
            _ = renderApprovalCards(approvalsBySid[sid] ?? [], into: stack)
            let qs = s["questions"] as? [[String: Any]] ?? []

            if !qs.isEmpty && shown < limit {
                // group by callId, render the first pending batch fully
                var order: [String] = []
                var groups: [String: [[String: Any]]] = [:]
                for q in qs {
                    let cid = q["callId"] as? String ?? ""
                    if groups[cid] == nil { groups[cid] = []; order.append(cid) }
                    groups[cid]!.append(q)
                }
                if let batchId = order.first, let items = groups[batchId] {
                    let singleSimple = items.count == 1 && !(items[0]["multiSelect"] as? Bool ?? false)
                    for (idx, q) in items.enumerated() {
                        let qid = q["id"] as? String ?? ""
                        let k = key(sid, batchId, qid)
                        let sel = selections[k] ?? []
                        let raw = (q["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let prefix = items.count > 1 ? "\(idx + 1)/\(items.count) " : ""
                        let head = addLabel("⚠ " + prefix + (raw.isEmpty ? "需要确认" : raw), size: 11, weight: .medium,
                                            color: NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1),
                                            maxWidth: W - 24, lines: 2)
                        stack.addArrangedSubview(head)
                        for o in (q["options"] as? [[String: Any]] ?? []).prefix(5) {
                            let label = o["label"] as? String ?? ""
                            let b = OptionButton(title: (sel.contains(label) ? "✓ " : "") + label,
                                                 target: self, action: #selector(optionClicked(_:)))
                            b.sessionId = sid
                            b.callId = batchId
                            b.pendingKey = q["key"] as? String ?? ""
                            b.questionId = qid
                            b.label = label
                            b.multi = q["multiSelect"] as? Bool ?? false
                            b.immediate = singleSimple
                            b.selected = sel.contains(label)
                            styleOption(b)
                            stack.addArrangedSubview(b)
                        }
                    }
                    if !singleSimple {
                        let sb = SubmitButton(title: "提交审批", target: self, action: #selector(submitClicked(_:)))
                        sb.sessionId = sid
                        sb.callId = batchId
                        sb.pendingKey = items.first?["key"] as? String ?? ""
                        sb.questionIds = items.map { $0["id"] as? String ?? "" }
                        let ready = items.allSatisfy { !((selections[key(sid, batchId, $0["id"] as? String ?? "")] ?? []).isEmpty) }
                        sb.isBordered = false
                        sb.wantsLayer = true
                        sb.layer?.backgroundColor = (ready ? NSColor(calibratedRed: 0.20, green: 0.55, blue: 0.38, alpha: 1)
                                                          : NSColor(calibratedRed: 0.25, green: 0.27, blue: 0.30, alpha: 1)).cgColor
                        sb.layer?.cornerRadius = 6
                        sb.contentTintColor = NSColor(calibratedWhite: ready ? 0.98 : 0.6, alpha: 1)
                        sb.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
                        sb.isEnabled = ready
                        sb.heightAnchor.constraint(equalToConstant: 26).isActive = true
                        sb.widthAnchor.constraint(equalToConstant: 110).isActive = true
                        stack.addArrangedSubview(sb)
                    }
                }
            }

            if shown >= limit { break }
            shown += 1
            let stt = s["state"] as? String ?? "idle"
            let rawTitle = s["title"] as? String ?? "untitled"
            let sidFull = s["id"] as? String ?? ""
            let sidPrefix = String(sidFull.prefix(6))
            let parentId = s["parentId"] as? String ?? ""
            let parentTitle = s["parentTitle"] as? String ?? ""
            let agentName = s["agentName"] as? String ?? ""
            let isChild = !parentId.isEmpty
            // 只有「直接挂在主会话下」的子会话才缩进并只显示 agentName；
            // 父不在列表、或父本身是子会话（多层）时按独立行处理，保留完整归属行。
            let isGroupedChild = isChild && !isPrimarySession(s, byId: byId)
            let indent: CGFloat = isGroupedChild ? 12 : 0
            let labelWidth = W - 24 - indent
            // 插件端在会话没有标题时会把 id 当标题回填（client.js: text(s.title) || id），
            // 所以「标题 == id」和「标题是完整 UUID」都按未命名处理。
            let isIdFallback = !sidFull.isEmpty && rawTitle == sidFull
            let isUUID = rawTitle.range(of: "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$", options: .regularExpression) != nil
            let title = (rawTitle.isEmpty || isUUID || isIdFallback) ? (sidPrefix.isEmpty ? "未命名会话" : "未命名会话 · \(sidPrefix)") : rawTitle
            let tl = addLabel(isChild ? "↳ " + title : title, size: 12, weight: .semibold, color: NSColor(calibratedWhite: 0.95, alpha: 1), maxWidth: labelWidth)
            let ml = addLabel(metaText(s), size: 10, weight: .regular, color: stateColor(stt), maxWidth: labelWidth)
            metaLabels[sid] = ml
            var rowViews: [NSView] = [tl]
            if isGroupedChild {
                // 父行在同屏：只显示 agentName（空则不显示第二行）。
                if !agentName.isEmpty {
                    rowViews.append(addLabel(agentName, size: 10, weight: .regular,
                                             color: NSColor(calibratedWhite: 0.6, alpha: 1), maxWidth: labelWidth))
                }
            } else if isChild {
                // 父标题缺失时用父 id 兜底；`session-<uuid>` 形式先去掉前缀再取前 6 位，
                // 否则只会显示 "session" 这种没有辨识度的片段。
                let pidBody = parentId.hasPrefix("session-") ? String(parentId.dropFirst(8)) : parentId
                let parentLabel = parentTitle.isEmpty ? String(pidBody.prefix(6)) : parentTitle
                // 父本身是子会话（多层委派）时不能叫「主会话」，否则归属指错。
                let parentIsChild = !((byId[parentId]?["parentId"] as? String) ?? "").isEmpty
                let attribution = (parentIsChild ? "父会话 " : "主会话 ") + parentLabel + (agentName.isEmpty ? "" : " · " + agentName)
                rowViews.append(addLabel(attribution, size: 10, weight: .regular,
                                         color: NSColor(calibratedWhite: 0.6, alpha: 1), maxWidth: labelWidth))
            }
            rowViews.append(ml)
            let row = SessionRowView(views: rowViews)
            row.sessionId = sid
            row.sessionTitle = title
            if isGroupedChild { row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0) }
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 2
            row.widthAnchor.constraint(lessThanOrEqualToConstant: W - 20).isActive = true
            stack.addArrangedSubview(row)
        }

        let hidden = sessions.count - shownSessions.count
        if !sessions.isEmpty, expanded || hidden > 0 {
            let hint = expanded ? "收起（共 \(sessions.count) 个会话）" : "还有 \(hidden) 个会话未显示 · 点击展开"
            stack.addArrangedSubview(hintButton(hint, #selector(toggleExpanded)))
        }

        if sessions.isEmpty {
            stack.addArrangedSubview(addLabel("暂无活动会话", size: 11, weight: .regular, color: NSColor(calibratedWhite: 0.6, alpha: 1)))
        }

        if let r = loadJSON(resultPath), let at = r["at"] as? Double,
           Date().timeIntervalSince1970 - at / 1000 < 8, (r["ok"] as? Bool) != true {
            stack.addArrangedSubview(addLabel("审批发送失败", size: 11, weight: .semibold, color: stateColor("error")))
            stack.addArrangedSubview(addLabel(String((r["message"] as? String ?? "发送失败").prefix(140)), size: 9,
                                              weight: .regular, color: stateColor("error"), maxWidth: W - 24, lines: 2))
        }
        } // end if !collapsed

        // 用真实布局高度决定窗口尺寸，避免手算 ROW_H 偏大导致底部留白。
        // 必须先布局 stack 再取 fittingSize；收起态保留一个 header 的高度。
        host.layoutSubtreeIfNeeded()
        let measured = collapsed ? HEADER_H + 16 : stack.fittingSize.height + 20
        let newH = max(HEADER_H + 16, min(measured, (NSScreen.main?.visibleFrame.height ?? 900) - 40))
        if !collapsed { expandedH = newH }
        let topY = win.frame.maxY
        isRepositioning = true
        stackWidthConstraint.constant = W
        win.setContentSize(NSSize(width: W, height: newH))
        host.frame = NSRect(x: 0, y: 0, width: W, height: newH)
        if let scr = NSScreen.main, !keepPosition {
            // keepPosition=true（固定/展开按钮）：只改尺寸、不重新定位，窗口留在原地。
            // 智能锚定只用于宽度切换/配置热加载，固定与展开不应触发跳边角。
            let f = scr.visibleFrame
            var x: CGFloat, y: CGFloat
            if anchor == "free" {
                // 水平：按窗口中心靠左/右，固定对应边（宽度切换时另一边动，位置不跳）
                let midX = win.frame.midX
                let screenMidX = (f.minX + f.maxX) / 2
                if midX < screenMidX {
                    x = f.minX + 8
                } else {
                    x = f.maxX - W - 8
                }
                // 垂直：按窗口中心靠上/下，固定对应边
                let midY = win.frame.midY
                let screenMidY = (f.minY + f.maxY) / 2
                if midY < screenMidY {
                    // 下半区：底边固定贴 screen 底（更贴边），展开向上长、收起向下缩
                    y = f.minY + 2
                } else {
                    // 上半区：顶边固定贴 screen 顶
                    y = f.maxY - newH - 8
                }
            } else {
                // 按 anchor 重新定位，保持对应边贴合
                switch anchor {
                case "topLeft":     x = f.minX + 16; y = f.maxY - newH - 8
                case "bottomRight": x = f.maxX - W - 16; y = f.minY + 8
                case "bottomLeft":  x = f.minX + 16; y = f.minY + 8
                default:            x = f.maxX - W - 16; y = topY - newH
                }
            }
            x = max(f.minX + 4, min(x, f.maxX - W - 4))
            y = max(f.minY + 2, min(y, f.maxY - newH - 2))
            win.setFrameOrigin(NSPoint(x: x, y: y))
        }
        isRepositioning = false
    }

    func tick() {
        // DSH 存活即显示：DSH 运行则确保窗口可见，退出则隐藏（仍常驻进程，DSH 再开时自动恢复）
        let dshOn = DshSessionJumper.isDshRunning()
        if dshOn {
            if !win.isVisible { win.orderFrontRegardless() }
        } else {
            if win.isVisible { win.orderOut(nil) }
            return
        }
        checkConfigChange()
        guard let st = loadJSON(statePath) else { return }
        let sessions = st["sessions"] as? [[String: Any]] ?? []
        let offline = st["offline"] as? Bool ?? false
        let approvals = st["approvals"] as? [[String: Any]] ?? []

        // 运行时长本地计时：running 首次被观测到时开始计时，非 running 清除
        let alive = Set(sessions.compactMap { $0["id"] as? String })
        for s in sessions {
            guard let sid = s["id"] as? String else { continue }
            if s["running"] as? Bool ?? false {
                if runStart[sid] == nil { runStart[sid] = Date() }
            } else {
                runStart.removeValue(forKey: sid)
            }
        }
        runStart = runStart.filter { alive.contains($0.key) }   // 清理已消失的会话，避免字典无限增长

        // 收起态遇到新审批：自动展开让卡片可见。
        // 用 key 去重——同一条审批只自动展开一次，用户手动收起后不反复弹开；
        // 待办清空后重置去重表，迎接下一批审批。
        if collapsed {
            let pending = approvals.filter { !($0["answered"] as? Bool ?? false) }
            if pending.isEmpty {
                autoExpandedFor.removeAll()
            } else {
                let unseen = pending.compactMap { $0["key"] as? String }.filter { !autoExpandedFor.contains($0) }
                if !unseen.isEmpty {
                    autoExpandedFor.formUnion(unseen)
                    collapsed = false
                    expanded = false
                    preExpandOrigin = nil
                    saveConfig()   // 同步 configSig，避免下一拍误判外部改动而二次 rebuild 跳边角
                    rebuild(force: true, keepPosition: true)
                    return
                }
            }
        }

        let sig = structSig(sessions, offline, approvals)
        if sig != builtSig {
            // 内容驱动重建：只改尺寸不重新定位，避免空闲→活跃/审批出现时跳边角。
            rebuild(keepPosition: true)
        } else {
            for s in sessions {
                if let sid = s["id"] as? String, let lbl = metaLabels[sid] { lbl.stringValue = metaText(s) }
            }
        }
    }
}

extension Controller: NSApplicationDelegate, NSWindowDelegate {
    func windowDidMove(_ notification: Notification) {
        if isRepositioning || !readyForMove || dragging { return }
        if lockPosition { return }
        // 程序化 rebuild 也会触发 windowDidMove；不要在这里改 anchor，
        // 否则固定模式（bottomRight 等）会在展开/收起时被污染成 free。
        // 只有用户真实拖动结束（leftMouseUp）才改 anchor 为 free。
        if anchor == "free" { savePos() }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        win.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        installDragMonitor()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.readyForMove = true }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in self.tick() }
    }
}

@main struct OverlayApp {
    static func main() {
        let c = Controller()
        c.build()
        c.app.run()
    }
}
