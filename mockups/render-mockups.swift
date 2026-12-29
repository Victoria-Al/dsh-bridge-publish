// 悬浮窗样式 / 交互模拟图渲染器（离屏渲染，不依赖屏幕录制权限）
// 用法：swiftc -O mockups/render-mockups.swift -o /tmp/render-mockups && /tmp/render-mockups mockups
// 颜色、字号、圆角、间距全部取自 src/overlay.swift 的实际取值，改动设计时只改本文件。
import AppKit

// MARK: - 主题（取自 src/overlay.swift）
enum T {
    static let winBg = NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.13, alpha: 0.93)
    static let winBorder = NSColor(white: 1, alpha: 0.12)
    static let hi = NSColor(calibratedWhite: 0.95, alpha: 1)
    static let mid = NSColor(calibratedWhite: 0.88, alpha: 1)
    static let dim = NSColor(calibratedWhite: 0.6, alpha: 1)
    static let hdrBtn = NSColor(calibratedWhite: 0.85, alpha: 1)
    static let btnText = NSColor(calibratedWhite: 0.96, alpha: 1)
    static let amber = NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 1)
    static let amberSoft = NSColor(calibratedRed: 0.95, green: 0.76, blue: 0.42, alpha: 0.16)
    static let green = NSColor(calibratedRed: 0.47, green: 0.84, blue: 0.63, alpha: 1)
    static let blue = NSColor(calibratedRed: 0.62, green: 0.70, blue: 0.80, alpha: 1)
    static let allow = NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
    static let reject = NSColor(calibratedRed: 0.45, green: 0.22, blue: 0.22, alpha: 1)
    static let opt = NSColor(calibratedRed: 0.18, green: 0.23, blue: 0.31, alpha: 1)
    static let optSel = NSColor(calibratedRed: 0.16, green: 0.46, blue: 0.33, alpha: 1)
    static let submitReady = NSColor(calibratedRed: 0.20, green: 0.55, blue: 0.38, alpha: 1)
    static let submitOff = NSColor(calibratedRed: 0.25, green: 0.27, blue: 0.30, alpha: 1)
    static let rowBg = NSColor(white: 1, alpha: 0.06)
    static let dotOff = NSColor(white: 1, alpha: 0.3)
    static let canvasText = NSColor(calibratedWhite: 0.12, alpha: 1)
    static let canvasDim = NSColor(calibratedWhite: 0.36, alpha: 1)
    static let red = NSColor(calibratedRed: 0.78, green: 0.18, blue: 0.18, alpha: 1)
    static let okGreen = NSColor(calibratedRed: 0.08, green: 0.48, blue: 0.28, alpha: 1)
}

// MARK: - 文本工具
func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
    NSFont.systemFont(ofSize: size, weight: weight)
}
func lineH(_ f: NSFont) -> CGFloat { ceil(f.ascender - f.descender + f.leading) }
func attrs(_ s: String, _ f: NSFont, _ c: NSColor, wrap: Bool = false, align: NSTextAlignment = .left) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
    p.alignment = align
    return NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c, .paragraphStyle: p])
}
func tw(_ s: String, _ f: NSFont) -> CGFloat { ceil(attrs(s, f, .black).size().width) }
func wrappedLines(_ s: String, _ f: NSFont, _ w: CGFloat, cap: Int) -> Int {
    let r = attrs(s, f, .black, wrap: true).boundingRect(
        with: CGSize(width: w, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin], context: nil)
    return max(1, min(cap, Int(ceil(r.height / lineH(f)))))
}

// MARK: - 悬浮窗模型（y 轴向下，坐标相对窗口左上角）
final class Win {
    struct Opt { let label: String; var recommended = false; var selected = false }

    let W: CGFloat
    let pad: CGFloat = 12
    var y: CGFloat = 10
    var cmds: [() -> Void] = []
    var marks: [String: CGFloat] = [:]
    var sumCount = 0
    var contentW: CGFloat { W - pad * 2 }
    var height: CGFloat { y + 6 }

    init(_ w: CGFloat) { W = w }

    func label(_ s: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular, _ color: NSColor = T.hi,
               width: CGFloat? = nil, lines: Int = 1, spacing: CGFloat = 4) {
        let f = font(size, weight)
        let w = width ?? contentW
        let n = lines
        let h = lineH(f) * CGFloat(n)
        let px = pad, py = y
        let wrap = n > 1
        cmds.append {
            attrs(s, f, color, wrap: wrap).draw(
                with: CGRect(x: px, y: py, width: w, height: h),
                options: wrap ? [.usesLineFragmentOrigin, .truncatesLastVisibleLine] : [])
        }
        y += h + spacing
    }

