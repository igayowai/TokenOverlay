# TokenOverlay macOS port spec: menus, Ctrl list, drawing, settings, extra lines

Source: Windows working tree `src/TokenOverlay/*.cs` (v0.10.13, read 2026-12-05, uncommitted edits included).
Mac port read: `macos/Sources/**` (0.11.0-mac). Scope: tray menu, capsule drawing, Ctrl/history list, settings,
CPU/GPU/account lines, keys, startup/update/diagnostics, self-checks. Data sources owned by other groups (weekly
usage, Claude/Codex/OpenCode/DSH/Antigravity/Paseo readers, cache watch, telemetry, drive share) are referenced only
where the UI needs their output strings.

Legend: `W:` = Windows behaviour (fact, read from code). `M:` = proposed macOS equivalent. `UNVERIFIED` = not
tried on this Mac. Korean strings are exact (copy them verbatim, including `·`, `…`, spaces).

---------------------------------------------------------------------------------------------------------------
## 1. Tray menu (Windows `OverlayContext.Menu.cs`, `.Accounts.cs`, `.Setup.cs`)

Tray icon: embedded `app.ico` (two stacked discs) at the system small-icon size; fallback system Info icon.
Tooltip: `TokenOverlay {version without +commit}\n{update line}` (cut at 127 chars). Update line values
(`AppUpdater.TrayLineFor`): `설치본이 아님 · 업데이트 확인 안 함` | `새 버전 {v} 나옴 · 메뉴 맨 위를 눌러 설치` (blocked) |
`새 버전 {v} 받음 · 메뉴 맨 위를 눌러 업데이트` | `업데이트 확인 중…` | `업데이트 확인 실패 · 나중에 다시 시도` |
`최신 버전 · HH:mm 확인` | `업데이트 확인 전`.

Final top-level order (after all inserts):

| # | Text | Kind | Action / state |
|---|------|------|----------------|
| 0 | version line (see below) | item, bold when a version waits | click: check now / install |
| 1 | `채팅: {shortId}{suffix}` | disabled | shortId = `ShortThreadId` (≤12 chars: first 4 + `…` + last 6) or `확인 중`; suffix `· 여러 창 {n}` (n>1) / ` · 연결됨` / ` · 연결 대기` |
| – | separator | | |
| 2 | `잠시 숨기기` ⇄ `다시 표시` | toggle text | hides all capsules (cancels edit mode); not persisted |
| 3 | `위치·크기 조절…` | visible when not editing; enabled when a target window exists | enters edit mode on the capsule |
| 4 | `조절 완료` | visible only while editing; enabled when the draft can be saved | saves manual placement (`ManualPlacementEnabled=true`, `MainAttachment`, `OverlayScalePercent`) |
| 5 | `조절 취소` | visible only while editing | reverts |
| 6 | `배치` ▸ | submenu, disabled while editing | see below |
| – | separator | | |
| 7 | `설정` ▸ | submenu | see below |
| – | separator | | |
| 8 | `종료` | | exit (saves telemetry cache) |

`채팅 고정`/`채팅 고정됨` (pin session) exists as a field but is never added to the menu: do not port.

Version line (`VersionMenuLine`): not installed → `버전 {v} · 설치본이 아니라 업데이트 없음` (disabled);
ready → `새 버전 {r} · 눌러서 업데이트` or blocked `새 버전 {r} · 눌러서 설치 파일로 업데이트` (bold, enabled);
busy → `버전 {v} · 업데이트 확인 중…` (disabled); else `버전 {v} · 최신 버전 (눌러서 확인)`.

### 1.1 `배치` submenu
Six app submenus, each with four radio items (check = `!ManualPlacementEnabled && AnchorFor(app)==mode`):
`Claude 배치`, `Codex 배치`, `OpenCode 배치`, `DeepSeek Harness 배치`, `Antigravity 배치`, `Paseo 배치` ▸
`제목 표시줄 오른쪽` (TitleBarTopRight=3) · `자동 배치` (Auto=0) · `창 안 오른쪽 위` (InsideTopRight=1) ·
`창 안 오른쪽 아래` (InsideBottomRight=2, default for all apps). Click: cancel edit, `ManualPlacementEnabled=false`,
set `<App>AnchorMode`, save, relayout. Then separator, `기본 위치로 복원` (reset manual placement).
Rules kept in layout: Codex `InsideBottomRight` becomes `InsideTopRight` on its home screen (title `ChatGPT`/`Codex`)
or when the window is not maximized; Claude split-view pane with a right neighbour also moves to top right.

### 1.2 `설정` submenu (in order)

| Text (exact) | Kind | Setting key (default) / effect |
|---|---|---|
| `Windows 시작 시 자동 실행` | check, refreshed on open | registry Run + logon task (§6). M: `로그인할 때 자동 실행` (already exists) |
| `컨텍스트 원 표시` | check | `ContextRingEnabled` (true). Tooltip: `캡슐 오른쪽 위에 컨텍스트 창이 얼마나 찼는지 원으로, 그 왼쪽에 모델 이름과 압축 한도를 함께 표시 (같이 켜고 꺼짐)` |
| `CPU·램·GPU 표시` | check | `CpuMeterEnabled` (false). Tooltip: `캡슐 왼쪽 위 빈자리에 CPU·램 사용률과 그래픽카드(막대는 팬 속도, 아래 숫자는 온도 °) 막대(파랑·보라·초록)를 넣어 오버레이를 꽉 찬 직사각형으로 표시 (끄면 지금 모양)` |
| `계정 이름` ▸ | dynamic submenu | §4.4 |
| `테마` ▸ | radio | `Theme` (0 Auto): `자동 (Windows 설정 따름)` / `밝게` / `어둡게`. M: `자동 (macOS 설정 따름)` |
| `딥식 캐시히트 줄 표시` | check | `CacheHitLineEnabled` (true). Tip `딥식 작업 한 번의 입력 중 캐시에서 읽은 비율` |
| `딥식 제공처 표시` | check | `ProviderLineEnabled` (true). Tip `딥식 작업이 부른 API 제공처(DSH 설정의 이름)` |
| `캐시 만료 알림` | check | `CacheWarningEnabled` (true). Tip `압축 안 한 Claude 세션의 컨텍스트가 150K 이상인데 캐시가 10분 안에 만료되면 알림` |
| `Claude 캐시 세션…` | opens window | CachePingForm (other group). Tip `캐시가 살아 있는 큰 세션 목록 · 골라서 핑` |
| `Claude Code 확장 (핑·자동 압축)` | check, disabled without Claude Code | ClaudeModSetup; confirm dialog text in code (`Claude Code에 TokenOverlay 확장을 켤까?…`); state tips: `Claude 앱에 포함된 Claude Code를 찾지 못했음 · …`, `다른 폴더의 확장이 켜져 있음 · …`, `켜져 있음 · …`, `핑 버튼과 만료 5분 전 자동 압축은 …` |
| `Antigravity 자동 압축` | check | `AntigravityCompactEnabled` (true) |
| `도크 한도 알약` | check | `DockPillsEnabled` (true). Windows-only (PowerToys dock), see §8 |
| `주간 한도 2분 갱신 (Claude 로그인 사용)` | check | WeeklyUsageMonitor.ApiEnabled (own store); tooltip = ApiStatus |
| `Codex 주간 한도 1분 갱신 (Codex 앱 사용)` | check | CodexWeeklyMonitor.ApiEnabled |
| `Claude 로그인… (2분 갱신에 필요)` | visible only without a Claude Code login | opens Claude Code sign-in; failure notice `Claude 앱에 포함된 Claude Code를 찾지 못했음. Claude 데스크톱 앱의 Code 탭을 한 번 연 뒤 다시 시도.` |
| separator | | |
| `내 기기 공유 (구글 드라이브)` | check | `DriveShareEnabled` (true) |
| `    {share status}` | disabled info line | 4 leading spaces + DriveShareLink.Status |
| `내 기기 관리…` | window | DeviceManagerForm; folder choice → `DriveShareFolder` (null = auto) |
| separator | | |
| `모델 요청 속도 계측 · Claude {s} · Codex {s}` | item, no check | s ∈ `켜짐`/`꺼짐`/`다른 설정 있음`/`앱 없음`/`확인 못 함`; click reconnects; tip `항상 켜 둠 · 누르면 다시 연결` or receiver error |
| separator | | |
| `프로그램 삭제 준비 (계측·자동 실행·Claude Code 확장 해제 후 종료)` | item | telemetry off, auto-start off, mod uninstall, exit |
| separator | | |
| `버그 신고용 로그 만들기` | item | zip on Desktop, reveals it (§6.3). Tip `바탕화면에 zip 파일을 만듦 · 대화 내용·채팅 제목·로그인 정보는 들어가지 않음` |
| `업데이트 확인` | item, enabled only when installed | check now with balloon |

