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
   球员键  = "sf:b:{球员SofascoreID}" / "sf:u19:{球员SofascoreID}" / "local:{梯队}:{拼音}"
   视频格式：{ videoId, title, site, label, date }
     · site："yt"（默认）或 "bili"；B站 用 BV 号
     · label：分组名（留空时站点显示「日期 · 个人集锦」）
     · date：MM-DD（用于排序与显示）
   ═══════════════════════════════════════════════════════════════ */
window.VIDEOS_DATA = {
  "matches": {
    "sofascore:16792416": [
      {
        "videoId": "A2UjVF7vI3A",
        "title": "FC Barcelona U18 vs Chinese Football Boy U18 | BEST CUP 2026 | 集锦"
      }
    ]
  },
  "players": {
    "sf:u18:2128084": [
      {
        "videoId": "9eOLL88phHU",
        "title": "Ebrima Tunkara vs Udinese | 08/08/2026 | U18 友谊赛",
        "site": "yt"
      }
    ],
    "local:barca-atletic:landryfarre": [
      {
        "videoId": "BV15DHE6qEXr",
        "title": "兰德里法雷对阵CD Tudelano个人集锦",
        "site": "bili",
        "label": "10-05 · 个人集锦",
        "date": "10-05"
      },
      {
        "videoId": "BV1Hxt66RE3u",
        "title": "",
        "site": "bili"
      }
    ],
    "local:barca-atletic:hamzaabdelkarim": [
      {
        "videoId": "BV1sQJz6zEkQ",
        "title": "",
        "site": "bili"
      },
      {
        "videoId": "BV16Nbo6TEqo",
        "title": "",
        "site": "bili"
      }
    ]
  },
  "blocked": {
    "sf:b:1977602": [
      "-xRAJTjKdQI",
      "BV1w4VB6jEAv"
    ],
    "sf:b:2128084": [
      "9eOLL88phHU"
    ],
    "local:cadete:lucasbernal": [
      "BV1rZt36gEGJ"
    ],
    "local:juvenil-a:nicomarcipar": [
      "BV1N8gA62Egh"
    ],
    "sf:b:1085572": [
      "BV1FDuv6bESg"
    ],
    "sf:b:2014710": [
      "4_Aj5crS8X0"
    ],
    "sf:b:1926082": [
      "4_Aj5crS8X0"
    ],
    "sf:u19:2014710": [
      "4_Aj5crS8X0"
    ],
    "sf:u19:1926082": [
      "4_Aj5crS8X0"
    ],
    "sfb:16866862": [
      "xC6XHDscPt4",
      "l_QEkeC1KJA",
      "WbP4hvDJ3Pw"
    ],
    "sfb:16696837": [
      "zw6c7QSbUtA"
    ]
  },
  "reSearch": []
};
