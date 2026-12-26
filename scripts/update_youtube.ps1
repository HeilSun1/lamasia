# ═══════════════════════════════════════════════════════════════
#   拉玛西亚信息站 · YouTube 视频集锦缓存（免 API key 版）
#
#   只在「有新的已完赛比赛」时抓取，平时不跑、不浪费：
#     · 已搜过的比赛记录在缓存 searchedMatches 里，下次跳过；
#     · 需要重搜可把比赛键放进 assets/js/videos-data.js 的 reSearch。
#   抓取方式（均无需 Google Cloud / API key）：
#     A. 整场集锦   Edge 无头抓 YouTube 搜索结果页 /results，解析内嵌 ytInitialData
#                   （与抓 Sofascore 同一套技术；YouTube 可能反爬，失败则优雅跳过）
#     B. 球员集锦   用 YouTube 公开 RSS 订阅流 /feeds/videos.xml?channel_id=…
#                   拉取集锦频道（默认 @ArsenKveFCB）的最新上传，按球员名+比赛日期匹配
#     C. 微博集锦   免登录 Edge 无头渲染账号主页（默认董路 1189615035），
#                   取带视频的帖子，按球员名匹配（李昊炎等；无登录只渲染最近一页，每日积累）
#   生成 assets/js/dqd-videos-cache.js（window.DQD_VIDEOS_CACHE，
#   由 match-detail.js / player-card.js 读取）。
#
#   本机在国内访问 YouTube 需代理；无代理时该步骤记日志跳过，
#   GitHub Actions 美区运行器可稳定访问（本功能最可靠的自动路径）。
#   人工覆盖层 assets/js/videos-data.js（VIDEOS_DATA）：可 pin 视频、否决错误匹配、reSearch 重搜。
#   由 run_daily_update.ps1 调用；日志 scripts/youtube-update.log
#   ⚠️ 自动匹配是"建议"性质，可能有误配，请用 videos-data.js 否决。
#
#   -YouTubeOnly（GitHub Actions 专用）：本机无代理抓不到 YouTube，运行器在美国可直连。
#     该模式只跑 A0/A1 整场搜索与 B1 频道 RSS，跳过 B站/微博与主缓存写回，
#     结果写成独立分片 scripts/dqd-videos-yt-shard.js，由本机下次运行时合并。
#     ⚠️ 结构保证：本模式下代码路径不碰 assets/js/dqd-videos-cache.js，
#        运行器不可能覆盖本机抓到的 B站/微博数据（不是靠合并逻辑兜底）。
# ═══════════════════════════════════════════════════════════════
param([switch]$YouTubeOnly)

$ErrorActionPreference = "Stop"
$script:WriteFailed = $false   # 写缓存失败时置位，末尾转成非零退出码（供主脚本判别）

$Root       = Split-Path -Parent $PSScriptRoot
$LogFile    = Join-Path $Root "scripts\youtube-update.log"
$OutFile    = Join-Path $Root "assets\js\dqd-videos-cache.js"
$UTF8       = New-Object System.Text.UTF8Encoding($false)

# 运行器 → 本机的中间产物（放 scripts/ 供脚本间传递，前端不引用，故无需改 HTML/JS）。
# 必须始终写合法文件、绝不删除：workflow 的 git add 是显式路径列表，缺文件会非零退出。
$ShardFile     = Join-Path $PSScriptRoot "dqd-videos-yt-shard.js"
$ShardKeepDays = 14   # 分片条目按写入日期保留 N 天（本机长期离线时防无限增长）

# 青年队集锦的标题标记。TeamTokens 会从 "Barcelona U19" 派生出宽泛的 barcelona/barca，
# HasToken 又是「任一 token 命中即通过」，于是同一对手的一线队集锦会被放行
# （实测 U19 vs Feyenoord U19 青年欧冠 配上一线队 "FC BARCELONA 5 vs 1 FEYENOORD"）。
# A1 搜索与分片合并两处都用这条规则——合并处也要校验，
# 否则改动前产出的旧分片会绕过新过滤。
$YouthPat = 'u1[5-9]|u-1[5-9]|youth|juvenil|academy|青年|青训|cadete|infantil|alevin'

# ── 配置 ────────────────────────────────────────────────────────
$PlayerChannelHandles = @("ArsenKveFCB")   # 常规球员集锦频道（可改/可加；非赛程集锦全频道扫描）
# 2026-11-23：删 barcanationyt（Barca Nation，10-20 后无更新）、bcnbest786（BCNBEST，08-18 后无更新）
$OneTimeChannelHandles = @()   # 一次性频道（已并入常规；未来如有个别一次性频道再加）
$FeedScanAll          = $true  # 非赛程集锦：YouTube 可达即全频道扫描，不依赖「有新赛程」
$OneTimeDoneFile = Join-Path $Root "scripts\one-time-channels.txt"   # 已抓记录（拉完写进去，下次不再抓）
$OneTimeDumpFile = Join-Path $Root "scripts\one-time-dump.txt"       # 一次性频道抓到的原始条目（诊断用，随 Actions 提交回来）
# B站 UP主（4 个，全部每轮都扫，没有"一次性"概念）：口菐 / 13站一直吞我評論 / 静静很甜美 / Leo-Sana
# 2026-11-23：删 1946872922（飞翔的拉杆箱／显示名 HeilSun，四个月只有 1 条）、加 175618531（Leo-Sana，525 条个人集锦）
$BiliUids             = @("470189", "1515150312", "473683296", "175618531")
$MaxBiliVideos        = 40                 # 每 UP 取最近 N 个 bvid（主页 DOM 只渲染最近 ~40 条，此处为防御性上限）
$BiliSeenFile  = Join-Path $PSScriptRoot "bili-seen.txt"   # 已抓过但未收录的 bvid 记录（未配的也记，冷却期后重试）
$BiliSeenDays  = 7                                          # 未收录投稿冷却天数：期间不再重复抓取
$MatchWithinDays      = 60                 # 只抓最近 N 天内新结束的比赛
$MaxMatchVideos       = 3                  # 每场保留条数
$MaxPlayerVideos      = 6                  # 每名球员赛程集锦累积上限
$MaxFeedVideosPerGroup = 4                 # 非赛程集锦：每个「比赛分组」视频上限
$MaxFeedGroupsPerPlayer = 10               # 非赛程集锦：每名球员分组上限
$FeedMatchDays        = 4                  # 非赛程集锦挂到比赛：发布日与比赛日相差 N 天内才算同一场
$PubAfterDays         = 15                 # 比赛结束后 N 天内的上传才算
$MaxRelDays           = 25                 # 搜索结果"发布于 N 天前"的上限（防误配旧场次）
$BTeamId              = "24343"            # Sofascore 巴萨竞技
$U19TeamId            = "90128"            # Sofascore 巴萨 U19

$U18TeamId            = "933330"           # Sofascore 巴萨 U18（Juvenil B）
$CutoffUnix           = 1780243200         # 只收 2026-06-01 起（与站点数据一致）

# ── 微博视频集锦源 ────────────────────────────────────────────
# 无登录只能渲染账号主页最近一页（约 8-12 条），本机每日更新每天抓一次、按球员关键词积累；
# 关键球员（如李昊炎）的视频通常在最新几条内出现。加账号改这里即可。
$WeiboUids           = @()               # 微博账号 UID（2026-11-23：删董路 1189615035，改由 B站/YouTube 覆盖）
$WeiboChannelLabel   = "董路微博"         # 视频 channel 显示名
$WeiboPostsPerRun    = 15                # 每账号取最近 N 条视频帖（实际由微博渲染页数决定）

# ── 中文译名变体（同一球员在站点/B站/媒体的中文写法不一致，补进中文段匹配，防漏配） ──
# key = 球员池键；zh = 额外可匹配的中文段。例：霍尔迪·佩斯克尔，口菐写"佩斯科尔"，另有"帕斯奎尔"写法。
$ZhAliases = @(
  @{ key = "local:juvenil-b:jordipesquer"; zh = @("佩斯科尔", "帕斯奎尔") },
  @{ key = "local:cadete-b:lihaoyan"; zh = @("昊炎") }   # 李昊炎：微博常写"昊炎"（省姓）
)

# ── 中文对手名 → 赛程规范队名（供非赛程集锦挂到具体比赛用）────────────────
# B站标题用中文写对手（"加里巴VS萨瓦德尔"），赛程里却是西语/英语队名（CE Sabadell），
# 光靠词元比对永远对不上 —— 非赛程集锦于是全部留在「未匹配到赛程」，
# 比赛详情弹窗的「本场球员个人集锦」就出不来东西。这张表把两者接上。
#
# 只登记**赛程里确实存在**的对手。友谊赛对手（开罗国民/Al Ahly、巴塞尔/FC Basel、Udinese）
# 有意不登记 —— 它们不属于任何赛程场次，留在「非赛程集锦」才是对的。
# 新增对手时在这里补一行即可；值可给多个规范队名（同名不同梯队）。
$TeamZhAliases = @{
  "萨瓦德尔" = @("CE Sabadell")   # 09-02/09-04 的"加里巴VS萨瓦德尔"→ 09-03 加泰杯决赛（也覆盖 CE Sabadell U19）
  "纳哈拉"   = @("Naxara CD")     # 09-07 的"加里巴VS纳哈拉"→ 09-07 5-0 Naxara CD
}

# ── 一线队同姓拦截 ──────────────────────────────────────────────
# B站 UP（口菐 等）同时发一线队与青年队内容，且标题常只写姓氏（"贝尔纳尔VS巴列卡诺"）。
# 匹配池只含青年队/巴竞技，一线队球员缺席 → 该姓氏在池内唯一命中同姓青年队球员，
# PlayerScore 正常通过，于是把一线队集锦配到青年队球员名下。
# 实测：BV1rZt36gEGJ「贝尔纳尔VS巴列卡诺」（封面 #BarçaRayo）是马克·贝尔纳尔，配给了卢卡斯·贝尔纳尔。
#
# 规则：标题命中 name、且要挂到 local: 青年队键时拒绝；但若标题出现该球员全名（full 里任一），
#       说明指向明确，放行。挂错时仍可用 assets/js/videos-data.js 的 players 段人工 pin 纠正。
# ⚠️ 只放**已确认为一线队**的姓名。2026-09-12 审计过 口菐 近期标题：加里巴（Hafiz Gariba）、
#    坎波斯（Alex Campos）是真青年队球员，属合法视频，**不要**加进来。
$FirstTeamNames = @(
  @{ name = "贝尔纳尔"; full = @("卢卡斯·贝尔纳尔", "Lucas Bernal") }   # Marc Bernal（一线队）↔ Lucas Bernal（cadete）
)

# ── 定位 Edge（优先配置文件，其次常见路径） ──────────────────────
$EdgeCfg = Join-Path $PSScriptRoot "sofascore-edge-path.txt"
$Edge = ""
if (Test-Path $EdgeCfg) { $Edge = (Get-Content $EdgeCfg -Raw -ErrorAction SilentlyContinue).Trim() }
if (-not $Edge -or -not (Test-Path $Edge)) {
  foreach ($p in @(
    "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    "C:\Program Files\Microsoft\Edge\Application\msedge.exe"
  )) { if (Test-Path $p) { $Edge = $p; break } }
}
if (-not (Test-Path $Edge)) { Write-Host "找不到 Edge！请把 msedge.exe 路径写入 $EdgeCfg"; exit 1 }
$Profile = Join-Path $env:TEMP "youtube-headless-profile"

function Log([string]$msg) {
  $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  $msg"
  Add-Content -Path $LogFile -Value $line -Encoding UTF8
  Write-Host $line
}

# ── 读取缓存 JS（window.X = {...};），用 UTF8 显式读取避免 PS5.1 中文乱码 ──
function Read-CacheJs([string]$file) {
  if (-not (Test-Path $file)) { return $null }
  try {
    $txt = [System.IO.File]::ReadAllText((Resolve-Path $file), $UTF8)
    if (-not $txt) { return $null }
    $json = [regex]::Replace($txt, '(?s)^.*?=\s*(?={)', '') -replace ';\s*$', ''
    return ($json | ConvertFrom-Json)
  } catch { return $null }
}

# ── YouTube 分片（运行器 → 本机中间产物）读写 ──────────────────
# 结构：{ version, updated, searched:[比赛键], items:[{at, src, t, k, v}] }
#   t = match|player|feed（目标桶）；k = 该桶的键；v = 视频对象（New-Video 的 6 字段）
function Read-Shard {
  $s = Read-CacheJs $ShardFile
  if (-not $s) { return [ordered]@{ version = 1; updated = ""; searched = @(); items = @() } }
  return $s
}