    @discardableResult
    func button(_ title: String, bg: NSColor, fg: NSColor = T.btnText, width: CGFloat? = nil,
                height h: CGFloat = 24, border: NSColor? = nil, align: NSTextAlignment = .left,
                weight: NSFont.Weight = .regular, spacing: CGFloat = 4,
                x: CGFloat? = nil, y: CGFloat? = nil, advance: Bool = true) -> CGFloat {
        let f = font(11, weight)
        let w = width ?? min(contentW, tw(title, f) + 18)
        let px = x ?? pad
        let py = y ?? self.y
        cmds.append {
            let r = NSBezierPath(roundedRect: CGRect(x: px, y: py, width: w, height: h), xRadius: 6, yRadius: 6)
            if bg.alphaComponent > 0.01 { bg.setFill(); r.fill() }
            if let b = border { b.setStroke(); r.lineWidth = 1; r.stroke() }
            let lh = lineH(f)
            attrs(title, f, fg, align: align).draw(in: CGRect(x: px + 9, y: py + (h - lh) / 2, width: w - 18, height: lh))
        }
        if advance { self.y += h + spacing }
        return w
    }

    // 现状：每个选项整行块
    func oldQuestion(_ idx: Int, _ total: Int, _ q: String, _ opts: [String]) {
        let s = "⚠ \(idx)/\(total) " + q
        label(s, 11, .medium, T.amber, lines: wrappedLines(s, font(11, .medium), contentW, cap: 2))
        for o in opts { button(o, bg: T.opt, width: contentW) }
    }

    // 改后：流式横排，推荐项高亮
    func options(_ opts: [Opt], more: Int = 0) {
        let f = font(11)
        let h: CGFloat = 24, gap: CGFloat = 6
        let cw = contentW, p = pad
        var x = p
        var rowTop = y
        for (i, o) in opts.enumerated() {
            let title = (o.selected ? "✓ " : (o.recommended ? "★ " : "")) + o.label
            let w = min(cw, tw(title, f) + 18)
            if x > p && x + w > p + cw + 0.5 { x = p; rowTop += h + gap }
            marks["opt\(i)"] = rowTop + h / 2
            button(title, bg: o.selected ? T.optSel : T.opt, width: w, height: h,
                   border: (o.recommended && !o.selected) ? T.amber : nil,
                   x: x, y: rowTop, advance: false)
            x += w + gap
        }
        y = rowTop + h + 4
        if more > 0 {
            let py = y
            let s = "更多 ▾（还有 \(more) 个）"
            let f2 = font(11)
            cmds.append { attrs(s, f2, T.dim).draw(in: CGRect(x: p + 4, y: py + 2, width: cw - 8, height: 18)) }
            y += 22
        }
    }

    func questionHead(_ idx: Int, _ total: Int, _ q: String) {
        let s = "⚠ \(idx)/\(total) " + q
        let f = font(11, .medium)
        marks["q"] = y + 8
        label(s, 11, .medium, T.amber, lines: wrappedLines(s, f, contentW, cap: 2))
    }

