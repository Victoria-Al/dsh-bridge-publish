# DSH 会话悬浮窗

在 macOS 桌面放一个**全局常驻**的小窗，显示 DSH 中正在运行的会话与进度，并在需要审批/确认时直接弹卡代答。

- **与敲敲猫（TYPINCAT）完全解耦**：无需安装敲敲猫，不读/写敲敲猫任何状态。
- **真正的全局悬浮**：原生独立窗口（`level=.floating` + `canJoinAllSpaces`），DSH 切后台、最小化、被其它窗口遮挡时依然可见。DSH Web 插件面板做不到这点，所以保留原生悬浮窗 + 插件桥接的混合架构。
- **DSH 存活即显示**：检测到 DSH 进程（bundle id `com.deepseek.dsh`）运行时显示，退出则隐藏，再次打开自动恢复。
- **零第三方 Python 依赖**：全部脚本纯 Python 标准库；审批采集/代答在浏览器插件内完成，不需要 zstd / HMAC 外部脚本。

## 功能

### 会话列表与信息呈现

- 默认只显示 **4 条主会话**（运行中优先），底部有「还有 N 个会话未显示 · 点击展开」提示行；**点击可展开至全部**（最多 12 条），再点「收起（共 N 个会话）」回到 4 条。
- 标题生成前的会话不再占最显眼位置显示裸 UUID，改为「**未命名会话 · {id 前 6 位}**」。
- 运行时长由 overlay **本地计时**（插件不写 `elapsed`），因此不会出现假的「运行 0s」；重启后已在运行的会话不显示时长，待下一轮重新起算。
- meta 行**不溢出**：模型名缩写（`codebuddy@hy4flash-free` → `codebuddy`，超长截断），易被截断的轮次 / token 后置，尾部超长以 `…` 收尾。

### 子会话分组归属

- 子会话**紧跟父会话**显示，按**生成顺序**（父会话 `subagentCatalog` 的 `createdAt`）排列，标题带 `↳` 前缀。
- 父会话同屏时，子会话第二行只显示 **agent name** 并缩进 12pt；父会话不在列表时保留完整归属行「主会话 … · agentName」。
- 折叠态（默认 4 条）只放主会话，子会话需展开后可见；父会话不在本次列表里的子会话按独立行参与排序。
- 采集侧补传 `parentId` / `origin` / `parentTitle` / `agentName` / `spawnAt`；bridge fallback 模式下这些字段缺失，悬浮窗行为与旧版一致。

### 审批代答

- 三类审批卡片：
  - **A 类**（DSH 原生权限确认）：`sessionStatus.pendingInteraction` → `PendingApproval.answer('allowed-once'|'rejected')`。
  - **B 类**（NTR 工具审批）：订阅 `dsh-ntr` 插件的 `/api/acp/stream` SSE → `connection.rpc.call('/acp','permission/respond')` 代答（先到者赢，与 dsh-ntr 自带审批卡共享 ledger）。
  - **C 类**（问答/方案选择）：`PendingQuestion.answer({answers})`，支持多题/多选/单选。
- 点击会话行跳转（通过内置 `dsh-session-jump` 插件调用 `uiWorkspace.openSession`）。

### 悬浮窗交互

- 拖动、角落吸附、锁定（🔒）、收起（▾）、宽度（⇔）、样式（◐）切换，位置与配置记忆。点击/拖动精确区分（>8px 才算拖动，单击会话行不跳位）。
- 列表**展开 / 收起不改变窗口位置**：顶边固定向下生长，新底边将超出屏幕时改为贴底向上生长，且不会跨屏；面板 ▾ 收起会**重置展开态**，再展开回到 4 条。
- 透明样式可读性：底色 alpha 由 0.52 提升到 **0.72**，header 按钮 tint 由 0.6 提升到 **0.85**，浅色背景下文字与按钮更易辨认。

## 环境要求

| 项 | 要求 |
|---|---|
| 系统 | macOS（验证于 macOS 15 / Apple Silicon） |
| DSH | 0.3.0-rc.1（已在 0.3.0-rc.1 验证；client 插件显式声明 `inject` 服务以兼容 Cordis 4.2.0 的 inject gate。升级 DSH 后若失效见下方回滚） |
| Swift | `swiftc`（安装 Xcode Command Line Tools：`xcode-select --install`） |
| Python | Python 3（系统自带 `/usr/bin/python3` 即可） |
| NTR（可选） | 若要支持 B 类工具审批，需安装 `dsh-ntr` 插件；未装则 A/C 类仍可用、B 类不显示 |

## 安装

```bash
git clone https://github.com/Victoria-Al/dsh-bridge-publish.git
cd dsh-bridge-publish
python3 install.py --dry-run     # 先预览会改什么
python3 install.py               # 正式安装
```

安装脚本自动完成：
1. `swiftc` 编译悬浮窗；
2. 把运行文件复制到 `~/Library/Application Support/dsh-session-overlay/`（**不在敲敲猫目录下**）；
3. 把 `dsh-session-jump` 插件以软链装进当前 DSH profile，并修改其 `package.json`（只增改插件项，备份为 `.bak-dsh-overlay`，不整份覆盖）；
4. 生成并加载 `~/Library/LaunchAgents/com.local.dsh-session-overlay.plist`，让 bridge 常驻。