# Mode=Merge   运行器用：旧条目按写入日期裁剪后，追加本轮新条目（按 videoId+桶+键 去重）
# Mode=Consume 本机用：合并后把仍未进主缓存的条目写回，使分片消费即空
function Write-Shard([string]$Mode, $Items = @(), $Searched = @()) {
  $old = Read-Shard
  $keep = @()
  if ($Mode -eq "Merge") {
    $cut = (Get-Date).Date.AddDays(-$ShardKeepDays)
    foreach ($it in @($old.items)) {
      if (-not $it -or -not $it.v) { continue }
      try { if ([datetime]::ParseExact([string]$it.at, 'yyyy-MM-dd', $null).Date -lt $cut) { continue } } catch { }
      $keep += $it
    }
  } elseif ($Mode -eq "Consume") {
    # 本机刚刚对旧分片的**每一条**都做过决策：并入主缓存（→$Known）、本来就在主缓存、
    # 或被校验规则拒绝（比赛过期 / 球员离队 / 青年标记不合格）。三种都已了结，
    # 所以整份清空即可——保留「不在 $Known 的」会恰好把被拒绝的条目留下来反复重试。
    $keep = @()
  }
  $sig = @{}
  foreach ($it in $keep) { if ($it.v) { $sig["$($it.v.videoId)|$($it.t)|$($it.k)"] = $true } }
  $add = @()
  foreach ($it in @($Items)) {
    if (-not $it -or -not $it.v -or -not $it.v.videoId) { continue }
    $sk = "$($it.v.videoId)|$($it.t)|$($it.k)"
    if ($sig.ContainsKey($sk)) { continue }
    $sig[$sk] = $true
    $add += $it
  }
  $merged = @($add) + @($keep)

  $searchedOut = @()
  if ($Mode -eq "Merge") {
    $sset = @{}
    foreach ($k in @($old.searched)) { if ($k) { $sset[[string]$k] = $true } }
    foreach ($k in @($Searched)) { if ($k) { $sset[[string]$k] = $true } }
    $searchedOut = @($sset.Keys | Sort-Object)
  }   # Consume：本机已折进主缓存，分片不再保留 searched

  # probeOk：本轮到底摸不摸得到 YouTube。这是区分「当天真没新视频」和
  # 「运行器那步根本抓不到」的唯一线索 —— 两种情况下分片都是空的，从外面看不出区别。
  # Merge（运行器）写本轮真实探测结果；Consume（本机）**保留运行器上一次的值** ——
  # 本机自己永远探不到 YouTube，若照写 $script:ytProbe 会把 false 覆盖上去变成误导。
  $probeOut = if ($Mode -eq "Merge") { ($script:ytProbe -eq $true) } else { $old.probeOk }
  $obj = [ordered]@{ version = 1; updated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss"); probeOk = $probeOut; searched = $searchedOut; items = @($merged) }
  $js = "/* 自动生成，请勿手动编辑 —— update_youtube.ps1 -YouTubeOnly 产出、本机全量运行时合并。" + "`r`n   运行器 → 本机的中间产物，不要在任何 HTML 中引用。 */`r`nwindow.DQD_VIDEOS_YT_SHARD = $($obj | ConvertTo-Json -Depth 10);`r`n"
  try {
    [System.IO.File]::WriteAllText($ShardFile, $js, $UTF8)
    Log "  · 分片写入（$Mode）：$($merged.Count) 条 / searched $($searchedOut.Count) 场"
  } catch {
    Log "  ✗ 分片写入失败：$($_.Exception.Message)"
  }
}

# ── 文本归一化：小写 + 去重音符号 ──
function Norm([string]$s) {
  $s = [string]$s
  $s = $s.ToLowerInvariant()
  $s = $s.Normalize([System.Text.NormalizationForm]::FormD)   # "Rodríguez"→"rodriguez"
  $s = [regex]::Replace($s, '[\u0300-\u036f]', '')
  return $s
}

# 队名/人名 → 有区分度的 token（去掉常见前后缀/泛词）
$STOP = @("u19","u18","u16","u17","u15","fc","cf","cd","ue","ce","de","el","la","los","las","del","club","barca","barcelona","atletic","atletico","reserva","b","a","real","the","of","vs","deportivo","femenino","juvenil")
# 中文名匹配评分：分段（· 分隔）命中取最长匹配长度；前缀≥3 字取 3（通用前缀分数低，多 Pedro 时长的优先）
function ZhScore([string]$titleNorm, [string]$zh) {
  $zn = Norm $zh
  $parts = @($zn -split '[·-]' | Where-Object { $_.Length -ge 2 })   # 兼容 data.js「·」与懂球帝「-」分隔
  if (-not $parts.Count) { $parts = @($zn) }
  $best = 0
  foreach ($part in $parts) {
    $p = [regex]::Replace($part, '[^一-鿿]', '')
    if (-not $p) { continue }
    if ($titleNorm.IndexOf($p) -ge 0) { if ($p.Length -gt $best) { $best = $p.Length } }
    elseif ($p.Length -ge 4 -and $titleNorm.IndexOf($p.Substring(0, 4)) -ge 0) { if (4 -gt $best) { $best = 4 } }
    # 不做 3 字前缀匹配：防「罗德里」误配「罗德里格斯」这类前缀撞车
  }
  return $best
}
# 全场/直播/旧赛季内容判定：这类不该配到「球员个人集锦」名下（但全场集锦仍可匹配到比赛）
function IsPlayerIrrelevant([string]$titleNorm) {
  if ($titleNorm -match 'full\s*match|full\s*game|live\s*stream|watch\s*live|全场|完整|回放|比赛录像') { return $true }
  if ($titleNorm -match '20(0[0-9]|1[0-9]|2[0-5])') { return $true }   # 旧赛季年份（≤2025），当前赛季 2026-27
  return $false
}

# 词元归一（JS 风格：小写 + 去重音 + 去所有非字母数字），与 player-card.js 的 norm() 一致
function Norm-Key([string]$s) {
  $s = $s.ToLowerInvariant()
  $s = $s.Normalize([System.Text.NormalizationForm]::FormD)
  $s = [regex]::Replace($s, '[̀-ͯ]', '')
  return [regex]::Replace($s, '[^a-z0-9]', '')
}

# 名字 → 词元（≥4 字符），供词元匹配（兼容简称/部分名）
function Name-Tokens([string]$name) {
  $base = (Norm $name) -replace '[^a-z0-9 ]', ' '
  return @(($base -split '\s+' | Where-Object { $_.Length -ge 4 } | Select-Object -Unique))
}

# 中文名分段（按 · 或 - 拆），供中文匹配
# ⚠ 俱乐部名不是球员名：「米卡埃尔·巴萨」会被拆出「巴萨」，而标题里
#   满篇都是「巴萨关注目标…」，于是所有转会传闻都挂到他名下（2026-12 踩过）。
$script:ClubNameParts = @('巴萨', '巴塞罗那', '巴塞', '拉玛西亚', '西甲', '欧冠', '青年队')
function Get-ZhParts([string]$zh) {
  if (-not $zh) { return @() }
  return @((Norm $zh) -split '[·-]' |
    Where-Object { $_.Length -ge 2 -and ($script:ClubNameParts -notcontains $_) })
}

# 球员-视频匹配分（唯一性判定：命中的名字部分必须能唯一确定该球员）
#   · 标题含全名 → 200000 + 长度
#   · 否则命中词元/中文段：对这些部分做「球员集合求交集」，交集落点必须全部是同名球员 → 100000 + 命中总长
#   · 只命中共享姓氏/名字（多名球员）→ 拒绝（0）
# 这样「哈维·埃斯帕特」不会配到哈维·卡斯特罗、「乔纳森·埃尔南德斯」不会配到胡安·埃尔南德斯
# 英文词元按整词匹配（\b 边界），避免 jose 命中 josep / alex 命中 alexander
function Test-Word([string]$titleNorm, [string]$t) {
  return [regex]::IsMatch($titleNorm, '\b' + [regex]::Escape($t) + '\b')
}

# 中文段按「完整段」匹配：前后不能是汉字（避免 克尔 命中 佩斯克尔 内部）。
# 例外：段后紧跟汉字但「段+后续汉字」整词不是池里任一球员的更长的名字时仍算命中——
# 中文正文常无空格紧贴队名/地点（如「李昊炎拉玛西亚首秀」，拉玛西亚不是球员名），
# 若一律拒绝会漏配。$script:allZh = 池内全部中文名（含全长），供整词比对。
function Test-ZhSegment([string]$titleNorm, [string]$part) {
  if (-not $part) { return $false }
  $idx = 0
  while (($idx = $titleNorm.IndexOf($part, $idx)) -ge 0) {
    $before = if ($idx -gt 0) { $titleNorm[$idx - 1] } else { "" }
    $after = if ($idx + $part.Length -lt $titleNorm.Length) { $titleNorm[$idx + $part.Length] } else { "" }
    if (($before -notmatch '[一-鿿]') -and ($after -notmatch '[一-鿿]')) { return $true }
    if (($before -notmatch '[一-鿿]') -and ($after -match '[一-鿿]') -and $script:allZh) {
      $wm = [regex]::Match($titleNorm.Substring($idx), '^[一-鿿]+')
      if ($wm.Success -and $wm.Value.Length -gt $part.Length -and -not $script:allZh.ContainsKey($wm.Value)) { return $true }
    }
    $idx++
  }
  return $false
}

# 两个中文名是否有共享字符（判断译名变体：乔迪/约尔迪 共享「迪」；埃里克/诺亚 无共享）
function Chars-Share([string]$x, [string]$y) {
  foreach ($c in $x.ToCharArray()) { if ($y.IndexOf($c) -ge 0) { return $true } }
  return $false
}

function PlayerScore([string]$titleNorm, $pl, $pool, $partPlayers) {
  # 转会传闻/关注目标类视频不是本队球员的比赛片段，一律不挂人
  if ($titleNorm -match '关注目标|转会目标|潜在转会|转会传闻|传闻目标|转会名单') { return 0 }
  $zhP = @($pl.zhParts)
  # 中文：给定名后紧跟汉字（塞尔吉→塞尔吉奥）→ 标题里是另一个更长名字 → 拒绝。
  # 但仅当「段+后续汉字」构成池里已知的更长球员名才拒绝（如塞尔吉奥）；
  # 李昊炎后跟拉玛西亚（不是球员名）则放行，交给 Test-ZhSegment 的整词判定。
  if ($zhP.Count -ge 2 -and $titleNorm.IndexOf($zhP[0]) -ge 0) {
    $gIdx = $titleNorm.IndexOf($zhP[0])
    $gEnd = $gIdx + $zhP[0].Length
    if ($gEnd -lt $titleNorm.Length -and $titleNorm[$gEnd] -match '[一-鿿]') {
      $wm = [regex]::Match($titleNorm.Substring($gIdx), '^[一-鿿]+')
      if (-not $wm.Success -or $wm.Value.Length -le $zhP[0].Length) { return 0 }
      if ($script:allZh -and $script:allZh.ContainsKey($wm.Value)) { return 0 }
    }
  }
  # 中文：标题里的「名·姓」对校验——
  #   ① 给定名一致但姓氏不同 → 另一人（哈维·埃斯帕特 ≠ 哈维·卡斯特罗）
  #   ② 本队姓氏出现在「名」位 → 标题是另一人（维克托·齐甘科夫：维克托是吉列姆的姓却当名用）
  #   ③ 本队姓氏在「姓」位但给定名不同 → 需给定名与球员名有字符关联（译名变体 乔迪≈约尔迪），否则是另一人（埃里克·加西亚 ≠ 诺亚·加西亚）
  if ($zhP.Count -ge 2) {
    $given = $zhP[0]; $sur = $zhP[1]
    foreach ($pm in [regex]::Matches($titleNorm, '([一-鿿]{2,4})·([一-鿿]{2,6})')) {
      $a = $pm.Groups[1].Value; $b = $pm.Groups[2].Value
      $ownPair = ($a -eq $given -and $b -eq $sur) -or ($a -eq $sur -and $b -eq $given)
      if ($ownPair) { continue }
      if (($a -eq $given -and $b -ne $sur) -or ($b -eq $given -and $a -ne $sur)) { return 0 }
      if ($a -eq $sur) { return 0 }
      if ($b -eq $sur -and -not (Chars-Share $a $given)) { return 0 }
    }
  }
  foreach ($f in @($pl.fullNorms)) { if ($f -and $titleNorm.IndexOf($f) -ge 0) { return 200000 + $f.Length } }
  $matched = @()
  foreach ($t in @($pl.tokens)) { if (Test-Word $titleNorm $t) { $matched += $t } }
  foreach ($s in @($zhP)) { if (Test-ZhSegment $titleNorm $s) { $matched += $s } }
  if (-not $matched.Count) { return 0 }
  $cands = $null
  foreach ($p in $matched) {
    $set = @($partPlayers[$p])
    if (-not $set.Count) { return 0 }
    if ($null -eq $cands) { $cands = $set }
    else { $cands = @($cands | Where-Object { $set -contains $_ }) }
    if (-not $cands.Count) { return 0 }
  }
  $names = @($cands | ForEach-Object { Norm $pool[$_].name } | Select-Object -Unique)
  $myName = Norm $pl.name
  if ($names.Count -eq 1 -and $names[0] -eq $myName) {
    $sum = 0; foreach ($p in $matched) { $sum += $p.Length }
    return 100000 + $sum
  }
  return 0
}

# data.js 高梯队球员（正则抽取 name/zh；data.js 是非严格 JSON，Read-CacheJs 读不了）
function Read-DataJsPlayers([string[]]$tiers) {
  $out = @{}
  $path = Join-Path $Root "assets\js\data.js"
  if (-not (Test-Path $path)) { return $out }
  $txt = [System.IO.File]::ReadAllText((Resolve-Path $path), $UTF8)
  foreach ($tier in $tiers) {
    # 行尾容错 \r?\n：data.js 若被编辑器转成 CRLF，\n 终止符会永不命中，
    # 整个梯队静默消失（2026-09-12 发生过：匹配池 209 → 104）。
    $m = [regex]::Match($txt, '"' + [regex]::Escape($tier) + '"\s*:\s*\[(.*?)\r?\n\s*\],?\r?\n', 'Singleline')
    if (-not $m.Success) {
      Log "  ✗ 梯队 $tier 名单块未匹配到（data.js 结构或行尾变化？匹配池会因此缺人）"
      continue
    }
    $list = @()
    foreach ($em in [regex]::Matches($m.Groups[1].Value, '\{[^{}]*name:\s*"([^"]*)"[^{}]*zh:\s*"([^"]*)"')) {
      $list += [pscustomobject]@{ name = $em.Groups[1].Value; zh = $em.Groups[2].Value }
    }
    if (-not $list.Count) { Log "  ✗ 梯队 $tier 名单解析为 0 人（匹配池会因此缺人）" }
    $out[$tier] = $list
  }
  return $out
}

# 构建全量球员匹配池：
#   Sofascore 四队(b/u19/u18/u16) → sf:{tier}:{id}
#   懂球帝 B队：能唯一对应到 sf:b 的并入该条目（别名，视频统一存 sf:b），否则单开 b:{person_id}
#   data.js 高梯队(juvenil-a/b/cadete) → local:{tier}:{Norm-Key name}
function Build-PlayerPool($sfb, $u19, $u18, $u16, $zhMap) {
  $pool = @{}
  foreach ($cfg in @(
    @{ cache = $sfb; tier = "b" },
    @{ cache = $u19; tier = "u19" },
    @{ cache = $u18; tier = "u18" },
    @{ cache = $u16; tier = "u16" }
  )) {
    if (-not $cfg.cache -or -not $cfg.cache.players) { continue }
    foreach ($p in @($cfg.cache.players)) {
      $plid = [string]$p.id; $pname = [string]$p.name
      if (-not $plid -or -not $pname) { continue }
      $pkey = "sf:$($cfg.tier):$plid"
      if ($pool.ContainsKey($pkey)) { continue }
      $zh = ""
      $nz = Norm $pname
      if ($zhMap.ContainsKey($nz)) { $zh = $zhMap[$nz] }
      $pool[$pkey] = [pscustomobject]@{ name = $pname; zh = $zh; fullNorms = @($nz); tokens = @(Name-Tokens $pname); zhParts = @(Get-ZhParts $zh) }
    }
  }
  $dqd = Read-CacheJs (Join-Path $Root "assets\js\dqd-barca-atletic-cache.js")
  if ($dqd -and $dqd.roster -and $dqd.roster.data -and $dqd.roster.data.list) {
    $sfbKeys = @($pool.Keys | Where-Object { $_ -like 'sf:b:*' })
    foreach ($g in @($dqd.roster.data.list)) {
      if ("$($g.type)" -notmatch '^(attacker|defender|midfielder|goalkeeper)$') { continue }
      foreach ($p in @($g.data)) {
        $plid = [string]$p.person_id; $pname = [string]$p.person_en_name
        if (-not $plid -or -not $pname) { continue }
        $dtk = @(Name-Tokens $pname)
        # 用「最稀有词元」在 sf:b 里定位（覆盖 Aziz Issah↔Abdul Aziz Issah、Alex Walton↔Alexander Walton）：
        # 取命中 sf:b 数最少的词元，若唯一对应则桥接
        $bestFreq = [int]::MaxValue
        $bestTok = ""
        foreach ($tk in $dtk) {
          $freq = @($sfbKeys | Where-Object { $pool[$_].tokens -contains $tk }).Count
          if ($freq -gt 0 -and $freq -lt $bestFreq) { $bestFreq = $freq; $bestTok = $tk }
        }
        $hits = @()
        if ($bestTok) { $hits = @($sfbKeys | Where-Object { $pool[$_].tokens -contains $bestTok }) }
        if ($hits.Count -eq 1) {
          $e = $pool[$hits[0]]
          $e.fullNorms = @(@($e.fullNorms) + (Norm $pname) | Select-Object -Unique)
          $e.tokens = @(@($e.tokens) + $dtk | Select-Object -Unique)
          $e.zhParts = @(@($e.zhParts) + @(Get-ZhParts ([string]$p.person_name)) | Select-Object -Unique)
          continue
        }
        # 无唯一 sf:b 对应 → dqd-only（如 Hamza、Eder Aller），单开 b: 键
        if ($pool.ContainsKey("b:$plid")) { continue }
        $pool["b:$plid"] = [pscustomobject]@{ name = $pname; zh = [string]$p.person_name; fullNorms = @((Norm $pname)); tokens = @($dtk); zhParts = @(Get-ZhParts ([string]$p.person_name)) }
      }
    }
  }
  $dataJs = Read-DataJsPlayers @("juvenil-a", "juvenil-b", "cadete", "cadete-b")
  $localAdded = 0
  foreach ($tier in @("juvenil-a", "juvenil-b", "cadete", "cadete-b")) {
    foreach ($p in @($dataJs[$tier])) {
      $pname = [string]$p.name
      if (-not $pname) { continue }
      $pkey = "local:${tier}:$(Norm-Key $pname)"
      if ($pool.ContainsKey($pkey)) { continue }
      $pool[$pkey] = [pscustomobject]@{ name = $pname; zh = [string]$p.zh; fullNorms = @((Norm $pname)); tokens = @(Name-Tokens $pname); zhParts = @(Get-ZhParts ([string]$p.zh)) }
      $localAdded++
    }
  }
  Log "  · 名单池：data.js 高梯队 $localAdded 人（juvenil-a/b · cadete · cadete-b）"
  return $pool
}

# 词元/中文段 → 拥有该部分的球员键索引（供唯一性交集判定）
function Build-PartIndex($pool) {
  $idx = @{}
  foreach ($pk in @($pool.Keys)) {
    $e = $pool[$pk]
    foreach ($p in @(@($e.tokens) + @($e.zhParts) | Select-Object -Unique)) {
      if (-not $idx.ContainsKey($p)) { $idx[$p] = @() }
      $idx[$p] = @($idx[$p]) + $pk
    }
  }
  return $idx
}

function TeamTokens([string]$name) {
  $n = Norm $name
  $tokens = @()
  if ($n) { $tokens += $n }
  if ($n -match '^fc(.+)$') { $tokens += $Matches[1] }            # 去 FC 前缀：FC Barcelona U18 → barcelonau18
  if ($n -match '^(.+)u(1[0-9])$') { $tokens += $Matches[1] }     # 去 U 年龄段后缀：→ fcbarcelona
  if ($n -match 'barcelona') { $tokens += @("barcelona", "barca") }
  if ($n -match 'realmadrid') { $tokens += @("realmadrid", "madrid") }
  if ($n -match 'espanyol') { $tokens += @("espanyol", "espanol") }
  if ($n -match 'atletic') { $tokens += @("atletic", "barca") }
  return @($tokens | Where-Object { $_ -and $_.Length -ge 3 } | Select-Object -Unique)
}

# 青年队别名：油管标题可能用 Juvenil B / JB / U19B 等，补进队名 token
function TeamAliases([string]$name) {
  $n = Norm $name
  $out = @()
  if ($n -match 'u18|juvenil.?b') { $out += @("jb", "juvenilb", "u19b") }
  if ($n -match 'u19|juvenil.?a') { $out += @("juvenila") }
  if ($n -match 'u16|cadete')      { $out += @("cadete") }
  if ($n -match 'atletic')         { $out += @("atletic") }
  return @($out | Select-Object -Unique)
}

function HasToken([string]$titleNorm, [string[]]$tokens) {
  foreach ($t in $tokens) { if ($titleNorm.IndexOf($t) -ge 0) { return $true } }
  return $false
}

# 频道可信度分（官方频道优先）
function ChannelScore([string]$channelTitle) {
  $n = Norm $channelTitle
  if ($n -match 'fcbarcelona|fc barcelona|barcafemenino') { return 30 }
  if ($n -match 'uefa') { return 30 }
  if ($n -match 'barca one|barça one|barcaone') { return 30 }
  if ($n -match 'arsenkve') { return 25 }
  if ($n -match 'barca tv|barcatv') { return 15 }
  return 0
}

# ISO "2026-08-10T13:00:00Z" → UTC [datetime]
function Get-UcDate([string]$iso) {
  try {
    return [datetime]::Parse($iso, [System.Globalization.CultureInfo]::InvariantCulture,
             [System.Globalization.DateTimeStyles]::AssumeUniversal).ToUniversalTime()
  } catch { return $null }
}

# 时长 "7:45"/"1:02:03" → 秒
function Get-LenSec([string]$t) {
  $m = [regex]::Match($t, '^(\d+):(\d{2})(?::(\d{2}))?$')
  if (-not $m.Success) { return 0 }
  if ($m.Groups[3].Success) { return [int]$m.Groups[3].Value + [int]$m.Groups[2].Value * 60 + [int]$m.Groups[1].Value * 3600 }
  return [int]$m.Groups[2].Value + [int]$m.Groups[1].Value * 60
}

# 相对发布时间 "3 days ago"/"1 week ago"/"2 months ago" → 天数（解析不了返回 -1）
function Get-RelDays([string]$s) {
  $m = [regex]::Match($s, '(\d+)\s+(day|week|month|year)s?\s+ago')
  if (-not $m.Success) { return -1 }
  $n = [int]$m.Groups[1].Value
  switch ($m.Groups[2].Value) {
    "day"   { return $n }
    "week"  { return $n * 7 }
    "month" { return $n * 30 }
    "year"  { return $n * 365 }
  }
  return -1
}

# 已抓过但未收录的 bvid：冷却期内返回 $true（7 天后重试，兜底新赛程/新球员出现时重新分类）
function Seen-Fresh([string]$bvid, $seen, [int]$days) {
  if (-not $seen -or -not $seen.ContainsKey($bvid)) { return $false }
  try {
    $d = [datetime]::ParseExact([string]$seen[$bvid], 'yyyy-MM-dd', $null)
    return (([datetime]::Now.Date) - $d.Date).Days -lt $days
  } catch {
    return $true   # 日期解析失败视为 fresh（保守：跳过，避免反复抓）
  }
}

# ── Edge 无头抓取 ──────────────────────────────────────────────
$ScrapeFail = 0
# Budget>0 时加 --virtual-time-budget（等异步 JS 渲染完，B站 空间页需要；YouTube 搜索结果页不需要）
function Get-YtDom([string]$url, [string]$what, [int]$Budget = 0) {
  try {
    $tmp = Join-Path $env:TEMP ("yt_" + [guid]::NewGuid().ToString("N") + ".html")
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    $edgeArgs = @("--headless=new", "--disable-gpu", "--no-first-run", "--disable-extensions", "--lang=en-US", "--user-data-dir=$Profile")
    if ($Budget -gt 0) { $edgeArgs += "--virtual-time-budget=$Budget" }
    $edgeArgs += @("--dump-dom", $url)
    # Edge 输出是 UTF-8 字节流；若不临时切编码，PowerShell 会按控制台代码页（中文 Windows=GBK）
    # 错误解码，中文文本（微博帖文/标题）会变乱码。捕获后还原。
    $prevOEnc = [Console]::OutputEncoding
    try {
      [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
      $html = (& $Edge @edgeArgs 2>$null | Out-String)
    } finally {
      [Console]::OutputEncoding = $prevOEnc
    }
    $ErrorActionPreference = $prevEAP
    [System.IO.File]::WriteAllText($tmp, $html, [System.Text.Encoding]::UTF8)
    $txt = [System.IO.File]::ReadAllText($tmp, [System.Text.Encoding]::UTF8)
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    if ([string]::IsNullOrWhiteSpace($txt)) {
      $script:ScrapeFail++
      Log "  ✗ $what 空页（网络不可达/被风控）"
      return ""
    }
    $script:ScrapeFail = 0
    return $txt
  } catch {
    $script:ScrapeFail++
    Log "  ✗ $what 抓取失败：$($_.Exception.Message)"
    return ""
  }
}

# 从 HTML 提取 JS 对象字面量（处理嵌套大括号与字符串），返回 JSON 文本
function Extract-JsObject([string]$html, [string]$marker) {
  $idx = $html.IndexOf($marker)
  if ($idx -lt 0) { return "" }
  $idx = $html.IndexOf('{', $idx)
  if ($idx -lt 0) { return "" }
  $depth = 0; $inStr = $false; $esc = $false
  for ($i = $idx; $i -lt $html.Length; $i++) {
    $c = $html[$i]
    if ($esc) { $esc = $false; continue }
    if ($c -eq '\') { $esc = $true; continue }
    if ($inStr) {
      if ($c -eq '"') { $inStr = $false }
      continue
    }
    if ($c -eq '"') { $inStr = $true; continue }
    if ($c -eq '{') { $depth++ }
    elseif ($c -eq '}') {
      $depth--
      if ($depth -eq 0) { return $html.Substring($idx, $i - $idx + 1) }
    }
  }
  return ""
}

# 解析页面内嵌的 ytInitialData → 对象，失败返回 $null
function Get-YtData([string]$url, [string]$what) {
  if ($ScrapeFail -ge 3) { return $null }   # 已判定被风控，不再逐个尝试
  $html = Get-YtDom $url $what
  if (-not $html) { return $null }
  $json = Extract-JsObject $html 'ytInitialData ='
  if (-not $json) { $json = Extract-JsObject $html 'window["ytInitialData"]' }
  if (-not $json) {
    $script:ScrapeFail++
    Log "  ✗ $what 未找到 ytInitialData（页面结构变化或被风控）"
    return $null
  }
  try { return ($json | ConvertFrom-Json) } catch {
    $script:ScrapeFail++
    Log "  ✗ $what ytInitialData 解析失败"
    return $null
  }
}

# 搜索结果页 → 视频列表 {videoId,title,channel,lengthText,publishedRel}；
# 抓取/解析失败返回 $null（与"成功但无结果=@()"区分，调用方据此决定是否标记已搜）
function Get-YtSearchResults([string]$q, [string]$what) {
  $url = "https://www.youtube.com/results?search_query=" + [uri]::EscapeDataString($q) + "&hl=en"
  $data = Get-YtData $url $what
  if (-not $data) { return $null }
  $items = @()
  try {
    $contents = $data.contents.twoColumnSearchResultsRenderer.primaryContents.sectionListRenderer.contents
    foreach ($s in @($contents)) {
      if (-not $s -or -not $s.itemSectionRenderer) { continue }
      foreach ($c in @($s.itemSectionRenderer.contents)) {
        if (-not $c -or -not $c.videoRenderer) { continue }
        $v = $c.videoRenderer
        $vid = [string]$v.videoId
        if (-not $vid) { continue }
        $title = ""
        foreach ($r in @($v.title.runs)) { $title += [string]$r.text }
        $chan = ""
        foreach ($r in @($v.ownerText.runs)) { $chan += [string]$r.text }
        $lenTxt = if ($v.lengthText) { [string]$v.lengthText.simpleText } else { "" }
        $pubRel = if ($v.publishedTimeText) { [string]$v.publishedTimeText.simpleText } else { "" }
        $items += [pscustomobject]@{ videoId=$vid; title=$title; channel=$chan; lengthText=$lenTxt; publishedRel=$pubRel }
      }
    }
  } catch {
    Log "  ✗ $what 解析搜索结果失败：$($_.Exception.Message)"
    return @()
  }
  return @($items)
}

# 快速连通性探测：YouTube 不可达（国内无代理）时直接跳过，
# 省去多次 Edge 无头调用各 20s+ 的慢超时。结果缓存，只探测一次。
$ytProbe = $null
function Test-YtProbe {
  if ($null -ne $script:ytProbe) { return $script:ytProbe }
  try {
    $null = Invoke-WebRequest -Uri "https://www.youtube.com" -UseBasicParsing -Method Head -TimeoutSec 8
    $script:ytProbe = $true
  } catch {
    $script:ytProbe = $false
    # 措辞刻意不用 ✗：本机无代理、抓不到 YouTube 是**设计如此**（YouTube 由运行器产分片），
    # 用告警图标每天报两次会把真故障淹掉。本机 B站/微博 不受影响。
    Log "  · YouTube 本机不可达（设计如此：本机无代理，YouTube 由运行器产分片）——跳过本机油管抓取。"
  }
  return $script:ytProbe
}

# 解析油管频道 ID（handle 需带 @）：先正则抓原始 HTML 的 externalId/channelId，再兜底 ytInitialData
function Get-YtChannelId([string]$handle) {
  $h = $handle.TrimStart('@')
  $url = "https://www.youtube.com/@$h"
  $html = Get-YtDom $url "解析频道 @$h"
  if ($html) {
    foreach ($pat in @('"externalId":"(UC[^"]+)"', '"channelId":"(UC[^"]+)"', '"browseId":"(UC[^"]+)"')) {
      $mm = [regex]::Match($html, $pat)
      if ($mm.Success) { return $mm.Groups[1].Value }
    }
  }
  $data = Get-YtData $url "解析频道 @$h"
  if ($data) {
    try { return [string]$data.metadata.channelMetadataRenderer.externalId } catch {}
  }
  return ""
}

# 频道 RSS 订阅（免 key 官方端点）→ 视频列表 {videoId,title,channel,channelId,published}
# 两个端点都试：channel_id 订阅流 → 上传播放列表流（UC… → UU…）。
# 原因：channel_id 端点近年会间歇性返回 404（平台侧问题，与频道 ID 是否正确无关——
# 实测三个频道 ID 解析正确且 8 月能成功抓取，仍会被 404）。上传播放列表端点免 key、
# XML 结构一致，作为回退。两条都失败才算抓取失败。
function Get-ChannelRss([string]$channelId) {
  $out = @()
  if (-not $channelId) { return $out }
  $urls = @("https://www.youtube.com/feeds/videos.xml?channel_id=$channelId")
  if ($channelId -like 'UC*') {
    $urls += "https://www.youtube.com/feeds/videos.xml?playlist_id=UU$($channelId.Substring(2))"
  }
  # 带浏览器 UA：自动化 UA 更容易被 404/风控，Edge 走的路径本来就带真 UA
  $ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
  $hdrs = @{ "Accept-Language" = "en-US,en;q=0.9" }
  $errs = @()
  for ($i = 0; $i -lt $urls.Count; $i++) {
    try {
      $resp = Invoke-WebRequest -Uri $urls[$i] -UseBasicParsing -TimeoutSec 25 -UserAgent $ua -Headers $hdrs
      $xml = [xml]$resp.Content
      foreach ($e in @($xml.feed.entry)) {
        # 提取 <yt:videoId>（带命名空间前缀，按 LocalName 匹配最稳）
        $vid = ""
        foreach ($n in $e.ChildNodes) { if ($n.LocalName -eq "videoId") { $vid = $n.InnerText; break } }
        if (-not $vid) { continue }
        $pub = ""
        try { $pub = (Get-UcDate ([string]$e.published)).ToString("yyyy-MM-dd") } catch {}
        $out += [pscustomobject]@{
          videoId = $vid
          title   = [string]$e.title
          channel = [string]$e.author.name
          channelId = $channelId
          published = $pub
          durationSec = ""
        }
      }
      if ($out.Count) {
        if ($i -gt 0) { Log "  · RSS 主端点失败，已回退上传播放列表端点（UU…）取到 $($out.Count) 条上传。" }
        break
      }
    } catch {
      $errs += "$(if ($i -eq 0) {'channel_id'} else {'playlist_id'}): $($_.Exception.Message)"
    }
  }
  if (-not $out.Count -and $errs.Count) {
    Log "  ✗ RSS 抓取失败：$($errs -join ' / ')"
  }
  return @($out)
}

# ── B站：渲染 UP 空间页取 bvid（反爬用 Edge 无头 + 虚拟时间等异步渲染完，失败重试） ──
function Get-BiliBvids([string]$uid) {
  $bvids = @()
  foreach ($attempt in 1..5) {
    if ($ScrapeFail -ge 3) { break }
    $url = "https://space.bilibili.com/$uid/video"
    $html = Get-YtDom $url "B站UP空间 $uid" 20000
    if ($html) {
      $ids = @([regex]::Matches($html, 'video/(BV[a-zA-Z0-9]+)') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
      if ($ids.Count) { $bvids = @($ids); break }
    }
    Start-Sleep -Milliseconds 800
  }
  if (-not $bvids.Count) { Log "  ✗ B站 UP $uid 未取到投稿，本次跳过该 UP（下次运行自动重试）" }
  return $bvids
}

# 已移除 arc/search 分页补抓（Get-BiliBvidsExtra）：该接口对本机 IP 长期 -799/风控页，
# 且重试固定 Start-Sleep 30s×2 等于每轮白等 60-90 秒。主页 DOM 是最新在前的可靠路径，
# 每日更新只需新投稿，DOM 窗口足够；更早的历史回填改为按需人工，不进每日路径。

# B站 view 接口：bvid → 元数据（无需 WBI，任意 buvid cookie 可通）
function Get-BiliVideoInfo([string]$bvid) {
  # 元数据接口偶发超时/风控：重试 3 次，超时加长到 25s（避免把视频整条漏掉）
  for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
      $uri = "https://api.bilibili.com/x/web-interface/view?bvid=$bvid"
      $headers = @{
        "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/120.0"
        "Referer"    = "https://space.bilibili.com/"
        "Cookie"     = "buvid3=lamasia"
      }
      $res = Invoke-RestMethod -Uri $uri -Method Get -Headers $headers -TimeoutSec 25
      if ($res -and $res.code -eq 0 -and $res.data) {
        $d = $res.data
        return [pscustomobject]@{
          bvid     = $bvid
          title    = [string]$d.title
          pic      = [string]$d.pic
          pubdate  = [string]$d.pubdate
          duration = [string]$d.duration
          owner    = [string]$d.owner.name
        }
      }
      return $null   # 请求成功但数据异常，无需重试
    } catch {
      if ($attempt -lt 3) { Start-Sleep -Milliseconds 1200; continue }
      Log "  ✗ B站视频 $bvid 元数据失败：$($_.Exception.Message)"
    }
  }
  return $null
}

# ── 微博：Edge 无头渲染账号主页取视频帖（免登录；微博访客页只能渲染最近一页，约 8-12 条） ──
function Get-WeiboPosts([string]$uid) {
  $posts = @()
  foreach ($attempt in 1..3) {
    if ($ScrapeFail -ge 3) { break }
    $url = "https://m.weibo.cn/u/$uid"
    $html = Get-YtDom $url "微博账号 $uid" 15000
    if ($html) {
      # 按 card-wrap 分块解析（每块一篇帖子；只收带视频 fid 的）
      $cards = @($html -split '<div class="card-wrap' | Select-Object -Skip 1)
      foreach ($card in $cards) {
        $mFid = [regex]::Match($card, 'fid=1034:(\d+)')
        if (-not $mFid.Success) { continue }
        $mText = [regex]::Match($card, '<div class="weibo-text"[^>]*>(.*?)</div>', 'Singleline')
        $text = ""
        if ($mText.Success) { $text = [regex]::Replace($mText.Groups[1].Value, '<[^>]+>', '').Trim() }
        if (-not $text) { continue }
        # 帖内多个 class="time"（可能是 span 或 div）：时长形如 "0:44"，相对时间形如 "2小时前" / "昨天 23:52"
        $rel = ""; $dur = ""
        foreach ($tm in [regex]::Matches($card, 'class="time"[^>]*>\s*([^<]{1,24}?)\s*</[^>]+>')) {
          $c = $tm.Groups[1].Value.Trim()
          if ($c -match '^\d{1,2}:\d{2}$') { if (-not $dur) { $dur = $c } }
          elseif (-not $rel) { $rel = $c }
        }
        $mThumb = [regex]::Match($card, 'https?://(?:wx|tvax)[12]?\.sinaimg\.cn/[^"''<]+')
        $thumb = if ($mThumb.Success) { $mThumb.Groups[1].Value -replace '&amp;', '&' } else { "" }
        $posts += [pscustomobject]@{ fid = $mFid.Groups[1].Value; text = $text; rel = $rel; dur = $dur; thumb = $thumb }
      }
      if ($posts.Count) { break }
    }
    Start-Sleep -Milliseconds 800
  }
  if (-not $posts.Count) { Log "  · 微博 $uid 未取到视频帖（渲染失败或被风控）" }
  return @($posts)
}

# 微博相对时间 → UTC DateTime（"刚刚"/"N分钟前"/"N小时前"/"今天 HH:MM"/"昨天 HH:MM"/"MM-DD"）
function Parse-WeiboTime([string]$rel, $nowLocal) {
  if (-not $rel) { return $null }
  $r = $rel.Trim()
  if ($r -eq "刚刚") { return $nowLocal.ToUniversalTime() }
  if ($r -match '^(\d+)分钟前$') { return $nowLocal.AddMinutes(-[int]$Matches[1]).ToUniversalTime() }
  if ($r -match '^(\d+)小时前$') { return $nowLocal.AddHours(-[int]$Matches[1]).ToUniversalTime() }
  if ($r -match '^今天\s*(\d{1,2}):(\d{2})') { $d = $nowLocal.Date.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2]); return $d.ToUniversalTime() }
  if ($r -match '^昨天\s*(\d{1,2}):(\d{2})?') {
    $d = $nowLocal.Date.AddDays(-1)
    if ($Matches[1] -and $Matches[2]) { $d = $d.AddHours([int]$Matches[1]).AddMinutes([int]$Matches[2]) }
    return $d.ToUniversalTime()
  }
  if ($r -match '^前天') { return $nowLocal.Date.AddDays(-2).ToUniversalTime() }
  if ($r -match '^(\d{1,2})-(\d{1,2})(?:\s|$)') {
    $y = $nowLocal.Year; if ($nowLocal.Month -lt [int]$Matches[1]) { $y-- }   # 跨年
    return ([datetime]::new($y, [int]$Matches[1], [int]$Matches[2])).ToUniversalTime()
  }
  if ($r -match '^(\d{4})-(\d{1,2})-(\d{1,2})') { return ([datetime]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3])).ToUniversalTime() }
  return $null
}

