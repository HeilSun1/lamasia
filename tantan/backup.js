/**
 * backup.js — 本地自动备份模块（通用）
 *
 * 解决的问题：纯本地 HTML 应用的数据只存在浏览器 localStorage，
 * 浏览器一旦清理站点数据就会全部丢失。本模块把数据自动写入一个
 * 用户选择的本地 JSON 文件，localStorage 被清空后仍可从备份恢复。
 *
 * 原理：
 *   - 用 File System Access API 获得本地文件的读写句柄（仅首次需用户选一次文件）
 *   - 句柄存入 IndexedDB，下次打开自动找回
 *   - 每次数据变动（Backup.trigger()）防抖后自动写入文件
 *   - 启动时若检测到 localStorage 被清空而备份存在，提示一键恢复
 *   - 无论如何都提供「导出 .json / 从文件恢复」手动兜底
 *
 * 依赖 app 通过 Backup.init() 注入钩子：
 *   storageKey      localStorage 主数据键（用于判断是否被清空）
 *   appName         应用名（用于提示语 / 备份文件名）
 *   getSnapshot()   返回 { ...app数据 } 对象
 *   applySnapshot(d)  把备份数据 d 恢复到 app 内存
 *   render()        恢复后刷新界面（可选）
 *
 * 调用点：
 *   每次数据变动 → Backup.trigger()（内部防抖，未开启时无开销）
 *   启动时       → Backup.init({...})
 */