Every checkbox: toggle → `TrySave(settings.json)` → on failure one notice per run (`… 설정을 저장하지 못했음.`) →
`RefreshPresentation` + relayout. Save is atomic (`settings.json.tmp` then move).

### 1.3 Notifications (tray balloons → M: `UNUserNotificationCenter`, or a transient panel if notifications are off)
`{version}(으)로 업데이트됨` · first run `TokenOverlay 첫 실행` · update found (`TokenOverlay 새 버전`, `{r} 받음 · 쉬는 동안
저절로 적용 (바로 하려면 트레이 메뉴 맨 위를 누름)` / `{r} 나옴 · 트레이 메뉴 맨 위를 눌러 설치`) · account change
(`계정 바뀜`: `{App} 계정이 '{name}'(으)로 바뀜 · 내 주간 기록으로 돌아옴|· 주간 기록은 따로 셈` + `\n이름은 트레이 → 설정 →
계정 이름에서 바꿈`) · Claude Code account (`Claude Code 계정 바뀜`) · new device (`새 기기 연결됨`) · cache lapse warning
(click opens `Claude 캐시 세션…`) · telemetry re-enabled. First run also shows a Yes/No dialog offering Claude login.

---------------------------------------------------------------------------------------------------------------
## 2. Capsule drawing (`TokenStripForm*.cs`, `AutoCapsule.cs`, `OverlayLayout.cs`, `OverlayPresentation.cs`, `TurnStatistics.cs`)

### 2.1 Window
Borderless, top-most, no taskbar, never activates (`WS_EX_NOACTIVATE`, `MA_NOACTIVATE`), tool window, drop shadow,
opacity 0.97, double buffered. Window shape = union of rounded capsule, rounded panel and ring module; hit-test outside
those is transparent. Hover: when the pointer moves onto the capsule (no Ctrl, no button, not expanded, not editing)
the window hides; it comes back after the pointer leaves `bounds ± 6 px` (80 ms poll). Click (mouse-up) on the
capsule: toggles the details panel (§2.7); click outside while expanded collapses (40 ms poll). Screen-capture tool
in front or list pinned → freeze everything (no relayout, no hide).
M: `NSPanel` `.nonactivatingPanel`, borderless, `level` just above the target window (existing `order(.above,
relativeTo:)`), `alphaValue 0.97`, `hasShadow`. Shape: transparent background + `CAShapeLayer`/drawn path; set
`ignoresMouseEvents` per pointer position (poll `NSEvent.mouseLocation` at 40–80 ms) so only the shape takes clicks.
Hover-hide and Ctrl list need the panel to receive clicks only on its shape; the current Mac panel ignores all mouse
events, so this must change.

### 2.2 Units, fonts, metrics
All sizes in DIP (1/96 in) × scale% (`OverlayScalePercent`, 60–130, default 100), times DPI/96. On a Mac 1 DIP = 1 pt.
Fonts are WinForms points drawn in pixels: px = pt × DPI/72 × scale/100, so Mac pt = Windows pt × 4/3:

| Role | Windows | Mac proposal |
|---|---|---|
| Label (labels, units, footer, notes, CPU lines) | Segoe UI 10 pt | SF Pro regular 13.33 pt |
| Value (capsule numbers, table numbers) | Segoe UI Semibold 12 pt | SF Pro semibold 16 pt, `monospacedDigit` |
| Panel header / section titles | Segoe UI Semibold 13 pt | 17.33 pt semibold |
| Highlighted value (details panel) | Semibold 15 pt | 20 pt semibold |
| Ring % | Semibold 11.2 pt (8×2.8/2) | 14.9 pt semibold |
| Meter numbers | Semibold 11 pt (shrinks to fit bar) | 14.67 pt semibold |
| Week share in bar | Bahnschrift SemiBold, label size ×1.15 | SF Pro Rounded semibold ×1.15 (or SF Compact) |
| Login action | label font ×1.15 bold, red | same |

Metrics (DIP before scale): capsule radius 10, panel radius 14, horizontal padding 10, metric gap 8, divider height
14, panel padding 14, header height 22, highlight top gap 6, highlight height 44, progress track 4, progress gap 10,
compact metric gap 4, edit handle 12, stroke 1. ItemGap = max(5, gap×4/3); ValueGap = max(4, gap). Line height =
measured height of `가Ag` in the value font. Label text is shifted down to share the value font's baseline
(`BaselineShift`, measured on the glyph `H`) → on a Mac align by `NSFont.ascender`/baseline directly.
Collapsed base size 360×34 DIP (title-bar mode width 240, primary-only 116); expanded details width 360.

### 2.3 Colours (`WindowsTheme.cs`)
| Name | Dark | Light |
|---|---|---|
| Background | 36,38,45 | 244,244,246 |
| Label | 157,161,170 | 92,96,105 |
| Value | 245,245,247 | 28,29,33 |
| Accent | 185,174,255 | 91,72,190 |
| Border | 255,255,255 @ α36 | 0,0,0 @ α32 |
| Divider | 80,84,93 | 208,210,216 |
| ProgressTrack | 70,74,83 | 221,222,227 |
| ProgressStart/End | 142,126,255 → 181,169,255 | 111,91,218 → 150,132,232 |
| TargetHighlight | 142,126,255 | 111,91,218 |
Level colours (both themes, white text on them): Fresh 46,158,99 · Middle 201,134,26 · Soon 217,68,59.
Meters: CPU 108,179,226 · RAM 178,120,218 · GPU 112,190,96. Person (weekly bar) 214,140,48.
Login red: dark 255,92,92 · light 206,32,41. Theme Auto = `HKCU\…\Personalize\AppsUseLightTheme`, watched live.
M: Auto = `NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua])`, observe `effectiveAppearance` (KVO) or the
distributed notification `AppleInterfaceThemeChangedNotification`. Border only drawn in edit mode (`ShowBorder`).