    func pager(_ idx: Int, _ total: Int, _ answered: [Bool], submit: Bool = false, ready: Bool = false) {
        let py = y
        let h: CGFloat = 26
        let p = pad
        marks["pager"] = py + h / 2
        var x = p
        let af = font(14, .medium)
        let prevColor = idx > 1 ? T.mid : T.dim
        let nextColor = idx < total ? T.mid : T.dim
        let x0 = x
        cmds.append { attrs("‹", af, prevColor).draw(in: CGRect(x: x0, y: py + 2, width: 14, height: 22)) }
        x += 18
        for i in 0..<total {
            let cx = x + 4, cy = py + h / 2
            let isCur = (i == idx - 1)
            let isAns = i < answered.count && answered[i]
            cmds.append {
                let r = NSBezierPath(ovalIn: CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7))
                if isAns { T.green.setFill(); r.fill() }
                else if isCur { T.amber.setFill(); r.fill() }
                else { T.dotOff.setStroke(); r.lineWidth = 1; r.stroke() }
            }
            x += 11
        }
        let x1 = x + 2
        cmds.append { attrs("›", af, nextColor).draw(in: CGRect(x: x1, y: py + 2, width: 14, height: 22)) }
        if submit {
            button("提交审批", bg: ready ? T.submitReady : T.submitOff,
                   fg: ready ? NSColor(calibratedWhite: 0.98, alpha: 1) : NSColor(calibratedWhite: 0.6, alpha: 1),
                   width: 110, height: 26, align: .center, weight: .semibold,
                   x: p + contentW - 110, y: py, advance: false)
        }
        y += h + 6
    }

    func submitOld() {
        button("提交审批", bg: T.submitOff, fg: NSColor(calibratedWhite: 0.6, alpha: 1),
               width: 110, height: 26, align: .center, weight: .semibold, spacing: 6)
    }

    func header(_ running: Int, _ pending: Int, collapsed: Bool = false) {
        let f = font(12, .semibold)
        let title = running > 0 ? "DSH · \(running) 个运行中" : "DSH · 空闲"
        let titleW = tw(title, f)
        let py = y
        let p = pad
        let cw = contentW
        marks["hdr"] = py + 9
        cmds.append { attrs(title, f, T.hi).draw(in: CGRect(x: p, y: py, width: titleW + 2, height: lineH(f))) }
        var x = p + titleW + 10
        if pending > 0 {
            let bf = font(11, .semibold)
            let badge = "⚠ \(pending)"
            let bw = tw(badge, bf) + 14
            let bx = x
            cmds.append {
                let r = NSBezierPath(roundedRect: CGRect(x: bx, y: py - 1, width: bw, height: 18), xRadius: 9, yRadius: 9)
                T.amberSoft.setFill(); r.fill()
                attrs(badge, bf, T.amber).draw(in: CGRect(x: bx, y: py - 1 + (18 - lineH(bf)) / 2, width: bw, height: lineH(bf)))
            }
            x += bw + 8
        }
        let btns = [collapsed ? "🔒" : "🔓", "◐", "⇔", collapsed ? "▸" : "▾"]
        var bx = p + cw - CGFloat(btns.count) * 24
        let bf2 = font(12)
        for b in btns {
            let px2 = bx
            cmds.append { attrs(b, bf2, T.hdrBtn).draw(in: CGRect(x: px2, y: py, width: 22, height: 18)) }
            bx += 24
        }
        y += 20 + 10
    }

    // 改后：有待办的会话标题行（收起 = 一行摘要；展开 = ▾ + 角标）
    func summaryRow(_ title: String, pending: Int, expanded: Bool = false) {
        let h: CGFloat = 28
        let py = y
        let p = pad
        let cw = contentW
        sumCount += 1
        marks["sum\(sumCount)"] = py + h / 2
        let badge = "⚠ \(pending)"
        let f = font(11, .semibold)
        let bw = tw(badge, f) + 14
        let t = (expanded ? "▾ " : "▸ ") + title
        let tf = font(11, .medium)
        cmds.append {
            let r = NSBezierPath(roundedRect: CGRect(x: p, y: py, width: cw, height: h), xRadius: 6, yRadius: 6)
            T.rowBg.setFill(); r.fill()
            let bx = p + cw - bw - 8
            let br = NSBezierPath(roundedRect: CGRect(x: bx, y: py + 5, width: bw, height: 18), xRadius: 9, yRadius: 9)
            T.amberSoft.setFill(); br.fill()
            attrs(badge, f, T.amber).draw(in: CGRect(x: bx, y: py + 5 + (18 - lineH(f)) / 2, width: bw, height: lineH(f)))
            attrs(t, tf, T.hi).draw(in: CGRect(x: p + 8, y: py + (h - lineH(tf)) / 2, width: cw - bw - 26, height: lineH(tf)))
        }
        y += h + 8
    }

    func sessionRow(_ title: String, _ meta: String, metaColor: NSColor = T.green, child: Bool = false, agent: String? = nil) {
        label((child ? "↳ " : "") + title, 12, .semibold, T.hi, spacing: 2)
        if let a = agent, !a.isEmpty { label(a, 10, .regular, T.dim, spacing: 2) }
        label(meta, 10, .regular, metaColor, spacing: 6)
    }

    func meta(_ s: String) { label(s, 10, .regular, T.green, spacing: 6) }
    func hint(_ s: String) { y += 2; label(s, 11, .regular, T.dim, spacing: 4) }

    func approvalCard(_ tool: String, ui: String = "A") {
        label((ui == "B" ? "🔧 工具审批" : "⚠ 权限确认") + " · " + tool, 11, .semibold, T.amber, spacing: 4)
        let py = y
        marks["card"] = py + 12
        let f = font(11)
        var x = pad
        let items: [(String, NSColor)] = ui == "B"
            ? [("Always Allow", T.allow), ("Allow", T.allow), ("Reject", T.reject), ("取消", T.reject)]
            : [("允许一次", T.allow), ("拒绝", T.reject)]
        for (t, c) in items {
            let w = tw(t, f) + 18
            button(t, bg: c, width: w, height: 24, x: x, y: py, advance: false)
            x += w + 8
        }
        y = py + 24 + 6
    }

    func draw(at origin: CGPoint, clip: CGFloat? = nil, scrollbar: Bool = false) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        let h = clip ?? height
        g.saveGState()
        g.translateBy(x: origin.x, y: origin.y)
        let r = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: W, height: h), xRadius: 12, yRadius: 12)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: 8), blur: 18, color: NSColor(calibratedWhite: 0, alpha: 0.30).cgColor)
        T.winBg.setFill(); r.fill()
        g.restoreGState()
        T.winBorder.setStroke(); r.lineWidth = 1; r.stroke()
        g.saveGState()
        r.addClip()
        for c in cmds { c() }
        if scrollbar {
            let sb = NSBezierPath(roundedRect: CGRect(x: W - 7, y: 14, width: 3.5, height: 96), xRadius: 2, yRadius: 2)
            NSColor(white: 1, alpha: 0.4).setFill(); sb.fill()
        }
        g.restoreGState()
        g.restoreGState()
    }
}