# 微博视频对象：标准字段 + site="weibo" + 封面 pic（videoId 用完整 fid "1034:xxx"，可直接嵌入 tv/show）
function New-WeiboVideo($post, [string]$published) {
  $o = New-Video ("1034:" + [string]$post.fid) ([string]$post.text) $WeiboChannelLabel "" $published ([string]$post.dur)
  $o | Add-Member -NotePropertyName site -NotePropertyValue "weibo" -Force
  if ([string]$post.thumb) { $o | Add-Member -NotePropertyName pic -NotePropertyValue ([string]$post.thumb) -Force }
  return $o
}

# ── 中文名映射：English(norm) → zh（来自 data.js + 懂球帝 B队名单） ──
function Build-ZhMap {
  $map = @{}
  $dataJs = Read-CacheJs (Join-Path $Root "assets\js\data.js")
  if ($dataJs -and $dataJs.players) {
    foreach ($tier in @($dataJs.players.PSObject.Properties)) {
      foreach ($p in @($tier.Value)) {
        if ($p.name -and $p.zh) { $k = Norm ([string]$p.name); if ($k) { $map[$k] = [string]$p.zh } }
      }
    }
  }
  $bteam = Read-CacheJs (Join-Path $Root "assets\js\dqd-barca-atletic-cache.js")
  if ($bteam -and $bteam.roster -and $bteam.roster.data -and $bteam.roster.data.list) {
    foreach ($g in @($bteam.roster.data.list)) {
      foreach ($p in @($g.data)) {
        $en = [string]$p.person_en_name; $zh = [string]$p.person_name
        if ($en -and $zh) { $k = Norm $en; if ($k -and -not $map.ContainsKey($k)) { $map[$k] = $zh } }
      }
    }
  }
  return $map
}

