# DSH 会话悬浮窗 — 实现方案与演进记录

> 位置：`~/Library/Application Support/com.orbitgroup.typincat/dsh-bridge/`
> 最后更新：2026-12-06

## 一、目标与边界

在敲敲猫（TYPINCAT）旁边放一个常驻小窗，显示 DSH 中正在运行的会话、进度，以及需要人处理的审批/提问，并允许直接在窗上选择。

**用户明确约束（不可违背）**：
1. **不修改敲敲猫二进制**（`Assembly-CSharp.dll` 无源码，不改包）。
2. **悬浮窗与 typinCat 完全解耦**：敲敲猫的 `catIsClaude` 已关闭，`claude-signal.txt` 仅为可选联动；悬浮窗的采集、展示、代答均不依赖敲敲猫任何状态——即使敲敲猫未运行也不受影响。
3. **悬浮窗必须全局显示**：DSH 开启时就显示，**无论 DSH 是否在前台**（最小化、切后台、被其它窗口遮挡都可见）。此能力由原生 Swift overlay（`level=.floating` + `canJoinAllSpaces`，DSH 进程存活时显示）提供；DSH Web 插件面板（`shell.overlay`）只在窗口框架内可见、受前后台限制，无法满足。
4. 插件立场随方案演进：最初坚决不装插件（要自己封装发布）；2026-12-02 批准把会话跳转做成本地 DSH 插件作为发布雏形；2026-12-06 确定走 **A 混合方案**（插件承载采集/代答 + 保留原生悬浮窗保证全局显示）。
5. 会话跳转：`uiWorkspace.openSession(id)`（插件渲染进程内调用）已端到端验证；Cmd+K + OCR 方案已放弃。

## 二、当前架构

```
DSH 数据源                bridge.py (daemon, 纯标准库)          悬浮窗 (Swift/AppKit)
─────────────────────────────────────────────────────────────────────────────
session/list RPC   ──┐
~/.codebuddy/...   ──┼─→ collect() ─→ state.json ─────────────→ overlay 渲染
心跳 JSON          ──┘      ↑              ↑                     │
                            │              │                     │ 点击
approval/asked     ──┐      │              │                     ↓
 (zstd 日志)        ─┼─→ tail_approval_logs()   handle_action() ← action.json
permission/request ─┘      │              │         │
 (SSE /api/acp/stream)     │              │         ├─→ /acp/permission/respond  (UI B)
                           └─ refresh.flag│         └─→ userQuestions/answer     (问答)
                              (即时触发)   │
                                          └─→ claude-signal.txt (猫动画，可选)
```

### 文件
| 文件 | 作用 |
|---|---|
| `bridge.py` | 主守护进程：采集会话/审批/提问，写 `state.json`，处理 `action.json`，可选写猫信号 |
| `overlay.swift` + `jump.swift` | 悬浮窗 UI（一起编译成 `overlay` 二进制） |
| `state.json` | UI 契约：`sessions[]` / `approvals[]` / `primary` / `signal` |
| `action.json` / `action-result.json` | UI → bridge 的代答命令与结果 |
| `refresh.flag` | UI 点击后写的即时刷新信号 |
| `logs` / `state.bak*.json` | 调试 |

### 关键通道（都经过实测）
1. **会话与进度**：`POST /api/session/list`（HMAC cookie 复用 `~/bin/dsh-session-rename.py`），降级到 `~/.codebuddy/sessions/*.json` 心跳。
2. **进度指标**：`projections.asOfSeq`（seq）与 `tokenUsage.outputTokens`（tok），配合首次观测起算的运行时长。DSH 不提供百分比，故不显示假精确进度。
3. **猫动画（可选）**：`claude-signal.txt` 写 `start|work|ask|done|fail|end` 六态；`settings.json.catIsClaude` 控制。用户已关掉猫的 Claude 联动，两者**可独立工作**。

## 三、审批/提问的三套机制（都支持）