(function () {
  if (window.Backup) return; // 防止重复加载
  'use strict';

  // ── 下面这几个键必须按应用名分开 ──
  // 本机的几个应用都是**双击 html 用 file:// 打开**的，而 Chromium 把所有 file:// 页面
  // 当成同一个源 —— localStorage 和 IndexedDB 全共享。
  // 原来键名（app_local_backup / file_handle / __backup_local_time__）不带应用区分，
  // 于是几个应用抢同一个「备份文件」槽位：谁最后设置谁赢，然后**都往那一个文件里写**。
  // 2026-09-18 就是这样把本应用的 背单词_备份_2026-09-11.json 覆盖成了错题本的数据。
  // 现在各用各的槽位。（同一处修改也已应用到错题本 D:\视频素材\Claude\math-error-book）
  function nsKey() { return (state.cfg && state.cfg.appName) || 'default'; }
  const IDB_STORE = 'handles';
  const IDB_KEY = 'file_handle';
  function idbName() { return 'app_local_backup__' + nsKey(); }
  function markerKey() { return '__backup_local_time__' + nsKey(); }
  const SUPPORTED = ('showSaveFilePicker' in window) && ('indexedDB' in window);
  // 旧的共享槽位名，只用于读一次旧句柄、把状况讲清楚（不会再往那边写）
  const LEGACY_IDB_NAME = 'app_local_backup';

  const state = {
    cfg: null,
    handle: null,
    status: SUPPORTED ? 'loading' : 'unsupported', // loading | not-setup | auto | denied | unsupported
    debounceTimer: null,
    legacyFileName: null,   // 旧共享槽位指向的文件名（用来提示用户重选）
  };

  // ---------- IndexedDB：持久化文件句柄 ----------
  function openDB() {
    return new Promise((resolve, reject) => {
      let req;
      try { req = indexedDB.open(idbName(), 1); } catch (e) { return reject(e); }
      req.onupgradeneeded = () => {
        if (!req.result.objectStoreNames.contains(IDB_STORE)) req.result.createObjectStore(IDB_STORE);
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error);
    });
  }
  async function getStoredHandle() {
    try {
      const db = await openDB();
      return await new Promise((resolve) => {
        let r;
        try { r = db.transaction(IDB_STORE, 'readonly').objectStore(IDB_STORE).get(IDB_KEY); }
        catch (e) { return resolve(null); }
        r.onsuccess = () => { try { resolve(r.result || null); } catch (e) { resolve(null); } };
        r.onerror = () => resolve(null);
      });
    } catch (e) { return null; }
  }
  async function putStoredHandle(handle) {
    const db = await openDB();
    return new Promise((resolve, reject) => {
      const tx = db.transaction(IDB_STORE, 'readwrite');
      tx.objectStore(IDB_STORE).put(handle, IDB_KEY);
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error);
    });
  }

  // ---------- 序列化 / 解析 ----------
  function serialize() {
    const data = state.cfg.getSnapshot();
    return JSON.stringify({ __backup: { app: state.cfg.appName, time: Date.now(), ver: 1 }, data });
  }
  function parseBackup(text) {
    try {
      const obj = JSON.parse(text);
      if (obj && obj.__backup && obj.data !== undefined) {
        return { data: obj.data, time: obj.__backup.time || null, app: obj.__backup.app || null };
      }
      return { data: obj, time: null, app: null }; // 兼容旧版裸导出格式（没有 app 标记）
    } catch (e) { return null; }
  }

  /**
   * 这个备份文件是不是别的应用的？
   * 为什么必须查：几个应用共用 file:// 这一个源，备份文件很容易串（2026-09-18 就把本应用的
   * 备份文件换成了错题本的数据）。本应用的数据结构（pages/folders/clusterGroups）和错题本
   * （problems）完全不同，真把别人的数据 apply 进来会把词库搞坏，所以一律拒绝。
   * 旧格式没有 app 标记 → 无从判断，按老规矩放行。
   */
  function isForeignBackup(parsed) {
    return !!(parsed && parsed.app && state.cfg && state.cfg.appName && parsed.app !== state.cfg.appName);
  }

  // ---------- 文件读写 ----------
  async function writeFile() {
    if (!state.handle || state.status !== 'auto') return false;
    try {
      let perm = await state.handle.queryPermission({ mode: 'readwrite' });
      if (perm !== 'granted') {
        try { perm = await state.handle.requestPermission({ mode: 'readwrite' }); }
        catch (e) { perm = 'prompt'; }
      }
      if (perm !== 'granted') { state.status = 'denied'; renderStatus(); return false; }
      const w = await state.handle.createWritable();
      await w.write(serialize());
      await w.close();
      localStorage.setItem(markerKey(), String(Date.now()));
      renderStatus();
      return true;
    } catch (e) {
      console.warn('backup write failed:', e);
      return false;
    }
  }
  async function readFile() {
    if (!state.handle) return null;
    try {
      const file = await state.handle.getFile();
      return await file.text();
    } catch (e) { return null; }
  }

  // ---------- 防抖触发 ----------
  function trigger() {
    if (state.status !== 'auto') return;
    clearTimeout(state.debounceTimer);
    state.debounceTimer = setTimeout(() => { writeFile(); }, 1200);
  }

  /**
   * 读旧版那个**共享**槽位里的句柄（升级前所有应用抢同一个）。
   * 只用来在界面上说清楚「为什么要重选一次备份文件」，不会再往那个文件里写任何东西。
   */
  async function getLegacyHandle() {
    try {
      // 先问一句「这个库存在吗」—— 直接 open 一个不存在的库会**把它创建出来**，
      // 那会污染别的应用的槽位（它之后打开会看到库已存在但里面没有 store）。
      if (indexedDB.databases) {
        const list = await indexedDB.databases();
        if (!list.some((d) => d.name === LEGACY_IDB_NAME)) return null;
      }
      const db = await new Promise((resolve, reject) => {
        let req;
        try { req = indexedDB.open(LEGACY_IDB_NAME, 1); } catch (e) { return reject(e); }
        req.onupgradeneeded = () => {};
        req.onsuccess = () => resolve(req.result);
        req.onerror = () => reject(req.error);
      });
      if (!db.objectStoreNames.contains(IDB_STORE)) return null;
      return await new Promise((resolve) => {
        const r = db.transaction(IDB_STORE, 'readonly').objectStore(IDB_STORE).get(IDB_KEY);
        r.onsuccess = () => { try { resolve(r.result || null); } catch (e) { resolve(null); } };
        r.onerror = () => resolve(null);
      });
    } catch (e) { return null; }
  }

  /**
   * 备份没在工作时必须让用户看见。
   * 这个版本原来只把状态写在右下角 💾 面板里 —— 不点开就看不到，等于「以为有备份其实没有」，
   * 2026-08 的数据丢失就是这么来的。所以启动时补一条提示。
   */
  function warnBackupOff() {
    // 手机端不弹自动备份提示，避免每次打开都遮挡内容；💾 手动导出/导入仍可用
    if (window.innerWidth <= 768) return;
    const tips = {
      'not-setup': '⚠️ 自动备份未开启：词库只存在浏览器里。点右下角 💾 选一个备份文件即可开启。',
      'denied': '⚠️ 备份权限已失效，自动备份已停止。点右下角 💾 →「选择 / 更换备份文件」恢复。',
      'unsupported': '⚠️ 此浏览器不支持自动写文件，请定期点 💾 →「导出 .json」手动存档。',
    };
    const msg = tips[state.status];
    if (!msg) return;
    const extra = (state.status === 'not-setup' && state.legacyFileName)
      ? '（需要重选一次，💾 面板里有说明）' : '';
    setTimeout(() => { try { toast(msg + extra); } catch (e) {} }, 1500);
  }

  // ---------- 启动：找回句柄 + 恢复检测 ----------
  async function startup() {
    if (!SUPPORTED) { state.status = 'unsupported'; renderStatus(); warnBackupOff(); return; }
    state.handle = await getStoredHandle();
    if (!state.handle) {
      state.status = 'not-setup';
      // 升级前的共享槽位里可能还躺着别的应用的文件句柄，说清楚免得以为备份坏了
      const legacy = await getLegacyHandle();
      state.legacyFileName = legacy ? legacy.name : null;
      renderStatus();
      warnBackupOff();
      return;
    }

    let perm = 'prompt';
    try {
      perm = await state.handle.queryPermission({ mode: 'readwrite' });
      if (perm === 'prompt') {
        try { perm = await state.handle.requestPermission({ mode: 'readwrite' }); } catch (e) { perm = 'prompt'; }
      }
    } catch (e) { perm = 'denied'; }
    if (perm !== 'granted') { state.status = 'denied'; renderStatus(); warnBackupOff(); return; }

    state.status = 'auto';
    renderStatus();

    const text = await readFile();
    if (!text) return;
    const parsed = parseBackup(text);
    if (!parsed || parsed.data === undefined || parsed.data === null) return;
    const hasData = Array.isArray(parsed.data) ? parsed.data.length > 0 : Object.keys(parsed.data).length > 0;
    if (!hasData) return;

    // 别的应用的数据摆在备份文件里 → 不提示恢复（否则会把词库搞坏），改成提醒换文件
    if (isForeignBackup(parsed)) {
      toast('⚠️ 备份文件里是「' + parsed.app + '」的数据，不是本应用的 —— 请点 💾 换一个自己单独的文件');
      return;
    }

    const marker = localStorage.getItem(markerKey());
    const storageEmpty = localStorage.getItem(state.cfg.storageKey) === null;

    if (marker === null || storageEmpty) {
      // localStorage 被清过 / 首次使用备份 → 询问是否恢复
      showRestoreBanner(parsed);
    } else if (parsed.time && parsed.time > Number(marker)) {
      // 备份比本地新（上次没来得及写盘）→ 询问
      showRestoreBanner(parsed);
    }
  }

  // ---------- 恢复 ----------
  function doRestore(parsed) {
    // 最后一道闸：别人的数据绝不 apply 进本应用（手动「从备份文件恢复」也走这里）
    if (isForeignBackup(parsed)) {
      toast('❌ 这个文件里是「' + parsed.app + '」的数据，不能恢复到本应用。（点 💾 手动导出/导入）');
      hideBanner();
      return;
    }
    try {
      state.cfg.applySnapshot(parsed.data);
      localStorage.setItem(markerKey(), String(Date.now()));
      if (state.cfg.render) { try { state.cfg.render(); } catch (e) { console.warn('render after restore:', e); } }
      toast('✅ 已从备份恢复数据');
    } catch (e) {
      toast('❌ 恢复失败：' + (e && e.message ? e.message : e));
    }
    hideBanner();
  }

  // ---------- UI ----------
  function ensureUI() {
    if (document.getElementById('backup-ui-root')) return;
    const root = document.createElement('div');
    root.id = 'backup-ui-root';
    root.innerHTML = `
      <style>
        #backup-ui-root *{box-sizing:border-box;}
        #bu-btn{position:fixed;right:16px;bottom:16px;z-index:99990;width:44px;height:44px;border:none;border-radius:12px;background:#1e293b;color:#f1f5f9;font-size:19px;cursor:pointer;box-shadow:0 3px 12px rgba(0,0,0,.35);display:flex;align-items:center;justify-content:center;transition:transform .15s;}
        #bu-btn:hover{transform:scale(1.08);}
        #bu-panel{position:fixed;right:16px;bottom:70px;z-index:99991;width:280px;background:#0f172a;color:#e2e8f0;border:1px solid #334155;border-radius:14px;box-shadow:0 10px 30px rgba(0,0,0,.45);padding:14px;display:none;font-size:13px;line-height:1.5;font-family:-apple-system,"Microsoft YaHei",sans-serif;}
        #bu-panel.show{display:block;}
        #bu-panel h4{margin:0 0 6px;font-size:14px;color:#fff;}
        #bu-status{font-size:12px;color:#94a3b8;margin-bottom:10px;white-space:pre-line;}
        #bu-panel button{display:block;width:100%;margin-top:6px;padding:7px 10px;border:none;border-radius:8px;background:#334155;color:#e2e8f0;font-size:13px;cursor:pointer;text-align:left;font-family:inherit;}
        #bu-panel button:hover{background:#475569;}
        #bu-panel button.bu-primary{background:#4c6ef5;}
        #bu-panel button.bu-primary:hover{background:#3b5bdb;}
        #bu-hint{margin-top:10px;font-size:11px;color:#64748b;line-height:1.6;}
        #bu-banner{position:fixed;left:50%;top:18px;transform:translateX(-50%);z-index:99995;background:#0f172a;border:1px solid #4c6ef5;color:#e2e8f0;padding:12px 16px;border-radius:12px;box-shadow:0 8px 24px rgba(0,0,0,.5);font-size:13px;max-width:520px;display:none;font-family:-apple-system,"Microsoft YaHei",sans-serif;}
        #bu-banner.show{display:block;}
        #bu-banner .bu-row{margin-top:10px;display:flex;gap:8px;justify-content:flex-end;}
        #bu-banner button{border:none;border-radius:8px;padding:6px 14px;cursor:pointer;font-size:13px;font-family:inherit;}
        #bu-banner .bu-yes{background:#4c6ef5;color:#fff;}
        #bu-banner .bu-no{background:#334155;color:#e2e8f0;}
        #bu-toast{position:fixed;left:50%;bottom:80px;transform:translateX(-50%);z-index:99999;background:#0f172a;color:#e2e8f0;border:1px solid #334155;padding:9px 16px;border-radius:10px;font-size:13px;box-shadow:0 6px 18px rgba(0,0,0,.4);opacity:0;transition:opacity .3s;pointer-events:none;font-family:-apple-system,"Microsoft YaHei",sans-serif;}
        #bu-toast.show{opacity:1;}
        @media (max-width:768px){
          #bu-btn{right:12px;bottom:calc(12px + env(safe-area-inset-bottom));width:48px;height:48px;}
          #bu-panel{left:8px;right:8px;bottom:calc(68px + env(safe-area-inset-bottom));width:auto;max-height:60vh;overflow-y:auto;font-size:14px;}
          #bu-panel button{min-height:44px;font-size:14px;}
          #bu-banner{left:8px;right:8px;transform:none;top:calc(8px + env(safe-area-inset-top));max-width:none;}
          #bu-toast{left:8px;right:8px;transform:none;bottom:calc(70px + env(safe-area-inset-bottom));text-align:center;}
        }
      </style>
      <button id="bu-btn" title="数据备份">💾</button>
      <div id="bu-panel">
        <h4>💾 数据备份</h4>
        <div id="bu-status">…</div>
        <button id="bu-pick" class="bu-primary">📂 选择 / 更换备份文件</button>
        <button id="bu-now">🔄 立即备份到文件</button>
        <button id="bu-export">📥 导出 .json 到电脑</button>
        <button id="bu-import">📤 从备份文件恢复…</button>
        <div id="bu-hint">开启自动备份后，每次数据变动都会写入所选文件，存在你的电脑磁盘上，浏览器清理数据也不怕。清理后点「从备份文件恢复」即可找回。</div>
      </div>
      <div id="bu-banner"></div>
      <div id="bu-toast"></div>
      <input id="bu-file-input" type="file" accept=".json,application/json" style="display:none">
    `;
    document.body.appendChild(root);

    const btn = root.querySelector('#bu-btn');
    const panel = root.querySelector('#bu-panel');
    btn.addEventListener('click', (e) => { e.stopPropagation(); panel.classList.toggle('show'); renderStatus(); });

    root.querySelector('#bu-pick').addEventListener('click', async (e) => {
      e.stopPropagation();
      try {
        const handle = await showSaveFilePicker({
          suggestedName: (state.cfg.appName || '数据') + '_备份_' + new Date().toISOString().slice(0, 10) + '.json',
          types: [{ description: 'JSON 备份', accept: { 'application/json': ['.json'] } }],
        });
        state.handle = handle;
        await putStoredHandle(handle);
        state.status = 'auto';
        renderStatus();
        panel.classList.remove('show');

        // 若选中的文件里已有备份数据，先提示恢复，避免刚选就把旧备份覆盖掉
        const text = await readFile();
        const parsed = text ? parseBackup(text) : null;
        const hasOldData = parsed && parsed.data !== undefined && parsed.data !== null &&
          (Array.isArray(parsed.data) ? parsed.data.length > 0 : Object.keys(parsed.data).length > 0);
        // 选到别的应用的文件了 —— 说清楚，因为一旦开始备份就会把那份数据覆盖掉
        if (isForeignBackup(parsed)) {
          toast('⚠️ 这个文件里是「' + parsed.app + '」的数据。继续用它会让那份数据被本应用覆盖，建议换一个文件。');
        }
        if (hasOldData && !isForeignBackup(parsed)) {
          localStorage.setItem(markerKey(), String(Date.now()));
          showRestoreBanner(parsed);
        } else {
          localStorage.setItem(markerKey(), String(Date.now()));
          await writeFile();
          toast('✅ 自动备份已开启，数据已保存');
        }
      } catch (err) {
        if (err && err.name === 'AbortError') return; // 用户取消选择
        toast('❌ 无法选择备份文件：' + (err && err.message ? err.message : err));
      }
    });

    root.querySelector('#bu-now').addEventListener('click', async (e) => {
      e.stopPropagation();
      if (state.status !== 'auto') { toast('请先点「选择 / 更换备份文件」开启自动备份'); return; }
      const ok = await writeFile();
      toast(ok ? '✅ 已保存到备份文件' : '❌ 保存失败，请更换备份文件');
    });

    root.querySelector('#bu-export').addEventListener('click', (e) => {
      e.stopPropagation();
      const blob = new Blob([serialize()], { type: 'application/json' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = (state.cfg.appName || '数据') + '_备份_' + new Date().toISOString().slice(0, 10) + '.json';
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 3000);
    });

    root.querySelector('#bu-import').addEventListener('click', (e) => {
      e.stopPropagation();
      root.querySelector('#bu-file-input').click();
    });
    root.querySelector('#bu-file-input').addEventListener('change', (e) => {
      const file = e.target.files && e.target.files[0];
      if (!file) return;
      const reader = new FileReader();
      reader.onload = (ev) => {
        const parsed = parseBackup(String(ev.target.result));
        if (!parsed || parsed.data === undefined) { toast('❌ 无法识别该文件'); return; }
        doRestore(parsed);
      };
      reader.readAsText(file);
      e.target.value = '';
    });

    // 点击面板外关闭
    document.addEventListener('click', (e) => {
      if (panel.classList.contains('show') && !panel.contains(e.target) && e.target !== btn) {
        panel.classList.remove('show');
      }
    });
  }

  function statusText() {
    switch (state.status) {
      case 'auto': {
        const m = localStorage.getItem(markerKey());
        const t = m ? new Date(Number(m)).toLocaleString('zh-CN', { hour12: false }) : '从未';
        return '✅ 自动备份已开启\n上次保存：' + t;
      }
      case 'not-setup': return '⚠️ 未设置备份文件\n点下方按钮选择备份文件，即可开启自动备份'
        + (state.legacyFileName
          ? '\n\n🔧 需要重选一次：以前同一个浏览器里的几个应用共用了一个备份槽位，'
            + '都往「' + state.legacyFileName + '」这一个文件里写（里面的内容可能已经被别的应用覆盖）。'
            + '现在改成各用各的文件 —— 请重选一个属于本应用的文件。'
          : '');
      case 'denied': return '⚠️ 备份权限未授权\n点「选择 / 更换备份文件」重新授权';
      case 'unsupported': return '⚠️ 此浏览器不支持自动写入文件\n请用「导出 .json」定期手动备份';
      default: return '…';
    }
  }
  function renderStatus() {
    const el = document.getElementById('bu-status');
    if (el) el.innerText = statusText();
  }

  function showRestoreBanner(parsed) {
    const banner = document.getElementById('bu-banner');
    if (!banner) return;
    const time = parsed.time ? new Date(parsed.time).toLocaleString('zh-CN', { hour12: false }) : '未知时间';
    banner.innerHTML = `
      <div>🔍 检测到备份文件（保存于 <b>${time}</b>），当前页面数据可能是被清空后重新开始的。</div>
      <div style="color:#94a3b8;font-size:12px;">是否从备份恢复？</div>
      <div class="bu-row"><button class="bu-no">暂不恢复</button><button class="bu-yes">恢复备份</button></div>
    `;
    banner.classList.add('show');
    banner.querySelector('.bu-yes').addEventListener('click', () => doRestore(parsed));
    banner.querySelector('.bu-no').addEventListener('click', hideBanner);
  }
  function hideBanner() {
    const b = document.getElementById('bu-banner');
    if (b) b.classList.remove('show');
  }
  function toast(msg) {
    let t = document.getElementById('bu-toast');
    if (!t) {
      t = document.createElement('div');
      t.id = 'bu-toast';
      document.body.appendChild(t);
    }
    t.textContent = msg;
    t.classList.add('show');
    clearTimeout(toast._t);
    toast._t = setTimeout(() => t.classList.remove('show'), 3500);
  }

  // ---------- 对外接口 ----------
  window.Backup = {
    init(cfg) { state.cfg = cfg; ensureUI(); startup(); },
    trigger() { trigger(); },
    status() { return state.status; },
  };

  // 尽力请求持久存储（降低浏览器在磁盘紧张时自动清除站点数据的概率）
  if (navigator.storage && navigator.storage.persist) {
    try { navigator.storage.persist(); } catch (e) {}
  }
})();