Log "开始 YouTube 集锦更新（免 key：搜索抓取 + 频道 RSS + B站 UP 空间）……"

# ── 读旧缓存（合并保留用） ──
$old = Read-CacheJs $OutFile
$oldMatches = @{}
$oldPlayers = @{}
$oldSearched = @{}
$oldFeed = @{}
if ($old) {
  if ($old.matches) {
    foreach ($p in $old.matches.PSObject.Properties) { $oldMatches[$p.Name] = @($p.Value) }
  }
  if ($old.players) {
    foreach ($p in $old.players.PSObject.Properties) { $oldPlayers[$p.Name] = @($p.Value) }
  }
  foreach ($k in @($old.searchedMatches)) { $oldSearched[[string]$k] = $true }
  if ($old.feed -and $old.feed.players) {
    foreach ($p in $old.feed.players.PSObject.Properties) { $oldFeed[$p.Name] = @($p.Value) }
  }
}

# ── 已知视频 ID 集合（已收录 → B站/RSS/微博 各源跳过重复抓取与分类，仅处理新投稿） ──
$known = @{}
foreach ($lst in @($oldMatches.Values) + @($oldPlayers.Values)) {
  foreach ($v in @($lst)) { if ($v -and $v.videoId) { $known[[string]$v.videoId] = $true } }
}
foreach ($lst in @($oldFeed.Values)) {
  foreach ($g in @($lst)) { foreach ($v in @($g.videos)) { if ($v -and $v.videoId) { $known[[string]$v.videoId] = $true } } }
}
Log "  · 已知视频 $($known.Count) 条（已收录，跳过重复抓取）"

# ── YouTube 分片：运行器在美区抓 YouTube 后留下的中间产物，本机负责合并 ──
$shard = Read-Shard
$shardItems = @()                 # -YouTubeOnly 时累积本轮新条目
$todayStr = (Get-Date).ToString("yyyy-MM-dd")
if (-not $YouTubeOnly -and $shard.updated) {
  # 把「运行器当天真没抓到新视频」和「运行器那步根本摸不到 YouTube」分开：
  # 两种情况分片都是空的，以前本机日志里看不出任何区别，排查时无从下手。
  $probeTxt = "无探测记录（旧格式分片）"
  if ($shard.probeOk -eq $true) { $probeTxt = "YouTube 可达" }
  elseif ($shard.probeOk -eq $false) { $probeTxt = "✗ 抓不到 YouTube（站内油管内容不会更新）" }
  Log "  · 运行器分片（$($shard.updated)）：$probeTxt；待合并 $(@($shard.items).Count) 条"
}