// MARK: - 画布工具
func bg(_ b: CGRect) {
    let g = NSGradient(starting: NSColor(calibratedWhite: 0.95, alpha: 1),
                       ending: NSColor(calibratedWhite: 0.87, alpha: 1))!
    g.draw(in: b, angle: -90)
}
func ctext(_ s: String, _ p: CGPoint, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
           _ color: NSColor = T.canvasText, width: CGFloat = 600, lines: Int = 1) {
    let f = font(size, weight)
    attrs(s, f, color, wrap: lines > 1).draw(
        with: CGRect(x: p.x, y: p.y, width: width, height: lineH(f) * CGFloat(lines)),
        options: lines > 1 ? [.usesLineFragmentOrigin] : [])
}
@discardableResult
func cpara(_ lines: [String], _ p: CGPoint, width: CGFloat, size: CGFloat = 12, color: NSColor = T.canvasDim) -> CGFloat {
    var yy = p.y
    let f = font(size)
    for l in lines {
        let n = wrappedLines(l, f, width, cap: 4)
        attrs(l, f, color, wrap: true).draw(with: CGRect(x: p.x, y: yy, width: width, height: lineH(f) * CGFloat(n)),
                                            options: [.usesLineFragmentOrigin])
        yy += lineH(f) * CGFloat(n) + 3
    }
    return yy - p.y
}
func arrowHead(_ a: CGPoint, _ b: CGPoint, _ color: NSColor) {
    let ang = atan2(b.y - a.y, b.x - a.x)
    let h = NSBezierPath()
    h.move(to: b)
    h.line(to: CGPoint(x: b.x - 9 * cos(ang - 0.45), y: b.y - 9 * sin(ang - 0.45)))
    h.line(to: CGPoint(x: b.x - 9 * cos(ang + 0.45), y: b.y - 9 * sin(ang + 0.45)))
    h.close()
    color.setFill(); h.fill()
}
func arrow(_ a: CGPoint, _ b: CGPoint, _ label: String? = nil, color: NSColor = T.canvasDim) {
    let p = NSBezierPath()
    p.move(to: a); p.line(to: b)
    color.setStroke(); p.lineWidth = 1.5; p.stroke()
    arrowHead(a, b, color)
    if let l = label {
        let f = font(11)
        let w = tw(l, f)
        ctext(l, CGPoint(x: (a.x + b.x) / 2 - w / 2, y: (a.y + b.y) / 2 - 20), 11, .regular, color, width: w + 4)
    }
}
func elbow(_ pts: [CGPoint], color: NSColor = T.canvasDim) {
    let p = NSBezierPath()
    p.move(to: pts[0])
    for i in 1..<pts.count { p.line(to: pts[i]) }
    color.setStroke(); p.lineWidth = 1.5; p.stroke()
    arrowHead(pts[pts.count - 2], pts[pts.count - 1], color)
}
func dashed(_ a: CGPoint, _ b: CGPoint, _ color: NSColor) {
    let p = NSBezierPath()
    p.move(to: a); p.line(to: b)
    p.setLineDash([5, 4], count: 2, phase: 0)
    color.setStroke(); p.lineWidth = 1.5; p.stroke()
}
func annotate(_ text: String, y: CGFloat, fromX: CGFloat, toX: CGFloat, width: CGFloat) {
    let p = NSBezierPath()
    p.move(to: CGPoint(x: fromX, y: y)); p.line(to: CGPoint(x: toX - 4, y: y))
    T.canvasDim.setStroke(); p.lineWidth = 1; p.stroke()
    ctext(text, CGPoint(x: toX, y: y - 7), 11, .regular, T.canvasText, width: width, lines: 2)
}
func tooltip(_ text: String, at p: CGPoint, width: CGFloat) {
    let f = font(11)
    let n = wrappedLines(text, f, width - 16, cap: 3)
    let h = lineH(f) * CGFloat(n) + 12
    let r = NSBezierPath(roundedRect: CGRect(x: p.x, y: p.y, width: width, height: h), xRadius: 6, yRadius: 6)
    if let g = NSGraphicsContext.current?.cgContext {
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: 4), blur: 10, color: NSColor(calibratedWhite: 0, alpha: 0.35).cgColor)
        NSColor(calibratedWhite: 0.97, alpha: 1).setFill(); r.fill()
        g.restoreGState()
    }
    attrs(text, f, T.canvasText, wrap: true).draw(with: CGRect(x: p.x + 8, y: p.y + 6, width: width - 16, height: h - 12),
                                                   options: [.usesLineFragmentOrigin])
}

