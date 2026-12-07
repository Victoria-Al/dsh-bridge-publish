import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

export const inject = ['webServer', 'connection'];
export const name = 'dsh-session-jump';

const HOME = os.homedir();
const DIR = path.join(HOME, '.dsh', 'session-jump');
const JUMP = path.join(DIR, 'jump-request.json');
const JUMP_DIR = process.env.DSH_OVERLAY_HOME || path.join(HOME, 'Library/Application Support/com.orbitgroup.typincat/dsh-bridge');
const STATE = path.join(JUMP_DIR, 'state.json');
const ACTION = path.join(JUMP_DIR, 'action.json');
const ACTION_RESULT = path.join(JUMP_DIR, 'action-result.json');
const PLUGIN_FLAG = path.join(JUMP_DIR, 'plugin-mode.flag');
const LOG = path.join(JUMP_DIR, 'jump-plugin.log');
const MAX_AGE_MS = 300000;

function dbg(msg) {
  try { fs.appendFileSync(LOG, new Date().toISOString() + ' ' + msg + '\n'); } catch {}
}
function readJSON(p) {
  try { return JSON.parse(fs.readFileSync(p, 'utf8')); } catch { return null; }
}
function writeAtomic(p, obj) {
  try {
    fs.mkdirSync(path.dirname(p), { recursive: true });
    const tmp = p + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(obj, null, 2));
    fs.renameSync(tmp, p);
    return true;
  } catch (e) { dbg('write fail ' + p + ': ' + e.message); return false; }
}

export function apply(ctx) {
  dbg('apply() v2 (state+answer bridge)');

  // ---- 跳转请求：overlay 写 jump-request.json → client 轮询 → openSession ----
  let pendingJump = null;
  let lastJumpAt = 0;
  const readJump = () => {
    const v = readJSON(JUMP);
    if (!v || typeof v.sessionId !== 'string' || !v.sessionId) return;
    const at = Number(v.at) || 0;
    if (at <= lastJumpAt || Date.now() - at > MAX_AGE_MS) return;
    lastJumpAt = at;
    pendingJump = { sessionId: v.sessionId };
    dbg('pending jump: ' + v.sessionId);
  };
  readJump();
  fs.watchFile(JUMP, { interval: 300 }, readJump);
  ctx.effect(() => () => { try { fs.unwatchFile(JUMP); } catch {} }, 'dsh-session-jump: jump watcher');

  // ---- 代答请求：overlay 写 action.json → client 轮询 → answer() → 回写结果 ----
  const readAction = () => readJSON(ACTION);
  const fence = (req) => {
    try { return ctx.connection?.requestRejection?.(req) === undefined; } catch { return false; }
  };
  const send = (res, code, obj) => {
    res.writeHead(code, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' });
    res.end(JSON.stringify(obj));
  };
  const body = (req) => new Promise((resolve) => {
    let raw = '';
    req.on('data', (c) => { raw += c; if (raw.length > 2e6) raw = ''; });
    req.on('end', () => { try { resolve(JSON.parse(raw || '{}')); } catch { resolve({}); } });
  });

  ctx.effect(() => ctx.webServer.register({
    kind: 'prefix',
    path: '/session-jump',
    async handler(req, res) {
      if (!fence(req)) { send(res, 403, { error: 'forbidden' }); return; }
      const p = new URL(req.url || '/', 'http://dsh.internal').pathname;

      // client 每拍把采集到的 state 推给 host，由 host 落盘给 overlay
      if (req.method === 'POST' && p === '/session-jump/state') {
        const data = await body(req);
        if (!data || typeof data !== 'object') { send(res, 400, { error: 'bad-body' }); return; }
        const out = {
          sessions: Array.isArray(data.sessions) ? data.sessions : [],
          approvals: Array.isArray(data.approvals) ? data.approvals : [],
          offline: !!data.offline,
          writeTime: Date.now(),
        };
        const ok = writeAtomic(STATE, out);
        send(res, 200, { ok });
        return;
      }

      // client 取跳转请求（一次性消费）
      if (req.method === 'GET' && p === '/session-jump/pending') {
        const v = pendingJump || {};
        pendingJump = null;
        send(res, 200, v);
        return;
      }

      // client 取代答请求（overlay → action.json）；client 处理后回写 action-result.json
      if (req.method === 'GET' && p === '/session-jump/action') {
        const v = readAction() || {};
        send(res, 200, v);
        return;
      }
      if (req.method === 'POST' && p === '/session-jump/action-result') {
        const v = await body(req);
        writeAtomic(ACTION_RESULT, { at: Date.now(), ok: !!v.ok, message: String(v.message || '') });
        send(res, 200, { ok: true });
        return;
      }

      // client 心跳：写 plugin-mode.flag，让 bridge.py 让出采集/代答
      if (req.method === 'POST' && p === '/session-jump/heartbeat') {
        const v = await body(req);
        try {
          fs.mkdirSync(path.dirname(PLUGIN_FLAG), { recursive: true });
          // 内容带诊断（mtime 仍是 bridge 判断新鲜度的依据）
          fs.writeFileSync(PLUGIN_FLAG, JSON.stringify({
            t: Date.now(), sessions: v.sessions ?? -1,
            approvals: v.approvals ?? -1, questions: v.questions ?? -1,
            statusSize: v.statusSize ?? -1, kinds: Array.isArray(v.kinds) ? v.kinds : [],
            offline: v.offline ?? true,
          }));
        } catch {}
        send(res, 200, { ok: true });
        return;
      }

      send(res, 404, { error: 'not-found' });
    },
  }), 'dsh-session-jump: routes');
}
