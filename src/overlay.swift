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
let MAX_WINDOW_H: CGFloat = 520          // 窗口高度硬上限（另受屏高 × 0.5 约束）
let SUMMARY_H: CGFloat = 28              // 待办会话摘要行高
let PAGER_H: CGFloat = 26                // 问题分页行高
let VISIBLE_OPTIONS = 3                  // 每题默认最多显示的选项数
let scrollerW: CGFloat = 0                 // macOS overlay 滚动条浮在内容上，不预留宽度
let HINT_H: CGFloat = 26                   // 底部提示行高度（含上方间隔）
let TITLE_H: CGFloat = 18                  // 一行会话标题高度（12pt 标题 + 行距），默认态底部多露出的长度
let amber = NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1)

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
    var advance = false             // 多题单选：点完自动跳下一题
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
/// 待办会话的摘要行：点一下切换手风琴（不跳转）。
class SummaryRowView: SessionRowView {}
/// 审批/问题卡片顶部的会话标题：点击跳转到该会话查看完整问题。
/// 用 NSButton 而非 SessionRowView，避免被默认可视区的会话行计数误算。
class JumpTitleButton: NSButton {
    var sessionId = ""
    var sessionTitle = ""
}
class PagerButton: NSButton {
    var sessionId = ""
    var callId = ""
    var step = 0            // -1 上一题 / +1 下一题 / 0 直接跳到 gotoIndex
    var gotoIndex = -1      // 注意：不能叫 target，NSControl 已有 target: AnyObject?
}
class DotButton: PagerButton {
    enum Dot { case answered, current, unanswered }
    var dot: Dot = .unanswered
    override func draw(_ dirtyRect: NSRect) {
        let d: CGFloat = 7
        let r = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        let p = NSBezierPath(ovalIn: r)
        switch dot {
        case .answered: NSColor(calibratedRed: 0.47, green: 0.84, blue: 0.63, alpha: 1).setFill(); p.fill()
        case .current: amber.setFill(); p.fill()
        case .unanswered: NSColor(white: 1, alpha: 0.3).setStroke(); p.lineWidth = 1; p.stroke()
        }
    }
}
class MoreButton: NSButton {
    var sessionId = ""
    var callId = ""
    var questionId = ""
}
/// 滚动视图的文档容器：翻转坐标系，内容从顶部开始排。
class FlippedView: NSView {
    override var isFlipped: Bool { return true }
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

/// 会话待办数量与签名（签名用于判断「手动收起后是否出现新一批待办」）。
struct PendingInfo { var count = 0; var signature = "" }
/// 会话标题与子会话归属信息。
struct TitleInfo { var title = ""; var isChild = false; var isGroupedChild = false; var indent: CGFloat = 0 }
/// 排序后的选项展示信息。
struct Opt { var label = ""; var desc = ""; var recommended = false; var display = "" }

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
    // —— 折叠 / 步进临时态（都不写入配置）——
    var expandedSid: String?             // 当前展开的待办会话；nil = 自动选第一个没被手动收起的待办
    var userCollapsed: [String: String] = [:]   // sid -> 手动收起时的待办签名（签名不变就不再自动展开）
    var qIndex: [String: Int] = [:]      // "sid|callId" -> 当前题序号
    var moreShown = Set<String>()        // "sid|callId|qid" -> 已点开「更多」
    var showAllPending = false           // 「全部展开」开关
    var scrollAlign: String?             // 下次 rebuild 后滚动对齐：nil=保持原偏移；""=顶部；sid=该摘要行贴顶
    var scrollY: CGFloat = 0             // 重建前的滚动偏移，重建后恢复
    var summaryRows: [String: SummaryRowView] = [:]
    var CW: CGFloat { return W - scrollerW }   // 列表内容区宽度：恒预留滚动条宽，避免滚动条出现/消失时文字重排
    var headerStack: DragStack!
    var scroll: NSScrollView!
    var docView: FlippedView!
    var hintBar: DragStack!                 // 底部固定提示行（不随列表滚动）
    var hintBarHeightConstraint: NSLayoutConstraint!
    var hintButtonRef: NSButton?            // 提示行里的「还有 N 个会话未显示」按钮
    var hintTotalCount = 0                  // 会话总数，用于按滚动位置计算未显示数量

    func key(_ sid: String, _ callId: String, _ qid: String) -> String { "\(sid)|\(callId)|\(qid)" }