| 类型 | 检测 | 回答 |
|---|---|---|
| **A 权限确认**（「等待审批 / 工具 X 请求越权执行 / 允许一次 / 拒绝」） | `tail_approval_logs()` 增量解码 `~/.dsh/sessions/*/*/session.v4.jsonl.zstd` 的 `approval/asked` / `approval/decided` | CGEvent **Enter / Esc**；点击前先让悬浮窗退出 key window、激活 DSH、等 1s、连按两次 |
| **B 工具审批**（「Always Allow / Allow / Reject / 取消」） | SSE `GET /api/acp/stream` 解析 `permission/request` / `resolved` / `synced` | `POST /acp/<method>` 的 `permission/respond`（`{requestId, optionId?}`；取消不带 optionId） |
| **C 问答/方案选择**（`ask_user_question`） | `session/list` 投影的 `userQuestions.active` | `userQuestions/answer`（`{agentId, callId, answer:{answers:[{id,selected}]}}`）；支持多题/多选/单选 |

**关键坑（已解决）**：
- zstd 日志是**多帧拼接**。必须把「最后一段」也当完整帧解码——否则刚写入的 `approval/asked` 要等下一个事件才可见（表现为「确认后才弹卡」）。
- 用**事件自带时间戳**判断新鲜度，不能用读取时刻（否则历史审批在 daemon 启动时被误显示）。
- Vision OCR 对 DSH 窗口截图返回 0 结果（对合成图正常），故**完全移除 OCR**。
- A 类按键代答：悬浮窗是 key window 时 Enter 发给了自己；必须 `NSApp.deactivate()` + `resignKey()` + 激活 DSH + 延时。
- `permission/respond` 的 HTTP 路径是 **`/acp/<method>`**（不是 `/api/permission/respond`），payload 直接放字段、**无 `args` 包装**。

## 四、状态同步提速（2026-11-28）

- `POLL_SEC` 2s → **1s**。
- 点击任意按钮写 `refresh.flag` → bridge 立即采集，并临时切到 0.4s 快轮询一拍。
- overlay 点击后本地乐观更新（按钮立即变「已发送 ✓」并禁用），不等 DSH 确认。

## 五、当前进度

**已完成**
- 会话列表 + 进度（seq/token/时长），最多 3 行；拖动、右上角锚定、位置记忆。
- 三套审批/提问机制全部接入，卡片显示 + 代答 + 结果回写。
- 与敲敲猫解耦；`--install` 默认不动 `catIsClaude`（`--with-cat` 可选）。
- OCR 完全移除；不装插件；不改 app.asar。
- 编译、进程、SSE 连接、zstd 增量解码、RPC 端点均验证通过。

**已知限制 / 待优化**
1. 会话跳转目前只聚焦 DSH，不定位具体会话（用户要求的简化）。
2. `sessionId` 在 zstd 审批事件里没有，A 类卡片的 `sessionId` 为空（不影响代答）。
3. `permission/expired` 无 `requestId`，靠 `deadlineAt` 清理，可能有短暂残留。
4. 多审批时最多显示 2 张卡；审批「已处理」状态保留 12 秒。
5. 历史审批的 `answered` 缓存窗口 12 秒，仅用于视觉反馈。

## 六、转化为 DSH 插件的方案（后续发布用）

调研结论（已验证）：DSH 0.2.2-rc.5 的客户端插件通过 `dsh.client.inject` + `cordis.patch.yml` 挂载，浏览器端模块用 `window.__ModuleLoader__.load({id, factory})` 注册，`ctx.get('uiWorkspace').openSession(id)` 是唯一受支持的会话跳转原语。已有范例：`dsh-ntr`、`dsh-better-sidebar`、`dsh-cost-meter`。

