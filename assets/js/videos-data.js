/* ═══════════════════════════════════════════════════════════════
   拉玛西亚信息站 · 视频集锦人工覆盖层
   ─────────────────────────────────────────────────────────────
   自动搜索（scripts/update_youtube.ps1）只生成"建议"匹配，可能有误配。
   在这里手动 pin / 否决，刷新即生效（无需重新跑脚本）：
     · matches：比赛键 -> 你手动指定的全场集锦（优先生效）
     · players：球员键 -> 你手动指定的球员集锦（优先生效）
     · blocked：把自动搜错/不要的视频 id 拉黑（该视频不再显示）
     · reSearch：把比赛键放进来 → 下次跑 update_youtube.ps1 会强制重搜（旧视频保留合并）
   比赛键  = "sfb:{Sofascore eventId}"（B队）/ "sofascore:{eventId}"（U19）
   球员键  = "sf:b:{球员SofascoreID}" / "sf:u19:{球员SofascoreID}"
   视频格式：{ videoId: "xxxx", title: "（可选，留空用原标题）", site: "yt" }
     · YouTube 视频 id 形如 "abc123xyz"，B站 视频 id 是 BV 号（如 "BV1xx..."）
     · pin B站 视频时加 site: "bili"（默认 yt）
   ═══════════════════════════════════════════════════════════════ */
window.VIDEOS_DATA = {
  matches: {
    "sofascore:16792416": [
      { videoId: "A2UjVF7vI3A", title: "FC Barcelona U18 vs Chinese Football Boy U18 | BEST CUP 2026 | 集锦" }
    ]
  },
  players: {
    // 08-08 vs Udinese 是 U18 比赛：Tunkara 这条从 B 队键转到 U18 键（B 队键已拉黑）
    "sf:u18:2128084": [
      { videoId: "9eOLL88phHU", title: "Ebrima Tunkara vs Udinese | 08/08/2026 | U18 友谊赛" }
    ],
    // 手动添加（2026-12-05）：兰德里·法雷 vs CD Tudelano（10-05），B站 Leo-Sana
    "local:barca-atletic:landryfarre": [
      { videoId: "BV15DHE6qEXr", title: "兰德里法雷对阵CD Tudelano个人集锦", site: "bili", label: "10-05 · 个人集锦", date: "10-05", channel: "Leo-Sana", published: "2026-10-04", pic: "https://i0.hdslb.com/bfs/archive/9e34751e290412f8ddf3ed085c4fe66da9a07012.jpg" }
    ]
  },
  blocked: {
    "sf:b:1977602": ["-xRAJTjKdQI", "BV1w4VB6jEAv"],   // "Jordi Pesquer vs FC Basel"（16/08）实为 Ignasi Quer，误配；"米克尔·布罗·汉森"为转会目标，非本队球员
    "sf:b:2128084": ["9eOLL88phHU"],   // "Ebrima Tunkara vs Udinese"（08/08）实为 U18 比赛，已转挂 sf:u18:2128084
    "local:cadete:lucasbernal": ["BV1rZt36gEGJ"],   // "贝尔纳尔VS巴列卡诺"（09-01）实为一线队 Marc Bernal vs Rayo（封面话题 #BarçaRayo）。已加结构性防护（update_youtube.ps1 的 $FirstTeamNames），缓存里那条已清掉；此处保留作防回归兜底
    "local:juvenil-a:nicomarcipar": ["BV1N8gA62Egh"],   // "巴萨关注目标 尼科洛·特雷索尔迪"（布鲁日转会目标）误配给马西帕
    "sf:b:1085572": ["BV1FDuv6bESg"],   // 同上（该视频在 GitHub Actions 版本曾挂此键，防回归）
    "sf:b:2014710": ["4_Aj5crS8X0"],   // "Juvenil B vs CF Damm 2021/22 全场回放"误配给现役球员
    "sf:b:1926082": ["4_Aj5crS8X0"],
    "sf:u19:2014710": ["4_Aj5crS8X0"],
    "sf:u19:1926082": ["4_Aj5crS8X0"],
    "sfb:16866862": ["xC6XHDscPt4", "l_QEkeC1KJA", "WbP4hvDJ3Pw"],  // 三条 07-30 发布、4-1/训练视频，本场是 08-19 的 1-0，误配
    "sfb:16696837": ["zw6c7QSbUtA"]    // Tona 场"WATCH LIVE FOOTBALL"直播流，非本场集锦，误配
  },
  reSearch: [
    // "sfb:16696837"   // 强制重搜（下次跑 update_youtube.ps1 生效）
  ]
};