    func build() {
        app.setActivationPolicy(.accessory)
        loadConfig()
        win = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: HEADER_H + 16),
                        styleMask: .borderless, backing: .buffered, defer: false)
        win.level = .floating
        win.isOpaque = false
        win.hasShadow = true
        win.collectionBehavior = [.canJoinAllSpaces, .stationary]
        win.isMovableByWindowBackground = true
        win.delegate = self

        host = DragView(frame: NSRect(x: 0, y: 0, width: W, height: HEADER_H + 16))
        host.controller = self
        // 透明主题的背景模糊层：垫在所有内容底下，由 applyStyle 按主题显隐
        let blur = NSVisualEffectView(frame: host.bounds)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        blur.isHidden = true
        host.addSubview(blur)
        blurView = blur

        // header 固定在顶部（不随列表滚动）；会话列表装进滚动视图。
        headerStack = DragStack()
        headerStack.orientation = .horizontal
        headerStack.spacing = 6
        headerStack.distribution = .fill
        headerStack.alignment = .centerY
        headerStack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(headerStack)

        scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.verticalScrollElasticity = .none
        scroll.horizontalScrollElasticity = .none
        host.addSubview(scroll)

        docView = FlippedView(frame: NSRect(x: 0, y: 0, width: CW, height: 0))
        scroll.documentView = docView
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(onScroll),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)

        // 提示行固定在窗口底部，与列表之间留出间隔；只有列表超出可视区时才显示。
        hintBar = DragStack()
        hintBar.orientation = .horizontal
        hintBar.spacing = 6
        hintBar.alignment = .centerY
        hintBar.distribution = .fill
        hintBar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        hintBar.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(hintBar)

        stack = DragStack()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        docView.addSubview(stack)

        NSLayoutConstraint.activate([
            headerStack.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            headerStack.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            headerStack.topAnchor.constraint(equalTo: host.topAnchor, constant: 8),
            headerStack.heightAnchor.constraint(equalToConstant: HEADER_H),
            scroll.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: headerStack.bottomAnchor),
            scroll.bottomAnchor.constraint(equalTo: hintBar.topAnchor),
            hintBar.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            hintBar.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            hintBar.bottomAnchor.constraint(equalTo: host.bottomAnchor),

            stack.leadingAnchor.constraint(equalTo: docView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: docView.trailingAnchor),
            stack.topAnchor.constraint(equalTo: docView.topAnchor),
            stack.widthAnchor.constraint(equalToConstant: CW),
        ])
        stackWidthConstraint = stack.constraints.first { $0.firstAttribute == .width }
        hintBarHeightConstraint = hintBar.heightAnchor.constraint(equalToConstant: HINT_H)
        hintBarHeightConstraint.isActive = true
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
        stackWidthConstraint?.constant = CW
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
        scrollAlign = ""
        saveConfig()
        rebuild(force: true, keepPosition: true)
    }

    @objc func toggleExpanded() {
        guard !collapsed else { return }
        if !expanded { preExpandOrigin = win.frame.origin }
        let topY = win.frame.maxY
        expanded.toggle()
        scrollAlign = ""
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
        b.widthAnchor.constraint(lessThanOrEqualToConstant: CW - 24).isActive = true
        return b
    }

    /// 底部固定提示行：左为「还有 N 个会话未显示 · 点击展开」，有待办时右侧附「全部展开 / 收起待办」开关。
    func buildHintBar(_ hint: String, totalPending: Int) {
        clearHintBar()
        let hb = hintButton(hint, #selector(toggleExpanded))
        hintButtonRef = hb
        hintBar.addArrangedSubview(hb)
        hintBar.addArrangedSubview(spacerView())
        if totalPending > 0 {
            let all = NSButton(title: showAllPending ? "收起待办" : "全部展开",
                               target: self, action: #selector(toggleShowAllPending))
            all.isBordered = false
            all.font = NSFont.systemFont(ofSize: 11)
            all.contentTintColor = NSColor(calibratedWhite: 0.6, alpha: 1)
            all.setContentHuggingPriority(.required, for: .horizontal)
            all.setContentCompressionResistancePriority(.required, for: .horizontal)
            hintBar.addArrangedSubview(all)
        }
    }

    /// 按当前滚动位置更新「还有 N 个会话未显示」：统计尚未滚入可视区的会话行数。
    func updateHintCount() {
        guard !expanded, !collapsed, hintTotalCount > 0, let hb = hintButtonRef else { return }
        let visTop = scroll.contentView.bounds.origin.y
        let visBottom = visTop + scroll.contentView.bounds.height
        var below = 0
        for v in stack.arrangedSubviews where v is SessionRowView {
            let f = docView.convert(v.frame, from: stack)
            // 没有完整滚入可视区的会话都算「未显示」，与加滚动条前「还有 8 个」口径一致。
            if f.maxY > visBottom + 1 { below += 1 }
        }
        let hidden = min(below, max(0, hintTotalCount - 1))
        hb.title = hidden > 0 ? "还有 \(hidden) 个会话未显示 · 点击展开"
                              : "已显示全部 \(hintTotalCount) 个会话"
    }

    @objc func onScroll(_ n: Notification) { updateHintCount() }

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
        } else if !sender.multi && sender.advance {
            // 多题单选：先重建显示选中态，0.2s 后自动跳到下一题（期间状态或题号变了就不跳）。
            let ik = "\(sender.sessionId)|\(sender.callId)"
            let at = qIndex[ik] ?? 0
            rebuild(force: true, keepPosition: true)
            let snap = builtSig
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self = self, self.builtSig == snap, self.qIndex[ik] == at else { return }
                self.qIndex[ik] = at + 1
                self.rebuild(force: true, keepPosition: true)
            }
        } else {
            rebuild(force: true, keepPosition: true)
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
        summaryRows.removeAll()
    }

    func clearHeader() {
        for v in headerStack.arrangedSubviews { headerStack.removeArrangedSubview(v); v.removeFromSuperview() }
    }

    func clearHintBar() {
        for v in hintBar.arrangedSubviews { hintBar.removeArrangedSubview(v); v.removeFromSuperview() }
        hintButtonRef = nil
    }

    /// 横向弹性占位，把 header / 提示行右侧按钮推到最右。
    func spacerView() -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        v.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        return v
    }

    /// 琥珀色待办角标药丸。
    func badgeView(_ text: String) -> NSView {
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = amber.withAlphaComponent(0.16).cgColor
        v.layer?.cornerRadius = 6
        let l = addLabel(text, size: 11, weight: .semibold, color: amber)
        l.translatesAutoresizingMaskIntoConstraints = false
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        v.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 6),
            l.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -6),
            l.topAnchor.constraint(equalTo: v.topAnchor, constant: 1),
            l.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -1),
        ])
        return v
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

    /// 统计所有会话的待办数（未处理审批中 ui != "C" 的 + 问题数；
    /// 若只剩 ui:"C" 的未处理审批，则按其数量兜底，避免卡片被藏起来）。
    /// 签名由未处理审批 key 与问题 key 排序拼接而成。
    func buildPending(_ sessions: [[String: Any]], _ approvals: [[String: Any]]) -> [String: PendingInfo] {
        var bySid: [String: [String: Any]] = [:]
        for s in sessions { if let id = s["id"] as? String { bySid[id] = s } }
        var info: [String: PendingInfo] = [:]
        for (sid, s) in bySid {
            let qs = s["questions"] as? [[String: Any]] ?? []
            let unanswered = approvals.filter {
                ($0["sessionId"] as? String ?? "") == sid && !($0["answered"] as? Bool ?? false)
            }
            let nonC = unanswered.filter { ($0["ui"] as? String ?? "A") != "C" }.count
            var count = nonC + qs.count
            if count == 0 { count = unanswered.count }
            var keys = unanswered.compactMap { $0["key"] as? String }.map { "a:" + $0 }
            keys += qs.compactMap { $0["key"] as? String }.map { "q:" + $0 }
            info[sid] = PendingInfo(count: count, signature: keys.sorted().joined(separator: ","))
        }
        return info
    }

    /// 只在展示列表里挑当前展开的待办会话；被手动收起且签名未变的不再自动展开。
    func resolveExpandedSid(_ shown: [[String: Any]], _ pending: [String: PendingInfo]) -> String? {
        func eligible(_ sid: String) -> Bool {
            guard let p = pending[sid], p.count > 0 else { return false }
            return userCollapsed[sid] != p.signature
        }
        if let cur = expandedSid, shown.contains(where: { ($0["id"] as? String ?? "") == cur }), eligible(cur) {
            return cur
        }
        for s in shown {
            let sid = s["id"] as? String ?? ""
            if eligible(sid) { return sid }
        }
        return nil
    }

    /// 会话标题与子会话归属信息（与普通会话行共用一套判定）。
    func sessionTitleInfo(_ s: [String: Any], byId: [String: [String: Any]]) -> TitleInfo {
        let rawTitle = s["title"] as? String ?? "untitled"
        let sidFull = s["id"] as? String ?? ""
        let sidPrefix = String(sidFull.prefix(6))
        let parentId = s["parentId"] as? String ?? ""
        let isChild = !parentId.isEmpty
        // 只有「直接挂在主会话下」的子会话才缩进并只显示 agentName；
        // 父不在列表、或父本身是子会话（多层）时按独立行处理，保留完整归属行。
        let isGroupedChild = isChild && !isPrimarySession(s, byId: byId)
        let indent: CGFloat = isGroupedChild ? 12 : 0
        // 插件端在会话没有标题时会把 id 当标题回填（client.js: text(s.title) || id），
        // 所以「标题 == id」和「标题是完整 UUID」都按未命名处理。
        let isIdFallback = !sidFull.isEmpty && rawTitle == sidFull
        let isUUID = rawTitle.range(of: "^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$", options: .regularExpression) != nil
        let title = (rawTitle.isEmpty || isUUID || isIdFallback) ? (sidPrefix.isEmpty ? "未命名会话" : "未命名会话 · \(sidPrefix)") : rawTitle
        return TitleInfo(title: title, isChild: isChild, isGroupedChild: isGroupedChild, indent: indent)
    }

    /// 待办会话摘要行：点一下切换手风琴（不跳转）。
    func makeSummaryRow(_ s: [String: Any], byId: [String: [String: Any]], open: Bool, count: Int) -> SummaryRowView {
        let ti = sessionTitleInfo(s, byId: byId)
        let row = SummaryRowView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.distribution = .fill
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8 + ti.indent, bottom: 0, right: 8)
        row.wantsLayer = true
        row.layer?.backgroundColor = NSColor(white: 1, alpha: 0.06).cgColor
        row.layer?.cornerRadius = 6
        row.heightAnchor.constraint(equalToConstant: SUMMARY_H).isActive = true
        row.widthAnchor.constraint(equalToConstant: CW - 20).isActive = true
        let t = addLabel((open ? "▾ " : "▸ ") + (ti.isChild ? "↳ " : "") + ti.title,
                         size: 11, weight: .medium, color: NSColor(calibratedWhite: 0.95, alpha: 1))
        t.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(t)
        row.addArrangedSubview(spacerView())
        row.addArrangedSubview(badgeView("⚠ \(count)"))
        row.sessionId = s["id"] as? String ?? ""
        row.sessionTitle = ti.title
        return row
    }

    func makeJumpTitleButton(_ s: [String: Any], byId: [String: [String: Any]]) -> JumpTitleButton {
        let ti = sessionTitleInfo(s, byId: byId)
        let b = JumpTitleButton(title: "↗ " + ti.title, target: self, action: #selector(jumpTitleClicked(_:)))
        b.sessionId = s["id"] as? String ?? ""
        b.sessionTitle = ti.title
        b.isBordered = false
        b.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        b.contentTintColor = NSColor(calibratedRed: 0.62, green: 0.82, blue: 1, alpha: 1)
        b.alignment = .left
        b.lineBreakMode = .byTruncatingTail
        b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        b.heightAnchor.constraint(equalToConstant: 18).isActive = true
        b.widthAnchor.constraint(equalToConstant: CW - 24).isActive = true
        return b
    }

    @objc func jumpTitleClicked(_ sender: JumpTitleButton) {
        guard !sender.sessionId.isEmpty else { return }
        jump(to: sender.sessionId, title: sender.sessionTitle)
    }

    @objc func pagerClicked(_ sender: PagerButton) {
        let ik = "\(sender.sessionId)|\(sender.callId)"
        let cur = qIndex[ik] ?? 0
        qIndex[ik] = sender.step != 0 ? max(0, cur + sender.step) : max(0, sender.gotoIndex)
        rebuild(force: true, keepPosition: true)
    }

    @objc func moreClicked(_ sender: MoreButton) {
        moreShown.insert(key(sender.sessionId, sender.callId, sender.questionId))
        rebuild(force: true, keepPosition: true)
    }

    @objc func toggleShowAllPending() {
        showAllPending.toggle()
        scrollAlign = ""
        rebuild(force: true, keepPosition: true)
    }

    func toggleSummary(_ sid: String) {
        guard let st = loadJSON(statePath) else { return }
        let sessions = st["sessions"] as? [[String: Any]] ?? []
        let approvals = st["approvals"] as? [[String: Any]] ?? []
        let pending = buildPending(sessions, approvals)
        let accSid = resolveExpandedSid(displaySessions(sessions), pending)
        if accSid == sid && !showAllPending {
            userCollapsed[sid] = pending[sid]?.signature ?? ""
            expandedSid = nil
        } else {
            userCollapsed.removeValue(forKey: sid)
            expandedSid = sid
            showAllPending = false
        }
        scrollAlign = sid
        rebuild(force: true, keepPosition: true)
    }

    /// 选项排序：已选 → 推荐 → 其余，组内保持原顺序；去掉「（推荐）」后缀用于显示。
    func orderedOptions(_ opts: [[String: Any]], sel: Set<String>) -> [Opt] {
        var chosen: [Opt] = [], rec: [Opt] = [], rest: [Opt] = []
        for o in opts {
            let label = o["label"] as? String ?? ""
            var display = label
            var recommended = false
            for tag in ["（推荐）", "(推荐)"] {
                if display.contains(tag) {
                    display = display.replacingOccurrences(of: tag, with: "")
                    recommended = true
                }
            }
            let item = Opt(label: label, desc: o["description"] as? String ?? "",
                           recommended: recommended, display: display)
            if sel.contains(label) { chosen.append(item) }
            else if recommended { rec.append(item) }
            else { rest.append(item) }
        }
        return chosen + rec + rest
    }

    func makeOptionButton(_ o: Opt, sel: Set<String>, sid: String, batchId: String, qid: String,
                          multi: Bool, immediate: Bool, advance: Bool, pendingKey: String) -> OptionButton {
        let selected = sel.contains(o.label)
        let b = OptionButton(title: (selected ? "✓ " : (o.recommended ? "★ " : "")) + o.display,
                             target: self, action: #selector(optionClicked(_:)))
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.backgroundColor = (selected
            ? NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
            : NSColor(calibratedRed: 0.18, green: 0.23, blue: 0.31, alpha: 1)).cgColor
        b.layer?.cornerRadius = 6
        if o.recommended && !selected {
            b.layer?.borderWidth = 1
            b.layer?.borderColor = amber.cgColor
        }
        b.contentTintColor = NSColor(calibratedWhite: 0.96, alpha: 1)
        b.font = NSFont.systemFont(ofSize: 11)
        b.alignment = .left
        b.lineBreakMode = .byTruncatingTail
        b.toolTip = o.desc.isEmpty ? o.label : o.label + "\n" + o.desc
        b.sessionId = sid
        b.callId = batchId
        b.questionId = qid
        b.label = o.label                 // 发送与 selections 都用原始 label（含「（推荐）」）
        b.multi = multi
        b.immediate = immediate
        b.advance = advance
        b.selected = selected
        b.pendingKey = pendingKey
        return b
    }

    /// 按文本宽度贪心分行，返回每行按钮；行内由调用方用横向 NSStackView 装（间距 6）。
    func flowRows(_ buttons: [OptionButton]) -> [[NSView]] {
        let avail = CW - 20
        let font = NSFont.systemFont(ofSize: 11)
        var rows: [[NSView]] = []
        var row: [NSView] = []
        var used: CGFloat = 0
        for b in buttons {
            let tw = (b.title as NSString).size(withAttributes: [.font: font]).width
            let bw = min(avail, ceil(tw) + 18)
            b.widthAnchor.constraint(equalToConstant: bw).isActive = true
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            if !row.isEmpty && used + 6 + bw > avail {
                rows.append(row)
                row = []
                used = 0
            }
            if !row.isEmpty { used += 6 }
            row.append(b)
            used += bw
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    func makePager(sid: String, batchId: String, items: [[String: Any]], idx: Int, ready: Bool) -> NSStackView {
        let pager = NSStackView()
        pager.orientation = .horizontal
        pager.spacing = 6
        pager.alignment = .centerY
        pager.distribution = .fill
        pager.heightAnchor.constraint(equalToConstant: PAGER_H).isActive = true
        pager.widthAnchor.constraint(equalToConstant: CW - 20).isActive = true

        func arrow(_ title: String, _ step: Int, enabled: Bool) -> PagerButton {
            let b = PagerButton(title: title, target: self, action: #selector(pagerClicked(_:)))
            b.sessionId = sid
            b.callId = batchId
            b.step = step
            b.isBordered = false
            b.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            b.contentTintColor = NSColor(calibratedWhite: 0.85, alpha: 1)
            b.widthAnchor.constraint(equalToConstant: 16).isActive = true
            b.isEnabled = enabled
            return b
        }
        pager.addArrangedSubview(arrow("‹", -1, enabled: idx > 0))
        for (i, q) in items.enumerated() {
            let d = DotButton(title: "", target: self, action: #selector(pagerClicked(_:)))
            d.sessionId = sid
            d.callId = batchId
            d.step = 0
            d.gotoIndex = i
            let qid = q["id"] as? String ?? ""
            let answered = !(selections[key(sid, batchId, qid)] ?? []).isEmpty
            d.dot = i == idx ? .current : (answered ? .answered : .unanswered)
            d.isBordered = false
            d.widthAnchor.constraint(equalToConstant: 12).isActive = true
            d.heightAnchor.constraint(equalToConstant: 12).isActive = true
            pager.addArrangedSubview(d)
        }
        pager.addArrangedSubview(arrow("›", 1, enabled: idx < items.count - 1))
        pager.addArrangedSubview(spacerView())
        if idx == items.count - 1 {
            pager.addArrangedSubview(makeSubmitButton(sid: sid, batchId: batchId, items: items, ready: ready))
        }
        return pager
    }

    func makeSubmitButton(sid: String, batchId: String, items: [[String: Any]], ready: Bool) -> SubmitButton {
        let sb = SubmitButton(title: "提交审批", target: self, action: #selector(submitClicked(_:)))
        sb.sessionId = sid
        sb.callId = batchId
        sb.pendingKey = items.first?["key"] as? String ?? ""
        sb.questionIds = items.map { $0["id"] as? String ?? "" }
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
        return sb
    }

    /// 只渲染当前批次的当前一题：题干 + 排序/精简后的选项 + 更多 + 分页/提交。
    func renderQuestions(_ s: [String: Any], into stack: NSStackView,
                         showTitle: Bool = false, byId: [String: [String: Any]] = [:]) {
        let sid = s["id"] as? String ?? ""
        let qs = s["questions"] as? [[String: Any]] ?? []
        guard !qs.isEmpty else { return }
        if showTitle && !sid.isEmpty {
            stack.addArrangedSubview(makeJumpTitleButton(s, byId: byId))
        }
        // group by callId, render the first pending batch fully（插件当前恒为 1 组，保留作防御）
        var order: [String] = []
        var groups: [String: [[String: Any]]] = [:]
        for q in qs {
            let cid = q["callId"] as? String ?? ""
            if groups[cid] == nil { groups[cid] = []; order.append(cid) }
            groups[cid]!.append(q)
        }
        guard let batchId = order.first, let items = groups[batchId], !items.isEmpty else { return }
        let n = items.count
        let ik = "\(sid)|\(batchId)"
        let idx = max(0, min(qIndex[ik] ?? 0, n - 1))
        qIndex[ik] = idx
        let q = items[idx]
        let qid = q["id"] as? String ?? ""
        let k = key(sid, batchId, qid)
        let sel = selections[k] ?? []
        let multi = q["multiSelect"] as? Bool ?? false
        let immediate = !multi && n == 1
        let raw = (q["question"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = n > 1 ? "\(idx + 1)/\(n) " : ""
        let head = addLabel("⚠ " + prefix + (raw.isEmpty ? "需要确认" : raw), size: 11, weight: .medium,
                            color: amber, maxWidth: CW - 24, lines: 2)
        stack.addArrangedSubview(head)

        let ordered = orderedOptions(q["options"] as? [[String: Any]] ?? [], sel: sel)
        let visible = moreShown.contains(k) ? ordered : Array(ordered.prefix(VISIBLE_OPTIONS))
        let hidden = ordered.count - visible.count
        let advance = !multi && n > 1 && idx < n - 1
        let buttons = visible.map { o in
            makeOptionButton(o, sel: sel, sid: sid, batchId: batchId, qid: qid,
                             multi: multi, immediate: immediate, advance: advance,
                             pendingKey: q["key"] as? String ?? "")
        }
        for row in flowRows(buttons) {
            let btnRow = NSStackView(views: row)
            btnRow.orientation = .horizontal
            btnRow.spacing = 6
            btnRow.alignment = .centerY
            btnRow.distribution = .fill
            stack.addArrangedSubview(btnRow)
        }
        if hidden > 0 {
            let more = MoreButton(title: "更多 ▾（还有 \(hidden) 个）", target: self, action: #selector(moreClicked(_:)))
            more.sessionId = sid
            more.callId = batchId
            more.questionId = qid
            more.isBordered = false
            more.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            more.contentTintColor = NSColor(calibratedWhite: 0.6, alpha: 1)
            more.alignment = .left
            stack.addArrangedSubview(more)
        }
        let ready = items.allSatisfy { !((selections[key(sid, batchId, $0["id"] as? String ?? "")] ?? []).isEmpty) }
        if n > 1 {
            stack.addArrangedSubview(makePager(sid: sid, batchId: batchId, items: items, idx: idx, ready: ready))
        } else if multi {
            stack.addArrangedSubview(makeSubmitButton(sid: sid, batchId: batchId, items: items, ready: ready))
        }
    }

    /// 恢复滚动偏移或在手风琴切换时把目标摘要行对齐到顶部（docView 已翻转，bounds.origin.y 即距顶偏移）。
    func applyScroll(docH: CGFloat) {
        let maxY = max(0, docH - scroll.contentView.bounds.height)
        var y = max(0, min(scrollY, maxY))
        if let a = scrollAlign {
            y = 0
            if !a.isEmpty, let row = summaryRows[a], let sup = row.superview {
                let f = docView.convert(row.frame, from: sup)
                y = max(0, min(f.minY - 8, maxY))
            }
        }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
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
        let shownForSig = displaySessions(sessions)
        let pendingForSig = buildPending(sessions, approvals)
        p.append("acc:\(resolveExpandedSid(shownForSig, pendingForSig) ?? "-")|all:\(showAllPending)")
        p.append("uc:" + userCollapsed.keys.sorted().map { "\($0)=\(userCollapsed[$0] ?? "")" }.joined(separator: ","))
        p.append("qi:" + qIndex.keys.sorted().map { "\($0)=\(qIndex[$0] ?? 0)" }.joined(separator: ","))
        p.append("more:" + moreShown.sorted().joined(separator: ","))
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
                    if cur is NSScroller { return event }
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
                    if let summary = row as? SummaryRowView {
                        self.toggleSummary(summary.sessionId)
                    } else {
                        self.jump(to: row.sessionId, title: row.sessionTitle)
                    }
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

    func renderApprovalCards(_ list: [[String: Any]], into stack: NSStackView,
                             byId: [String: [String: Any]] = [:], showTitle: Bool = false) -> CGFloat {
        var added: CGFloat = 0
        var titledSids = Set<String>()
        for a in list.prefix(2) {
            let sid = a["sessionId"] as? String ?? ""
            // 同一会话的审批卡只在首张上方放一行标题，避免多张卡片重复。
            if showTitle, !sid.isEmpty, !titledSids.contains(sid), let s = byId[sid] {
                stack.addArrangedSubview(makeJumpTitleButton(s, byId: byId))
                titledSids.insert(sid)
                added += 20
            }
            let ui = a["ui"] as? String ?? "A"
            let tool = (a["toolName"] as? String ?? "工具").trimmingCharacters(in: .whitespacesAndNewlines)
            let isQuestion = a["isQuestion"] as? Bool ?? false
            // 提问型审批的 reason 就是第一题题干，下方问题块会完整渲染，不重复显示。
            let reasonText = isQuestion ? "" : (a["displayReason"] as? String ?? a["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let answered = a["answered"] as? Bool ?? false
            let badge = answered ? "✓ 已处理" : (ui == "B" ? "🔧 工具审批" : "⚠ 权限确认")
            stack.addArrangedSubview(addLabel(badge + " · " + tool, size: 11, weight: .semibold,
                                              color: NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1), maxWidth: CW - 24))
            added += 24
            if !reasonText.isEmpty {
                // 行数按内容自适应（上限 8 行），避免长审批理由被截成省略号看不到
                let cap = 8
                let n = approxLines(reasonText, size: 10, width: CW - 24, cap: cap)
                let rl = addLabel(reasonText, size: 10, weight: .regular,
                                  color: NSColor(calibratedWhite: 0.88, alpha: 1), maxWidth: CW - 24, lines: n)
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
        let pending = buildPending(sessions, approvals)
        userCollapsed = userCollapsed.filter { pending[$0.key] != nil }
        let sig = structSig(sessions, offline, approvals)
        if !force && sig == builtSig { return }
        builtSig = sig
        if !collapsed { scrollY = scroll.contentView.bounds.origin.y }
        clear()
        clearHeader()
        let totalPending = pending.values.reduce(0) { $0 + $1.count }
        let accSid = resolveExpandedSid(shownSessions, pending)

        let runningCount = sessions.filter { $0["running"] as? Bool ?? false }.count
        let titleLabel = addLabel(offline ? "DSH · 未连接" : (runningCount > 0 ? "DSH · \(runningCount) 个运行中" : "DSH · 空闲"),
                                  size: 12, weight: .semibold,
                                  color: offline ? stateColor("error") : NSColor(calibratedWhite: 0.95, alpha: 1))
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerStack.addArrangedSubview(titleLabel)
        if totalPending > 0 { headerStack.addArrangedSubview(badgeView("⚠ \(totalPending)")) }
        headerStack.addArrangedSubview(spacerView())
        headerStack.addArrangedSubview(headerButton(lockPosition ? "🔒" : "🔓", #selector(toggleLock)))
        headerStack.addArrangedSubview(headerButton("◐", #selector(cycleStyle)))
        headerStack.addArrangedSubview(headerButton("⇔", #selector(cycleWidth)))
        headerStack.addArrangedSubview(headerButton(collapsed ? "▸" : "▾", #selector(toggleCollapse)))
        scroll.isHidden = collapsed
        hintBar.isHidden = collapsed
        hintBarHeightConstraint.constant = collapsed ? 0 : HINT_H

        if !collapsed {
        // 默认态只把前 4 个会话放在可视区，但其余会话同样渲染进滚动文档，
        // 这样「默认只显示 4 条」时滚动条也能滑动查看后面的会话。
        let allSessions = orderedSessions(sessions)
        let shownIds = Set(shownSessions.compactMap { $0["id"] as? String })
        let extraSessions = expanded ? [] : allSessions.filter { !shownIds.contains($0["id"] as? String ?? "") }
        let renderSessions = expanded ? allSessions : (shownSessions + extraSessions)
        let renderIds = Set(renderSessions.compactMap { $0["id"] as? String })
        hintTotalCount = sessions.count
        let hidden = sessions.count - shownSessions.count
        // 审批按所属会话分组：卡片紧贴对应会话行，不再统一堆在最上方。
        // sessionId 缺失或对应会话未进入展示列表时，仍置顶兜底，避免漏显。
        var approvalsBySid: [String: [[String: Any]]] = [:]
        var orphanApprovals: [[String: Any]] = []
        for a in approvals {
            let sid = a["sessionId"] as? String ?? ""
            if sid.isEmpty || !renderIds.contains(sid) {
                orphanApprovals.append(a)
            } else {
                approvalsBySid[sid, default: []].append(a)
            }
        }
        let byId = sessionsById(sessions)
        _ = renderApprovalCards(orphanApprovals, into: stack, byId: byId, showTitle: true)

        for s in renderSessions {
            let sid = s["id"] as? String ?? ""
            if let p = pending[sid], p.count > 0 {
                // 有待办：摘要行 + 展开内容（meta / 审批卡 / 当前题）
                let isOpen = showAllPending || sid == accSid
                let row = makeSummaryRow(s, byId: byId, open: isOpen, count: p.count)
                summaryRows[sid] = row
                stack.addArrangedSubview(row)
                if isOpen {
                    let ml = addLabel(metaText(s), size: 10, weight: .regular,
                                      color: stateColor(s["state"] as? String ?? "idle"), maxWidth: CW - 24)
                    metaLabels[sid] = ml
                    stack.addArrangedSubview(ml)
                    let hasApprovals = !(approvalsBySid[sid] ?? []).isEmpty
                    _ = renderApprovalCards(approvalsBySid[sid] ?? [], into: stack, byId: byId, showTitle: hasApprovals)
                    renderQuestions(s, into: stack, showTitle: !hasApprovals, byId: byId)
                }
                continue
            }
            // 该会话的审批卡片放在会话信息行上方，位置与所属会话一致。
            _ = renderApprovalCards(approvalsBySid[sid] ?? [], into: stack)

            let stt = s["state"] as? String ?? "idle"
            let parentId = s["parentId"] as? String ?? ""
            let parentTitle = s["parentTitle"] as? String ?? ""
            let agentName = s["agentName"] as? String ?? ""
            let ti = sessionTitleInfo(s, byId: byId)
            let labelWidth = CW - 24 - ti.indent
            let tl = addLabel(ti.isChild ? "↳ " + ti.title : ti.title, size: 12, weight: .semibold, color: NSColor(calibratedWhite: 0.95, alpha: 1), maxWidth: labelWidth)
            let ml = addLabel(metaText(s), size: 10, weight: .regular, color: stateColor(stt), maxWidth: labelWidth)
            metaLabels[sid] = ml
            var rowViews: [NSView] = [tl]
            if ti.isGroupedChild {
                // 父行在同屏：只显示 agentName（空则不显示第二行）。
                if !agentName.isEmpty {
                    rowViews.append(addLabel(agentName, size: 10, weight: .regular,
                                             color: NSColor(calibratedWhite: 0.6, alpha: 1), maxWidth: labelWidth))
                }
            } else if ti.isChild {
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
            row.sessionTitle = ti.title
            if ti.isGroupedChild { row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 0) }
            row.orientation = .vertical
            row.alignment = .leading
            row.spacing = 2
            row.widthAnchor.constraint(lessThanOrEqualToConstant: CW - 20).isActive = true
            stack.addArrangedSubview(row)
        }
        // 底部提示行固定在 scroll 下方：默认态按当前滚动位置显示未显示数量，展开态显示「收起」。
        // 会话未超出 4 条且无待办时不显示提示行（与加滚动条前一致）。
        let showHint = !sessions.isEmpty && (expanded || hidden > 0 || totalPending > 0)
        hintBar.isHidden = !showHint
        hintBarHeightConstraint.constant = showHint ? HINT_H : 0
        if showHint {
            let hint = expanded ? "收起（共 \(sessions.count) 个会话）"
                                : "还有 \(hidden) 个会话未显示 · 点击展开"
            buildHintBar(hint, totalPending: totalPending)
        } else {
            clearHintBar()
        }

        if sessions.isEmpty {
            stack.addArrangedSubview(addLabel("暂无活动会话", size: 11, weight: .regular, color: NSColor(calibratedWhite: 0.6, alpha: 1)))
        }

        if let r = loadJSON(resultPath), let at = r["at"] as? Double,
           Date().timeIntervalSince1970 - at / 1000 < 8, (r["ok"] as? Bool) != true {
            stack.addArrangedSubview(addLabel("审批发送失败", size: 11, weight: .semibold, color: stateColor("error")))
            stack.addArrangedSubview(addLabel(String((r["message"] as? String ?? "发送失败").prefix(140)), size: 9,
                                              weight: .regular, color: stateColor("error"), maxWidth: CW - 24, lines: 2))
        }
        } // end if !collapsed

        // 用真实布局高度决定窗口尺寸，避免手算 ROW_H 偏大导致底部留白；
        // 默认态窗口只容纳前 4 条会话 + 底部提示行，展开态高度封顶，超出部分由 scroll 承载。
        stackWidthConstraint.constant = CW
        host.layoutSubtreeIfNeeded()
        let docH = collapsed ? 0 : stack.fittingSize.height
        var visibleDocH = docH
        if !expanded {
            // 从顶部累加到第 4 条会话行底部（含其审批卡/问题块），得到默认可视区高度。
            var acc = stack.edgeInsets.top
            var rows = 0
            for v in stack.arrangedSubviews {
                acc += v.frame.height
                if v is SessionRowView {
                    rows += 1
                    if rows >= shownSessions.count { break }
                }
                acc += stack.spacing
            }
            acc += stack.edgeInsets.bottom
            // 底部再多留一行会话标题的长度，让窗口下沿更舒展。
            visibleDocH = min(docH, acc + TITLE_H)
        }
        let measured = collapsed ? HEADER_H + 16 : 8 + HEADER_H + visibleDocH + hintBarHeightConstraint.constant + 4
        let cap = min((NSScreen.main?.visibleFrame.height ?? 900) * 0.5, MAX_WINDOW_H)
        let newH = max(HEADER_H + 16, min(measured, cap))
        if !collapsed { expandedH = newH }
        let topY = win.frame.maxY
        isRepositioning = true
        docView.frame = NSRect(x: 0, y: 0, width: CW, height: docH)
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
        host.layoutSubtreeIfNeeded()
        if !collapsed { applyScroll(docH: docH) }
        updateHintCount()
        scrollAlign = nil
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