# ── 已抓过但未收录的 bvid（未配视频冷却期去重）：每行 bvid<TAB>yyyy-MM-dd ──
$seenBili = @{}
if (Test-Path $BiliSeenFile) {
  foreach ($ln in @(Get-Content $BiliSeenFile -ErrorAction SilentlyContinue)) {
    if ($ln -match '^([BV0-9a-zA-Z]+)\t(\d{4}-\d{2}-\d{2})') { $seenBili[$Matches[1]] = $Matches[2] }
  }
}

# 人工 reSearch 列表（videos-data.js）→ 强制重搜
$reSearch = @{}
$vd = Read-CacheJs (Join-Path $Root "assets\js\videos-data.js")
if ($vd -and $vd.reSearch) { foreach ($k in @($vd.reSearch)) { $reSearch[[string]$k] = $true } }

# ── 解析输入缓存 ──
$sfb = Read-CacheJs (Join-Path $Root "assets\js\dqd-barca-atletic-sf-cache.js")
$u19 = Read-CacheJs (Join-Path $Root "assets\js\dqd-u19-cache.js")
$u18 = Read-CacheJs (Join-Path $Root "assets\js\dqd-u18-cache.js")
$u16 = Read-CacheJs (Join-Path $Root "assets\js\dqd-u16-cache.js")
$sfbDetails = Read-CacheJs (Join-Path $Root "assets\js\dqd-barca-atletic-sf-details-cache.js")
$u19Details = Read-CacheJs (Join-Path $Root "assets\js\dqd-u19-details-cache.js")
$u18Details = Read-CacheJs (Join-Path $Root "assets\js\dqd-u18-details-cache.js")

$outMatches = @{}   # 比赛键 -> 视频列表
$outPlayers = @{}   # 球员键 -> 赛程相关视频列表
$outFeed    = @{}   # 球员键 -> 非赛程集锦分组（feed.players；0.5 段用增强对手提取重建）
$searched    = @{}  # 已搜索的比赛键集合
$newMatchList = @() # 本次新搜索的比赛（其阵容球员需要搜按场集锦）
$playerKeys  = @{}  # 本次已处理过的球员键（同一人只搜一次）

function New-Video($videoId, $title, $channel, $channelId, [string]$published, [string]$durationSec) {
  return [pscustomobject]@{
    videoId     = [string]$videoId
    title       = [string]$title
    channel     = [string]$channel
    channelId   = [string]$channelId
    published   = [string]$published
    durationSec = [string]$durationSec
  }
}

# B站视频对象：在标准字段上附加 site="bili" 与封面 pic（https 化）
function New-BiliVideo($info, [string]$published) {
  $pic = [string]$info.pic
  if ($pic -match '^//') { $pic = "https:" + $pic }
  elseif ($pic -match '^http://') { $pic = $pic -replace '^http:', 'https:' }
  $o = New-Video $info.bvid $info.title $info.owner "" $published ([string]$info.duration)
  $o | Add-Member -NotePropertyName site -NotePropertyValue "bili" -Force
  $o | Add-Member -NotePropertyName pic -NotePropertyValue $pic -Force
  return $o
}

function Merge-Videos($existing, $incoming, [int]$cap) {
  $seen = @{}
  $out = @()
  foreach ($v in @($existing) + @($incoming)) {
    $id = [string]$v.videoId
    if (-not $id -or $seen.ContainsKey($id)) { continue }
    $seen[$id] = $true
    $out += $v
    if ($out.Count -ge $cap) { break }
  }
  return $out
}

# ── 非赛程集锦：比赛 / 对手分类辅助 ─────────────────────────────
# 在已完赛列表里找「标题含双方 token + 发布日在窗口内」的比赛；返回 endedList 项或 $null
function Find-EndedMatch($titleNorm, $pubT, $endedList) {
  foreach ($em in $endedList) {
    if (-not (HasToken $titleNorm $em.homeTk) -or -not (HasToken $titleNorm $em.awayTk)) { continue }
    $lo = $em.mDate.AddDays(-1); $hi = $em.mDate.AddDays($PubAfterDays)
    if ($pubT -lt $lo -or $pubT -gt $hi) { continue }
    return $em
  }
  return $null
}

# 专有名词首字母大写；常见俱乐部缩写（FC/CF/CE/CD/UE…）保持全大写
function To-PropCase([string]$s) {
  if ([string]::IsNullOrWhiteSpace($s)) { return "" }
  $ti = (Get-Culture).TextInfo
  $words = @($s.Trim() -split '\s+' | Where-Object { $_ })
  $out = @()
  foreach ($w in $words) {
    $uw = $w.ToUpperInvariant()
    if ($uw -match '^(FC|CF|CE|CD|UE|CA|UD|SD|AO|AC|SS|AS|SC|RB|RC|AD|PSV|RB)$') { $out += $uw }
    else { $out += $ti.ToTitleCase($w) }
  }
  return ($out -join ' ')
}

# 从标题提取对手名：
#   ① 对手候选池里最长 token 命中（赛程已知对手 → 显示规范名，如 CF Damm U19）
#   ② 兜底：标题 "vs 对手" 结构直接提取（覆盖赛程外对手，如友谊赛 vs Udinese / FC Basel）
function Find-Opponent([string]$titleNorm, $oppPool) {
  $best = ""; $bestLen = 0
  foreach ($o in $oppPool) {
    foreach ($tk in @($o.tokens)) {
      if ($tk.Length -lt 4) { continue }
      if ($titleNorm.IndexOf($tk) -ge 0 -and $tk.Length -gt $bestLen) { $bestLen = $tk.Length; $best = $o.name }
    }
  }
  if ($best) { return $best }
  # 标题「vs/VS 对手」提取（支持中文对手与无空格，如 哈姆扎VS开罗国民 → 开罗国民）
  $m = [regex]::Match($titleNorm, '(?<![a-z0-9])vs\.?\s*([一-鿿a-z0-9][一-鿿a-z0-9 .\-]*)')
  if ($m.Success) {
    $raw = $m.Groups[1].Value.Trim()
    $raw = $raw -replace '\s*[-–—|:]\s*.*$', ''            # 分隔符后的描述（- UEFA Youth League）
    $raw = $raw -replace '\s+\d{1,4}(/\d{1,4})*$', ''        # 尾部日期/年份
    $raw = $raw -replace '\s+u\d+$', ''                      # 尾部年龄组
    $raw = $raw -replace '\s+(full|highlights|match|game|goals|1st|2nd)$', ''
    if ($raw.Length -lt 2) { return "" }                     # 过短无实义
    $nn = Norm $raw
    if ($nn -and $nn -notmatch 'barcelona|barca|atletic|juvenil') {   # 排除本方梯队
      return (To-PropCase $raw)
    }
  }
  return ""
}

# 队名 → 词元集合（≥3 字符，避开 CD/CE/FC/U19 这类缩写造成的误命中）
# 必须按词元集合比而不是子串：标题提取出的 "CD Naxara" 与赛程里的 "Naxara CD" 子串互不包含，
# 但词元集合相同。
function TeamTokensForMatch([string]$name) {
  return @((Norm $name) -replace '[^a-z0-9一-鿿]+', ' ' -split '\s+' |
    Where-Object { $_ -and $_.Length -ge 3 } | Select-Object -Unique)
}
function TeamNameMatches([string]$side, [string]$cand) {
  $ct = @(TeamTokensForMatch $cand)
  if (-not $ct.Count) { return $false }
  $st = @(TeamTokensForMatch $side)
  foreach ($t in $ct) { if ($st -notcontains $t) { return $false } }
  return $true
}

# 非赛程集锦组 → 具体比赛键。命中才返回比赛键，否则返回 ""（宁可不出，也不要挂错）。
#   ① 候选规范队名：中文别名表命中值，否则就是 $opp 本身
#   ② 候选场次：某侧队名匹配候选规范名，且发布日落在比赛 ±$FeedMatchDays 天内
#   ③ 恰好只有一个不同 key 才算命中 —— 同一天两场（如 08-16 两场 U18）一律放弃
function Resolve-FeedMatchKey([string]$opp, $pubT, $endedList) {
  if (-not $opp -or $null -eq $pubT) { return "" }
  # 用 ContainsKey 判断，不能用 @($TeamZhAliases[$opp]).Count —— 哈希表取不存在的键返回 $null，
  # 而 @($null) 的 Count 是 1，会把候选队名变成 $null 导致永远匹配不上（非中文 opp 全挂）。
  if ($TeamZhAliases.ContainsKey($opp)) { $cands = @($TeamZhAliases[$opp]) }
  else { $cands = @($opp) }
  $keys = @{}
  foreach ($em in @($endedList)) {
    $diff = [Math]::Abs(($em.mDate - $pubT).TotalDays)
    if ($diff -gt $FeedMatchDays) { continue }
    foreach ($c in $cands) {
      if ((TeamNameMatches ([string]$em.home) $c) -or (TeamNameMatches ([string]$em.away) $c)) {
        $keys[[string]$em.key] = $true
        break
      }
    }
  }
  if ($keys.Count -eq 1) { return [string]@($keys.Keys)[0] }
  return ""
}

# 视频类型：match(有对阵) / preseason(季前/友谊) / training(训练) / reel(个人集锦) / other
function Get-VideoKind([string]$titleNorm) {
  if ($titleNorm -match '\bvs\b|vs[一-鿿]') { return "match" }
  if ($titleNorm -match '季前|友谊|本场|preseason|friendly') { return "preseason" }
  if ($titleNorm -match '训练') { return "training" }
  if ($titleNorm -match '个人|精彩|reel|skills|hidden gem|shot.stop|best of|top \d+|compilation|highlight reel|goalkeeper') { return "reel" }
  return "other"
}

# 非赛程视频 → feed.players[sfKey]：按（对手名, 发布日）分组，组内 videoId 去重 + 上限
# $endedList 用于给分组算出「这场比赛」的键（matchKey），前端据此把集锦挂到比赛详情里。
function Add-FeedVideo($feed, [string]$pkey, $v, [string]$titleNorm, $oppPool, $pubT, $endedList) {
  if ($null -eq $pubT) { return }
  if (-not $feed.ContainsKey($pkey)) { $feed[$pkey] = [System.Collections.Generic.List[object]]::new() }
  $groups = $feed[$pkey]
  $opp = Find-Opponent $titleNorm $oppPool
  $kind = Get-VideoKind $titleNorm
  if ($kind -eq "match" -and -not $opp) { $kind = "other" }
  $dateStr = $pubT.ToString("yyyy-MM-dd")
  $matchKey = ""
  if ($kind -eq "match" -and $opp) { $matchKey = Resolve-FeedMatchKey $opp $pubT $endedList }
  # 分组键：比赛类按日期（同场中文/英文视频合并，如 开罗国民 / Al Ahly 归一组）；非比赛类按 类型|日期
  $key = if ($kind -eq "match") { "M|$dateStr" } else { "$kind|$dateStr" }
  $grp = $null
  foreach ($g in $groups) { if ([string]$g.key -eq $key) { $grp = $g; break } }
  if ($null -eq $grp) {
    $grp = [pscustomobject]@{ key = $key; date = $dateStr; opp = $opp; kind = $kind; matchKey = $matchKey; videos = @() }
    [void]$groups.Add($grp)
  } else {
    if ($grp.kind -eq "match" -and -not $grp.opp -and $opp) {
      $grp.opp = $opp   # 比赛组补充对手名（同场合并时）
    }
    if ($grp.kind -eq "match" -and -not $grp.matchKey -and $matchKey) {
      $grp.matchKey = $matchKey   # 同场合并时，后到的视频解析出了比赛键就补上
    }
  }
  foreach ($x in $grp.videos) { if ([string]$x.videoId -eq [string]$v.videoId) { return } }
  if (@($grp.videos).Count -lt $MaxFeedVideosPerGroup) { $grp.videos = @($grp.videos) + $v }
}

# 赛程相关个人集锦 → players[球员键]：在视频上记下它属于哪场比赛（matchKey），
# 前端「本场球员个人集锦」直接认这个键，不再靠发布日期猜。
function Add-PlayerVideo($playerMap, [string]$pkey, $v, [string]$matchKey) {
  # 一律克隆并 -Force 覆盖：调用方传 "" 就是"本视频不属于任何比赛"，不能被 $v 上可能残留的
  # 旧 matchKey 顶掉（迁移路径会把带 matchKey 的旧条目再喂回来）。
  $tagged = [pscustomobject]@{}
  foreach ($p in $v.PSObject.Properties) {
    if ($p.Name -eq 'matchKey') { continue }
    $tagged | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value
  }
  $tagged | Add-Member -NotePropertyName matchKey -NotePropertyValue ([string]$matchKey)
  $playerMap[$pkey] = @(Merge-Videos ($playerMap[$pkey] | Where-Object { $_ }) $tagged $MaxPlayerVideos)
}

# 一线队同姓拦截（规则与豁免见 $FirstTeamNames 的说明）
function Test-FirstTeamCollision([string]$titleNorm, [string]$pkey) {
  if ($pkey -notlike 'local:*') { return $false }   # 只拦青年队键；sf:/b: 是一线队预备与 Sofascore 现役，不适用
  foreach ($e in $FirstTeamNames) {
    $ftN = Norm ([string]$e.name)
    if (-not $ftN -or $titleNorm.IndexOf($ftN) -lt 0) { continue }
    foreach ($fn in @($e.full)) {
      $fnN = Norm ([string]$fn)
      if ($fnN -and $titleNorm.IndexOf($fnN) -ge 0) { return $false }   # 标题带全名 → 指向明确，放行
    }
    return $true
  }
  return $false
}