### 2.4 Collapsed capsule, normal case (`CompactMiddle` set = a turn is known)
Built by `TurnPresentation.Create(snapshot)`; `ChooseLines` drops worker cache/provider lines per settings.
```
            ┌──── ring module (§2.5) ─────────┐
┌───────────┴─────────────────────────────────┴┐
│[icon][•] 소모 4826만   1분 2초      71.50 TPS │  main row
│캐시 42분 남음▓▓▓▓░░          모델 68.10 TPS │  SubLine (right aligned)
│                              생성 175.00 TPS │  SubLine2 (right aligned); cache note sits on the LOWEST line
├──────────────────────────────────────────────┤  divider only when a worker/children section exists
│DeepSeek V4.1 Flash               141.07 TPS │  WorkerLine: label left (ellipsis), rate right, rate in Secondary colour
│openrouter                     모델 120.00 TPS │  WorkerRows: provider left / WorkerSubLine, ThirdLine, CacheLine right
└──────────────────────────────────────────────┘
```
- Icon: the host app's own executable icon (`AppIconCache`, extracted from the running exe, nothing bundled), square,
  0.9 × line height. M: `NSRunningApplication(processIdentifier:).icon` or `NSWorkspace.shared.icon(forFile: bundle)`.
- Running dot: accent filled circle, diameter max(4, lineHeight/3), drawn when `Running` (a turn is in progress; numbers
  are the previous finished turn) and the primary label then reads `직전` instead of `소모`.
- Primary: label `소모`/`직전` + bold value `FormatTokenCount(total)`; Middle: bold duration centred
  (`FormatDuration`: `12초`, `1분 2초`, `1시간 1분`); Secondary: bold `0.00` rate then unit `TPS` / `⚡ TPS` (fast on) /
  `⚡⚡ TPS` (ultra) / `⚡* TPS` (mixed). Secondary is pinned to the right edge so its `TPS` lines up with the sub lines.
  Primary/Secondary value colour: Accent if field is Context/ContextPercent (Secondary uses ContextPercent slot, so the
  TPS value is **accent**), else Value. Labels/units in Label colour.
- SubLine `모델 {x:0.00} TPS` / `모델 —`; SubLine2 `생성 {x:0.00} TPS` / `생성 —` (only for Claude, Codex, OpenCode,
  DSH, Antigravity, Paseo). A `—` value keeps the unit slot empty so the dash sits in the number column.
- Cache note (`SubLineLeft`, from `CacheStatus.CapsuleNote`), on the lowest rate line, left:
  `캐시 {n}분 남음` drawn inside a bar (`SubLineLeftBar`: track + fill = time left / TTL, colour Fresh >30 min, Middle
  >15, Soon ≤15; text white over fill, Value over track; bar width = width of `캐시 60분 남음` + height) ·
  `캐시 만료 {109.0k}` (count right-aligned under the token count, value font) · `캐시 만료 · 압축됨` ·
  `캐시히트 {99.1%}` (Codex; label + bold value). Accent colour when `SubLineLeftAlert` (≤15 min left or lapsed).
- Formats: `FormatTokenCount`: <1만 → `4,800`; <1억 → `{round(v/1e4)}만` (`207만`); else `{v/1e8:0.0}억`.
  `FormatContextCount`: `1.20M`, `109.0k`, `950`.
- Autosize (`AutoCapsule.Measure`): width = primary + middle + secondary + 2×ValueGap + 2×padding + icon/dot lead
  (+ shift so a lower-left count fits under the token count); widened for each sub line and worker row; height =
  max(34 DIP, line + 2×gap); with sub lines `line + sub + gap×1.5 + 15 % line gap` per line; worker section adds
  `(1+rows)×sub + rows×gap + divider space (max(3, line/4))`. If it does not fit the host, scale steps down 1 % at a
  time to 60 %; below that the capsule is hidden (`HiddenForSpace`).

### 2.5 Ring module (above the capsule's right end)
Shown when `ContextRingEnabled`, `ContextFill != null` and no status text. Diameter = round(2.8 × line) + 2×margin,
margin = max(2, line/10). Ring: track pen ProgressTrack, arc clockwise from 12 o'clock, stroke max(2, w/9), colour by
fill (<50 % Fresh, <80 % Middle, ≥80 % Soon), text `{fill×100:0}%` centred in Value colour.
Ring note (`RingNote`, lines left of the ring, centred both ways, label font): line 1 = model short name (Label
colour), last line = limit (`600K`, `1M`) in Value colour, or `압축 좋음` in Middle amber (`RingNoteAlert`), or
`압축됨` in Fresh green (`RingNoteDone`). Note omitted if it does not fit; model name broken onto two lines at the
best space when that is narrower and three lines still fit the ring height.
- `압축 좋음` (Codex, `CodexCompactHint`): context ≥ 300,000 tokens, last turn `완료` and not running, ≥ 2 min since it
  ended, no live sub-agents. Replaces the limit line.
- `압축됨` (Antigravity): conversation compacted by AntigravityCompactor (≥ its threshold, quiet window) → note
  `{model}\n압축됨`.
Module shape: rounded top corners (capsule radius), straight sides into the capsule; a joint line (Label α110) across
the module where it meets the capsule. At a top-right anchor the window top is treated as lower by the ring height.

### 2.6 CPU meter row (`CpuMeterEnabled`) — the module spans the full capsule width (one rounded rectangle)
Left of the ring note: three bars (CPU, RAM, GPU), each `disc − 4·margin` tall, 7:8 aspect, ≥ width of `100`+margins,
a margin apart, first one clear of the rounded corner; the last bar drops first if the row is too narrow; the capsule
widens leftward so all three plus the ring and note fit. Bar: Task-Manager style 3-D box (top/left edge black α105,
bottom/right white α110, inside black α70), filled from the bottom in whole percents with the partial row alpha-blended.
Foot number: whole percent (no `%`), white with a 1-px dark (20,20,20) shadow; GPU foot = temperature `63°` or `—`.
Above the bars: **CPU lines** area (2 rows, label font, `CPU 재는 중…` until the 2nd reading), then a divider (Label
α110). Height = 2 × line(`CPU 1위 가Ag`) + 3 × margin. Meters also show above a waiting/status capsule (no ring).

### 2.7 Status capsule and details panel
Status text replaces the rows (app icon at left, text centred, label font, width = text + padding):
`현재 채팅 확인 중…` (start) · `채팅 {shortId} 집계 대기…` (chat switched) · `현재 채팅 확인 대기` (no route/one window) ·
`현재 채팅 · 집계 대기` (no turn) · `작업 중 · 완료 후 표시` (first turn running). Empty metric value = `—`.
Details panel (capsule click; not the Ctrl list): header `완료 턴 통계`, two highlighted metrics (expanded label over
value), progress bar if `ShowContextProgress`, then rows (label left half — `채팅` row label 1/7 — value right; a row
with empty label is drawn as centred Label-colour text): `채팅`, `상태`, `Fast 설정` (`⚡ ON`/`⚡⚡ Ultrafast`/`OFF`/
`⚡* 혼합 · 턴 도중 변경`/`확인 불가`), `전체 소모 토큰`, `입력 토큰`, `입력 중 캐시`, `출력 토큰`, `소요 시간`,
`{out} ÷ {dur} = {r} TPS`, `도구·대기 포함 · 본 에이전트 · 로그 기준`, `모델 (도구 제외)`, formula, `생성 (대기 제외)`,
formula, optional partial note. Panel chrome 122 DIP, rows 30 DIP (min 24).

### 2.8 Edit mode (`위치·크기 조절…`)
Capsule becomes activatable, border drawn, text `끌어서 위치 조절`, resize handle (two diagonal strokes) at the bottom
right. Drag body = move; drag handle = scale (60–130 %); Enter = save (`조절 완료`), Esc = cancel. M: same with
`NSPanel` made key temporarily (`canBecomeKey` true only in edit mode).