**迁移映射**（外部通道 → 插件内部能力）：
| 现在（外部） | 插件内 |
|---|---|
| `session/list` RPC 读会话 | `ctx.sessions` / `ctx.uiWorkspace` 直接读 |
| zstd 日志 tail 检测 A 类 | `ctx.remote.$on(...)` 实时接瀑布事件；公开会话状态面是 `ctx.sessionStatus`（`HostObservable<SessionStatusSnapshot>`，含 `pendingInteraction/running/completionUnread`）；`pendingSnapshot` 是 private，不可直接用 |
| SSE `/api/acp/stream` 检测 B 类 | **dsh-ntr 插件注册的事件流**（不在 app.asar 内）：client `EventSource("/api/acp/stream")` 订阅 `permission/request`/`resolved`/`synced`/`expired`（带 `permission/` 前缀）；代答走 `ctx.get("connection").rpc.call("/acp","permission/respond",{requestId,optionId?})`。注意不是 `ctx.remote.$on`——该通道是 ntr 自有的 |
| `POST /acp/permission/respond` | 插件作权限 answerer 直接返回决策（`manager.respondPermission()` 为 ntr 自有实现，非官方 API） |
| `userQuestions/answer` RPC | `userQuestions` 是 host 服务；client 侧走 `PendingQuestion.answer(answer)` |
| CGEvent Enter/Esc 代答 A 类 | 插件作为 answerer 直接返回 `allowed-once`/`rejected`（不再模拟按键） |
| `claude-signal.txt` | 插件可完全不管（猫联动可选） |

**插件骨架**（源码在 `~/dsh-plugins/session-jump/`，已 link 安装到 desktop profile，当前只做跳转）：
```
package.json          dsh.bundle.patch + dsh.client{platform:'web', immediately:true}
cordis.patch.yml      - insert: [{id, name}]（包名必须与 __ModuleLoader__.load 的 id 一致）
lib/index.js          host: export {inject, apply}; ctx.webServer.register / ctx.remote
lib/client.js         browser: window.__ModuleLoader__.load({id, factory(){return {apply, inject, name}}})
```
安装：`dsh plugin --profile <name> add <pkg>`（会同步 `dsh.profile.bundles`）。

**迁移原则（2026-12-06 定为 A 混合）**：保持 `state.json` 的 UI 契约不变（overlay 实际只读 `sessions/approvals/offline`），由插件 host 接管采集/代答并写 `state.json`；**保留原生 Swift overlay** 以满足全局显示与解耦约束。纯插件 Web 面板（`shell.overlay`）仅作未来备选——它受前后台/遮挡限制，无法全局显示。

## 七、常用命令

```bash
B="$HOME/Library/Application Support/com.orbitgroup.typincat/dsh-bridge"
python3 "$B/bridge.py" --once          # 单次采集，看 sessions/approvals
python3 "$B/bridge.py" --status        # 详细状态
cd "$B" && swiftc -O overlay.swift jump.swift -o overlay   # 重新编译悬浮窗
tail -f "$B/bridge.log" | grep -E 'SSE|approval|acp'
# 卸载服务：
python3 "$B/bridge.py" --uninstall
```


## 八、会话跳转插件（2026-12-02 新增）

- 插件源码：`~/dsh-plugins/session-jump/`（已安装到 desktop profile，link 方式）。
- 数据流：悬浮窗 `jump(to:title:)` 写 `~/.dsh/session-jump/jump-request.json` → 插件 host `fs.watchFile` → route `GET /session-jump/pending` → 插件 client `ctx.get('uiWorkspace').openSession(id)` → 真正跳转；同时 `dsh://open` 聚焦。
- host/client 均已用 Node mock 验证（读请求 → 返回并清空），悬浮窗写文件已验证。
- **2026-12-02 已重启 DSH 并端到端验证通过**：写 `jump-request.json` 指向 `session-e89bebf2`，localStorage `dsh.sessions.current` 变为该 id，证明 client 的 `openSession` 真正执行。
- 修复记录：`inject` 必须含 `connection`（否则 fence 把同源 fetch 判为 403）；点击/拖动阈值 4px→8px（手抖不再误判为拖动）；去掉 client 的 `lastSession` 去重（连点同一会话也能跳）；`OVERLAY CLICK -> <sid>` 写入 `jump-plugin.log` 便于确认触发。用户反馈「灵敏多了」。
- 回滚：删 `~/.dsh/profiles/desktop/package.json` 中 `dependencies["dsh-session-jump"]` 与 `bundles` 中对应项 + 删 `node_modules/dsh-session-jump` 软链；备份在 `package.json.bak-jump`（不要整份覆盖，因 profile 后来新增了其它依赖）。


