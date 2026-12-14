import { existsSync } from 'node:fs';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join } from 'node:path';

const ipa = process.argv[2] || 'C:\\Users\\X\\projects\\musika-ios\\Musika.ipa';
const targetUdid = '00008150-000004941A9BC01C';
if (!existsSync(ipa)) { console.error('IPA missing'); process.exit(1); }

const logDir = join(process.env.APPDATA || '', 'me.nabdev.iloader', 'logs');
function logFiles() {
  try { return readdirSync(logDir, {recursive:true}).map(x=>join(logDir,String(x))).filter(p=>{try{return statSync(p).isFile();}catch{return false;}}); } catch { return []; }
}
function logSnapshot() { return new Set(logFiles()); }
function newOrChangedLogs(before) {
  const after = logFiles();
  return after.filter(p=>!before.has(p) || statSync(p).mtimeMs > 0).map(p=>{try{return readFileSync(p,'utf8');}catch{return '';}}).join('\n');
}
function redact(s) {
  let out = String(s ?? '');
  out = out.replace(/[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}/ig, '***');
  out = out.replace(/(password|passwd|secret|token|session|key|certificate)[=: ]+[^\s,;]+/ig, '$1=***');
  out = out.replace(/\b\d{6}\b/g, '***');
  return out.slice(0, 1200);
}
function errInfo(e) {
  if (!e) return {empty:true};
  if (typeof e === 'string') return {message: redact(e)};
  const obj = typeof e === 'object' ? e : {};
  const msg = obj.message || obj.msg || obj.error || obj.description || obj.type || obj.kind || JSON.stringify(obj) || String(e);
  return {
    keys: Object.keys(obj).slice(0,30),
    type: obj.type || obj.kind || obj.code || obj.name || null,
    message: redact(msg),
  };
}

const targets = await (await fetch('http://127.0.0.1:9222/json')).json();
const page = targets.find(t => t.type === 'page' && t.title === 'iloader') || targets.find(t=>t.type==='page');
if (!page) { console.error('iloader page not found'); process.exit(1); }
const ws = new WebSocket(page.webSocketDebuggerUrl);
let id = 0; const pending = new Map();
let printed2fa = false;
ws.onmessage = (ev) => {
  const msg = JSON.parse(ev.data);
  if (msg.id && pending.has(msg.id)) { pending.get(msg.id)(msg); pending.delete(msg.id); }
};
await new Promise((res, rej) => { ws.onopen=res; ws.onerror=rej; });
function send(method, params={}) { const i=++id; ws.send(JSON.stringify({id:i,method,params})); return new Promise(r=>pending.set(i,r)); }
async function evalValue(expression) {
  const r = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true, userGesture: true });
  if (r.result?.exceptionDetails) {
    const d = r.result.exceptionDetails;
    const props = d.exception?.preview?.properties || [];
    const prop = (name) => props.find(p=>p.name===name)?.value;
    const e = new Error(prop('message') || d.exception?.description || d.text || JSON.stringify(d).slice(0,500));
    e.type = prop('type') || d.exception?.className || null;
    throw e;
  }
  return r.result?.result?.value;
}
async function invoke(command, params={}) {
  return await evalValue(`(async function(){ const inv=window.__TAURI_INTERNALS__&&window.__TAURI_INTERNALS__.invoke; if(!inv) throw new Error('Tauri invoke unavailable'); return await inv(${JSON.stringify(command)}, ${JSON.stringify(params)}); })()`);
}
function normUdid(v) { return String(v || '').replace(/-/g,'').toLowerCase(); }
function matchDevice(d) {
  const uuid = d?.uuid || d?.udid || d?.id || '';
  return normUdid(uuid) === normUdid(targetUdid) || String(uuid).replace('-','') === targetUdid.replace('-','');
}