---------------------------------------------------------------------------------------------------------------
## 3. Ctrl list (history panel) (`OverlayContext.History.cs`, `TokenStripForm.Drawing.cs DrawPanel`, `OverlayLayout.AdaptiveList`)

### 3.1 Opening / closing
- Poll every 80 ms. Opens when Ctrl is held AND the pointer is inside the capsule's screen bounds AND the capsule is
  visible (or hover-hidden) AND details are not expanded AND not manually hidden / editing AND the presentation has a
  panel (`HasHistoryPanel`: sessions, a table, or footer lines). For Claude it first rescans cache sessions.
- Split view: each pane capsule opens its own list in place.
- While open: ~1 s refresh of Claude session rows, Go/credit numbers re-read each poll (relayout if changed).
- Closes when Ctrl is released, the pointer leaves list bounds ± 6 px, the list hides, or editing starts — except
  while pinned or a screen-capture tool is in front.
- Click on the capsule (or on the list when shown alone) while open → pin for 60 s (title gets ` · 고정됨`); click again
  → close. Pinned/capture → contents frozen so screenshots catch it.
- Clicks inside: `압축`/`유지`/`핑` buttons on session rows; the week's login line (`… · 눌러서 다시 로그인`) opens the
  Claude sign-in (max once per 10 s).
- M: `NSEvent.modifierFlags.contains(.control)` (class property, no permission) — decide Control vs Command
  (open question Q2); `NSEvent.mouseLocation`; `NSEvent.addGlobalMonitorForEvents(.flagsChanged)` needs Input
  Monitoring/Accessibility, so prefer polling. Capture tools on Mac: `screencaptureui`, `Screenshot`, `CleanShot X`,
  `Shottr`, `Snagit`, `Xnapper` (by bundle id of `NSWorkspace.frontmostApplication`).

### 3.2 Panel content, top to bottom
1. Title row (header font, Value colour): `최근 턴` if turn rows shown; else the first Go table's title; else
   `Claude 캐시 세션` if sessions; else `주간 사용량`. + ` · 고정됨` when pinned.
2. Tables (all share the same 7 column lines):
   - **Recent turns** — shown only when no Go key exists (`WithTables`: any Go table replaces the turns).
     Up to 5 turns (`TurnHistory.Size`), newest first. Header `["", "소모", "시간", "전체", "모델", "캐시", "모델명"]`.
     Row: `{n}턴 전` · tokens (`FormatTokenCount`) · duration · whole-turn TPS (prefix `⚡ `/`⚡⚡ `/`⚡* `, Accent) ·
     model-request TPS · cache % (`↻ ` prefix when the cache was restored) · model short name (`Opus 5.5`). Missing = `—`.
   - **OpenCode Go** tables, top first: account 3, account 2, account 1 (only those with a key). Header
     `["", "사용", "초기화까지", "남은 %", "한도", "상태", "초기화 시각"]`. Rows `5시간`/`주간`/`월간`: used `{p}%` ·
     `Until` (`40분`, `3시간`, `31시간` up to 2 days, then `9일`, `곧` when past) · `{100−p}%` · `월의 20%`/`월의 50%`/
     `월 한도` · `정상`/`막힘` · reset `MM-dd (ddd) HH:mm` KST (ko-KR day name). `막힘` row: whole row on red (light:
     206,32,41 α70; dark: 200,40,40 α120). Title `OpenCode Go[ 2| 3] · HH:mm 조회` (KST) or `· 키가 맞지 않음` (401) /
     `· 구독 확인 안 됨` (403) / `· 조회 실패 HH:mm` / `· 갱신 실패 HH:mm` (keeps last numbers). No numbers → dashes with
     the limit column filled. A table below another gets its own section title row.
   - OpenAI free tokens: implemented (`OpenAiFreeTokenMonitor`, header `["", "사용", "남음", "남은 %", "한도", "요청",
     "오늘 쓴 모델"]`, rows `큰 묶음` 25만/day, `작은 묶음` 250만/day, `유료 청구` with $ cost, title `OpenAI 무료 토큰 ·
     HH:mm 조회 · 09:00 초기화`) but **not started** since 2026-11-12 (user removed it). Port the code+checks, keep it off.
3. **Claude 캐시 세션** section (Claude in front and the Claude Code mod running on this machine): section title when a
   table is above; rows: name (value font) · time left + size (Accent when soon) · mod state (label font) · buttons
   `압축` `유지` `핑` at the right (pill outlines, Accent when enabled, Divider colour when not; `유지` filled while on,
   `압축` filled while armed; text Background colour when filled). Empty → `핑할 세션 없음`.
4. **Footer** (weekly lines from the weekly monitors, split on `\n`):
   - Week bar line `[{who} · ]이번주 {d(요)}~ · {name} {p}% · … · 다른 곳 {p}% · 계정 {p}%`: row 1 = `이번주 …` left (who in
     bold Accent), right-to-left `계정 {p}%` (bold) then each part as coloured dot + `{name} {p}%`; Anthropic credit
     `API: $188.03` (bold amount) inserted before the parts **only when the Claude app is in front** and it fits.
     Row 2 = stacked bar (track, parts in order: this PC Accent, other own devices Accent α160/α80 alternating, people
     amber α255/α150, last part "다른 곳" Label α150), account share written at the used end (`DrawUsageShare`).
     Stale (`… 이후 갱신 안 됨 · …` present) → everything grey.
   - Reset line `초기화 MM-dd (요) HH:mm[ (추정)] · {n일 n시간|n시간 n분|n분} 남음[ · 리셋 크레딧 n개]`: row 1 = week-time
     line (thin track, 8 day ticks, thick elapsed part, clock icon at now — outlined on light, filled on dark — dotted
     guide up through the usage bar), row 2 = text left + `경과 {p}%` right.
   - Login line ending ` · 눌러서 다시 로그인`: text grey + action bold red ×1.15; clickable.
   - Any other line: label font, Value colour (Label colour if stale).
   Section lines: between sections a thick line (Label α230, 2.5 × stroke) across the panel; under Claude sessions the
   thin divider instead.
5. While no chat is known the list still shows the app's weekly footer (Claude/Codex).

### 3.3 Sizing and placement
Row height 30 DIP (may shrink to 24). Compact panel chrome 54 DIP. Rows = title-less tables (header + rows, + 1 per
section title) + sessions (≥1) + footer lines (+1 for each week bar / reset line). Width = max(fixed columns + name
column, footer width) (sessions: max(session width, footer width, table width)). Fixed columns = 406 DIP − 2×padding
split in parts `[11,14,21,18,14,15]`/95; a column grows by what its widest text lacks (gap = max(4, row/6) each side;
times reserve a ` 00초` slot); name column = widest name/header + 4 px. Header cells centred, numbers right-aligned,
`when` and name left-aligned; vertical column lines from header to last row.
Placement: opens above/below the capsule as the anchor dictates. If it does not fit (`AdaptiveList`): (1) the other
side of the capsule (above first when the capsule sits low), (2) the list alone, capsule hidden, over the capsule's
spot so the pointer stays on it, (3) alone with scale stepping down to 60 %; if nothing fits it stays shut.
Data refresh: Go 60 s (first at 4 s), Anthropic credit 5 min (first at 5 s), OpenAI 60 s (off).

---------------------------------------------------------------------------------------------------------------
## 4. Extra lines and their data