## 九、悬浮窗交互改造（2026-12-05）

新增 `overlay-config.json`（同目录）+ `overlay-config.py`（标准库 CLI），overlay 用**内容签名**热加载（0.5s tick 检测，避免 mtime 同秒精度问题）。配置：`width`(260-560) / `anchor`(topRight|topLeft|bottomRight|bottomLeft|free) / `lockPosition` / `style`(border|plain) / `edgeCollapse` / `collapsed`。

- **大小**：W 改为实例变量从 config 读；header 加「⇔」按钮循环 300/380/480；stack 宽度约束保存为 `stackWidthConstraint` 并在 rebuild/applyStyle 更新 constant（否则约束把窗口压回旧宽度）。
- **样式**：`style=border` 时 host.layer 加 cornerRadius 12 / borderWidth 1 / 白12% border + `win.backgroundColor=.clear`；`plain` 恢复原深色半透明。
- **固定**：`anchor` 角落吸附（build/rebuild 按角落算位置，拖动结束记 free）；`lockPosition=true` 时 `leftMouseDragged` 直接 return event（硬锁）。
- **隐藏/收起**：header 加「▾/▸」按钮手动收起成 32px 药丸；`checkEdgeCollapse()` 在拖动结束判窗口中心距屏边 <24pt 自动收起（**只在 leftMouseUp 调用，不在 windowDidMove 调用**——否则默认贴顶位置会误触发）；`NSStatusItem` 菜单栏「◈」图标切换显示/隐藏。
- 保留：会话行单击跳转、审批/问答按钮、8px 点击/拖动阈值、默认右上角。

**验证**（AX `kAXPosition/kAXSize` 读真实 frame，截图在本环境被缓存不可靠）：width 480/300/380 生效（含热加载）；⇔ 按钮 380→480；▾/▸ 收起 32px↔84px；anchor bottomLeft→x=16、bottomRight→x=1404；默认位置不再误收起。贴边自动收起的 CGEvent 拖动无法触发 local monitor（测试方法限制），逻辑已就位。


## 十、两处 bug 修复（2026-12-05）
- **透明**：`applyStyle()` 的 border 分支此前只设 layer 圆角/边框、`win.backgroundColor=.clear`，无填充色 → 窗口只剩文字和白边。已补 `host.layer.backgroundColor = 深色 0.93`，plain 分支补 `=nil` 清残留；圆角/边框保留。
- **贴边不收起**：`checkEdgeCollapse()` 原比较窗口**中心**距屏边 <24pt，宽 300-380 的窗口中心不可能那么近屏边 → 改为比较窗口**四边**（`r.minX-f.minX` 等）。仍只在拖动路径调用，不进 `windowDidMove`。
- 备份：`overlay.swift.bak-fix2`。收起配置路径已用 AX 验证（84↔32）；贴边实际触发需用户手动拖确认（合成 CGEvent 不走 local monitor）。


## 十一、样式示例图 + 固定按钮 + 按钮加大（2026-12-05）
- **样式示例图**：`~/Downloads/overlay-style-options.png`（Core Graphics 离屏渲染，5 列 A-E：当前/更实/蓝灰描边/浅色磨砂/明亮主题）。本环境截图看不到悬浮窗，用离屏渲染模拟供用户选择，选定后再改 `applyStyle()`。
- **位置固定 UI**：header 新增 📌/📍 按钮 → `toggleLock()` 切换 `lockPosition`（此前只有 CLI 配置、无 UI）。锁定时图标 📌 + 高亮背景；`lockPosition=true` 时拖动被拦（`leftMouseDragged` 直接 return event）。
- **按钮加大**：三个 header 按钮统一用 `headerButton()` 生成——尺寸 28×22（AX 实测 30×24）、字体 11→13、圆角 6、带浅色背景；收起态高度从 32 提到 48 以容纳按钮。
- 验证：AX 读按钮 size 30×24；点击 📍 → config.lockPosition=true、图标变 📌；收起态 h=48。备份 `overlay.swift.bak-ui3`。