**最后一步：重启 DSH 一次**，插件才会加载。

### 指定 profile / 数据目录

```bash
python3 install.py --profile web            # 默认自动发现（优先 desktop）
python3 install.py --data-dir /some/path    # 自定义数据目录
```

## 卸载

```bash
python3 uninstall.py             # 移除 LaunchAgent + 插件软链 + package.json 插件项
python3 uninstall.py --dry-run   # 预览
```

数据目录（配置/状态/日志）默认保留，需彻底清理时手动删除：

```bash
rm -rf ~/Library/Application Support/dsh-session-overlay
```

## 原理（插件化架构）

```
浏览器渲染进程（dsh-session-jump 插件 client.js）      Node host（lib/index.js）     overlay（Swift 原生）
ctx.sessions.list.getSnapshot() ─┐
uiSession.sessionStatus ─────────┼─ collect() ──POST /state──> state.json ───读───> 渲染
EventSource('/api/acp/stream') ──┘                                                      │ 点击
  （dsh-ntr 的 B 类审批）                                action.json <────写────────────┘
                                                             │
PendingApproval.answer()   <──GET /action── <────────────────┤
PendingQuestion.answer()                                     │
connection.rpc.call('/acp', 'permission/respond') <──type:acp┘
                              ──POST /action-result──> action-result.json ──> 显示结果
uiWorkspace.openSession(id) <──GET /pending── <── jump-request.json（overlay 写）
```

- **采集与代答都在插件 client（浏览器渲染进程）**：DSH 的 `ctx.sessions` / `uiSession.sessionStatus` / `PendingApproval.answer` / `PendingQuestion.answer` 只存在于渲染进程，Node host 没有这些服务。
- **B 类是独立通道**：`dsh-ntr` 插件用 `ctx.connection.fetch.register('/api/acp/stream')` + `rpc.handle('/acp')` 自建审批 ledger，与 DSH 原生 `sessionStatus` 互不镜像。client 用 `EventSource` 订阅其 SSE 事件（`permission/request`/`resolved`/`synced`/`expired`），代答走 `/acp/permission/respond`。**注意**：`permission/request` 等事件不在 DSH app.asar 里，而在 dsh-ntr 插件目录。
- **Node host 只做文件桥**：把 client 推来的 state 写盘、把 overlay 写的 action 暴露给 client、回写 action-result。
- **bridge.py 退居保活**：检测到插件心跳（`plugin-mode.flag`，5s 内）就让出采集/代答，只负责保活 overlay；插件停了自动恢复旧的外部采集作为 fallback。
- **全局显示**：overlay 是原生 `level=.floating` 窗口，加 DSH 进程存活检测——DSH 开着就显示（无论前后台），退出就隐藏。

所有路径由环境变量 `DSH_OVERLAY_HOME` 决定（安装脚本写入 LaunchAgent），不绑定敲敲猫。鉴权协议内联在 [src/dsh_auth.py](src/dsh_auth.py)，不依赖你机器上的 `~/bin/dsh-session-rename.py`（仅 fallback 模式用到）。

## 与敲敲猫的关系

历史上悬浮窗曾作为敲敲猫的旁挂小窗。现已**完全解耦**：
- 不修改敲敲猫二进制/包；
- 不写敲敲猫的 `claude-signal.txt`；
- 即使敲敲猫未安装、未运行，悬浮窗照常工作。

## 已知限制

- 采集/代答/跳转依赖 DSH 插件 API（`ctx.sessions` / `PendingApproval` / `uiWorkspace.openSession`），DSH 大版本升级后可能失效 → 用 `uninstall.py` 回滚，bridge.py 会自动恢复外部采集 fallback。
- **DSH 0.3.0+（Cordis 4.2.0+）启用严格 `inject` gate**：client 插件必须在返回对象里显式声明所用服务（`sessions` / `uiSession` / `uiSession.sessionStatus` / `uiWorkspace` / `connection`），否则访问会抛 `cannot get property "…" without inject`，导致采集为空。本版本已声明；若未来 DSH 再次调整服务名，表现为心跳 `plugin-mode.flag` 中 `offline:true` / `kinds` 含 `without inject`。
- B 类审批依赖 `dsh-ntr` 插件：未安装该插件时 B 类卡片不显示；与 dsh-ntr 自带审批卡**先到者赢**（两边都能代答同一个 requestId，后到的会收到 `unknown_request`）。
- 悬浮窗只对「DSH 进程存活期间」有意义：DSH 未运行时没有会话数据可显示（窗口会隐藏）。
- `seq` 显示为会话轮次数（`sessionStats.turns`）：client 侧 projection 不暴露事件序号（真正的 `asOfSeq` 只在 host RPC），故用轮次作为进度近似。

## 目录结构

```
install.py / uninstall.py     一键安装/卸载（纯标准库）
src/                          bridge.py（保活 fallback）+ dsh_auth.py + overlay.swift + jump.swift + overlay-config.py
plugin/                       dsh-session-jump 插件（lib/index.js host + lib/client.js 浏览器）
```

## License

MIT — 见 [LICENSE](LICENSE)。