### 4.1 CPU / RAM meters (`CpuUsage.cs`), sampled ~1 s while `CpuMeterEnabled`
W: CPU = PDH `\Processor Information(_Total)\% Processor Utility` (capped 100), opened on a worker thread; fallback
`GetSystemTimes` idle/kernel/user deltas. RAM = `1 − AvailPhys/TotalPhys` (`GlobalMemoryStatusEx`).
M: CPU = `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` (or `host_statistics(HOST_CPU_LOAD_INFO)`) tick deltas:
`1 − idle/(user+system+idle+nice)`. RAM = Activity Monitor "Memory Used" = (internal − purgeable + wired + compressor
pages) × page size / `hw.memsize`, from `host_statistics64(HOST_VM_INFO64)`. No permission needed. First reading → null.

### 4.2 GPU bar (`GpuSensor.cs`)
W: NVIDIA NVML (`nvml.dll`): fan % fills the bar (capped 100), GPU temperature `{t}°` at the foot; retry every 30 s;
no NVIDIA card → empty bar and `—`.
M: no NVML, no discrete GPU, the GPU has no fan of its own. Options (UNVERIFIED on this Mac mini M4):
(a) bar = GPU utilisation from IORegistry `IOAccelerator` → `PerformanceStatistics["Device Utilization %"]`
(public IOKit, no root); foot = SoC/GPU temperature from AppleSMC keys (`Tg0*`/`Tp0*`) via IOKit `AppleSMC` user
client, or IOHIDEventSystemClient thermal sensors (private API). (b) bar = system fan speed `F0Ac/F0Mx` from SMC
(the Mac mini has one fan). `powermetrics` needs root: do not use. Recommend (a) and relabel the tooltip
(`막대는 GPU 사용률, 아래 숫자는 온도 °`) — user decision Q3.

### 4.3 CPU top lines (`CpuTop.cs`), every 2 s on a background timer while meters are on
W algorithm (keep identical in the core library):
- Snapshot all processes (`CreateToolhelp32Snapshot`: pid, ppid, exe name); per process `GetProcessTimes` (created,
  kernel+user) kept open; usage = sum of the last 3 deltas (6 s window); capacity = elapsed × logical CPUs over the
  same window. Own-user processes only (no elevation).
- Group = a process plus its ancestors up to a root (`explorer.exe`, `services.exe`, `svchost.exe`, `wininit.exe`,
  `winlogon.exe`, `smss.exe`, `csrss.exe`, `System`, `userinit.exe`), a missing parent, or a parent created later
  (pid reuse). A `claude.exe` whose command line has `--output-format` is a Claude Code session; its id from
  `--resume <uuid>` (no id → `""`, later named from the mod's bridge reports `{pid, sessionId}` written < 2 min ago,
  reread every 30 s). Orphan group heads: session id from `CLAUDE_CODE_SESSION_ID` in the process environment.
  Codex work: thread from `CODEX_THREAD_ID` in the environment of the process or its ancestors (title via Codex
  thread titles, else first 8 chars). Environment blocks are scanned as bytes for that one name and wiped.
- Top 2 groups by usage. Launcher = nearest ancestor matching: `Claude` (claude.exe) · `GPT` (ChatGPT.exe, codex.exe,
  `codex-*`) · `OpenCode` (OpenCode.exe, opencode.exe, `opencode-*`) · `DeepSeek` (DeepSeek Harness.exe) ·
  `Antigravity` (Antigravity.exe, agy.exe) · `Gemini` (Gemini.exe, GeminiAppLauncher.exe); a session group with no
  launcher counts as Claude.
- Text: program = launcher word if the heaviest process is the launcher itself, else `{word} {exe without .exe}`, else
  exe name. Then `{share}%` of whole CPU. Then ` · 앱` (launcher busy with itself), ` · {session title|8-char id|이름
  모름}`, or ` · {codex thread}`. Examples: `Claude python 48% · 작업 세션`, `GPT 12% · 앱`.
- Drawing: the launcher word replaced by the app's own icon (from its program file; logo programs: claude.exe,
  ChatGPT.exe, OpenCode.exe/opencode-cli.exe, DeepSeek Harness.exe, Antigravity.exe, Gemini.exe/GeminiAppLauncher.exe);
  a runtime (`python`, `pythonw`, `python3.x`; `java(w)`, `node`, `dotnet`, `bun`, `deno`, `ruby(w)`, `php`,
  `php-cgi`, `perl`, `julia`, `Rscript`, `lua`, `kotlin`) replaced by its file's icon (Python: only the blue/yellow
  snake pixels cut out); Claude icon before a Claude session's name when another app ran the work; ellipsis at end.
M equivalents: pids `proc_listallpids`; ppid/start time `proc_pidinfo(PROC_PIDTBSDINFO)` (`pbi_ppid`,
`pbi_start_tvsec/usec`); CPU time `proc_pid_rusage(RUSAGE_INFO_V2)` `ri_user_time+ri_system_time` — **in Mach time
units on Apple Silicon, convert with `mach_timebase_info`** — works for own-user processes only (EPERM otherwise,
same as Windows); exe path `proc_pidpath`; name = last path component (no `.exe` stripping). Command line and
environment: `sysctl(KERN_PROCARGS2)` (same uid; `ps -E` shows env of own processes on this Mac — confirmed for the
shell only). Roots: `launchd` (pid 1), `loginwindow`, `login` (Terminal tab head), `WindowServer`. Launchers by bundle
id / binary name: Claude.app `com.anthropic.claudefordesktop` + `claude` binary; ChatGPT.app `com.openai.codex` +
`codex`; OpenCode `ai.opencode.desktop` + `opencode`; Antigravity/Gemini/DeepSeek Harness bundle ids UNKNOWN (Q5).
Session detection: Claude Code on Mac is a `claude` (node or native) process; check `--output-format` the same way.
Icons: for a process inside an `.app`, `NSWorkspace.shared.icon(forFile: bundlePath)`; CLI runtimes have only the
generic Unix-exec icon on a Mac → keep the name (python's snake cut-out does not apply; Python.app icon exists only for
python.org installs). Capacity = elapsed × `hw.logicalcpu` (10 here).