## 十二、固定图标/底色/底边固定修复（2026-12-05）
- **固定图标**：📌/📍 → **🔒/🔓**（更搭配深色窗口），按钮恢复无边框纯文字样式（26×17）。
- **底色调浅**：0.10/0.11/0.13 → **0.15/0.16/0.19**（border 与 plain 都改）。
- **底边固定 bug**：底部吸附（bottomRight/bottomLeft）时展开再收起窗口"上移"。两根因：
  1. `build()` 用 `overlay-pos.json` 的 `anchor=free` 覆盖了 config 的 bottomRight → 改为仅 `anchor=="free"` 时才恢复 pos 坐标；
  2. `windowDidMove` 在程序化 rebuild 后把 anchor 改成 free → 改为只在 `anchor=="free"` 时 savePos，不改 anchor。
  验证（AX，底部吸附）：展开 y=1032 h=84 → 收起 y=1076 h=40 → 再展开 y=1032 h=84，**底边恒为 1116**。
- 按钮样式示例图：`~/Downloads/overlay-button-options.png`（A-E 五款）。


## 十三、free 模式底边固定（2026-12-05）
- 用户实际是**拖窗口到底部**（`leftMouseUp` 把 anchor 设 `free`），不是 config 选 bottomRight，所以之前的 bottomRight 修复没覆盖到。
- `free` 模式展开/收起原用「保持左上角」→ 底部时底边乱跳。改为按**窗口中心相对屏幕中心**判断上下半区：
  - 下半区 → `y = f.minY + 8`（底边恒贴屏幕底，展开向上长）
  - 上半区 → `y = f.maxY - newH - 8`（顶边恒贴屏幕顶）
- 曾尝试 `y = frame.maxY - newH` 失败（展开被 clamp 后 maxY 变大，再收起算错），改为确定性贴边才解决。
- AX 验证（free + 底部）：收起 y=1076 h=40、展开 y=1032 h=84、再收起 y=1076 h=40，**底边恒 1116**。
- 副作用：free 模式展开/收起会把窗口吸附到最近屏幕边（对"底部固定"是合理行为）。
- 透明度过渡示例图：`~/Downloads/overlay-transparency-options.png`（A-E 五档，待用户选）。


## 十四、底色选定 C（2026-12-05）
- 用户从透明度示例图（A-E）选定 **C 档**：`0.13/0.14/0.17 @ alpha 0.86`。
- 已改 `applyStyle()` 的 border 分支 `host.layer.backgroundColor` 与 plain 分支 `win.backgroundColor` 两处。备份 `overlay.swift.bak-colorC`。


## 十五、底色微调（2026-12-05）
- 用户要「底色再浅一点 + 试下 B 的透明度」→ 改为 `0.16/0.17/0.20 @ alpha 0.80`（比 C 档 0.13/0.14/0.17 浅，alpha 用 B 档 0.80）。备份 `overlay.swift.bak-colorB`。


## 十六、底色选定（细边框+圆角示例图 C 档，2026-12-05）
- 用户参考「细边框+圆角」版本要了几张示例图（`~/Downloads/overlay-border-style-options.png`，A-E），选定 **C 档**：`0.12/0.13/0.16 @ alpha 0.90`。
- 已改 `applyStyle()` 两处底色（border layer + plain window）。备份 `overlay.swift.bak-colorC2`。


## 十七、底色微调（2026-12-05）
- 用户要「B 透明度 + 底色再浅一点」→ 改为 `0.15/0.16/0.19 @ alpha 0.88`。备份 `overlay.swift.bak-colorB2`。


## 十八、三档样式切换 + A 档底色（2026-12-05）
- 底色统一回 **A 档** `0.10/0.11/0.13 @ 0.93`（`baseColor` 常量，border/plain 都用）。
- 样式扩到三种：`border`（圆角+细边+底色）、`transparent`（圆角+12%白边、**无填充**=原透明版）、`plain`（无圆角无边框）。
- header 加「◐」按钮循环 `border→transparent→plain`；`overlay-config.py style=transparent|border|plain` 也可切。
- 验证：AX 点 ◐ 四次 → transparent/plain/border/transparent/plain 循环正常。备份 `overlay.swift.bak-transparent`。