// MARK: - 场景数据（取自用户截图）
let A_T = "29481【安全】深圳市南山区人民医院-住院预交…"
let A_M = "MiniMax-M4 · 执行中 · 运行 15m · seq 1 · 40.4k tok"
let B_T = "泉州一院「患者移动平台」登录页整改"
let B_M = "MiniMax-M4 · 执行中 · 运行 8m · seq 3 · 22.1k tok"
let QA = ["归属校验用哪个判据方案？",
          "prepayRecord/find 的 openId 怎么取？",
          "改动范围到哪里？",
          "无卡患者 / 新生儿 / 手动选号模式怎么处理？"]
let QA_OPT: [[Win.Opt]] = [
    [.init(label: "A 身份证锚点 + HIS 反查", recommended: true),
     .init(label: "B 仅 SHC 就诊人 + 绑卡住院号比对"),
     .init(label: "C 前端带 bindingId/medicalId")],
    [.init(label: "实现内读 header（B 类）", recommended: true),
     .init(label: "契约加 openId header（A 类）")],
    [.init(label: "本单 3 接口 + 修 getChargeTotal 绕过", recommended: true),
     .init(label: "顺带覆盖同类 4 个未校验接口")],
    [.init(label: "先摸底南山医院实际流程再定", recommended: true),
     .init(label: "严格 fail-closed，不做放行"),
     .init(label: "预留配置开关控制放行")],
]
let QB = ["泉州一院「患者移动平台」的登录页对应哪个工程？",
          "采用哪种整改方案？",
          "本 story 的改动范围到哪里？"]
let QB_OPT: [[Win.Opt]] = [
    [.init(label: "v5 ip-pat-mgr-web 登录页", recommended: true),
     .init(label: "v5 ip-pat-web 患者端"),
     .init(label: "v6_Front patient2.0 / user"),
     .init(label: "工作区外仓库（锐狐 / ip-dtr-web）")],
    [.init(label: "改 RSA/SM2 非对称加密", recommended: true),
     .init(label: "服务端下发一次性会话密钥"),
     .init(label: "取消前端加密 + HTTPS + 服务端强校验"),
     .init(label: "先只圈定范围，方案另行评审")],
    [.init(label: "登录页 + 全部硬编码密钥点", recommended: true),
     .init(label: "仅登录页（PAT-03 字面范围）"),
     .init(label: "全部密钥点 + 关联 PAT-01 验证现状")],
]
func oldLabels(_ opts: [Win.Opt]) -> [String] { opts.map { $0.label + ($0.recommended ? "（推荐）" : "") } }

// MARK: - 窗口构造
func winOld() -> Win {
    let w = Win(300)
    w.header(2, 0)
    w.approvalCard("工具")
    for i in 0..<4 { w.oldQuestion(i + 1, 4, QA[i], oldLabels(QA_OPT[i])) }
    w.submitOld()
    w.sessionRow(A_T, A_M)
    w.approvalCard("工具")
    for i in 0..<3 { w.oldQuestion(i + 1, 3, QB[i], oldLabels(QB_OPT[i])) }
    w.submitOld()
    w.sessionRow(B_T, B_M)
    return w
}

func winNew() -> Win {
    let w = Win(300)
    w.header(2, 9)
    w.summaryRow(A_T, pending: 5, expanded: true)
    w.meta(A_M)
    w.approvalCard("工具")
    w.questionHead(1, 4, QA[0])
    w.options(QA_OPT[0])
    w.pager(1, 4, [])
    w.summaryRow(B_T, pending: 4)
    w.hint("还有 10 个会话未显示 · 点击展开")
    return w
}

