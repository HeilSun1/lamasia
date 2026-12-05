/* 集锦体检：把「集锦页」和「球员卡」两条渲染路径都跑一遍，找不一致与坏数据。
   用法：node scripts/audit-videos.js [--json]
   只读，不改任何文件。 */
"use strict";
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const ROOT = process.env.LAMASIA_REPO || path.resolve(__dirname, "..");
const J = (p) => path.join(ROOT, p);
const read = (p) => fs.readFileSync(J(p), "utf8");

const ctx = {
  console,
  setTimeout, clearTimeout,
  localStorage: { getItem: () => null, setItem: () => {}, removeItem: () => {} },
  document: {
    createElement: () => ({ style: {}, classList: { add() {}, remove() {}, toggle() {} }, appendChild() {}, addEventListener() {}, setAttribute() {} }),
    addEventListener: () => {},
    querySelector: () => null,
    querySelectorAll: () => [],
    body: { appendChild() {}, classList: { add() {}, remove() {} } }
  },
  location: { pathname: "/highlights.html" },
  navigator: { userAgent: "node" }
};
ctx.window = ctx;
ctx.globalThis = ctx;
vm.createContext(ctx);

const FILES = [
  "assets/js/people.js",
  "assets/js/teams.js",
  "assets/js/name-zh.js",
  "assets/js/data.js",
  "assets/js/scout-cards-data.js",
  "assets/js/dqd-videos-cache.js",
  "assets/js/videos-data.js",
  "assets/js/videos-ui.js"
];
for (const f of FILES) vm.runInContext(read(f), ctx, { filename: f });

const VIDEOS = ctx.DQD_VIDEOS_CACHE || {};
const UI = ctx.VideosUI;
const DATA = ctx.LAMASIA_DATA || { players: {} };
const TEAMS = ctx.Teams;
const People = ctx.People;
const OVER = ctx.VIDEOS_DATA || {};
const norm = (s) => People.norm(s);

/* player-card.js 里的 ensureVideoGroups：把 local: 与 6 种 sf:<code>:<id> 登记成一组 */
const CODES = ["b", "u19", "u18", "u16", "u15", "u14"];
let groups = 0;
Object.keys(DATA.players || {}).forEach((tier) => {
  (DATA.players[tier] || []).forEach((p) => {
    if (!p.sfId) return;
    const keys = ["local:" + tier + ":" + norm(p.name)];
    CODES.forEach((c) => keys.push("sf:" + c + ":" + p.sfId));
    UI.registerGroup(keys);
    groups++;
  });
});
const VARIANT = { u19: "u19", u18: "u18", u16: "u16", b: "b", u15: "u15", u14: "u14" };
/* 球员卡实际怎么算：resolve + feedFor（跨梯队变体都算），与 player-card.js 的 videoCountFor 一致 */
function cardVideos(tier, p) {
  const code = (TEAMS && TEAMS.code && TEAMS.code(tier)) || VARIANT[tier] || tier;
  const ids = new Set();
  const tiers = p.sfId ? [code, "b", "u19", "u18", "u16", "u15", "u14"] : [null];
  tiers.forEach((t) => {
    const k = t ? "sf:" + t + ":" + p.sfId : "local:" + tier + ":" + norm(p.name);
    UI.resolve("players", k).forEach((v) => v && v.videoId && ids.add(v.videoId));
    UI.feedFor(k).forEach((g) => (g.videos || []).forEach((v) => v && v.videoId && ids.add(v.videoId)));
  });
  return ids;
}

/* 集锦页口径：feed 分组 + 未被 feed 覆盖的 pin */
function pageVideos(key) {
  const seen = {};
  const out = [];
  UI.feedFor(key).forEach((g) => {
    (g.videos || []).forEach((v) => {
      if (!v.videoId || seen[v.videoId]) return;
      seen[v.videoId] = 1;
      out.push({ videoId: v.videoId, title: v.title || "", site: v.site || "yt", where: g.label || "" });
    });
  });
  UI.resolve("players", key).forEach((v) => {
    if (!v.videoId || seen[v.videoId]) return;
    seen[v.videoId] = 1;
    out.push({ videoId: v.videoId, title: v.title || "", site: v.site || "yt", where: v.label || "(pin)" });
  });
  return out;
}

const issues = { mismatch: [], dup: [], rumour: [], noTitle: [], siteBad: [], stranger: [], blockedLeak: [] };
const rows = [];
const blockedSet = {};
Object.keys(OVER.blocked || {}).forEach((k) => (OVER.blocked[k] || []).forEach((id) => (blockedSet[id] = 1)));

/* 名字索引：用于「标题里写的是别人」 */
const byName = [];
Object.keys(DATA.players || {}).forEach((tier) => {
  (DATA.players[tier] || []).forEach((p) => {
    byName.push({ tier, key: "local:" + tier + ":" + norm(p.name), zh: p.zh || "", en: p.name || "" });
  });
});