### 4.4 Accounts (`AccountBook.cs`, `OverlayContext.Accounts.cs`), checked every 5 s off the UI thread
W reads (parsed again only when mtime/length change), keeps only `acct-` + first 10 hex of
SHA256(`TokenOverlay|account|` + lower(trim(id)))`:
- Claude desktop app: newest `config.json` among Claude data roots → `lastKnownAccountUuid` (in use).
- Claude Code terminal: `%CLAUDE_CONFIG_DIR%` or `~/.claude.json` → `oauthAccount.accountUuid` + `organizationUuid`.
- Codex: `%CODEX_HOME%` or `~/.codex/auth.json` → `tokens.account_id`.
Store `%APPDATA%\TokenOverlay\accounts.json` `{version:1, accounts:[{app,key,name,mine,org}], periods:[{app,key,fromMs}]}`;
first account per app = `나` (mine), later `계정 2`, `계정 3`; periods older than 30 days pruned except the one covering
the cut. Claude Code counts as mine if its account is mine or shares the user's organization. Changes → balloon,
weekly monitors refresh (another account's week shows `{name} · 이번주 …` with `이 PC` instead of `나`).
Menu `계정 이름` ▸ (rebuilt on open; tooltip `이 PC에서 쓴 Claude·Codex 계정마다 이름을 붙임. '내 계정'이 아닌 계정을 쓰는 동안
주간 칸에 그 이름과 그 계정의 사용량이 뜨고, 내 주간 기록·기기 공유에는 들어가지 않음`): disabled headers `Claude`,
`Codex`; per account `{name}[ (내 계정)][ · 지금 쓰는 중]` ▸ `이름 바꾸기…` (prompt `계정 이름` / `{App} 계정을 부를 이름
(예: 나, 동생):`, name passes `LineName`: `·`→`-`, ≤16 chars) and `내 계정으로 정하기` (checked+disabled when mine).
Empty → `아직 읽은 계정 없음`; before first open `(읽는 중)`.
M: confirmed on this Mac (2026-12-05, keys only): `~/Library/Application Support/Claude/config.json` has
`lastKnownAccountUuid`; `~/.claude.json` has `oauthAccount`; `~/.codex/auth.json` has `tokens.account_id`. Same code,
paths changed; store at `~/Library/Application Support/TokenOverlay/accounts.json`. Rename prompt = `NSAlert` with a
text field. `~/.codex` must only be read.

---------------------------------------------------------------------------------------------------------------
## 5. Keys and secrets

| Feature | Secret | Windows storage | Status |
|---|---|---|---|
| OpenCode Go table, accounts 1–3 | Go API key (Bearer) | `%APPDATA%\TokenOverlay\opencode-go-key.dpapi`, `-2.dpapi`, `-3.dpapi` | active |
| Anthropic Console credit (`API: $…`) | Console login cookie value (`sessionKey`, else `sessionKeyV3`) — a full account login | `anthropic-session.dpapi` | active |
| OpenAI free tokens | OpenAI **admin** key (Usage + Costs API) | `openai-admin-key.dpapi` | code present, not started |
| Claude weekly 1–2 min reading | Claude Code OAuth token (Claude Code's own store) | read-only from Claude Code | other group |
DPAPI (`ProtectedData.Unprotect`, CurrentUser) via `KeyFile`, reread only when the file's mtime changes; missing file
= feature off; written by `scripts/save-key.ps1` (referenced in comments; **not in the repo**). Never logged.
Credit flow: `GET https://platform.claude.com/api/organizations` with `Cookie: sessionKey=…` (401/403 → try the other
cookie name once → `로그인 만료`), pick the org whose `capabilities` contains `api`, then
`/api/organizations/{org}/prepaid/credits`; left = Σ unexpired `promo_tranches[].remaining_amount_minor_units` (≥0) +
`amount_without_scoped_credits`, cents → `$190.46` / `-$9.54`; failure keeps last value, else `조회 실패`/`—`.
M: all secrets in the login keychain, generic passwords. Existing pattern (keep): service `TokenOverlay.OpenCodeGo`,
account = display name (`OpenCode Go`, `OpenCode Go 2`, …), written/read through `/usr/bin/security -i` with the
value on stdin so rebuilds of the ad-hoc-signed app never prompt; `--import-go-key` + `ImportSocket` for ssh imports.
Add services `TokenOverlay.AnthropicSession` (account `sessionKey`) and `TokenOverlay.OpenAIAdmin` (account
`admin`), with the same add/remove menu pattern (`… 키 추가…`/`… 키 지우기`) and the same `--import-*` path from
Windows (`send-go-keys-from-windows.ps1` already maps the three Go `.dpapi` files). Windows-side the unlimited Go
count is capped at 3; the Mac already allows N — keep N but order tables highest number on top.

---------------------------------------------------------------------------------------------------------------
## 6. Startup, update, diagnostics, probes

### 6.1 Startup
W: `HKCU\Software\Microsoft\Windows\CurrentVersion\Run\TokenOverlay` = `"<exe>" --watch-codex` plus a logon task
(schtasks XML, normal priority, no time limit); `Repoint()` moves it to a moved copy; first run turns it on
(marker `first-run-done`); `--startup on|off|status <json>`. `--watch-codex` = watcher process that starts the
overlay when Codex starts; single instance via mutex `Local\TokenOverlay`; `--quit` signals event
`Local\TokenOverlayQuit` and waits.
M: `SMAppService.mainApp` (already used, item `로그인할 때 자동 실행`). No watcher needed (the app is a light
accessory app); single instance via `NSRunningApplication` bundle check or a lock file; `--quit` via
`DistributedNotificationCenter` or the existing `ImportSocket`. First-run auto-enable: needs user approval on a Mac
(System Settings may ask) — do it with a one-time `NSAlert`, not silently (Q6).

### 6.2 Auto-update
W: Velopack, GitHub `igayowai/TokenOverlay` releases; check 3 min after start, then hourly; download in background;
apply after 1 quiet minute (no running turn, no edit, no list open/pinned, menu closed, device manager closed) or on
click; Smart-App-Control fallback downloads `TokenOverlay-win-Setup.exe` and runs it (marker `update-blocked.txt`).
M options: (a) Sparkle 2 (EdDSA-signed appcast, e.g. on GitHub Pages/Releases; needs a real `.app` bundle; with an
ad-hoc/unsigned app Gatekeeper/quarantine behaviour of the installed update is UNVERIFIED); (b) no auto-update: the
version line checks the GitHub releases API for a newer `*-mac` tag and opens the download page. Recommend (b) until
the app is Developer-ID signed (Q7). Keep the same version-line texts.

### 6.3 Diagnostics
W: daily log `%APPDATA%\TokenOverlay\logs\overlay-yyyyMMdd.log`, 7 days, ≤2 MB/day, line `yyyy-MM-dd HH:mm:ss.fff
[LEVEL] area: message`, `Change(key,value)` writes only on change; scrubs profile path → `%USERPROFILE%`, user name →
`%USERNAME%`; never chat text, titles, logins. Bug report zip on the Desktop `TokenOverlay-log-{deviceId}-yyyyMMdd-HHmm.zip`
= `summary.txt` (version, device, OS, screens, telemetry, share, weekly status, route, overlay bounds, settings JSON,
install diagnosis, Claude/Codex lookup diagnosis) + logs + last 3000 lines of Velopack log; Explorer opens with it
selected. Device id `pc-` + 8 hex of SHA256(`TokenOverlay|` + MachineGuid).
`--diagnostics <json>` writes live state every second (route, presentation, gesture state, host window).
M: logs in `~/Library/Logs/TokenOverlay/` (same format; scrub `$HOME` → `~`, `NSUserName()`); zip with
`/usr/bin/ditto -c -k --sequesterRsrc` or `Archive` via `Process`; reveal with
`NSWorkspace.shared.activateFileViewerSelecting`. Device id from IOKit `IOPlatformUUID` hashed the same way (keep
`pc-` prefix for drive-share compatibility). Crash hooks: `NSSetUncaughtExceptionHandler` + signal handler writing
one line.