func state1() -> Win {
    let w = Win(300)
    w.header(2, 9)
    w.summaryRow(A_T, pending: 5, expanded: true)
    w.meta(A_M)
    w.approvalCard("工具")
    w.questionHead(1, 4, QA[0])
    w.options(QA_OPT[0])
    w.pager(1, 4, [])
    w.summaryRow(B_T, pending: 4)
    w.hint("还有 10 个会话未显示 · 点击展开")
    return w
}
func state2() -> Win {
    let w = Win(300)
    w.header(2, 9)
    w.summaryRow(A_T, pending: 5)
    w.summaryRow(B_T, pending: 4, expanded: true)
    w.meta(B_M)
    w.approvalCard("工具")
    w.questionHead(1, 3, QB[0])
    w.options(Array(QB_OPT[0].prefix(3)), more: 1)
    w.pager(1, 3, [])
    w.hint("还有 10 个会话未显示 · 点击展开")
    return w
}
func state3() -> Win {
    let w = Win(300)
    w.header(2, 9)
    w.summaryRow(A_T, pending: 5, expanded: true)
    w.meta(A_M)
    w.approvalCard("工具")
    w.questionHead(2, 4, QA[1])
    var opts = QA_OPT[1]; opts[0].selected = true
    w.options(opts)
    w.pager(2, 4, [true, false, false, false])
    w.summaryRow(B_T, pending: 4)
    return w
}
func state4() -> Win {
    let w = Win(300)
    w.header(2, 9)
    w.summaryRow(A_T, pending: 5, expanded: true)
    w.meta(A_M)
    w.approvalCard("工具")
    w.questionHead(4, 4, QA[3])
    var opts = QA_OPT[3]; opts[0].selected = true
    w.options(opts)
    w.pager(4, 4, [true, true, true, false], submit: true, ready: true)
    w.summaryRow(B_T, pending: 4)
    return w
}
func state5() -> Win {
    let w = Win(300)
    w.header(2, 4)
    w.sessionRow(A_T, "MiniMax-M4 · 等待中 · seq 2 · 41.0k tok", metaColor: T.amber)
    w.summaryRow(B_T, pending: 4, expanded: true)
    w.meta(B_M)
    w.approvalCard("工具")
    w.questionHead(1, 3, QB[0])
    w.options(Array(QB_OPT[0].prefix(3)), more: 1)
    w.pager(1, 3, [])
    w.hint("还有 10 个会话未显示 · 点击展开")
    return w
}
func winPill() -> Win {
    let w = Win(300)
    w.y = 16
    w.header(2, 9, collapsed: true)
    return w
}
func winAll() -> Win {
    let w = Win(300)
    w.header(3, 9)
    w.summaryRow(A_T, pending: 5, expanded: true)
    w.meta(A_M)
    w.approvalCard("工具")
    w.questionHead(1, 4, QA[0])
    w.options(QA_OPT[0])
    w.pager(1, 4, [])
    w.summaryRow(B_T, pending: 4, expanded: true)
    w.meta(B_M)
    w.approvalCard("工具")
    w.questionHead(1, 3, QB[0])
    w.options(Array(QB_OPT[0].prefix(3)), more: 1)
    w.pager(1, 3, [])
    w.sessionRow("31207 门诊挂号接口幂等修复", "MiniMax-M4 · 执行中 · 运行 6m · seq 2 · 12.3k tok")
    w.sessionRow("结算中心对账任务性能优化", "codebuddy · 执行中 · 运行 21m · seq 7 · 58.2k tok")
    w.sessionRow("用户画像标签同步脚本", "MiniMax-M4 · 空闲 · seq 4 · 9.6k tok", metaColor: T.blue)
    w.sessionRow("提取桥接与插件交互证据", "MiniMax-M4 · 执行中 · 运行 2m · seq 1 · 3.1k tok",
                 child: true, agent: "deepseek-flash-minimax-china")
    w.sessionRow("订单超时自动关单逻辑", "MiniMax-M4 · 等待中 · seq 3 · 18.0k tok", metaColor: T.amber)
    w.sessionRow("数据看板周报生成", "MiniMax-M4 · 空闲 · seq 2 · 6.4k tok", metaColor: T.blue)
    w.hint("收起（共 12 个会话）")
    return w
}
let LONG_OPT = "取消前端加密 + HTTPS + 服务端强校验（需与安全组确认排期与灰度方案）"
func win380() -> Win {
    let w = Win(380)
    w.header(2, 9)
    w.summaryRow(B_T, pending: 4, expanded: true)
    w.meta(B_M)
    w.approvalCard("工具")
    w.questionHead(1, 3, QB[1])
    w.options([.init(label: "改 RSA/SM2 非对称加密", recommended: true),
               .init(label: "服务端下发一次性会话密钥"),
               .init(label: LONG_OPT)], more: 1)
    w.pager(1, 3, [])
    return w
}
func state9() -> Win {
    let w = Win(380)
    w.header(2, 9)
    w.summaryRow(B_T, pending: 4, expanded: true)
    w.meta(B_M)
    w.questionHead(1, 3, QB[0])
    w.options(Array(QB_OPT[0].prefix(3)), more: 1)
    w.pager(1, 3, [])
    w.label("⚠ 还有 2 组问题待答 · 共 5 题", 11, .medium, T.amber, spacing: 4)
    w.hint("还有 10 个会话未显示 · 点击展开")
    return w
}