# 一条频道上传的统一定位：
#   · 命中赛程比赛 → matches[key]（全场集锦）
#   · 命中球员关键词 → 同时命中赛程 → players[sfKey]；仅球员命中 → feed.players[sfKey]（非赛程）
# 返回是否命中赛程（供日志用）
function Classify-Video($v, $pubT, [string]$titleNorm, $pool, $partPlayers, $endedList, $oppPool, $matchMap, $playerMap, $feedMap) {
  $isMatchLike = $titleNorm -match 'watch\s*live|live\s*stream|live\s*score|training|press\s*conference|interview|preview|prediction|vlog|reaction|post.?match|直播|训练|发布会|前瞻|预告|采访'
  $em = $null
  if (-not $isMatchLike -and $null -ne $pubT) {
    $em = Find-EndedMatch $titleNorm $pubT $endedList
  }
  # targets：本视频归属的「桶 + 键」，仅供 -YouTubeOnly 分片记录用。
  # 纯附加信息，不改变下面任何写出行为；现有调用点只读 .match/.player，不受影响。
  $targets = @()
  if ($em) {
    # [dry-run] 青年标记缺失观察：与 A1 搜索 / 分片合并同一条规则，但这里**只记日志不丢弃**。
    # 走这条路的是 B站/微博（本机）与运行器 RSS，它们直接写主缓存，没有合并复校验兜底。
    # 先观察会命中哪些视频（尤其 BEST CUP 那类无青年标记的青年赛事），确认无误杀后再改成真丢弃。
    if ($em.tier -ne 'b' -and $titleNorm -notmatch $YouthPat) {
      Log "    [dry-run] 青年标记缺失（若启用校验将被丢弃）：$([string]$v.title) → $($em.key)"
    }
    $matchMap[$em.key] = @(Merge-Videos ($matchMap[$em.key] | Where-Object { $_ }) $v $MaxMatchVideos)
    $targets += @{ t = "match"; k = $em.key }
  }
  if (-not (IsPlayerIrrelevant $titleNorm)) {
    $bestScore = 0; $bestKeys = @()
    foreach ($pk in @($pool.Keys)) {
      $sc = PlayerScore $titleNorm $pool[$pk] $pool $partPlayers
      if ($sc -gt $bestScore) { $bestScore = $sc; $bestKeys = @($pk) }
      elseif ($sc -eq $bestScore -and $sc -gt 0) { $bestKeys += $pk }
    }
    if ($bestScore -gt 0) {
      $ftHit = @($bestKeys | Where-Object { Test-FirstTeamCollision $titleNorm $_ })
      if ($ftHit.Count) { Log "    · 跳过一线队同姓匹配（$($ftHit -join ', ')）：$([string]$v.title)" }
      foreach ($pk in @($bestKeys | Where-Object { $ftHit -notcontains $_ })) {
        if ($em) {
          Add-PlayerVideo $playerMap $pk $v $em.key
          $targets += @{ t = "player"; k = $pk }
        } else {
          Add-FeedVideo $feedMap $pk $v $titleNorm $oppPool $pubT $endedList
          $targets += @{ t = "feed"; k = $pk }
        }
      }
    }
  }
  return @{ match = ($null -ne $em); player = ($bestScore -gt 0); targets = @($targets) }
}

# ════════════ 0. 当前全部已完赛（用于视频保留与 searchedMatches 裁剪） ════════════
$currentEnded = @{}
foreach ($cfg in @(
  @{ cache = $sfb; prefix = "sfb:" },
  @{ cache = $u19; prefix = "sofascore:" },
  @{ cache = $u18; prefix = "sofascore:" }
)) {
  if (-not $cfg.cache -or -not $cfg.cache.matches) { continue }
  foreach ($m in @($cfg.cache.matches | Where-Object { $_.status -eq 'Ended' })) {
    $currentEnded[$cfg.prefix + [string]$m.id] = $true
  }
}
foreach ($k in @($oldMatches.Keys)) {
  if ($currentEnded.ContainsKey($k)) { $outMatches[$k] = @($oldMatches[$k]) }
}
# 旧 players 不直接整体搬入——待构建完 endedList 后逐条迁移：赛程→players，非赛程→feed（见「0.5 迁移」）
foreach ($k in @($oldSearched.Keys)) {
  if ($currentEnded.ContainsKey($k)) { $searched[$k] = $true }
}
# 分片带入的「运行器已搜过」比赛：必须在 A0 之前折入 $searched，
# 否则本机每轮都会把它们当新比赛重搜（日志反复刷「有 N 场新比赛」）。
if (-not $YouTubeOnly -and $shard.searched) {
  $fromShard = 0
  foreach ($k in @($shard.searched)) {
    $kk = [string]$k
    if ($currentEnded.ContainsKey($kk) -and -not $searched.ContainsKey($kk)) { $searched[$kk] = $true; $fromShard++ }
  }
  if ($fromShard) { Log "  · 分片带入已搜索比赛 $fromShard 场（运行器搜过，本机不再重复搜索）" }
}
# -YouTubeOnly：记下 A1 前的基线，收尾用差集得出「本轮真正搜过」的比赛写入分片
$searchedBefore = @{}
if ($YouTubeOnly) { foreach ($k in $searched.Keys) { $searchedBefore[$k] = $true } }

# ════════════ A. 整场集锦（YouTube 搜索抓取） ════════════
$nowUtc = [datetime]::UtcNow
# A0. 先收集「新出现的已完赛」——YouTube 不可达也要收集，B站 匹配仍可用
$matchSeen = @{}
foreach ($cfg in @(
  @{ cache = $sfb; prefix = "sfb:"; details = $sfbDetails; teamId = $BTeamId; tier = "b" },
  @{ cache = $u19; prefix = "sofascore:"; details = $u19Details; teamId = $U19TeamId; tier = "u19" },
  @{ cache = $u18; prefix = "sofascore:"; details = $u18Details; teamId = $U18TeamId; tier = "u18" }
)) {
  if (-not $cfg.cache -or -not $cfg.cache.matches) { continue }
  foreach ($m in @($cfg.cache.matches | Where-Object { $_.status -eq 'Ended' })) {
    $eid = [string]$m.id
    if (-not $eid -or $matchSeen.ContainsKey($eid)) { continue }
    $matchSeen[$eid] = $true
    $key = $cfg.prefix + $eid
    try { $mDate = [DateTimeOffset]::FromUnixTimeSeconds([int64]$m.start).UtcDateTime } catch { continue }
    if (($nowUtc - $mDate).TotalDays -gt $MatchWithinDays) { continue }
    if ($searched.ContainsKey($key) -and -not $reSearch.ContainsKey($key)) { continue }
    $newMatchList += $m | Add-Member -PassThru -NotePropertyName _cfg -NotePropertyValue $cfg
  }
}
# A1. YouTube 整场集锦搜索（探测不可达则跳过，B站 不受影响）
if ($YouTubeOnly) {
  $ytOk = Test-YtProbe
} else {
  # 本机长期直连不到 YouTube（日志里「YouTube 不可达」累计 468 次）。
  # 统一交给 GitHub Actions 的 -YouTubeOnly 抓，本机只合并它产出的分片，省掉每轮的超时等待。
  $ytOk = $false
  Log "  · 本机跳过 YouTube 抓取（由 GitHub Actions 每日 -YouTubeOnly 产出分片）"
}
if ($newMatchList.Count -and -not $ytOk) {
  if ($YouTubeOnly) { Log "  · 有 $($newMatchList.Count) 场新比赛，但 YouTube 不可达：仅做 B站 匹配。" }
  else { Log "  · 有 $($newMatchList.Count) 场新比赛待 YouTube：本机跳过，等 Actions 分片补。" }
}
if ($newMatchList.Count -and $ytOk) {
  foreach ($nm in $newMatchList) {
    if ($ScrapeFail -ge 3) { Log "  · 搜索抓取已被风控，停止整场集锦搜索。"; break }
    $m = $nm
    $cfg = $nm._cfg
    $eid = [string]$m.id
    $key = $cfg.prefix + $eid
    $searched[$key] = $true
    try { $mDate = [DateTimeOffset]::FromUnixTimeSeconds([int64]$m.start).UtcDateTime } catch { continue }

    $homeTk = @((TeamTokens ([string]$m.home)) + (TeamAliases ([string]$m.home)) | Select-Object -Unique)
    $awayTk = @((TeamTokens ([string]$m.away)) + (TeamAliases ([string]$m.away)) | Select-Object -Unique)
    # 青年队场次（U19/U18/U16）额外要求标题带青年标记。
    # 原因：TeamTokens("Barcelona U19") 会派生出宽泛的 barcelona/barca（见上面「去 U 年龄段后缀」），
    # HasToken 又是「任一 token 命中即通过」，于是同一对手的一线队集锦会被放行——
    # 实测 U19 vs Feyenoord U19（青年欧冠）配上了一线队的 "FC BARCELONA 5 vs 1 FEYENOORD
    # | UEFA CHAMPIONS LEAGUE"。巴萨竞技（tier=b）是预备队、标题本就不含青年标记，故不约束。
    $needYouth = ($cfg.tier -ne "b")
    $youthDrop = 0
    $lo = $mDate.AddDays(-$PubAfterDays)
    Log "  · 整场集锦（新比赛）：$($m.home) vs $($m.away)（$($mDate.ToString('yyyy-MM-dd'))）"

    $q1 = "$($m.home) vs $($m.away) highlights"
    $r = Get-YtSearchResults $q1 "整场集锦 $q1"
    if (-not $r) {
      $q2 = "$($m.home) $($m.away) highlights"
      $r = Get-YtSearchResults $q2 "整场集锦 $q2"
      if ($r) { Log "    ↳ 主查询无结果/失败，已用回退查询。$($r.Count) 个候选" }
    }
    if ($null -eq $r) {
      # 两次查询都抓取失败（网络/被风控）→ 不标记已搜，下次自动重试
      Log "    ↳ 搜索抓取失败（网络/被风控），该场不标记已搜，下次自动重试。"
      $searched.Remove($key)
      continue
    }
    $items = @($r)
    if (-not $items.Count) { Log "    ↳ 无搜索候选（该场 YouTube 可能无集锦）。"; continue }

    # 候选过滤：标题含双方 token + 相对发布 ≤ MaxRelDays + 时长 90–7200 秒 + 逻辑校验
    $cand = @()
    foreach ($it in $items) {
      $titleN = Norm ([string]$it.title)
      if (-not (HasToken $titleN $homeTk)) { continue }
      if (-not (HasToken $titleN $awayTk)) { continue }
      # 青年队场次必须带青年标记，否则视为一线队同对手集锦（见上方 $needYouth 说明）
      if ($needYouth -and $titleN -notmatch $YouthPat) { $youthDrop++; continue }
      # 非整场集锦的标题词：直播流 / 训练 / 发布会 / 访谈 / 前瞻 / 反应等
      if ($titleN -match 'watch\s*live|live\s*stream|live\s*score|training|press\s*conference|interview|preview|prediction|vlog|reaction|post.?match|直播|训练|发布会|前瞻|预告|采访') { continue }
      $rel = Get-RelDays ([string]$it.publishedRel)
      if ($rel -ge 0 -and $rel -gt $MaxRelDays) { continue }
      # 逻辑校验：整场集锦发布时间必须 ≥ 本场开赛（-1 天容差，兼容当天上传），≤ 赛后 PubAfterDays 天；
      # 杜绝把比赛之前发布的旧比赛视频 / 直播流配到本场
      if ($rel -ge 0) {
        $pubDt = $nowUtc.AddDays(-$rel)
        if ($pubDt -lt $mDate.AddDays(-1) -or $pubDt -gt $mDate.AddDays($PubAfterDays)) { continue }
      }
      $dur = Get-LenSec ([string]$it.lengthText)
      if ($dur -gt 0 -and ($dur -lt 90 -or $dur -gt 7200)) { continue }
      $score = (ChannelScore ([string]$it.channel)) + 2 + 2
      $cand += [pscustomobject]@{ score=$score; it=$it; dur=$dur; rel=$rel }
    }
    if ($youthDrop) { Log "    ↳ 青年标记过滤掉 $youthDrop 个候选（疑似一线队同对手集锦）。" }
    if (-not $cand.Count) { Log "    ↳ 候选 $($items.Count) 个，无一通过标题/时长过滤。"; continue }

    $scored = @($cand | Sort-Object -Property score -Descending | Select-Object -First $MaxMatchVideos)
    $new = @($scored | ForEach-Object {
      $pub = ""
      if ($_.rel -ge 0) { $pub = $nowUtc.AddDays(-$_.rel).ToString("yyyy-MM-dd") }
      New-Video $_.it.videoId $_.it.title $_.it.channel "" $pub ([string]$_.dur)
    })
    $outMatches[$key] = @(Merge-Videos ($outMatches[$key] | Where-Object { $_ }) $new $MaxMatchVideos)
    # A1 不走 Classify-Video，手工记 target；忠实复刻现有行为：A1 结果只进 match 桶，从不进 players
    if ($YouTubeOnly) {
      foreach ($nv in @($new)) { $shardItems += [ordered]@{ at = $todayStr; src = "yt-search"; t = "match"; k = $key; v = $nv } }
    }
    Log "    ✓ 收录 $($new.Count) 条：$((@($outMatches[$key]) | ForEach-Object { $_.title }) -join ' | ')"
    Start-Sleep -Milliseconds 600
  }
}

# ════════════ 0.5 已完赛列表 + 对手候选池 + 旧球员迁移 ════════════
# 已完赛列表（双方队名 token + 时间窗），供全场集锦 / 球员集锦分类匹配
$endedList = @()
foreach ($cfg in @(
  @{ cache = $sfb; prefix = "sfb:"; tier = "b" },
  @{ cache = $u19; prefix = "sofascore:"; tier = "u19" },
  @{ cache = $u18; prefix = "sofascore:"; tier = "u18" }
)) {
  if (-not $cfg.cache -or -not $cfg.cache.matches) { continue }
  foreach ($m in @($cfg.cache.matches | Where-Object { $_.status -eq 'Ended' })) {
    $eid = [string]$m.id
    try { $mDate = [DateTimeOffset]::FromUnixTimeSeconds([int64]$m.start).UtcDateTime } catch { continue }
    $endedList += [pscustomobject]@{
      key = $cfg.prefix + $eid
      tier = $cfg.tier
      # 原始队名：Resolve-FeedMatchKey 按词元集合比对手名用（token 那两项供 Find-EndedMatch 用）
      home = [string]$m.home
      away = [string]$m.away
      homeTk = @((TeamTokens ([string]$m.home)) + (TeamAliases ([string]$m.home)) | Select-Object -Unique)
      awayTk = @((TeamTokens ([string]$m.away)) + (TeamAliases ([string]$m.away)) | Select-Object -Unique)
      mDate = $mDate
    }
  }
}