## 十九、水平锚定 + 底边下移（2026-12-05）
- 用户反馈「左右展开（宽度切换）也有之前上下那种位置跳变」→ free 模式新增水平智能锚定：按窗口中心靠左/右，固定 `x = f.minX+8` 或 `x = f.maxX-W-8`，宽度变化时另一边动、位置不跳。
- 底边「再下一点」：下半区 `y = f.minY+2`（原 +8），clamp 下限同步 `f.minY+2`。
- AX 验证：宽 380→480 时 x 1412→1312、右边恒 1792；底边距可见底 3pt。备份 `overlay.swift.bak-horizontal`。


## 二十、去掉状态栏图标（2026-12-05）
- 用户要求去掉菜单栏 ◈ 图标 → 删除 `statusItem` 属性、`setupStatusItem()`、`toggleVisibility()` 及 build 里的调用。隐藏/显示改由 header 的 ▾/▸ 收起按钮承担。备份 `overlay.swift.bak-noStatus`。


## 二十一、插件化方向定稿 + 两条硬约束（2026-12-06）
- **全局显示约束**：悬浮窗必须「DSH 开启时就显示，无论是否前台」。核实结论：DSH Web 插件面板（`shell.overlay`）只在 DSH 窗口框架内可见，DSH 后台/最小化/被遮挡时不可见，Electron `alwaysOnTop` 在主进程、插件（渲染进程）拿不到 → **纯插件方案不满足**。必须保留原生 Swift overlay（`level=.floating` + `canJoinAllSpaces`），并加 DSH 进程存活检测（`NSWorkspace.runningApplications` 查 bundle id）：DSH 运行即显示、退出即隐藏。
- **与 typinCat 完全解耦**：`catIsClaude` 已关，`claude-signal.txt` 仅为可选联动；悬浮窗的采集/展示/代答均不依赖敲敲猫任何状态，敲敲猫未运行也不受影响。
- **方案定稿 A 混合**：插件（`~/dsh-plugins/session-jump/` 扩展）承载采集/代答（host 用 `ctx.sessions` / `ctx.remote.$on` / `sessionStatus`；client 用 `PendingApproval.answer` / `PendingQuestion.answer` 代答），继续写 `state.json`（仅留 overlay 实际读的 `sessions/approvals/offline`）供 overlay 消费；原生 overlay 保留全部交互与全局显示。`bridge.py` 瘦身为文件桥或退出。纯插件 Web 面板（B）降为备选。
- **第六节迁移映射已修正**：`pendingSnapshot`(private)→公开 `sessionStatus`；`ctx.userQuestions.answer`→client `PendingQuestion.answer`/host 服务；`manager.respondPermission()` 为 ntr 自有非官方 API；`approval/request` 事件名需实测。
- 完整方案见 `/Users/victoria/.codebuddy/plans/toasty-beacon-turing-rl6NbwJq.md`。


## 二十二、B 类审批（NTR 通道）修正（2026-12-07）
- **之前调研漏了**：全 asar 搜不到 `permission/request`/`/api/acp/stream` 就断言 B 类通道不存在——**错**。这些是 `dsh-ntr@0.5.3` 插件通过 `ctx.connection.fetch.register({path:'/api/acp/stream'})` + `connection.rpc.handle('/acp', ...)` 注册的，在插件目录 `~/.dsh/profiles/desktop/node_modules/dsh-ntr/`，不在 app.asar。
- **两套审批独立**：DSH 原生审批走 `approval/request` waterfall → `sessionStatus.pendingInteraction`（client 的 A/C 类）；NTR 审批走自有 permission ledger → SSE `/api/acp/stream` → `/acp/permission/respond`（B 类）。**互不镜像**。
- **本次修复**：client.js 加 `EventSource('/api/acp/stream')` 订阅 B 类、collect 合并 B 到 approvals（`ui:'B', answerVia:'rpc', requestId`）、answerAction 加 `type:'acp'` 分支用 `connection.rpc.call('/acp','permission/respond',...)` 代答；overlay 的 B 类按钮写 `type:'acp'` + requestId + optionId。
- 历史 bridge.py 的 B 类外部 SSE 实现是有效的，插件化时曾误删，现已补回。