// MARK: - 图 1：现状 vs 改后
func makeCompare() -> (CGSize, (CGRect) -> Void) {
    let old = winOld()
    let new = winNew()
    let oldClip: CGFloat = 560
    let top: CGFloat = 118
    let x0: CGFloat = 40, x1: CGFloat = 420
    let size = CGSize(width: 920, height: 800)
    return (size, { b in
        bg(b)
        ctext("悬浮窗样式对比 · 同一场景（2 个会话 · 7 道待答问题 · 宽度 300）", CGPoint(x: 40, y: 28), 17, .semibold, width: 840)
        ctext("左：现状（全量平铺）　右：改后（会话级 + 问题级折叠）", CGPoint(x: 40, y: 56), 12, .regular, T.canvasDim, width: 840)
        ctext("现状", CGPoint(x: x0, y: 92), 13, .semibold, T.red, width: 60)
        ctext("30+ 行 · 顶满屏高", CGPoint(x: x0 + 42, y: 93), 11, .regular, T.canvasDim, width: 240)
        ctext("改后", CGPoint(x: x1, y: 92), 13, .semibold, T.okGreen, width: 60)
        ctext("约 12 行 · 高度降到约 1/3", CGPoint(x: x1 + 42, y: 93), 11, .regular, T.canvasDim, width: 240)

        old.draw(at: CGPoint(x: x0, y: top), clip: oldClip)
        let cy = top + oldClip
        dashed(CGPoint(x: x0 - 10, y: cy + 10), CGPoint(x: x0 + 310, y: cy + 10), T.red)
        ctext("↓ 窗口高度 = 屏高 − 40：超出部分被裁掉，且无法滚动", CGPoint(x: x0, y: cy + 18), 12, .medium, T.red, width: 320, lines: 2)
        cpara(["· 审批卡 + 4 题 × 全部选项全部平铺",
               "· 两个会话叠加 → 顶满屏高，底部选项点不到"],
              CGPoint(x: x0, y: cy + 62), width: 320)

        new.draw(at: CGPoint(x: x1, y: top))
        let ax = x1 + 300 + 14
        annotate("待处理角标（总数）", y: top + (new.marks["hdr"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("展开的会话（▾ 可收起）", y: top + (new.marks["sum1"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("审批卡不变", y: top + (new.marks["card"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("只显示当前题", y: top + (new.marks["q"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("推荐项高亮 ★", y: top + (new.marks["opt0"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("分页 · 末题才出提交", y: top + (new.marks["pager"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        annotate("其余待办压成一行", y: top + (new.marks["sum2"] ?? 0), fromX: x1 + 302, toX: ax, width: 150)
        cpara(["· 只展开一个待办会话，其余压成一行摘要",
               "· 摘要行 = ▸ 标题 + ⚠ N（待处理项数），点一下切换",
               "· 多题批次只显示当前题；底部分页 ‹ ●○○○ ›，末题才出「提交审批」",
               "· 选项：推荐项置顶高亮 ★，最多 3 个，其余收进「更多 ▾」",
               "· header 加待处理总数角标；会话标题移到卡片上方",
               "· 长标签截断一行，悬停显示全文"],
              CGPoint(x: x1, y: top + new.height + 18), width: 320)
    })
}

// MARK: - 图 2：交互流
func makeFlow() -> (CGSize, (CGRect) -> Void) {
    let s = [state1(), state2(), state3(), state4()]
    let caps = [
        "① 默认：只展开最近活动的待办会话；其余有待办的会话压成一行摘要",
        "② 点另一行摘要：当前会话收起，切换过去（手风琴）",
        "③ 选完一题自动跳下一题；绿点 = 已答，‹ › 可回看修改",
        "④ 末题才出「提交审批」；提交后卡片消失，自动切到下一个待办，角标 9 → 4",
    ]
    let x0: CGFloat = 40, x1: CGFloat = 420
    let r1y: CGFloat = 110
    let row1H = max(s[0].height, s[1].height)
    let midY = r1y + row1H + 86
    let r2y = midY + 30
    let row2H = max(s[2].height, s[3].height)
    let size = CGSize(width: 780, height: r2y + row2H + 96)
    let pos = [CGPoint(x: x0, y: r1y), CGPoint(x: x1, y: r1y), CGPoint(x: x0, y: r2y), CGPoint(x: x1, y: r2y)]
    return (size, { b in
        bg(b)
        ctext("交互图 · 折叠后的操作流", CGPoint(x: 40, y: 28), 17, .semibold, width: 700)
        ctext("同一时刻只展开一个会话 · 多题逐题作答 · 提交后自动切到下一个待办", CGPoint(x: 40, y: 56), 12, .regular, T.canvasDim, width: 700)
        for i in 0..<4 {
            s[i].draw(at: pos[i])
            cpara([caps[i]], CGPoint(x: pos[i].x, y: pos[i].y + s[i].height + 10), width: 300)
        }
        arrow(CGPoint(x: x0 + 304, y: r1y + 130), CGPoint(x: x1 - 6, y: r1y + 130), "点击 ▸")
        arrow(CGPoint(x: x0 + 304, y: r2y + 130), CGPoint(x: x1 - 6, y: r2y + 130), "到末题")
        let rx = x1 + 300 + 24
        elbow([CGPoint(x: x1 + 304, y: r1y + 100), CGPoint(x: rx, y: r1y + 100), CGPoint(x: rx, y: midY),
               CGPoint(x: 20, y: midY), CGPoint(x: 20, y: r2y + 100), CGPoint(x: x0 - 6, y: r2y + 100)])
        ctext("② → ③ 继续作答", CGPoint(x: x0 + 150, y: midY - 18), 11, .regular, T.canvasDim, width: 200)
    })
}

// MARK: - 图 3：边界情况
func makeEdge() -> (CGSize, (CGRect) -> Void) {
    let s5 = state5()
    let pill = winPill()
    let all = winAll()
    let w380 = win380()
    let s9 = state9()
    let x0: CGFloat = 40, x1: CGFloat = 420
    let top: CGFloat = 110
    let allClip: CGFloat = 400
    let row2y = top + s5.height + 110
    let size = CGSize(width: 840, height: row2y + allClip + 110)
    let p380 = CGPoint(x: x1, y: top + pill.height + 76)
    return (size, { b in
        bg(b)
        ctext("边界情况 · 提交后 / 收起态 / 超长内容 / 宽版", CGPoint(x: 40, y: 28), 17, .semibold, width: 760)
        ctext("⑤ 提交后的自动切换　⑥ 全部展开时的封顶与滚动　⑦ 收起态药丸　⑧ 380 宽下的选项横排　⑨ 多批问题", CGPoint(x: 40, y: 56), 12, .regular, T.canvasDim, width: 760)

        s5.draw(at: CGPoint(x: x0, y: top))
        cpara(["⑤ 提交后：A 的卡片消失、回到普通会话行；自动展开下一个待办会话 B；角标 9 → 4"],
              CGPoint(x: x0, y: top + s5.height + 10), width: 320)

        pill.draw(at: CGPoint(x: x1, y: top))
        cpara(["⑦ 收起成药丸时仍显示 ⚠ 9，不展开也知道有活要干"],
              CGPoint(x: x1, y: top + pill.height + 10), width: 380)

        w380.draw(at: p380)
        if let oy = w380.marks["opt2"] {
            tooltip(LONG_OPT, at: CGPoint(x: p380.x + 100, y: p380.y + oy + 16), width: 280)
        }
        cpara(["⑧ 380 / 480 宽：短标签自动两个一行（300 宽下同一题换行成 3 行）；长标签截断一行，悬停显示全文"],
              CGPoint(x: x1, y: p380.y + w380.height + 10), width: 380)

        s9.draw(at: CGPoint(x: x1, y: row2y))
        cpara(["⑨ 同一会话有多批问题：只显示当前批，底部提示「还有 N 组问题待答」，答完自动切下一批"],
              CGPoint(x: x1, y: row2y + s9.height + 10), width: 380)

        all.draw(at: CGPoint(x: x0, y: row2y), clip: allClip, scrollbar: true)
        cpara(["⑥ 保留「全部展开」开关：12 个会话全量显示时，窗口封顶 min(屏高 × 0.5, 520pt)，超出部分内部滚动，不再顶满屏"],
              CGPoint(x: x0, y: row2y + allClip + 10), width: 320)
        cpara(["· 上图为封顶后的窗口（示意 400pt）：右侧细条为滚动条"],
              CGPoint(x: x0, y: row2y + allClip + 62), width: 320, size: 11)
    })
}

// MARK: - 渲染
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
    var body: ((CGRect) -> Void)?
    override func draw(_ dirtyRect: NSRect) { body?(bounds) }
}

func writePNG(_ size: CGSize, to path: String, _ body: @escaping (CGRect) -> Void) {
    let v = FlippedView(frame: CGRect(origin: .zero, size: size))
    v.body = body
    let scale: CGFloat = 2
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    v.cacheDisplay(in: v.bounds, to: rep)
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: URL(fileURLWithPath: path))
    print("wrote \(path) \(Int(size.width * scale))x\(Int(size.height * scale))")
}

@main
struct MockupRenderer {
    static func main() {
        let dir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath
        let a = makeCompare()
        writePNG(a.0, to: dir + "/overlay-mockup-1-compare.png", a.1)
        let f = makeFlow()
        writePNG(f.0, to: dir + "/overlay-mockup-2-flow.png", f.1)
        let e = makeEdge()
        writePNG(e.0, to: dir + "/overlay-mockup-3-edge.png", e.1)
    }
}