# 对手候选池：赛程里所有非巴萨侧队名 → token（供非赛程视频提取对手名）
$oppPool = @()
$oppSeen = @{}
foreach ($cfg in @(
  @{ cache = $sfb },
  @{ cache = $u19 },
  @{ cache = $u18 }
)) {
  if (-not $cfg.cache -or -not $cfg.cache.matches) { continue }
  foreach ($m in @($cfg.cache.matches)) {
    foreach ($nm in @([string]$m.home, [string]$m.away)) {
      $nn = Norm $nm
      if (-not $nn) { continue }
      if ($nn -match 'barcelona|barca|atletic|juvenil') { continue }   # 巴萨本方梯队，非对手
      if ($oppSeen.ContainsKey($nn)) { continue }
      $oppSeen[$nn] = $true
      $oppPool += [pscustomobject]@{ name = $nm; tokens = @(TeamTokens $nm) }
    }
  }
}
Log "  · 已完赛 $($endedList.Count) 场 / 对手候选 $($oppPool.Count) 个"

# 构建全量匹配池（B/B2 段复用；0.5 段先用于旧 feed 重校验）
$zhMap = Build-ZhMap
$pool  = Build-PlayerPool $sfb $u19 $u18 $u16 $zhMap
# 译名变体补丁：追加中文匹配段（须在 Build-PartIndex 之前，否则词元索引里没有这些段）
foreach ($al in $ZhAliases) {
  if ($pool.ContainsKey($al.key)) {
    $pool[$al.key].zhParts = @(@($pool[$al.key].zhParts) + @($al.zh) | Select-Object -Unique)
    Log "  · 译名变体：$($al.key) ← $($al.zh -join ' / ')"
  } else {
    Log "  · 译名变体跳过（不在匹配池）：$($al.key)"
  }
}
$partPlayers = Build-PartIndex $pool
# 全部中文名集合（含全长）：供 Test-ZhSegment 判定「段后跟的汉字词」是否为更长球员名
$script:allZh = @{}
foreach ($pk in @($pool.Keys)) {
  foreach ($zp in @($pool[$pk].zhParts)) {
    $k = ([string]$zp) -replace '[^一-鿿]', ''
    if ($k.Length -ge 2) { $script:allZh[$k] = $true }
  }
  $f = ([string]$pool[$pk].zh) -replace '[^一-鿿]', ''
  if ($f.Length -ge 2) { $script:allZh[$f] = $true }
}
Log "  · 匹配池 $($pool.Count) 名球员 / 词元索引 $($partPlayers.Count) 项"

# -YouTubeOnly 只产分片、不写主缓存：下面「旧 feed 重归类」与「旧 players 迁移」两段
# 纯粹服务于主缓存重建，这里清空其数据源让两段空转（$known 已在上面建好，不受影响），
# 省掉一轮全量重分类。不能用 continue 之类跳过——保持脚本单线执行、避免破坏后续段。
if ($YouTubeOnly) { $oldFeed = @{}; $oldPlayers = @{} }

# 旧 feed 重建：用增强的对手提取重新归类（把「未识别对手」尽量识别出具体对手）；
# 同时重校验该视频是否仍匹配该球员（清掉 Rodri 误配这类过期归属）
$refeed = 0
foreach ($fk in @($oldFeed.Keys)) {
  $pe = $pool[$fk]
  if (-not $pe) { continue }   # 球员已不在池（离开名单）
  foreach ($g in $oldFeed[$fk]) {
    foreach ($v in @($g.videos)) {
      if (-not $v -or -not $v.videoId) { continue }
      $titleNorm = Norm ([string]$v.title)
      if (IsPlayerIrrelevant $titleNorm) { continue }   # 全场/直播不进个人集锦
      if ((PlayerScore $titleNorm $pe $pool $partPlayers) -le 0) { continue }   # 不再匹配该球员
      if (Test-FirstTeamCollision $titleNorm $fk) { continue }   # 一线队同姓（同 A1），旧缓存里的也一并清掉
      $pubT = Get-UcDate ([string]$v.published)
      Add-FeedVideo $outFeed $fk $v $titleNorm $oppPool $pubT $endedList
      $refeed++
    }
  }
}
if ($refeed) { Log "  · 旧 feed 重归类 $refeed 条（刷新对手识别）" }

# 旧 players 逐条迁移：命中赛程 → players（保留）；未命中 → feed（非赛程）
$migratedPlayers = 0; $migratedFeed = 0
foreach ($k in @($oldPlayers.Keys)) {
  foreach ($v in @($oldPlayers[$k])) {
    if (-not $v -or -not $v.videoId) { continue }
    $titleNorm = Norm ([string]$v.title)
    if (IsPlayerIrrelevant $titleNorm) { continue }   # 全场/直播不进个人集锦
    $pubT = Get-UcDate ([string]$v.published)
    $em = $null
    if ($null -ne $pubT) { $em = Find-EndedMatch $titleNorm $pubT $endedList }
    if ($null -ne $em) {
      Add-PlayerVideo $outPlayers $k $v $em.key
      $migratedPlayers++
    } elseif ($null -eq $pubT) {
      # 无发布时间无法判定：保留在 players（旧行为）
      Add-PlayerVideo $outPlayers $k $v ""
      $migratedPlayers++
    } else {
      Add-FeedVideo $outFeed $k $v $titleNorm $oppPool $pubT $endedList
      $migratedFeed++
    }
  }
}
if ($migratedPlayers -or $migratedFeed) {
  Log "  · 旧球员视频迁移：赛程保留 $migratedPlayers 条 / 非赛程 feed $migratedFeed 条"
}

# ════════════ B0. 合并 YouTube 分片（运行器产出 → 本机主缓存） ════════════
# 运行器在美区抓到 YouTube 后写成 scripts/dqd-videos-yt-shard.js；本机在这里把它折进
# 主缓存的三个桶。复用本机的 Merge-Videos / Add-FeedVideo，因此条数上限、videoId 去重、
# feed 分组键与 label 生成都以本机为准，不会因运行器版本差异产生不同结构。
# 丢弃规则（有意为之）：match 键不在 $currentEnded、player/feed 键不在 $pool 的一律丢——
# 与上面 searchedMatches / 旧 feed 的裁剪同源，不让过期分片复活已消失的比赛或离队球员。
if (-not $YouTubeOnly -and @($shard.items).Count) {
  $foldM = 0; $foldP = 0; $foldF = 0; $foldSkip = 0; $foldDrop = 0
  # 运行器对「既命中比赛、又命中球员」的视频会产出两条分片（t=match 记比赛键 + t=player 记球员键），
  # 两条各自独立，合并时需要按 videoId 把比赛键带回给 player 条目。
  $shardMatchOf = @{}
  foreach ($it in @($shard.items)) {
    if ([string]$it.t -eq "match" -and $it.v -and $it.v.videoId) {
      $shardMatchOf[[string]$it.v.videoId] = [string]$it.k
    }
  }
  foreach ($it in @($shard.items)) {
    $v = $it.v
    if (-not $v -or -not $v.videoId) { continue }
    $vid = [string]$v.videoId
    if ($known.ContainsKey($vid)) { $foldSkip++; continue }   # 幂等：已进主缓存（或本机已抓过）
    $k = [string]$it.k
    $titleN = Norm ([string]$v.title)
    switch ([string]$it.t) {
      "match" {
        if (-not $currentEnded.ContainsKey($k)) { $foldDrop++; continue }
        # 青年队场次（sofascore: 前缀 = U19/U18/U16）同样要求标题带青年标记。
        # 合并路径必须复校验：否则本规则生效前运行器产出的旧分片会绕过 A1 的过滤。
        if ($k -like 'sofascore:*' -and $titleN -notmatch $YouthPat) { $foldDrop++; continue }
        $outMatches[$k] = @(Merge-Videos ($outMatches[$k] | Where-Object { $_ }) $v $MaxMatchVideos)
        $known[$vid] = $true; $foldM++
      }
      "player" {
        if (-not $pool.ContainsKey($k)) { $foldDrop++; continue }
        if (Test-FirstTeamCollision $titleN $k) { $foldDrop++; continue }   # 一线队同姓，同 A1
        Add-PlayerVideo $outPlayers $k $v ([string]$shardMatchOf[$vid])
        $known[$vid] = $true; $foldP++
      }
      "feed" {
        $pubT = Get-UcDate ([string]$v.published)
        if (-not $pool.ContainsKey($k) -or $null -eq $pubT) { $foldDrop++; continue }
        if (Test-FirstTeamCollision $titleN $k) { $foldDrop++; continue }   # 一线队同姓，同 A1
        Add-FeedVideo $outFeed $k $v $titleN $oppPool $pubT $endedList
        $known[$vid] = $true; $foldF++
      }
      default { $foldDrop++ }
    }
  }
  $msg = "  · YouTube 分片合并：赛程 $foldM / 球员 $foldP / 非赛程 $foldF 条"
  if ($foldSkip) { $msg += "（已收录跳过 $foldSkip）" }
  if ($foldDrop) { $msg += "（过期/离队丢弃 $foldDrop）" }
  Log $msg
}

# ════════════ B. 球员按场个人集锦（油管频道 RSS + B站，覆盖全部在队球员） ════════════
# 非赛程集锦全频道扫描：YouTube 可达即拉 RSS（不依赖新赛程）
$oneTimeDone = @()
if (Test-Path $OneTimeDoneFile) { $oneTimeDone = @(Get-Content $OneTimeDoneFile) }
$pendingOneTime = @($OneTimeChannelHandles | Where-Object { $oneTimeDone -notcontains $_ })
if ($ytOk -and ($newMatchList.Count -gt 0 -or $pendingOneTime.Count -gt 0 -or $FeedScanAll)) {
  # 解析全部频道 ID（常规 + 一次性），逐个拉取 RSS（不止第一个可用的频道）
  $channelIds = @()
  foreach ($handle in @($PlayerChannelHandles + $pendingOneTime)) {
    $cid = Get-YtChannelId $handle
    if (-not $cid) { Log "✗ 未能从 @$handle 页面解析频道 ID，跳过该频道。" }
    else { $channelIds += $cid; Log "  · 已解析频道 @$handle = $cid" }
  }

  if ($channelIds.Count) {
    # 球员池已在 0.5 段构建（$pool），此处复用
    $skippedRss = 0   # 已收录跳过计数
    foreach ($cid in $channelIds) {
      Log "  · 频道 $cid 拉取 RSS……"
      $rss = @(Get-ChannelRss $cid)
      Log "  · 频道 $cid RSS 共 $($rss.Count) 条上传；匹配池 $($pool.Count) 名球员"
      # 一次性频道的原始条目落盘，随 Actions 提交回来供诊断
      if ($pendingOneTime.Count -and $rss.Count) {
        Set-Content $OneTimeDumpFile (("## $cid " + $nowUtc.ToString('yyyy-MM-dd HH:mm') + " items=" + $rss.Count))
        foreach ($it in $rss) { Add-Content $OneTimeDumpFile ("  " + $it.published + " | " + $it.channel + " | " + $it.title) }
        Log "  · 已把一次性频道 $cid 的 $($rss.Count) 条原始条目写入 $OneTimeDumpFile"
      }
    foreach ($it in $rss) {
      # 时间过滤：只要 2026-06-01 起的上传
      $pubT = Get-UcDate ([string]$it.published)
      if (-not $pubT) { continue }
      if ($pubT -lt [DateTimeOffset]::FromUnixTimeSeconds($CutoffUnix).UtcDateTime) { continue }
      $titleN = Norm $it.title
      $v = New-Video $it.videoId $it.title $it.channel $it.channelId $it.published ""
      if ($known.ContainsKey([string]$v.videoId)) { $skippedRss++; continue }   # 已收录，跳过重复分类
      # 统一分类：赛程→matches / 球员+赛程→players / 球员且非赛程→feed（非赛程集锦）
      $st = Classify-Video $v $pubT $titleN $pool $partPlayers $endedList $oppPool $outMatches $outPlayers $outFeed
      if ($st.match -or $st.player) {
        Log "    ✓ 油管分类：$($it.title)（$(if ($st.match) {'赛程'} elseif ($st.player) {'非赛程'} else {'未配'})）"
      }
      # 分片：把该视频归属的桶与键记下来，供本机合并（本机再跑一遍 Merge/Add-FeedVideo，
      # 条数上限、去重、feed 分组与 label 生成始终以本机为准）
      if ($YouTubeOnly -and $st.targets) {
        foreach ($tg in @($st.targets)) {
          $shardItems += [ordered]@{ at = $todayStr; src = "yt-rss"; t = $tg.t; k = $tg.k; v = $v }
        }
      }
    }
    }
    if ($skippedRss) { Log "  · 油管 RSS 跳过已收录 $skippedRss 条上传（不再重复分类）" }
    # 一次性频道只抓这一次：拉完写进记录文件，下次不再抓
    if ($pendingOneTime.Count) {
      Add-Content $OneTimeDoneFile ($pendingOneTime | ForEach-Object { "youtube:$($_)" })
      Log "  · 已记录一次性频道 @$($pendingOneTime -join ', @')，下次不再抓取"
    }
  }
} else {
  Log "  · YouTube 不可达，跳过油管频道集锦（B站 匹配不受影响）。"
}