## 二十三、多会话待办过长 → 三层折叠 + 高度封顶滚动（2026-12-25，样式与交互模拟图已确认）

- **问题**：多个会话同时有待办时，悬浮窗把每个待办会话的审批卡 + 整批问题 + 全部选项全量平铺（2 会话 7 题即 30+ 行）；高度只受 `屏高 − 40` 限制且没有滚动视图，超出部分被裁掉、底部选项点不到；会话标题画在卡片下方，卡片一长看不出归属；只画第一批问题，没有「还有 N 组」提示。
- **改后设计（用户已确认）**：
  - 会话级手风琴：有待办的会话压成一行摘要 `▾/▸ 标题 ⚠ N`，同一时刻只展开一个，点另一行即切换，答完自动切下一个待办。
  - 问题级步进：只显示当前题 `⚠ i/n`，底部分页点 `‹ ● ● ○ ›` 可回看修改，「提交审批」只在末题出现。
  - 选项级：推荐项置顶加 `★` 与琥珀描边，最多显示 3 个、其余进「更多 ▾」，长标签单行截断 + 悬停 tooltip；宽 ≥380 时短标签两个一行。
  - 可扫读性：header 加待处理总数角标（收起成药丸时仍显示）；会话标题移到卡片上方。
  - 高度：窗口封顶 `min(屏高 × 0.5, 520pt)`，超出部分用滚动条查看；列表保持「默认 4 个主会话 → 点提示行展开看全部（≤12）」，展开后靠滚动。
- **效果**：30+ 行 → 约 12 行，高度约降到 1/3；示例场景（A 会话 1 审批 + 4 题、B 会话 1 审批 + 3 题）header 角标 `⚠ 9`，提交后 `⚠ 4`。
- **模拟图**（AppKit 离屏渲染 2x，本机无截图权限；用于确认样式与交互，现已按此实现）：

**① 现状 vs 改后（W=300 并排）**——左：现状平铺，560pt 处被硬裁切且无法滚动；右：改后约 12 行。

![现状 vs 改后](mockups/overlay-mockup-1-compare.png)

**② 交互流**——①默认只展开一个 → ②点摘要行手风琴切换 → ③逐题作答（绿点=已答，`‹ ›` 回看）→ ④末题出「提交审批」，提交后自动切下一个待办、角标 9→4。

![交互流](mockups/overlay-mockup-2-flow.png)

**③ 边界情况**——⑤提交后自动切换 ⑥全部展开封顶 + 滚动 ⑦收起态药丸仍显示角标 ⑧380 宽选项横排 + 长标签 tooltip ⑨多批问题提示（⑨ 不实现，见下）。

![边界情况](mockups/overlay-mockup-3-edge.png)

- **⑨ 不实现**：插件每个会话只有一个 `pendingInteraction`，`questions` 的 `callId` 全部相同，分组恒为 1 组，「还有 N 组问题待答」永远不会触发。
- **配套改动**：
  - `plugin/lib/client.js`：B 类提问型审批（`askKind:'question'`）把结构化题干/选项并入所属会话的 `questions`（`q_0..q_n`，`callId:'acp:<requestId>'`），复用 overlay 的问题步进渲染；`answer` 动作按 `answers` 走 `/acp/permission/respond` 代答，而非 `optionId`。
  - `src/bridge.py`：插件心跳新鲜度 5s → 15s，新增 `plugin_state_grace()` 宽限保护（心跳刚断时保留插件写好的非空状态，不被空采集覆盖）；外部采集的 `offline` 恒为 `false`（仅表示采集通道断连，不表示无会话）。
- **状态**：改动计划见 `悬浮窗折叠与滚动-计划.md`（2026-12-25 已确认）；`src/overlay.swift` 已按上述设计实现，尚未部署/重启线上 overlay。重新出图：`swiftc -O -parse-as-library mockups/render-mockups.swift -o mockups/render-mockups && ./mockups/render-mockups mockups`。