async function inspectBlockingModal(label) {
  const state = await evalValue(`(function(){const hs=[...document.querySelectorAll('h2')].map(h=>(h.textContent||'').trim());const modalRoots=[...document.querySelectorAll('.modal,[role=dialog],[class*=modal]')];const modalTitles=modalRoots.map(m=>(m.querySelector('h2')?.textContent||m.innerText||'').trim()).filter(Boolean);return {twoFactorOpen:modalTitles.some(h=>/two-factor|two factor|verification|2fa/i.test(h)) || !!document.querySelector('.modal input[placeholder], [role=dialog] input[placeholder]') && /verification/i.test(document.body.innerText||''),appleIdModal:!!document.querySelector('.new-login input[type=password], .modal input[type=password], [role=dialog] input[type=password]'),maxCertsOpen:!!document.querySelector('.cert-header'),titles:hs.slice(0,12),modalTitles:modalTitles.slice(0,8),hasSubmit:[...document.querySelectorAll('button')].some(b=>/submit/i.test(b.textContent||''))};})()`).catch(()=>({}));
  if (state.twoFactorOpen || state.appleIdModal || state.maxCertsOpen) {
    console.log(JSON.stringify({status:'STOP',reason: label + (state.twoFactorOpen?' Apple ID / 2FA verification required': state.appleIdModal?' Apple ID login required':' certificate limit requires user choice'), state},null,2));
    return true;
  }
  return false;
}

const beforeLogs = logSnapshot();
let invokeSent = false;
try {
  let loggedIn = !!(await invoke('logged_in_as'));
  if (!loggedIn) {
    // Restart case: sign in again with iloader's already-saved account, no credentials entered.
    const appData = process.env.APPDATA || '';
    let savedIds = [];
    let anisetteServer = 'mac-ani.jkcoxson.com';
    try {
      const storePath = join(appData, 'me.nabdev.iloader', 'data.json');
      const store = JSON.parse(readFileSync(storePath, 'utf8'));
      savedIds = store.ids || store.data?.ids || [];
      anisetteServer = store['anisetteServer3-1'] || store.data?.['anisetteServer3-1'] || anisetteServer;
    } catch {}
    if (Array.isArray(savedIds) && savedIds.length > 0) {
      await invoke('login_stored', { email: savedIds[0], anisetteServer });
      loggedIn = !!(await invoke('logged_in_as'));
    }
    // iloader's saved-login UI can read its own store; call its rendered Sign in button if needed.
    if (!loggedIn) {
      const clicked = await evalValue(`(function(){const b=[...document.querySelectorAll('button')].find(x=>(x.textContent||'').trim()==='Sign in');if(!b)return false;b.click();return true;})()`).catch(()=>false);
      if (clicked) {
        await new Promise(r=>setTimeout(r,12000));
        loggedIn = !!(await invoke('logged_in_as'));
      }
    }
  }
  const rawDevices = await invoke('list_devices');
  const devices = Array.isArray(rawDevices) ? rawDevices.filter(x=>x?.Ok).map(x=>x.Ok) : [];
  const match = devices.find(matchDevice);
  console.log(JSON.stringify({loggedIn, deviceCount: devices.length, targetUdidMatch: !!match, name: match?.name || null, connectionType: match?.connectionType || match?.connection_type || null, version: match?.version || null},null,2));
  if (!loggedIn) throw new Error('iloader is not logged in');
  if (!match) throw new Error('target iPhone UDID not found');
  await invoke('set_selected_device', { device: match });
  if (await inspectBlockingModal('before sideload')) { ws.close(); process.exit(2); }

  invokeSent = true;
  await invoke('sideload_operation', { appPath: ipa });
  const logs = newOrChangedLogs(beforeLogs);
  const installedLogged = logs.includes('InstallComplete') && logs.includes(targetUdid);
  console.log(JSON.stringify({status:'INSTALLED', ipa, invokeReturned:true, installCompleteLogMentionsTargetUdid: installedLogged},null,2));
  ws.close();
  process.exit(0);
} catch (e) {
  const blocked = await inspectBlockingModal('after sideload rejection').catch(()=>false);
  if (!blocked) console.log(JSON.stringify({status: invokeSent ? 'FAILED_AFTER_INVOKE' : 'NOT_INVOKED', error: errInfo(e)},null,2));
  ws.close();
  process.exit(3);
}