# ════════════ B2. B站 UP 主集锦（口菐 / 13站一直吞我評論 / 静静很甜美 / 飞翔的拉杆箱） ════════════
# 独立于 YouTube 探测：国内 B站 可直连，无代理也能拉到；非赛程集锦全 UP 扫描（不依赖新赛程）
if ($BiliUids.Count -and -not $YouTubeOnly) {
  $allPlayers = $pool   # 全量匹配池（0.5 段构建）
  # （$endedList 已在 B 段开头构建，供全场集锦匹配）
  $skippedBili = 0      # 已收录跳过计数（避免重复抓元数据/分类）
  Log "  · B站 匹配池：$($allPlayers.Count) 名在队球员 / $($endedList.Count) 场已完赛"
  foreach ($uid in $BiliUids) {
    $bvids = @(Get-BiliBvids $uid)
    # 只走主页 DOM（唯一可靠路径）；arc/search 分页补抓已移除，原因见 Get-BiliBvids 下方注释。
    # DOM 列表最新在前：本次渲染失败则该 UP 本轮零产出，下次运行仍在 DOM 窗口内可自然补齐。
    # 用 if 包裹而非 continue —— 让循环末尾的节流 sleep 始终执行，避免 4 个 UP 连续打 DOM 触发风控。
    if ($bvids.Count) {
      $count = [Math]::Min($bvids.Count, $MaxBiliVideos)
      Log "  · B站 UP $uid：检查最近 $count 条投稿"
      $i = 0
      foreach ($bvid in $bvids) {
        if ($i -ge $count) { break }
        $i++
        if ($known.ContainsKey($bvid)) { $skippedBili++; continue }   # 已收录，跳过抓元数据/分类
        if (Seen-Fresh $bvid $seenBili $BiliSeenDays) { $skippedBili++; continue }   # 近期已抓过但未收录，冷却期内跳过
        $info = Get-BiliVideoInfo $bvid
        if (-not $info) { continue }
        $seenBili[$bvid] = (Get-Date).ToString("yyyy-MM-dd")   # 抓到了就记 seen（即使未配，冷却期后再重试）
        try { $pubDt = [DateTimeOffset]::FromUnixTimeSeconds([int64]$info.pubdate).UtcDateTime } catch { continue }
        if ([int64]$info.pubdate -lt $CutoffUnix) { continue }   # 只要 2026-06-01 起
        $titleN = Norm $info.title
        $v = New-BiliVideo $info $pubDt.ToString("yyyy-MM-dd")
        # 统一分类：赛程→matches / 球员+赛程→players / 球员且非赛程→feed（非赛程集锦）
        $st = Classify-Video $v $pubDt $titleN $allPlayers $partPlayers $endedList $oppPool $outMatches $outPlayers $outFeed
        if ($st.match -or $st.player) {
          Log "    ✓ B站分类：$($info.title)（$(if ($st.match) {'赛程'} elseif ($st.player) {'非赛程'} else {'未配'})）"
        }
      }
    }
    Start-Sleep -Milliseconds 500
  }
  if ($skippedBili) { Log "  · B站 跳过已收录/冷却期内 $skippedBili 条投稿（不再重复抓取）" }
  # 写回 seen 记录（已匹配的交由 $known 集合处理，不占文件）
  $seenLines = @()
  foreach ($k in @($seenBili.Keys)) {
    if ($known.ContainsKey($k)) { continue }
    $seenLines += "$k`t$($seenBili[$k])"
  }
  if ($seenLines.Count) { Set-Content $BiliSeenFile $seenLines -Encoding UTF8 }
  elseif (Test-Path $BiliSeenFile) { Remove-Item $BiliSeenFile -Force -ErrorAction SilentlyContinue }
}

# ════════════ B3. 微博账号视频集锦（董路·中国足球小将） ════════════
# 微博无登录只能渲染最近一页（约 8-12 条），随本机每日更新每天抓一次、按球员关键词积累；
# 关键球员（如李昊炎）的视频通常在最新几条内出现。非赛程集锦 → feed.players。
if ($WeiboUids.Count -and -not $YouTubeOnly) {
  Log "  · 微博账号 $($WeiboUids -join ', ')（$WeiboChannelLabel）：抓取最近视频帖"
  $nowLocal = Get-Date
  $skippedWeibo = 0   # 已收录跳过计数
  foreach ($uid in $WeiboUids) {
    $posts = @(Get-WeiboPosts $uid)
    if (-not $posts.Count) { continue }
    Log "  · 微博 $uid 取到 $($posts.Count) 条视频帖"
    $i = 0
    foreach ($post in $posts) {
      if ($i -ge $WeiboPostsPerRun) { break }
      $i++
      $pubDt = Parse-WeiboTime ([string]$post.rel) $nowLocal
      if (-not $pubDt) { Log "    · 跳：时间无法解析（$($post.rel)）"; continue }
      if ($pubDt -lt [DateTimeOffset]::FromUnixTimeSeconds($CutoffUnix).UtcDateTime) { continue }   # 只收 2026-06-01 起
      $titleN = Norm ([string]$post.text)
      $v = New-WeiboVideo $post $pubDt.ToString("yyyy-MM-dd")
      if ($known.ContainsKey([string]$v.videoId)) { $skippedWeibo++; continue }   # 已收录，跳过重复分类
      # 统一分类：赛程→matches / 球员+赛程→players / 球员且非赛程→feed（非赛程集锦）
      $st = Classify-Video $v $pubDt $titleN $pool $partPlayers $endedList $oppPool $outMatches $outPlayers $outFeed
      if ($st.match -or $st.player) {
        $snip = ([string]$post.text).Substring(0, [Math]::Min(40, ([string]$post.text).Length))
        Log "    ✓ 微博分类：$snip（$(if ($st.match) {'赛程'} else {'非赛程'})）"
      }
    }
    Start-Sleep -Milliseconds 500
  }
  if ($skippedWeibo) { Log "  · 微博 跳过已收录 $skippedWeibo 条帖子（不再重复分类）" }
}

# ════════════ C. 合并写回 ════════════
if ($YouTubeOnly) {
  # 运行器模式：走到这里只写分片，**不触碰主缓存**（本段之后立即 return，下面所有行都不会执行）。
  # 「本轮真正搜过」= 收尾时的 $searched 减去 A1 前基线：A1 里 :1050 设 $true、抓取失败时
  # :1068 Remove，所以差集天然等于真正搜过的键，且不会把从主缓存继承的旧键重复塞进分片。
  $newSearched = @($searched.Keys | Where-Object { -not $searchedBefore.ContainsKey($_) })
  Write-Shard -Mode Merge -Items $shardItems -Searched $newSearched
  Log "YouTube-only 完成：本轮新增分片 $($shardItems.Count) 条 / 新搜索 $($newSearched.Count) 场"
  Log "  ⚠️ 本模式不写 assets/js/dqd-videos-cache.js —— 运行器结构上不可能覆盖本机抓到的数据"
  if ($script:ytProbe -ne $true) {
    # 这个模式唯一的职责就是抓 YouTube，摸不到就是失败。以前这里静默 exit 0，
    # 于是「当天没有新视频」和「根本抓不到」在 Actions 界面上一模一样（都是绿的），
    # 运行器侧断供可以连续好几天没人发现。给个非零退出码让它在那步直接显红。
    # （该步骤是 continue-on-error，后面的提交步骤照常跑，不会连累其它缓存。）
    Log "✗ 运行器本轮摸不到 YouTube，分片无新增 —— 退出码 3，该步骤会显示失败。"
    exit 3
  }
  return
}

$core = [ordered]@{
  searchedMatches = @($searched.Keys | Sort-Object)
  matches = [ordered]@{}
  players = [ordered]@{}
  feed = [ordered]@{ players = [ordered]@{} }
}
foreach ($k in @($outMatches.Keys | Sort-Object)) { $core.matches[$k] = @($outMatches[$k]) }
foreach ($k in @($outPlayers.Keys | Sort-Object)) { $core.players[$k] = @($outPlayers[$k]) }
# 非赛程集锦：分组按日期倒序、生成标签、限组数
foreach ($k in @($outFeed.Keys | Sort-Object)) {
  $gs = @()
  foreach ($g in $outFeed[$k]) {
    if (-not @($g.videos).Count) { continue }
    $mm = ""
    if ($g.date -match '^\d{4}-(\d{2}-\d{2})') { $mm = $Matches[1] }
    $label = switch ($g.kind) {
      "match"     { "vs $($g.opp) · $mm" }
      "reel"      { "$mm · 个人集锦" }
      "training"  { "$mm · 训练" }
      "preseason" { "$mm · 季前赛/友谊赛" }
      default     { "$mm · 集锦" }
    }
    # matchKey：该组属于哪场比赛（"sfb:{id}" / "sofascore:{id}"），前端据此把集锦挂进比赛详情。
    # 空串 = 未识别/不在赛程（友谊赛等），留在「非赛程集锦」。
    $mk = if ($null -ne $g.PSObject.Properties['matchKey']) { [string]$g.matchKey } else { "" }
    $gs += [ordered]@{ date = $g.date; opp = $g.opp; label = $label; matchKey = $mk; videos = @($g.videos) }
  }
  $gs = @($gs | Sort-Object -Property @{ Expression = { $_["date"] }; Descending = $true } | Select-Object -First $MaxFeedGroupsPerPlayer)
  if ($gs.Count) { $core.feed.players[$k] = @($gs) }
}
# ── 首次入库日期 firstSeen ──
# 红点按「网站第一次收到这条视频」判断（发现往往比发布晚 1-3 天），旧缓存里有的保留原值。
$fsToday = (Get-Date).ToString('yyyy-MM-dd')
$fsMap = @{}
if (Test-Path $OutFile) {
  try {
    $prevForFs = Read-CacheJs $OutFile
    if ($prevForFs) {
      $fsOld = @()
      if ($prevForFs.feed -and $prevForFs.feed.players) {
        foreach ($pp in $prevForFs.feed.players.PSObject.Properties) {
          foreach ($grp in @($pp.Value)) { $fsOld += @($grp.videos) }
        }
      }
      foreach ($bucket in @($prevForFs.players, $prevForFs.matches)) {
        if ($bucket) { foreach ($pp in $bucket.PSObject.Properties) { $fsOld += @($pp.Value) } }
      }
      foreach ($v in $fsOld) {
        $vid = [string]$v.videoId
        if (-not $vid) { continue }
        if ($null -ne $v.PSObject.Properties['firstSeen']) {
          $f = [string]$v.firstSeen
          if ($f) { $fsMap[$vid] = $f }
        }
      }
    }
  } catch { }
}
function Set-VideoFirstSeen($v) {
  if (-not $v) { return }
  $vid = [string]$v.videoId
  if (-not $vid) { return }
  $f = if ($fsMap.ContainsKey($vid)) { $fsMap[$vid] } else { $fsToday }
  Add-Member -InputObject $v -NotePropertyName firstSeen -NotePropertyValue $f -Force
}
foreach ($pp in @($core.feed.players.Keys)) {
  foreach ($grp in @($core.feed.players[$pp])) {
    foreach ($v in @($grp['videos'])) { Set-VideoFirstSeen $v }
  }
}
foreach ($pp in @($core.players.Keys)) { foreach ($v in @($core.players[$pp])) { Set-VideoFirstSeen $v } }
foreach ($pp in @($core.matches.Keys)) { foreach ($v in @($core.matches[$pp])) { Set-VideoFirstSeen $v } }

$coreJson = $core | ConvertTo-Json -Depth 10

# 与旧缓存的核心数据比较（忽略 updated 时间戳），内容没变就不写，避免每日空 diff
$oldCoreJson = ""
if (Test-Path $OutFile) {
  $oldObj = Read-CacheJs $OutFile
  if ($oldObj) {
    $oc = [ordered]@{ searchedMatches = @($oldObj.searchedMatches); matches = [ordered]@{}; players = [ordered]@{}; feed = [ordered]@{ players = [ordered]@{} } }
    if ($oldObj.matches) {
      foreach ($p in $oldObj.matches.PSObject.Properties) { $oc.matches[$p.Name] = @($p.Value) }
    }
    if ($oldObj.players) {
      foreach ($p in $oldObj.players.PSObject.Properties) { $oc.players[$p.Name] = @($p.Value) }
    }
    if ($oldObj.feed -and $oldObj.feed.players) {
      foreach ($p in $oldObj.feed.players.PSObject.Properties) { $oc.feed.players[$p.Name] = @($p.Value) }
    }
    $oldCoreJson = $oc | ConvertTo-Json -Depth 10
  }
}

if ($coreJson -eq $oldCoreJson) {
  Log "  · 集锦缓存内容无变化，跳过写入"
} else {
  $newCache = [ordered]@{ updated = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss") }
  $newCache.searchedMatches = $core.searchedMatches
  $newCache.matches = $core.matches
  $newCache.players = $core.players
  $newCache.feed = $core.feed
  $feedCount = 0
  foreach ($pp in @($core.feed.players.Keys)) {
    foreach ($grp in @($core.feed.players[$pp])) { $feedCount += @($grp.videos).Count }
  }
  $js = "/* 自动生成，请勿手动编辑 —— 由 update_youtube.ps1 更新于 $(Get-Date -Format 'yyyy-MM-dd HH:mm') 数据源：YouTube 搜索/RSS + B站 UP 空间 + 微博 */`r`nwindow.DQD_VIDEOS_CACHE = $($newCache | ConvertTo-Json -Depth 10);`r`n"
  try {
    [System.IO.File]::WriteAllText($OutFile, $js, $UTF8)
    Log "  ✓ 已写入：$($core.matches.Count) 场比赛、$($core.players.Count) 名球员赛程集锦、$feedCount 条非赛程集锦（本次新增搜索 $($newMatchList.Count) 场）"
  } catch {
    Log "  ✗ 写入缓存失败：$($_.Exception.Message)"
    $script:WriteFailed = $true
  }
}

# 分片消费：已进主缓存的条目不再保留，分片消费后即空。写入与「内容无变化跳过写入」
# 两种情况都要执行，否则内容无变化的那一轮分片会白留一天。
if (@($shard.items).Count) { Write-Shard -Mode Consume }

# 写缓存失败以前只写日志就结束，退出码仍是 0 ——
# 主脚本的"产物新鲜度审计"是第二道防线，但这里给出退出码是第一道
if ($script:WriteFailed) {
  Log "YouTube 集锦更新结束（有写入失败 ✗）"
  exit 1
}

Log "YouTube 集锦更新完成 ✔"

# 显式退出码：脚本内 curl/Edge 这类原生命令即使失败已被处理，也会把非零值留在 $LASTEXITCODE 里
# （例如 curl 超时返回 28）。上层 run_daily_update.ps1 通过 $LASTEXITCODE 判定子脚本成败，
# 所以成功路径必须显式归零，否则会出现「缓存写成功却标降级」的幽灵失败。
exit 0