Object.keys(DATA.players || {}).forEach((tier) => {
  (DATA.players[tier] || []).forEach((p) => {
    const ck = p.sfId ? "sf:" + ((TEAMS && TEAMS.code && TEAMS.code(tier)) || "u19") + ":" + p.sfId : "local:" + tier + ":" + norm(p.name);
    const card = [...cardVideos(tier, p)];
    const page = pageVideos(ck);
    const cardIds = new Set(card);
    const pageIds = new Set(page.map((v) => v.videoId));
    const onlyCard = [...cardIds].filter((id) => !pageIds.has(id));
    const onlyPage = [...pageIds].filter((id) => !cardIds.has(id));
    if (onlyCard.length || onlyPage.length) {
      issues.mismatch.push({
        player: (p.zh || p.name) + "（" + tier + "）", key: ck,
        card: cardIds.size, page: pageIds.size,
        onlyCard, onlyPage
      });
    }
    page.forEach((v) => {
      if (blockedSet[v.videoId]) issues.blockedLeak.push({ player: p.zh || p.name, ...v });
      const isBili = /^BV[0-9A-Za-z]{8,}$/.test(v.videoId);
      if (isBili !== (v.site === "bili")) {
        issues.siteBad.push({ player: p.zh || p.name, videoId: v.videoId, site: v.site, 应为: isBili ? "bili" : "yt" });
      }
      if (!v.title.trim()) issues.noTitle.push({ player: p.zh || p.name, videoId: v.videoId });
      if (/关注目标|转会目标|潜在转会|转会传闻|传闻目标|转会名单/.test(v.title)) {
        issues.rumour.push({ player: p.zh || p.name, title: v.title });
      }
      /* 标题里出现别人的名字（且不含本人） */
      const mine = [p.zh, p.en].filter(Boolean).map(norm);
      const others = byName.filter((o) => o.key !== "local:" + tier + ":" + norm(p.name));
      const t = norm(v.title);
      /* 只认「全名两段都出现」，避免 Gerard 这种同名撞车 */
      const hitOther = others.filter((o) => {
        const toks = String(o.en || "").split(/\s+/).filter((x) => x.length >= 4).map(norm);
        return toks.length >= 2 && toks.every((x) => x && t.indexOf(x) >= 0);
      });
      const mineHit = mine.some((m) => m && t.indexOf(m) >= 0);
      if (hitOther.length && !mineHit) {
        issues.stranger.push({ player: p.zh || p.name, title: v.title, 像是: hitOther.slice(0, 3).map((o) => o.zh || o.en) });
      }
    });
    rows.push({ tier, zh: p.zh || p.en, card: cardIds.size, page: pageIds.size });
  });
});

/* 同一个视频挂在多个人名下 */
const vidOwners = {};
Object.keys(DATA.players || {}).forEach((tier) => {
  (DATA.players[tier] || []).forEach((p) => {
    const ck = p.sfId ? "sf:" + ((TEAMS && TEAMS.code && TEAMS.code(tier)) || "u19") + ":" + p.sfId : "local:" + tier + ":" + norm(p.name);
    pageVideos(ck).forEach((v) => {
      (vidOwners[v.videoId] = vidOwners[v.videoId] || new Set()).add(p.zh || p.en);
    });
  });
});
Object.keys(vidOwners).forEach((id) => {
  if (vidOwners[id].size > 1) issues.dup.push({ videoId: id, owners: [...vidOwners[id]] });
});

const total = rows.reduce((a, r) => a + r.page, 0);
const withAny = rows.filter((r) => r.page > 0).length;
const out = {
  generatedAt: new Date().toISOString().slice(0, 19).replace("T", " "),
  缓存条数: Object.values(VIDEOS.feed && VIDEOS.feed.players || {}).reduce((a, g) => a + g.reduce((b, x) => b + (x.videos || []).length, 0), 0),
  球员数: rows.length,
  有集锦的人: withAny,
  集锦页总条数: total,
  分组数: groups,
  问题: {
    卡片与页面条数不一致: issues.mismatch.length,
    同一条挂在多人名下: issues.dup.length,
    转会传闻混入: issues.rumour.length,
    无标题: issues.noTitle.length,
    site与id不匹配: issues.siteBad.length,
    标题像别人: issues.stranger.length,
    已拉黑仍出现: issues.blockedLeak.length
  }
};

if (process.argv.includes("--json")) {
  console.log(JSON.stringify({ summary: out, issues }, null, 2));
} else {
  console.log("== 概览 ==");
  Object.keys(out).forEach((k) => {
    if (k === "问题") return;
    console.log("  " + k + "：" + out[k]);
  });
  console.log("== 问题 ==");
  Object.keys(out.问题).forEach((k) => console.log("  " + k + "：" + out.问题[k]));
  const show = (name, arr, fmt, n) => {
    if (!arr.length) return;
    console.log("\n-- " + name + "（前 " + Math.min(n || 6, arr.length) + " 条 / 共 " + arr.length + "）--");
    arr.slice(0, n || 6).forEach((x) => console.log("  " + fmt(x)));
  };
  show("卡片与页面不一致", issues.mismatch, (x) => `${x.player}  卡片 ${x.card} / 页面 ${x.page}` + (x.onlyCard.length ? `  只在卡片：${x.onlyCard.join(",")}` : "") + (x.onlyPage.length ? `  只在页面：${x.onlyPage.join(",")}` : ""), 8);
  show("同一条挂在多人名下", issues.dup, (x) => `${x.videoId} → ${x.owners.join(" / ")}`, 8);
  show("转会传闻", issues.rumour, (x) => `${x.player}：${x.title}`, 6);
  show("无标题", issues.noTitle, (x) => `${x.player}：${x.videoId}`, 6);
  show("site 与 id 不匹配", issues.siteBad, (x) => `${x.player}：${x.videoId} site=${x.site} 应为 ${x.应为}`, 6);
  show("标题像别人", issues.stranger, (x) => `${x.player}：${x.title} → 像 ${x.像是.join("、")}`, 8);
  show("已拉黑仍出现", issues.blockedLeak, (x) => `${x.player}：${x.videoId}`, 6);
}