### 6.4 Probes and test flags
All `--*-tests` / `--*-probe` write a JSON result (`{passed, checks[]}` or probe data) to `args[1]` and log to a temp
folder. In my group: `--autosize-tests <json> <pngdir>`, `--account-tests <json>`, `--openai-free-tests <json>` (also
renders 6 list PNGs + 3 adaptive PNGs next to the json), `--theme-probe`, `--settings-probe`, `--presentation-probe`,
`--layout-probe`, `--form-probe`, `--interaction-probe`, `--menu-refresh-tests` (Windows submenu window refresh after a
display change: no Mac equivalent), `--startup`, `--diagnostics`, `--settings <abs path>`, `--sessions <codex
sessions dir>`. Others' flags exist (`--claude-tests`, `--turn-tests`, `--deepseek-tests`, `--opencode-tests`,
`--antigravity-tests`, `--paseo-tests`, `--telemetry-tests`, `--dock-pills-tests`, `--watcher-tests`, …).
M: put pure logic in `CodexTokenCore` with XCTest; keep CLI flags for render checks (existing `--render-capsules`):
add `--render-list <dir>` and `--render-capsule-states <dir>` that draw offscreen `NSView`s to PNG (the window
server hides this app's windows from screen capture without permission, per `main.swift`).

---------------------------------------------------------------------------------------------------------------
## 7. Self-checks to port (input → expected, one line each)

### 7.1 `AccountChecks.cs` (`--account-tests`)
- key: `Key("11111111-aaaa")` = `Key(" 11111111-AAAA ")` ≠ `Key("22222222")`, matches `^acct-[0-9a-f]{10}$`.
- first/second: observe me@t0, me@t0+1h, sibling@t0+2h → first two return null; third returns From{mine,`나`} To{not
  mine,`계정 2`}; Current=sibling; MineNow(Claude)=false, MineNow(Codex)=true.
- moments: after back to me@t0+3h → IsMine true at t0+1h, false at t0+2.5h, true at t0+4h, true before t0; Codex apart.
- restart: rename sibling `"  동생 "` → reload file → accounts `[나 mine, 동생]`, periods kept, Current=me.
- storage: accounts.json contains derived keys, never the text `uuid`.
- SetMine(sibling) → MineOf=sibling; IsMine flips accordingly; one mine per app.
- pruning: Codex me@t0, sibling@t0+1h, me@t0+40d → IsMine false at t0+39d, true at t0+41d.
- probe files: config `{lastKnownAccountUuid:"app-uuid"}`, `.claude.json {oauthAccount:{accountUuid:"cli-uuid",
  organizationUuid:"org-1"}}`, `auth.json {tokens:{account_id:"codex-1"}}` → ClaudeInUse=(Key(app-uuid),true),
  ClaudeCode=(Key(cli-uuid),Key(org-1)), CodexInUse=Key(codex-1).
- no desktop config → ClaudeInUse=(Key(cli-uuid),false); no files → CodexInUse null.
- rewritten config (mtime +5 s) `app-2` → re-read gives Key(app-2).
- `Named("동생", "이번주 5(목)~ · 나 3% · 다른 곳 1% · 계정 4%")` parses Who=`동생`, Account 4, Since `5(목)~`, first part
  (`이 PC`,3); plain line Who null; `Unknown("동생","Codex")` is not a bar line.
- Claude sibling week: history samples org-1/org-2, sibling in use from −1 h → line starts `동생 · 이번주 ` and ends
  `· 이 PC 5% · 다른 곳 20% · 계정 25%`, ResetLine null, user's own window Account 9 / ThisPc 6.
- Claude share: only the user's own account's numbers go to the drive share file.
- back on user's account → week is theirs again.
- another account with no record yet → `{name} 계정 사용 중 · 주간 사용량은 {app} 기록이 쌓이면 보임`.
- Claude Code signed in elsewhere → usage API not asked; line `Claude Code 로그인: {name} · 눌러서 다시 로그인`.
- Claude Code back → API asked at once, reset time shown again.
- Claude Code other account id but same org → mine; no sign-in → mine.
- Codex sibling / share / back: same three rules as Claude for Codex's week and reset.

### 7.2 `OpenAiFreeChecks.cs` (`--openai-free-tests`)
- Usage JSON (incentivized rows + one `default` tier row) → Small {125 tokens, 2 req}, Large {125,000, 5}; billed apart.
- models per group, most tokens first, snapshot date stripped: Large `[gpt-6-astra, gpt-6.1-sol]`, Small
  `[gpt-5.6-terra, gpt-5.4-mini]`.
- IsSmall: `gpt-5.6-terra`, `gpt-5-mini-2025-08-07` small; `gpt-6-luna` large, `gpt-5.6-luna` small; unknown `*mini*`/`*nano*` small.
- Billed {401,000 tokens, 1 req, [gpt-6-astra]}.
- SumCost of 1.81+3.03+0.62 → 5.46.
- title at 00:30 KST → `OpenAI 무료 토큰 · 00:30 조회 · 09:00 초기화`.
- rows → `(큰 묶음, 13만, 13만, 50.0%, 25만, "6 Astra · 6.1 Sol", "5")`, `(작은 묶음, 125, 250만, 99.9%, 250만, "5.6 Terra · 5.4 Mini", "2")`.
- billed row `(유료 청구, 40만, —, —, $5.46, 6 Astra, 1)`; cost null → `금액 —`; nothing billed → 2 rows.
- over the limit → left `0`, share `0%`.
- failed with no data → title contains `조회 실패 00:30`, all tokens `—`.
- empty results → zeros.
- Go parse: rolling 0 % ok, weekly 4 %, monthly 100 % not ok → 3 windows, [2] reached.
- Go table at 00:30 → title `OpenCode Go · 00:30 조회`; rows `(5시간,0%,2시간,100%,월의 20%,11-12 (목) 02:10,정상)`,
  `(주간,4%,31시간,96%,월의 50%,11-13 (금) 07:00,정상)`, `(월간,100%,9일,0%,월 한도,11-21 (토) 12:44,막힘)`.
- Go failed (`키가 맞지 않음`) → title `OpenCode Go · 키가 맞지 않음`, 3 rows of `—`.
- `{"type":"error",…}` → Parse null.
- `Until(39.2 min)` → `40분`; `Until(0)` → `곧`.
- Anthropic credits sample (one live grant 19046¢ + one expired) → `$190.46`; paid −20000¢ → `-$9.54`.
- `Text(null,…,"로그인 만료")` → `로그인 만료`; failed refresh with last value → `$190.46`.
- unknown credits JSON → null; ApiOrganization picks the uuid whose capabilities include `api`.
- `WithTables(turns, [], null)` keeps History (1); with a Go table History=0, GoTables=1.
- second account title `OpenCode Go 2 · 00:30 조회`.
- 1/2/3 Go accounts + week footer: TableRows 4/9/14, HistoryPanelRows 8/13/18; GoTop(1)=5, GoTop(2)=10; GoTitle(0) false.
- adaptive (1920×1128 work area, 144 DPI, 3 Go tables): maximized → Up, capsule shown, scale 100; small window at top
  → Down; top-half window → list alone at 100 %, capsule hidden; 600-px screen → alone, 60 ≤ scale < 100; every case
  inside the work area and under the opening pointer; 300-px screen → stays Collapsed.

### 7.3 `AutoCapsuleChecks.cs` (`--autosize-tests`, 53 checks; DPI 96/144/192 × scale)
- long values grow capsule; configured scale kept when there is room; narrow screen shrinks scale but keeps TwoFields.
- expanded window panel ≥ capsule width.
- lower-left count note sits under the token count and clears the 모델 line (running and not); a note without a count
  keeps the top row in place.
- ring stands on the capsule's right end flush right; at top right the ring takes the capsule's place and the capsule
  steps down; window shape includes the whole ring and its foot.
- ring note: one module with the ring, as tall as it, window unchanged; gone with the ring.
- CPU line: two thin lines above the meters, under ring height, inside the rectangle.
- meters: row spans capsule width; ring/note/capsule/window unchanged; bars ≤ 7:8, a margin apart; window is one
  rounded rectangle; +1 % fills a little more.
- CPU line icons: python/pythonw/python3.14 and runtimes go by icon, others by name; Python icon replaces its name; a
  file without icon keeps the name; launcher icon replaces its word (word kept without icon); Claude icon before a
  Claude session name only when another app ran the work.
- meters shown alone without a ring and over a waiting capsule; not on the open panel.
- CpuTop.Lines: heaviest group, session processes named by session or `이름 모름`, reused pid not a parent; mod report
  (build 9) names a fresh session, stale report ignored; orphan named by `CLAUDE_CODE_SESSION_ID` only; Codex work by
  `CODEX_THREAD_ID`; two lines busiest first; live environment read returns the id; live Windows reading.
- CPU %: from time totals in whole percents; first Sample does not block while the counter opens; live CPU and memory
  readings; GPU: fan fills (capped), temperature whole at foot.
- `FormatTokenCount`: 만 below 1억, `x.x억` from 1억; context in k/M.
- OpenCode and DSH drafts: TPS/모델/생성 from one turn; DSH ring against its compaction point.
- long model name: all three meters stay and the name clears them; at 192 DPI the name goes on two lines; short turn
  line: capsule widens left so CPU line and meters stay.
- list column widens for `9999만` and `12시간 59분`; a list that fits keeps its width.
- cache list: one row per session (or the none line) above the footer, `압축` `유지` `핑` inside the panel; each button
  acts on its own session, greyed does nothing, none pins the list; Codex keeps recent turns; Claude list opens with
  no sessions.
- another account's week: same rows, panel wide enough for the name; login line click asks sign-in, bar click does not.
- reset line gives time left + share elapsed; Codex reset with credits gets the time line too.
- no ring on the open panel or a waiting capsule; waiting with meters on: three bars + CPU line, no ring; off: nothing.
- only a note ending in a token count goes to the count column; one ending in `%` goes to the lower left.

---------------------------------------------------------------------------------------------------------------
## 8. Mac today vs missing

Already on the Mac (0.11.0-mac): menu-bar item (`gauge.with.dots.needle.33percent`), menu sections Codex / Claude /
OpenCode Go with limit lines (`UsageFormat.line`), current Codex task summary, `OpenCode Go 키 추가…`/`OpenCode Go 키
지우기` (keychain via `security`), `캡슐` ▸ per-app `… 창에 띄우기` toggles (UserDefaults `capsuleHidden.<bundle>`) and
`위치: 오른쪽 위|가운데 위|왼쪽 위 (신호등 옆)` (UserDefaults `capsulePlacement`, default top centre), `Codex 현재 작업
고정(됨)`, `지금 다시 읽기`, `로그인할 때 자동 실행` (SMAppService), version info, `끝내기`. Capsules: one-line pill per
app window (ChatGPT/Claude/OpenCode) with weekly/5h % (+ context % on Codex, + Go windows ≥70 %), coloured
green/orange/red at 70/90 %, click-through, ordered just above the target window. Flags `--render-capsules`,
`--print-usage`, `--keychain-check`, `--import-go-key [--via-app]`. Core: Codex IPC route + log monitor, Codex rate
limits via CLI, Claude usage via CLI token, OpenCode Go fetch. Tests: router, log monitor, usage parsing.
Note: the Mac capsule is closer to the Windows **dock pills** (limits) than to the Windows capsule (turn stats).

Missing on the Mac (this group):
1. Windows-style turn capsule: icon, running dot, 소모/시간/TPS row, 모델/생성 lines, cache note/bar, worker section,
   status texts, autosize/scale-down, hover-hide, details panel on click, edit mode with scale.
2. Ring module with model/limit note, `압축 좋음`/`압축됨`; CPU·RAM·GPU meters and two CPU top lines.
3. Ctrl list: gesture, pin, recent-turns table, Go tables as a table (now only menu lines), Claude cache-session rows
   with buttons, weekly bar/time line/reset/login footer, Anthropic `API: $…`, adaptive placement.
4. Settings model (`settings.json` keys below) and the whole `설정` submenu; per-app anchors (6 apps × 4 modes) and
   manual placement; theme light/dark/auto (Mac capsule is dark-only).
5. Accounts book + `계정 이름` menu + account-change notices.
6. Anthropic session and OpenAI admin keys in the keychain; credit monitor; OpenAI monitor (off).
7. Diagnostics log, bug-report zip, `--diagnostics`; update check / version line; first-run flow; uninstall-prep item.
8. Notifications (balloons) for update/account/device/cache warnings.
9. Self-checks of §7 as XCTest + render flags.
Owned by other groups but surfaced in this UI: weekly footers, cache watch/ping window, Claude Code mod,
telemetry item, drive share + device manager, Antigravity compactor, DSH/Paseo/Antigravity readers.

Cannot exist / must change on a Mac: PowerToys dock pills (`도크 한도 알약`, no dock; the Mac menu-bar item or
per-window pills already cover it → drop the setting or repurpose as "show limits in the menu bar" — Q1); NVML fan
GPU bar (§4.2); DPAPI files (keychain); registry Run + schtasks + `--watch-codex` watcher (SMAppService); Velopack and
Smart App Control fallback (§6.2); `explorer /select` (Finder reveal); Windows capture-tool names; PEB environment
reading (KERN_PROCARGS2); `MenuDisplayRefresh`; `Windows 시작 시 자동 실행` text (Mac text already exists).

### 8.1 Settings file for the Mac (`~/Library/Application Support/TokenOverlay/settings.json`, same JSON as Windows)
`SettingsVersion` 1 · `AnchorMode` (legacy = Claude's) · `ClaudeAnchorMode`/`CodexAnchorMode`/`OpenCodeAnchorMode`/
`DeepSeekAnchorMode`/`AntigravityAnchorMode`/`PaseoAnchorMode` (2 InsideBottomRight; missing → Claude's; unknown
value → 3) · `ContextRingEnabled` true · `CpuMeterEnabled` false · `CacheHitLineEnabled` true · `ProviderLineEnabled`
true · `CacheWarningEnabled` true · `AntigravityCompactEnabled` true · `DockPillsEnabled` true · `Theme` 0 ·
`VisibleFields` 639 (Total|Input|Output|CacheHit|CacheHitRate|CacheMiss|Context|ContextPercent) ·
`CollapsedPrimaryField` 1 · `CollapsedSecondaryField` 64 (must differ) · `ManualPlacementEnabled` false ·
`MainAttachment {ReferencePoint, OffsetXDip, OffsetYDip}` · `OverlayScalePercent` 100 (60–130) · `DriveShareEnabled`
true · `DriveShareFolder` null. Missing `SettingsVersion` → migrate (keep VisibleFields, ManualPlacement) and rewrite.
Mac-only additions (new keys, ignored by Windows): `CapsuleHidden.{bundleId}` and the current `capsulePlacement`
(migrate from UserDefaults once).

### 8.2 Open questions for the user
- Q1 Keep the current limits pill on each window in addition to the turn capsule, or replace it (Windows shows limits
  only in dock pills and the Ctrl list)?
- Q2 Ctrl list gesture: Control (as Windows) or Command/Option on the Mac?
- Q3 Third meter on Apple Silicon: GPU utilisation + temperature, or fan speed?
- Q4 `CPU·램·GPU 표시` CPU-line icon for Python/runtimes: drop (no icons on Mac CLI binaries) — confirm.
- Q5 Mac bundle ids/binaries for Antigravity, Gemini, DeepSeek Harness, Paseo (not installed/unknown here).
- Q6 First run: auto-enable login item silently (Windows does) or ask?
- Q7 Auto-update: Sparkle (needs signing decision) or "check and open download page"?
