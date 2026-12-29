/* DSH session overlay bridge — browser side (webview).
 *
 * All DSH session/approval APIs (ctx.sessions, uiSession, PendingApproval,
 * PendingQuestion) live in the RENDERER, so collection + answering happen here.
 * The Node host only bridges files (state.json / action.json) via local routes.
 */
window.__ModuleLoader__.load({
  id: 'dsh-session-jump',
  factory() {
    const NAME = 'dsh-session-jump';
    const ROOT = '/session-jump';
    const log = (...a) => { try { console.log('[' + NAME + ']', ...a); } catch {} };
    const text = (v) => {
      if (typeof v === 'string') return v;
      if (v && typeof v === 'object') {
        if (typeof v.en === 'string') return v.en;
        const first = Object.values(v).find((x) => typeof x === 'string');
        if (first) return first;
      }
      return '';
    };
    const svc = (ctx, name) => {
      try { return ctx.get(name); } catch { return undefined; }
    };

    const apply = (ctx) => {
      // 动态取服务：Cordis 下服务可能晚于 apply 就绪，闭包捕获会永久持有 undefined。
      // 采用 dsh-ntr 已验证模式——每次使用时 ctx.get()，不闭包捕获。
      const getSvc = () => ({
        sessions: svc(ctx, 'sessions'),
        uiSession: svc(ctx, 'uiSession'),
        uiWorkspace: svc(ctx, 'uiWorkspace'),
      });
      log('apply v4 (inject gate for DSH 0.3.0)');

      let lastActionAt = 0;
      let lastStateSig = '';

      // ---- B 类：订阅 dsh-ntr 的 /api/acp/stream SSE（NTR 插件自有审批 ledger）----
      const pendingB = new Map();
      let acpStream = null;
      const subscribeAcp = () => {
        try {
          acpStream = new EventSource('/api/acp/stream');
          acpStream.onmessage = (ev) => {
            let e;
            try { e = JSON.parse(ev.data); } catch { return; }
            const t = e && e.type;
            if (t === 'permission/request') {
              pendingB.set(e.requestId, {
                requestId: e.requestId,
                sessionId: e.dshSessionId || e.sessionId || '',
                toolName: e.toolName || '工具',
                reason: e.reason || '',
                options: Array.isArray(e.options) ? e.options : [],
                deadlineAt: e.deadlineAt || 0,
                // CodeBuddy 提问型审批：题干与选项在 questions 里，options 只是允许/拒绝。
                askKind: e.askKind || '',
                questions: Array.isArray(e.questions) ? e.questions : [],
              });
              log('B pending', e.requestId, e.toolName, e.askKind || '', (e.questions || []).length);
            } else if (t === 'permission/resolved' || t === 'permission/synced') {
              if (e.requestId) pendingB.delete(e.requestId);
              if (Array.isArray(e.requestIds)) e.requestIds.forEach((id) => pendingB.delete(id));
            } else if (t === 'permission/expired') {
              const now = Date.now();
              for (const [id, v] of pendingB) if (v.deadlineAt && now > v.deadlineAt) pendingB.delete(id);
            }
          };
          acpStream.onerror = () => {};
        } catch (err) { log('SSE subscribe error', err && err.message); }
      };
      subscribeAcp();

      // ---- collect sessions + pending interactions from renderer APIs ----
      const collect = () => {
        const out = { sessions: [], approvals: [], offline: true };
        try {
          const { sessions, uiSession } = getSvc();
          const list = sessions?.list?.getSnapshot?.();
          const statusMap = uiSession?.sessionStatus?.getSnapshot?.();
          if (!list) return out;
          out.offline = false;

          const ids = Array.isArray(list.ids) ? list.ids : Object.keys(list.byId || {});
          const byId = list.byId || {};
          const projections = list.projectionsBySession || {};
          const runningCount = { n: 0 };

          for (const id of ids) {
            const s = byId[id] || {};
            const st = statusMap && typeof statusMap.get === 'function'
              ? statusMap.get(id) : undefined;
            const running = !!st?.running;
            if (running) runningCount.n += 1;
            const proj = projections[id] || {};
            const vals = proj.values || {};
            // 子会话归属：父会话标题 + 父会话 subagentCatalog 里的 agent name
            const parentId = text(s.parentId);
            const parent = parentId ? (byId[parentId] || {}) : null;
            const parentVals = parentId ? (projections[parentId]?.values || byId[parentId]?.projectionValues || {}) : {};
            const catalog = Array.isArray(parentVals.subagentCatalog) ? parentVals.subagentCatalog : [];
            const entry = catalog.find((e) => e && e.id === id);
            // spawnAt：父会话 subagentCatalog 条目的 createdAt 归一化为毫秒数值。
            // 实测是毫秒整数；兼容秒级数字与 ISO 字符串。取不到则省略字段，不写 0/null。
            let spawnAt = null;
            const rawSpawnAt = entry?.createdAt;
            if (typeof rawSpawnAt === 'number' && Number.isFinite(rawSpawnAt) && rawSpawnAt > 0) {
              spawnAt = rawSpawnAt < 1e12 ? rawSpawnAt * 1000 : rawSpawnAt;
            } else if (typeof rawSpawnAt === 'string' && rawSpawnAt.trim()) {
              const n = Number(rawSpawnAt);
              if (Number.isFinite(n) && n > 0) spawnAt = n < 1e12 ? n * 1000 : n;
              else {
                const t = Date.parse(rawSpawnAt);
                if (Number.isFinite(t) && t > 0) spawnAt = t;
              }
            }

            const session = {
              id,
              title: text(s.title) || text(vals.subagent?.label) || text(s.displayTitle) || id,
              // 模型在 client projection 的 modelSelection.lastUsed.model（asar 已验证）
              model: text(s.model) || text(vals.model) || text(vals.modelSelection?.lastUsed?.model) || '',
              source: 'plugin',
              running,
              state: running ? 'running' : (st?.completionUnread ? 'waiting' : 'idle'),
              // client 侧 values 无 seq 字段（真正的 seq 未进快照），用 turn 数表达进度
              seq: Number(vals.sessionStats?.turns ?? 0) || 0,
              tokens: Number(vals.tokenUsage?.outputTokens ?? vals.tokens ?? proj.tokenUsage?.outputTokens) || 0,
              cwd: text(s.cwd),
              updatedAt: Number(s.updatedAt) || 0,
              questions: [],
              error: proj.state === 'error',
              parentId,
              origin: text(s.origin),
              parentTitle: parent ? (text(parent.title) || text(parent.displayTitle) || '') : '',
              agentName: text(entry?.name),
            };
            if (spawnAt !== null) session.spawnAt = spawnAt;

            const pi = st?.pendingInteraction;
            if (pi) {
              if (pi.kind === 'question' || pi.kind === 'plan-review') {
                const qs = Array.isArray(pi.questions) ? pi.questions : [];
                session.questions = qs.slice(0, 4).map((q, qi) => ({
                  key: text(pi.key),
                  id: text(q.id) || String(qi),
                  question: text(q.question),
                  header: text(q.header),
                  multiSelect: !!q.multiSelect,
                  callId: text(pi.callId),
                  options: (Array.isArray(q.options) ? q.options : []).slice(0, 6).map((o, oi) => ({
                    label: text(o.label) || text(o.description) || ('选项' + (oi + 1)),
                    description: text(o.description),
                  })),
                }));
                out.approvals.push({
                  key: text(pi.key), ui: 'C', answerVia: 'plugin',
                  sessionId: id, callId: text(pi.callId),
                  questions: session.questions,
                });
              } else if (pi.kind === 'approval') {
                out.approvals.push({
                  key: text(pi.key), ui: 'A', answerVia: 'plugin',
                  sessionId: id,
                  toolName: text(pi.toolName) || '工具',
                  reason: text(pi.reason),
                  displayReason: text(pi.displayReason),
                  callId: text(pi.callId),
                  options: [
                    { optionId: 'allowed-once', name: '允许一次' },
                    { optionId: 'rejected', name: '拒绝' },
                  ],
                });
              }
            }
            out.sessions.push(session);
          }
          // 合并 NTR B 类审批（SSE 通道，独立于 sessionStatus）
          for (const v of pendingB.values()) {
            const isQuestion = v.askKind === 'question' && v.questions.length > 0;
            out.approvals.push({
              key: 'acp:' + v.requestId, ui: 'B', answerVia: 'rpc',
              sessionId: v.sessionId, requestId: v.requestId,
              toolName: v.toolName, reason: v.reason,
              displayReason: v.reason,
              isQuestion,
              options: v.options.slice(0, 3).map((o) => ({ optionId: o.optionId, name: o.name })),
            });
            // 提问型审批把结构化题干/选项并入所属会话，复用 overlay 的问题步进渲染。
            // q_0..q_n 与 dsh-ntr 的 questionAnswersOf 键一致，answer 直接回传。
            if (isQuestion) {
              const s = out.sessions.find((x) => x.id === v.sessionId);
              if (s) {
                s.questions = s.questions.concat(v.questions.slice(0, 4).map((q, qi) => ({
                  key: 'acp:' + v.requestId,
                  id: 'q_' + qi,
                  question: text(q.question),
                  header: text(q.header),
                  multiSelect: !!q.multiSelect,
                  callId: 'acp:' + v.requestId,
                  options: (Array.isArray(q.options) ? q.options : []).slice(0, 6).map((o, oi) => ({
                    label: text(o.label) || text(o.description) || ('选项' + (oi + 1)),
                    description: text(o.description),
                  })),
                })));
              }
            }
          }
          // 运行中的优先，同类按最近活动倒序（与 overlay 展示顺序一致）
          out.sessions.sort((a, b) => {
            const ar = a.running ? 1 : 0, br = b.running ? 1 : 0;
            if (ar !== br) return br - ar;
            return (Number(b.updatedAt) || 0) - (Number(a.updatedAt) || 0);
          });
          if (out.sessions.length > 12) out.sessions.length = 12;
        } catch (e) {
          log('collect error', e && e.message);
        }
        return out;
      };

      const post = async (path, obj) => {
        try {
          const r = await fetch(ROOT + path, {
            method: 'POST', credentials: 'same-origin',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify(obj || {}),
          });
          return r.ok ? await r.json() : null;
        } catch { return null; }
      };
      const get = async (path) => {
        try {
          const r = await fetch(ROOT + path, { credentials: 'same-origin' });
          return r.ok ? await r.json() : null;
        } catch { return null; }
      };

      // ---- answer a pending interaction from overlay action.json ----
      const answerAction = async (action) => {
        if (!action || !action.type) return;
        const at = Number(action.at) || 0;
        if (at <= lastActionAt) return;
        lastActionAt = at;

        try {
          // B 类提问型审批（CodeBuddy）：答案走 answers，不是 optionId
          if (action.type === 'answer' && text(action.key).startsWith('acp:')) {
            const reqId = text(action.key).slice(4);
            const answers = {};
            for (const item of (action.answer && action.answer.answers) || []) {
              const qid = text(item.id);
              const sel = (Array.isArray(item.selected) ? item.selected : []).map(text).filter(Boolean);
              if (!qid || sel.length === 0) continue;
              answers[qid] = sel.length === 1 ? sel[0] : sel;
            }
            if (!reqId || Object.keys(answers).length === 0) {
              await post('/action-result', { ok: false, message: '缺少答案' });
              return;
            }
            const conn = svc(ctx, 'connection');
            const r = await conn?.rpc?.call?.('/acp', 'permission/respond', { requestId: reqId, answers });
            pendingB.delete(reqId);
            const ok = !!(r && (r.ok !== false));
            await post('/action-result', { ok, message: ok ? '已提交' : '提交失败' });
            log('B question answered', reqId, ok);
            return;
          }

          // B 类（NTR）：走 /acp/permission/respond RPC 代答
          if (action.type === 'acp') {
            const reqId = text(action.requestId);
            if (!reqId) { await post('/action-result', { ok: false, message: '缺少 requestId' }); return; }
            const conn = svc(ctx, 'connection');
            const payload = { requestId: reqId };
            if (text(action.optionId)) payload.optionId = text(action.optionId);
            const r = await conn?.rpc?.call?.('/acp', 'permission/respond', payload);
            pendingB.delete(reqId);
            const ok = !!(r && (r.ok !== false));
            await post('/action-result', { ok, message: ok ? '已审批' : '审批失败' });
            log('B answered', reqId, ok);
            return;
          }

          const { uiSession } = getSvc();
          const statusMap = uiSession?.sessionStatus?.getSnapshot?.();
          const findPending = (key) => {
            if (!statusMap || typeof statusMap.forEach !== 'function') return undefined;
            let found;
            statusMap.forEach((st) => {
              const pi = st?.pendingInteraction;
              if (pi && text(pi.key) === key) found = pi;
            });
            return found;
          };

          if (action.type === 'approval') {
            const pi = findPending(text(action.key));
            if (!pi || typeof pi.answer !== 'function') {
              await post('/action-result', { ok: false, message: '未找到待审批项' });
              return;
            }
            await pi.answer(action.decision === 'rejected' ? 'rejected' : 'allowed-once');
            await post('/action-result', { ok: true, message: '已审批' });
            log('answered approval', action.decision);
            return;
          }

          if (action.type === 'answer') {
            const pi = findPending(text(action.key));
            if (!pi || typeof pi.answer !== 'function') {
              await post('/action-result', { ok: false, message: '未找到待回答问题' });
              return;
            }
            const ans = action.answer && action.answer.answers ? action.answer : { answers: [] };
            await pi.answer(ans);
            await post('/action-result', { ok: true, message: '已提交' });
            log('answered question');
            return;
          }
        } catch (e) {
          await post('/action-result', { ok: false, message: String(e && e.message || e) });
          log('answer error', e && e.message);
        }
      };

      // ---- main tick ----
      const tick = async () => {
        // heartbeat: 通知 bridge.py 插件已接管
        const hbState = collect();
        const qCount = hbState.sessions.reduce((n, s) => n + ((s.questions || []).length), 0);
        let statusSize = -1;
        const kinds = [];
        try {
          const us = getSvc().uiSession;
          const sm = us?.sessionStatus?.getSnapshot?.();
          if (sm && typeof sm.size === 'number') {
            statusSize = sm.size;
            if (typeof sm.forEach === 'function') {
              sm.forEach((st, sid) => {
                const k = st?.pendingInteraction?.kind;
                if (k) kinds.push(String(sid).slice(0, 8) + ':' + k);
              });
            }
          }
        } catch (e) { kinds.push('err:' + String(e && e.message || e)); }
        await post('/heartbeat', { sessions: hbState.sessions.length,
                                   approvals: hbState.approvals.length,
                                   questions: qCount,
                                   statusSize, kinds: kinds.slice(0, 8),
                                   offline: hbState.offline });

        // jump request -> openSession
        const jump = await get('/pending');
        if (jump && typeof jump.sessionId === 'string' && jump.sessionId) {
          try { getSvc().uiWorkspace?.openSession?.(jump.sessionId); } catch (e) { log('jump error', e); }
        }

        // action request -> answer()
        const action = await get('/action');
        if (action && action.type) await answerAction(action);

        // collect -> host writes state.json every tick.
        // (No dedup: the external bridge may have overwritten state.json in
        //  fallback mode; an unconditional POST keeps the plugin as authority.)
        const state = collect();
        await post('/state', state);
      };

      const timer = setInterval(() => { tick().catch((e) => log('tick error', e)); }, 400);
      tick().catch((e) => log('initial tick error', e));
      ctx.effect(() => () => {
        clearInterval(timer);
        try { acpStream?.close?.(); } catch {}
      }, NAME + ': poll');
    };

    // DSH 0.3.0 (Cordis 4.2.0) enforces a strict inject gate: services not
    // declared here are unreachable via ctx.get() and throw
    // "cannot get property ... without inject". Declare every service the
    // client face reads so collect()/answerAction()/jump work again.
    return {
      apply,
      inject: ['sessions', 'uiSession', 'uiSession.sessionStatus', 'uiWorkspace', 'connection'],
      name: NAME,
    };
  },
});
