# Porting spec: prompt cache, compaction, weekly split, device sharing

Source: ~/Projects/TokenOverlay working tree (Windows C#, v0.10.13, branch mac/menubar-capsules), read 2026-12-05.
Paths below are relative to `src/TokenOverlay/` unless they start with `src/claude-mod` or `macos/`.
Line numbers are working-tree lines.

Working-tree caveat (verified): `OverlayContext.cs` in the working tree no longer calls `CodexCompactHint.Apply` or
`CodexCacheLog.Append` and calls a `CodexDetails(snapshot)` that is defined nowhere (uncommitted refactor in progress,
probably another session). The committed wiring is `HEAD:src/TokenOverlay/OverlayContext.cs:486-504`; this spec
describes that behaviour.

---------------------------------------------------------------------------------------------------------------------

## 0. Feature list (this group)

| # | Feature | Windows files |
|---|---------|---------------|
| F1 | Claude cache countdown on the capsule (lower-left note + bar) and in the list footer | CacheStatus.cs, ClaudeDesktop.cs:220-269, 604-619 |
| F2 | Codex cache hit share on the capsule + `codex-cache.jsonl` record | CacheStatus.cs, TurnStatistics.cs:55-80, CodexCacheLog.cs |
| F3 | Cache-lapse tray notice ("캐시 만료 알림") | CacheWatch.cs:337-395, 550-568; OverlayContext.cs:589-603 |
| F4 | "Claude 캐시 세션" window (핑 / 유지 / 압축 per session) + same rows in the capsule's Ctrl list | CachePingForm.cs; OverlayContext.cs:666-735 |
| F5 | Partner Claude Code plugin `tokenoverlay-cache` (ping, keep, compaction before lapse, on-request and turn-end compaction) | src/claude-mod/**, ClaudeModSetup.cs |
| F6 | Turn-end compaction decided by the overlay (300k / 2 min quiet / background-work hold / "지금 /compact 하기 좋음") | CacheWatch.cs:82-327 |
| F7 | Compaction outcome tracking and one retry | CacheWatch.cs:40-62, 406-430 |
| F8 | Codex "압축 좋음" ring notice (Codex cannot be compacted by us) | CodexCompactHint.cs, TurnStatistics.cs:80-85, 342-350 |
| F9 | Antigravity auto /compact before Gemini cache cools | AntigravityCompactor.cs (+ "압축됨" in AntigravitySessions.cs:363-375) |
| F10 | Claude weekly split "이 PC / 내 다른 기기 / @사람 / 다른 곳 / 계정" | WeeklyUsage.cs |
| F11 | Codex weekly split (same line format) | CodexWeekly.cs |
| F12 | Device sharing via Google Drive folder (`TokenOverlay/devices/*.json`, `group.json`) | DriveShare.cs |
| F13 | "내 기기 관리" device manager window | DeviceManagerForm.cs |
| F14 | Device ID | DiagnosticLog.cs:26-58 (DeviceIdentity) |
| F15 | Codex launch watcher (start overlay when Codex opens) | CodexLaunchWatcher.cs |

---------------------------------------------------------------------------------------------------------------------

## 1. What the user sees (exact strings)

### F1 Claude cache on the capsule / list (CacheStatus.cs)
- Capsule lower-left note (`CapsuleNote`, :60-69):
  - alive: `캐시 {ceil(min)}분 남음` (e.g. `캐시 47분 남음`)
  - lapsed and compacted: `캐시 만료 · 압축됨`
  - lapsed, not compacted: `캐시 만료 {ctx}` (ctx via FormatContextCount, e.g. `캐시 만료 301K`)
- Bar behind the note (`CapsuleBar`, :72-75): fill = minutesLeft / TTL; green > 30 min, amber > 15 min, red ≤ 15 min;
  none once lapsed. Colours (WindowsTheme.cs:48-53): Fresh (46,158,99), Middle (201,134,26), Soon (217,68,59).
- Accent ("alert") colour on the note when ≤ 15 min left or lapsed (`CapsuleAlert`, :78-79).
- List footer line (`Line`, :38-55), joined with " · ", placed above the weekly lines (check ClaudeChecks:1318):
  - `캐시 유지 · {n}분 남음` (> 15 min) / `캐시 곧 만료 · {n}분 남음` (≤ 15)
  - `캐시 만료(추정) · 압축됨 · 다시 보내면 요약부터 새로 저장`
  - `캐시 만료(추정) · 다시 보내면 {ctx} 전체 재저장`
  - while alive but compacted: `압축됨 · 다음 요청 때 새로 저장`
  - always (if known): `세션 캐시 읽기 {pct}%`
  - example: `캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%`

### F2 Codex cache (CacheStatus.cs:26-31, 60-61)
- Capsule note: `캐시히트 99.1%` (one decimal; never 100% while any token missed: capped at 99.9).
- Footer: `마지막 요청 캐시히트 99.1%` + `세션 캐시 읽기 N%`. No countdown, no bar, no lapse ever (OpenAI said
  signed-in Codex keeps cache with no expiry, comment :6-7).

### F3 Tray notice (CacheWatch.cs:559-568)
- Title: `Claude 캐시 곧 만료 · 압축 안 한 세션`
- Body: up to 3 lines `{name ≤24ch} · {n}분 뒤 {ctx} 다시 저장`, then `그 밖에 {k}개` if more, then
  - with the plugin in any listed session: `눌러서 핑할 세션 고르기 · 그냥 두면 만료 5분 전 자동 압축`
  - else: `자리를 비울 거면 그 세션에서 /compact`
- Click on the balloon opens F4 (OverlayContext.cs:161). Shown 10 s, warning icon.

### F4 "Claude 캐시 세션" window (CachePingForm.cs)
- Title `Claude 캐시 세션`, 960x400, min 520x220, refresh every 3 s with a fresh scan.
- Hint text (4 lines, :49): `핑: 그 세션의 캐시를 한 번 읽어 1시간 더 살림 · 대화에는 안 남음` /
  `유지: 켜 두면 만료 10분 전마다 확장이 알아서 핑 (켠 뒤 8시간 동안)` / `그냥 두면: 만료 5분 전에 확장이 알아서 압축` /
  `압축: 두 번 누르면 그 세션을 바로 압축 (답하는 중이면 끝난 뒤)`
- Empty: `지금 캐시가 살아 있는 큰 세션 없음 (150K 이상, 압축 안 한 세션만 보임)`
- Row columns: name | left (`{m}분 남음 · {K}K` or `캐시 만료 · {K}K`, red when ≤ 10 min or lapsed) | state (grey) |
  spacer | button `압축` (→ `한 번 더` while armed 5 s) | toggle `유지` / `유지 중` | button `핑`. Close button `닫기`.
- State strings (CachePings, :177-298): `확장 없음`, `확장이 멈춰 있음`, `새 버전 · /reload-plugins 치면 적용`,
  `한 번 더 누르면 압축`, `핑 보내는 중…`, `확장이 답하지 않음`, `HH:mm 핑함` / `HH:mm 자동 핑함`
  (+ ` · 다음 HH:mm` while kept) (+ ` · 유지 ~HH:mm`), `HH:mm 핑 못 함 · {reason}` with reasons
  busy→`작업 중이었음`, cold→`캐시가 이미 식었음`, cache-missed→`캐시를 못 읽음`, nothing-to-fork→`대화가 없음`, else `응답 오류`;
  `HH:mm 자동 핑 예정 · 유지 ~HH:mm`, `HH:mm 자동 압축 예정` (lapse − 5 min), `답이 끝나면 압축`, `압축 요청함…`,
  `압축 중…`, `압축 확인 중…`, `압축 다시 시도 중…`, `압축 못 함`, `HH:mm 압축 실패`.
- Error dialogs: `유지 설정 파일을 쓰지 못했음: …`, `압축 요청 파일을 쓰지 못했음: …`, `핑 요청 파일을 쓰지 못했음: …`.
- Ctrl list under the capsule (Claude in front AND some bridge report fresh, OverlayContext.cs:669-700): same rows as
  `SessionRow` with buttons drawn `압축`/`유지`/`핑` (TokenStripForm.Drawing.cs:424); none → `핑할 세션 없음`.
  Without a fresh plugin report the Ctrl list keeps the recent turns.

### F5 Plugin switch (OverlayContext.Menu.cs:165-207)
- Menu `Claude Code 확장 (핑·자동 압축)` (checked when installed from this overlay's folder). Tooltips:
  NoClaudeCode `Claude 앱에 포함된 Claude Code를 찾지 못했음 · Claude 데스크톱 앱의 Code 탭을 한 번 연 뒤 다시`;
  OtherFolder `다른 폴더의 확장이 켜져 있음 · 누르면 이 오버레이에 든 확장으로 바꿈`;
  On `켜져 있음 · 오버레이가 업데이트되면 확장도 같이 바뀜 · 누르면 끔`;
  Off `핑 버튼과 만료 5분 전 자동 압축은 Claude Code 안의 확장이 함 · 누르면 켬`.
- Confirm dialog on enable: `Claude Code에 TokenOverlay 확장을 켤까?` + 2 bullets (ping; 150K+ auto compaction 5 min
  before lapse) + `확장은 Claude Code 안에서 내 계정 권한으로 돌고, Claude 설정(.claude\settings.json)에 등록됨. 새로 여는
  세션부터 적용되고, 이미 열린 세션은 다시 열거나 /reload-plugins 해야 함. 끄면 등록이 지워짐.`
- Result balloons: `Claude Code 확장 켜짐 · 새로 여는 세션부터 (열린 세션은 /reload-plugins)` / `Claude Code 확장 꺼짐` /
  `Claude Code 확장을 바꾸지 못했음: {last line}`; missing files: `확장 파일이 오버레이 폴더에 없음`.
- Plugin's own log lines (`$.ui.log`, register.ts): `tokenoverlay-cache: 압축 건너뜀 (…)`, `… 압축 못 함 (…)`,
  `… 중지된 세션이라 압축 못 함 (이 세션에 직접 입력하면 다시 됨)`, `… 방금 압축돼서 이 압축은 건너뜀`; veto skip reason
  `방금 압축됨 (토큰오버레이 요청 건너뜀)`.

### F8 Codex ring notice (CodexCompactHint.cs)
- Ring note's last line becomes `압축 좋음` in amber (RingNoteAlert), model short name kept above it.

### F9 Antigravity
- Menu `Antigravity 자동 압축` (checked, default on). Tooltip: `컨텍스트 300K 이상 대화가 답을 마치고 10분 조용하면 캐시가
  식기 전에 Antigravity의 /compact로 압축 (20분 넘게 쉰 대화는 안 함) · 창은 건드리지 않음 · 압축된 대화는 캡슐에 '압축됨'`.
- Capsule ring note last line `압축됨` in green (RingNoteDone) while the newest step is a checkpoint.

### F10/F11 Weekly split lines (WeeklySplit, WeeklyUsage.cs:24-131)
- Running week line: `이번주 {day}({요일})~ · {parts} · 다른 곳 {o}% · 계정 {a}%`, day from `Since` (e.g. `9(금)`).
  - no share: `이번주 9(금)~ · 나 5% · 다른 곳 3% · 계정 8%`
  - share, one other device: `이번주 …~ · PC1 0% · LAPTOP 6% · 다른 곳 3% · 계정 9%` (names = device-manager names;
    fallback names `나1`/`나2`; two+ unnamed others `내 다른 기기`)
  - share, ≤ 4 other devices: each device by name with its part; > 4: summed as one `내 다른 기기`
  - other people: ` · @친구1 3%` before `다른 곳`
  - names cleaned by `LineName`: `·`→`-`, leading `@` stripped, > 16 chars → 15 + `…`.
- Another account in use: `{who} · 이번주 …~ · 이 PC 5% · …` (WeeklySplit.Named) or
  `{who} 계정 사용 중 · 주간 사용량은 {Claude 앱|Codex} 기록이 쌓이면 보임`.
- Second line (reset): `초기화 10-17 (토) 20:00 · 4일 3시간 남음`, passed time rolled forward with ` (추정)`; Codex
  adds ` · 리셋 크레딧 2개`.
- Third line (Claude only): `11-05 02:12 이후 갱신 안 됨 · 눌러서 다시 로그인` / `… · 조회 실패`,
  `로그인 2일 5시간 후 만료 · 눌러서 다시 로그인` (last 3 days), `Claude Code 로그인: {name} · 눌러서 다시 로그인`.
- The list panel draws a bar under the week line by parsing it back (`ParseLine`, regex :74-75); stale line → grey bar.

### F12/F13 Sharing menu and device manager
- Menu `내 기기 공유 (구글 드라이브)` (default on), tooltip `내 다른 기기와 사용 시각·% 숫자만 주고받아 '이 PC / 내 다른 기기 /
  다른 곳'으로 나눔 (기기 이름은 내 기기 관리에서 바꿈)`; disabled status item below it with `DriveShareLink.Status`:
  `꺼짐 · 이 PC 사용만 '나'로 셈`, `구글 드라이브 찾는 중… (데스크톱 앱이 켜지면 자동 연결)`, `지정한 공유 폴더를 찾는 중…`,
  `연결됨 · 이 기기만 ({self}) · 다른 기기에도 설치하면 합쳐짐`, `연결됨 · 내 기기 {n}대 ({a}, {b})` + ` · 다른 사람 {names}`.
- Menu `내 기기 관리…`. New device balloon: title `새 기기 연결됨`, text
  `{name} · 내 기기로 묶였음. 다른 사람 기기면 설정 → 내 기기 관리에서 주인을 정하면 됨.`
- Window `내 기기 관리` (720x380): status (2 lines, + `\n공유 폴더: {BaseFolder} (자동)|(직접 지정)`), list with checkboxes
  columns `이름 | 주인 | 상태 | 마지막으로 보임 | 기기 ID`; state `이 기기` / `셈에서 뺌` / `` / `다른 사람` / `{x}에 합쳐짐`;
  last seen `방금` / `N분 전` / `N시간 전` / `N일 전` / `기록 없음`. Hint: `체크 = 셈에 넣음. 주인이 같은 기기끼리 '나', 주인이
  다른 기기는 그 사람으로 셈.\n합치기: 같은 컴퓨터가 Windows 재설치 등으로 두 번 보일 때 두 줄을 골라 누름.`
  Buttons: `이름 바꾸기`, `주인 정하기…`, `기본 주인 이름…` (only when someone else exists), `합치기`/`합치기 풀기`,
  `목록에서 지우기`, `공유 폴더 바꾸기…`, `자동(구글 드라이브)으로` (only with an override), `닫기`.
  Prompts: `이 기기를 부를 이름 (비우면 컴퓨터 이름):`, `이 기기를 쓰는 사람 (비우면 기본 주인):`,
  `주인을 따로 정하지 않은 기기의 주인 (다른 사람 화면에 이 이름으로 보임):`; confirms
  `'{fold}'을(를) '{keep}'에 합칠까요?\n같은 컴퓨터일 때만 합치면 됨.`, `{names}을(를) 목록에서 지울까요?\n그 기기의 공유
  파일도 지움. 아직 쓰는 기기면 다시 나타남.`; folder picker description `같이 볼 수 있는 폴더 (예: 두 구글 계정이 함께 쓰는
  공유 폴더, 또는 공유받은 TokenOverlay 폴더)`. Default owner placeholder `공유 폴더 주인`.

---------------------------------------------------------------------------------------------------------------------

## 2. Mechanics

### 2.1 Cache lifetime estimate (F1, F3)
- ClaudeTurnReader (ClaudeDesktop.cs:220-245): per assistant message with usage: `input = input_tokens +
  cache_creation_input_tokens + cache_read_input_tokens`; TTL = 60 if `usage.cache_creation.ephemeral_1h_input_tokens > 0`,
  else 5 if `ephemeral_5m_input_tokens > 0` (main agent of a subscription session writes 1 h; sub-agents 5 min).
  `LastRequest` = newest message timestamp; `LastContext` = last non-zero input; a `system`/`compact_boundary` line sets
  Compacted (ClaudeDesktop.cs:135-137); `model == "<synthetic>"` lines are ignored.
- `CacheWatch.Effective` (:399-404): if the plugin's bridge `lastAt` (a ping or request it saw) is newer than the log's
  last request, it replaces LastRequest (a ping leaves nothing in the log).
- RemainingMinutes = LastRequest + TTL − now (an estimate; server does not report it).

### 2.2 Lapse watch (F3) — CacheWatch.Check (:350-395)
- Timer: first scan 30 s, then every 1 min (:78). Also `ScanNow` from F4 (3 s) and Ctrl list (≥ 20 s apart).
- Candidates: every `~/.claude/projects/*/*.jsonl` written < 65 min ago or having a bridge report; real folders before
  symlinked/junction folders, each session id once.
- Listed (Session) when TTL = 60, not compacted, LastContext ≥ 150_000, and cache alive or a compaction attempt pending.
- Notice due when 0 < left ≤ 10 min (`Due`, :551-553); told once per (session, LastRequest). Off switch
  `CacheWarningEnabled` stops notices but the scan still runs while any plugin report is fresh (:340).

### 2.3 Bridge folder protocol (F4, F5, F6) — `%APPDATA%\TokenOverlay\cache-bridge`
Files per session (`<id>` = Claude session UUID; overlay refuses non-GUID ids):
- `<id>.json` — written by the plugin every 30 s (`keep()`, register.ts:83-96). Example:
  ```json
  {"v":1,"code":13,"sessionId":"…","aliveAt":1796000000000,"busy":false,"lastAt":1795999000000,"context":312000,
   "compacted":false,"handled":"<last ping id>","ping":{"request":"…","at":…,"ok":true,"read":300000,"write":1200,"auto":true},
   "compactedAt":…,"compactHandled":"turnend-…","compact":{"request":"…","at":…,"ok":true},
   "attempt":{"at":…,"by":"auto|asked|retry|turnend","done":…,"via":"api|command","ok":true,"reason":"skipped|failed|stopped"},
   "autoTried":…,"turnEndTried":…,"window":1000000,"threshold":967000,"keepUntil":…,"pid":12345}
  ```
  Fresh = file mtime / `aliveAt` < 2 min (PartnerFresh, :18). `window`/`threshold` = `$.session.usage({breakdown:'summary'})
  .context.breakdown.rawMaxTokens / autoCompactThreshold` (also feed the context ring, ClaudeDesktop.cs:607-609;
  `pid` feeds the CPU line, CpuTop.cs:399-418).
- `<id>.ping` — overlay writes a fresh request id (`Guid N`, 32 hex) on 핑 (`RequestPing`, :533).
- `<id>.compact` — overlay writes `<id>` on 압축 (second press within 5 s), `retry-<id>` for a retry,
  `turnend-<id>` for turn-end compaction (`Request`, :540-548).
- `<id>.keep` — `{"until": <ms>}` = now + 8 h while 유지 is on; deleted when off (`SetKeep`, :512-520).
- The plugin treats a request file older than 2 min at session start as already handled (`settleRequests`).
- Build gates (`code`): keep ≥ 3, 압축 ≥ 4, retry ≥ 5, builds 8–9 self-compact at 400k (left alone below), reload hint
  shown for code < 13 (`ReloadHintCode`); current `ModCode = 13` must equal `code` in register.ts (checked).

### 2.4 Plugin behaviour (src/claude-mod/tokenoverlay-cache/hooks/register.ts)
- Constants (:20-39): TICK 30 s, TTL 60 min, COMPACT_AT 55 min idle, KEEP_AT 50 min, KEEP_RETRY_AT 54 min,
  LARGE_CONTEXT 150_000, REQUEST_WAITS 2 min, STALE_AFTER 2 s.
- Hooks: `session.start` (restore own report, settle old requests, measure window, seed lastAt from transcript mtime,
  start 30 s tick, find pid), `turn.start`/`turn.complete` (busy flag, main loop only: `!e.agentId`), `turn.step`
  (lastAt, context = input+cache_read+cache_creation, compacted=false), `session.compact` (veto own queued compaction
  overtaken by another; record compactedAt, context = 0).
- Ping (:154-166): skipped if busy or idle ≥ 60 min (`cold`); `$.model.fork({prompt: PING_PROMPT})` where
  PING_PROMPT = `캐시 유지용 확인임. 도구를 쓰지 말고 ok 한 단어로만 답할 것.` — a tool-less fork over the transcript; ok when
  answered and cache_read > 0 and cache_write×10 < cache_read; ok resets lastAt (cache lives another hour).
- Keep (:273-281): while `.keep` until > now, not busy, not compacted: auto ping at 50 min idle, one retry at 54 min.
- Auto compaction (:283-292): not busy, not compacted, context ≥ 150k, idle 55–59.5 min, once per idle stretch
  (`autoTried`), instructions COMPACT_INSTRUCTIONS.
- On-request compaction (:255-272): when not busy and `.compact` holds a new id. `turnend-` id dropped if a request came
  > 2 s after the file's mtime or a compaction after it. Instructions: asked → ASKED_INSTRUCTIONS, turnend →
  TURN_END_INSTRUCTIONS, retry → same as the attempt it retries, taken the other way (`avoid`).
- `run()` (:179-210): first `$.session.compact({instructions})` ("api"; desktop-hosted headless sessions reject it), then
  `$.command.run({command:'compact', args})` ("command", as if typed). "session was stopped" → reason `stopped`.
- Instruction strings (verbatim): COMPACT `자리를 비운 동안 캐시가 식기 전에 하는 압축임. 목표, 진행 상황, 바꾼 파일, 정해진 것과
  남은 결정, 다음 할 일을 남길 것.`; ASKED `사용자가 오버레이의 압축 버튼으로 요청한 압축임. …`; TURN_END `턴이 끝난 안전 지점에서
  하는 압축임. …` (same tail).
- Windows-only bits: folder from `$.env.get('APPDATA')` + `\\TokenOverlay\\cache-bridge` (:303-304; empty folder →
  plugin does nothing); paths joined with `\\` everywhere; `findPid` runs `powershell.exe … Get-CimInstance Win32_Process`
  (:72-81); `seed()` uses `USERPROFILE`/`HOME` + `\\.claude\\projects`.

### 2.5 Plugin install (ClaudeModSetup.cs)
- Bundled next to the exe: `<exe dir>\claude-mod\` (csproj:36-37 copies `src/claude-mod/**` minus types and *.test.ts):
  `.claude-plugin/marketplace.json` (marketplace `tokenoverlay`, plugin source `./tokenoverlay-cache`),
  `tokenoverlay-cache/.claude-plugin/plugin.json` (name, version 0.1.0), `hooks/hooks.json` = `{ "modules": ["./register.ts"] }`.
- Enable = run the desktop app's bundled CLI: `claude plugin marketplace add <folder>` then
  `claude plugin install tokenoverlay-cache@tokenoverlay`; disable = `plugin uninstall …` then
  `plugin marketplace remove tokenoverlay` ("not found" tolerated). 60 s timeout per step; last output line reported.
- State is read from Claude settings only (`TelemetrySetup.ClaudeSettingsPath` = `~/.claude/settings.json`):
  On ⇔ `extraKnownMarketplaces.tokenoverlay.source.path` == bundled folder (case-insensitive full path) AND
  `enabledPlugins["tokenoverlay-cache@tokenoverlay"] == true`; another path → OtherFolder.
- Loads in place: an overlay update reaches new sessions; running ones need `/reload-plugins`.
- CLI lookup (`ClaudeTokenRenewal.FindCli`, WeeklyUsage.cs:538-547): newest `claude.exe` under
  `<Claude data root>\claude-code\<ver>\<build>\`.
- Uninstall paths: tray `프로그램 삭제 준비 …` and the uninstaller remove it only when state == On.
- CLI test hook: `TokenOverlay.exe --claude-mod on|off|status <result.json> [folder]`.

### 2.6 Turn-end compaction (F6) — CacheWatch.TurnEnds (:128-164), every 5 s
For each fresh `<id>.json` (GUID name):
1. `WithdrawStale` (:189-203): delete a pending `turnend-` request whose session made a request > 2 s after its mtime
   or was compacted after it (unless already taken up).
2. `TurnEndDue` (:171-179): bridge busy=false, compacted=false, has lastAt, code ≥ 4, fresh; no attempt since lastAt;
   not already asked for this lastAt; no other request pending (file absent or equal to `compactHandled`).
3. Size: `large` = context ≥ 300_000 (TurnEndAt); `pausable` = context ≥ 150_000; builds 8–9 only below 400k.
4. Log tail (last 1 MB of the session jsonl) via `TurnEndState` (:233-253):
   - Ended: going back, skip `isSidechain:true`; `system/local_command` → ended; `system/stop_hook_summary` → closed;
     non-meta `user` → not ended; first main `assistant` → ended iff `stop_reason == "end_turn"` and (closed or log quiet
     ≥ 10 s).
   - Paused (`pausable`): this turn's main assistant line matches regex `지금 /compact 하기 좋음\.?(?:\\n|")` (line end only)
     → wait 3 min (PauseWait) instead of 2.
   - Wait: log mtime quiet ≥ 2 min (large) / 3 min (paused); near threshold (context ≥ bridge.threshold − 30_000)
     → wait 0 and no background hold.
   - Background hold: regex starts `running in background with ID: <id>` | `Async agent launched successfully.…agentId: <id>`
     | `Monitor started (task <id>`; ends `<task-id>X</task-id>…<status>completed|failed|stopped|killed</status>`.
5. Due → write `turnend-<32hex>` to `<id>.compact`, remember lastAt, log reason.
History: 400k (X-3127) → 350k → 300k on 2026-11-10 (user). 2-min quiet rule 2026-11-10 ("보낸 말이 기다림"); pause 3 min
2026-11-15 ("3분 여유좀 줘").

### 2.7 Outcome + retry (F7) — `Outcome` (:407-415), `Retry` (:418-430)
- Attempt with `done == null`: Running (Retrying if by=retry) for < 10 min, then Failed.
- Answered ok: Checking for 3 min after `at`, then Failed (log never got `compact_boundary`).
- Ended by: log shows compacted, a newer request, or 12 h.
- Failed → once per attempt write `retry-<id>`, unless by=retry, reason skipped/stopped, code < 5, stale, busy.
  Retry counted pending 2 min.

### 2.8 Codex compaction (F8)
- We cannot start a compaction in the Codex app. Notice rule (CodexCompactHint.cs:14-16): context ≥ 300_000,
  live sub-agents = 0, last turn not running, state `완료`, EndedAt set, now − EndedAt ≥ 2 min.
- Live sub-agents (TurnStatistics.cs:342-350): `item_completed` with `item.type == "SubAgentActivity"`,
  `kind == "started"` adds `agent_thread_id`, `kind == "completed"` removes; forgotten after 1 h.
- Backstop is Codex's own config: `model_post_turn_compact_threshold_percent = 70` (~407k). On this Mac
  `~/.codex/config.toml` already has `model_auto_compact_token_limit = 550000` and
  `model_post_turn_compact_threshold_percent = 70` (read 2026-12-05). ~/.codex is read-only for us: never write it.

### 2.9 Codex cache record (F2) — CodexCacheLog.cs
- `<data>/codex-cache.jsonl`, one line per Codex request read, de-duplicated per session by time; rotated at 16 MB to
  `codex-cache.old.jsonl`. Line: `{"at":"2026-…Z","session":"…","model":"gpt-…","gapMin":12.5,"prevInput":…,"input":…,"cached":…,"hit":99.1}`.

### 2.10 Antigravity (F9) — AntigravityCompactor.cs
- Every 1 min (first 40 s): chats with status `CASCADE_RUN_STATUS_IDLE`, fully idle, newest step not checkpoint (type 23),
  last input answered, context ≥ 300k, quiet 10–20 min; once per newest step index.
- Sends POST `http://127.0.0.1:{httpPort}/exa.language_server_pb.LanguageServerService/SendUserCascadeMessage` with
  headers `Connect-Protocol-Version: 1`, `x-antigravity-csrf-token: {csrfToken}`; body
  `{"cascadeId":"<id>","items":[{"item":{"slashCommand":{"info":{"name":"compact","type":"SLASH_COMMAND_TYPE_SYSTEM","icon":"collapse_all"}}}}]}`.
  Port/token from newest `~/.gemini/antigravity/daemon/hub_*.json` (`httpPort`, `csrfToken`). 20 s timeout.

### 2.11 Weekly split, Claude (F10) — WeeklyUsageMonitor (WeeklyUsage.cs:638-1181)
- Inputs: app record `<Claude data root>/plan-usage-history.json` (`{"samples":[{"t":ms,"org":"…","u":{"sd":weekly%,"fh":5h%}}]}`,
  ~15-min), usage API readings (`GET https://api.anthropic.com/api/oauth/usage`, header `anthropic-beta: oauth-2025-04-20`;
  110 s while active (response or Claude window in front within 3 min), 20 min idle, 15 min backoff after refusal, at once on
  resume), session logs `~/.claude/projects/**/*.jsonl` (assistant lines with usage, keyed `message.id|requestId`),
  presence minutes (Claude window in front, any tab), share files.
- Token weight per response (:369): `input + 1.25·cache_creation + 0.1·cache_read + 5·output`.
- Attribution (`Windows`, :196-241): readings merged (a dip ≤ 2 points within 10 min is noise; a falling percent = new
  week); each rise between readings goes to the sides busy in [from − 2 min lag, to]: by weight when all busy sides have
  weight, else all to this PC if busy, else evenly; nobody busy → `다른 곳`. First reading's percent is nobody's.
- With share: side 0 = this PC + my other devices (their `minutes` count as busy, `weights` added); then people.
  Running week recomputed with each of my devices as its own side → `ThisPcOnly` + `DeviceParts` (rounded, evened on the
  biggest, ≤ 4 shown).
- Store `<data>/weekly-usage.json` (v3): `{"version":3,"weeks":[{"start":iso,"end":iso,"accountPercent","thisPcPercent","tokens"}],
  "presence":[[minFrom,minTo]],"apiSamples":[[ms,pct]],"usageApi":true,"renewNote":…,"weeklyReset":ms}`; saved ≤ every 5 min.
  Presence kept 9 days, responses 14 days; a week with no reading for 7 days shows nothing.
- Accounts (AccountBook): only the user's own account's readings/responses count and go to the share.

### 2.12 Weekly split, Codex (F11) — CodexWeekly.cs
- Readings from Codex logs (`payload.type == token_count`, `rate_limits.limit_id == "codex"`, window_minutes 10080,
  `used_percent`, `resets_at` s) + `codex app-server` `account/rateLimits/read` (55 s active / 10 min idle / 15 min backoff /
  1 min retry). Store `<data>/codex-weekly.json` `{"version":1,"api":true,"samples":[[ms,pct,resetMs]]}`.
- Weight per request (:156-163): `(input − cached) + cached/10 + 8·output` from `info.last_token_usage`.
- Rise credited when consecutive readings ≤ 15 min apart and someone's request lies in (from − 2 min, to]; my sides
  split by spend (evenly if unknown/NaN); drop ≥ 5 points that persists = new week; one low reading taken back = stale.

### 2.13 Drive share (F12) — DriveShare.cs
- Folder: `<Drive>\내 드라이브\TokenOverlay\` (or `My Drive`), else `<Drive>\.shortcut-targets-by-id\<id>\TokenOverlay`
  (someone else's shared folder), else a folder picked by hand (picking the TokenOverlay folder itself works).
  `DriveShareLink` retries every 60 s while missing.
- Layout: `TokenOverlay/group.json`, `TokenOverlay/devices/<deviceId>.claude.json`, `…/<deviceId>.codex.json`.
  Written whole via `.tmp` + rename. Only files written in the last 9 days are read. Numbers only.
- `<id>.claude.json`: `{"device":"pc-37c98b64","name":"MYTH5","minutes":[[29927713,29927713],…],"weights":[[minute,w],…],"readings":[[ms,pct],…]}`
  (minutes = Unix minutes as runs; rewritten only when its key changes).
- `<id>.codex.json`: `{"device":…,"name":…,"samples":[[ms,pct,resetMs],…],"tokens":[[ms,weight],…]}`.
- `group.json` (indented camelCase): `{"version":1,"devices":{"pc-…":{"name":null,"excluded":false,"mergedInto":null,"owner":null}},"defaultOwner":null}`.
  A new device file adds an entry and raises `DeviceAdded`. Mine ⇔ same owner as this device (merged device follows the
  one it merged into). Remove deletes that id's files (plain ids only) and unmerges dependents.
- Verified on this Mac: `~/Library/CloudStorage/GoogleDrive-<account>/내 드라이브/TokenOverlay/` exists with `group.json` and
  two Windows devices (`MYTH5`, `13500H`) writing both kinds; the Mac would be the third device.

### 2.14 Device ID (F14) — DeviceIdentity (DiagnosticLog.cs:29-58)
- `pc-` + first 8 hex of SHA-256(`"TokenOverlay|" + MachineGuid.trim().lower()`), MachineGuid from
  `HKLM\SOFTWARE\Microsoft\Cryptography`. Fallback random `pc-xxxxxxxx` stored in `<data>/device-id.txt`.
  Name shown = `Environment.MachineName`.

### 2.15 Codex launch watcher (F15)
- `TokenOverlay.exe --watch-codex` (logon task) loops every 2 s, starts the overlay when a new Codex main window appears
  and the overlay mutex `Local\TokenOverlay` is absent; respects a manual exit for the same window. Mutexes/events:
  `Local\TokenOverlayWatcher`, `Local\TokenOverlayWatcherStop`.

---------------------------------------------------------------------------------------------------------------------

## 3. Paths (Windows → macOS)

| What | Windows | macOS |
|---|---|---|
| Overlay data folder (`AppPaths.DataFolder`) | `%APPDATA%\TokenOverlay` | `~/Library/Application Support/TokenOverlay` (Mac app already uses it: UsageStore.swift:10, ImportSocket.swift:12) |
| Settings | `<data>\settings.json` | Mac app uses UserDefaults today; keep keys below |
| Bridge | `<data>\cache-bridge\` | `<data>/cache-bridge/` |
| Weekly stores | `<data>\weekly-usage.json`, `codex-weekly.json`, `codex-cache.jsonl`, `device-id.txt`, `renew\` | same names under `<data>/` |
| Claude projects | `%USERPROFILE%\.claude\projects` (or `CLAUDE_CONFIG_DIR`) | `~/.claude/projects` (or `CLAUDE_CONFIG_DIR`) |
| Claude settings (plugin state) | `%USERPROFILE%\.claude\settings.json` | `~/.claude/settings.json` (today has only marketplace `local-mods`; tokenoverlay not registered — verified) |
| Claude app record | `<Claude data root>\plan-usage-history.json` | `~/Library/Application Support/Claude/plan-usage-history.json` (exists) |
| Claude Code CLI | newest `…\claude-code\<ver>\<build>\claude.exe` | newest `~/Library/Application Support/Claude/claude-code/<ver>/<build>/claude.app/Contents/MacOS/claude` (exists: 2.1.335), else `/opt/homebrew/bin/claude` (→ Caskroom 2.1.332) |
| Bundled plugin | `<exe dir>\claude-mod\` | `TokenOverlay.app/Contents/Resources/claude-mod/` (see risk R7) |
| Codex logs | `%USERPROFILE%\.codex\sessions`, `archived_sessions` | `~/.codex/sessions`, `~/.codex/archived_sessions` (read-only) |
| Codex CLI | running ChatGPT/Codex process dir + `resources\codex.exe` | `/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex` (Mac already: CodexRateLimits.findCLI) |
| Google Drive root | drive letter or `%USERPROFILE%` + `내 드라이브`/`My Drive` | `~/Library/CloudStorage/GoogleDrive-*/내 드라이브` or `/My Drive` |
| Shared-with-me target | `<root>\.shortcut-targets-by-id\<id>\TokenOverlay` | `~/Library/CloudStorage/GoogleDrive-*/.shortcut-targets-by-id/<id>/TokenOverlay` (dir exists) |
| Antigravity home | `%USERPROFILE%\.gemini\antigravity` | `~/.gemini/antigravity` (exists, `daemon/hub_49155.json` present) |

---------------------------------------------------------------------------------------------------------------------

## 4. Settings / menu items and where saved

| Item | Default | Saved |
|---|---|---|
| `캐시 만료 알림` (F3) | on | settings.json `CacheWarningEnabled` (OverlaySettings.cs:141-142) |
| `Claude 캐시 세션…` (F4) | — | — |
| `Claude Code 확장 (핑·자동 압축)` (F5) | off | `~/.claude/settings.json` (`extraKnownMarketplaces.tokenoverlay`, `enabledPlugins`) + Claude's plugin store |
| `Antigravity 자동 압축` (F9) | on | settings.json `AntigravityCompactEnabled` |
| `내 기기 공유 (구글 드라이브)` (F12) | on | settings.json `DriveShareEnabled` |
| share folder override (F13) | null | settings.json `DriveShareFolder` |
| device names/owners/merge/exclude (F13) | — | Drive `TokenOverlay/group.json` (shared by all devices) |
| 유지 per session (F4) | off | `<data>/cache-bridge/<id>.keep` (8 h) |
| Claude usage API on/off | on | `weekly-usage.json` `usageApi` |
| `Codex 주간 한도 1분 갱신 (Codex 앱 사용)` | on | `codex-weekly.json` `api` |
| context ring (shows `압축 좋음`/`압축됨`) | on | settings.json `ContextRingEnabled` |

On the Mac: keep one switch per row in the menu-bar menu; plain booleans can live in UserDefaults, but the file-based
ones (bridge, group.json, Claude settings) must stay files because other processes read them.

---------------------------------------------------------------------------------------------------------------------

## 5. Windows-only dependencies → macOS equivalents

| Windows | Used for | macOS |
|---|---|---|
| `%APPDATA%` in register.ts (`$.env.get('APPDATA')`) | plugin finds the bridge | if `APPDATA` unset use `$.env.get('HOME') + '/Library/Application Support/TokenOverlay/cache-bridge'`; join with `/` (Node accepts `/` on Windows too). Without this the plugin silently does nothing on the Mac. |
| `powershell.exe Get-CimInstance Win32_Process` (findPid) | session pid for CPU line | `$.process.run(['/bin/sh','-c','echo $PPID'])` (parent of a shell-less run = session process); unverified on the mod engine |
| `\\` separators in register.ts (`seed`, file names) | paths | `/` |
| `claude.exe` lookup under desktop data root | plugin install, token renewal | `claude.app/Contents/MacOS/claude` under `~/Library/Application Support/Claude/claude-code/<ver>/<build>/`, else `/opt/homebrew/bin/claude` |
| Tray balloon + click | F3, new-device notice, plugin result | `UNUserNotificationCenter` (needs a bundled app + permission) with a click action opening F4; or a menu-bar badge if permission is denied |
| WinForms `CachePingForm`, `DeviceManagerForm`, `FolderBrowserDialog`, `Prompt` | windows | `NSWindow`/SwiftUI window, `NSOpenPanel` (canChooseDirectories), `NSAlert` with text field |
| `DriveInfo.GetDrives()` + profile | find Drive | enumerate `~/Library/CloudStorage/GoogleDrive-*`; prefer the one that already holds `내 드라이브/TokenOverlay` or `My Drive/TokenOverlay`, then a shortcut target; several accounts possible |
| Registry `MachineGuid` | device id | `IOPlatformUUID` (IOKit `IOPlatformExpertDevice`, or `ioreg -rd1 -c IOPlatformExpertDevice`); same hash `pc-`+sha256("TokenOverlay|"+uuid.lower())[..8]; fallback random in `<data>/device-id.txt` |
| `Environment.MachineName` | shown name | `scutil --get ComputerName` / `Host.current().localizedName` (here `igayowai의 Mac mini`, 18 chars → line shows `igayowai의 Mac …`; suggest the user renames it in the device manager) |
| Claude window in front (presence) | weekly split | `NSWorkspace.frontmostApplication.bundleIdentifier == com.anthropic.claudefordesktop` sampled each minute (Mac app already tracks front apps) |
| `Process.GetProcessesByName("ChatGPT")` | Codex CLI path | fixed bundle path (already ported) |
| Mutex / EventWaitHandle / logon task (CodexLaunchWatcher) | auto-start with Codex | not needed: the Mac app is a menu-bar app with `로그인할 때 자동 실행` (SMAppService); optional `NSWorkspace.didLaunchApplicationNotification` |
| Windows SQLite (Antigravity DB, Codex titles) | F9 reading | system `libsqlite3` (out of this group, needed before F9) |
| `HttpClient` to 127.0.0.1 | F9 send | `URLSession` (ATS allows localhost http for loopback; verify) |
| File share modes `ReadWrite|Delete` | reading files being written | plain reads; Drive on macOS is File Provider: reading a not-yet-downloaded file blocks while it downloads — read off the main thread |

---------------------------------------------------------------------------------------------------------------------

## 6. Self-tests that pin this behaviour (name → input → expected)

Cache (ClaudeChecks.cs):
- :658 `cache: session sums count each response once; lifetime from the 1-hour write…` → 1 h write ⇒ TtlMinutes 60, sums 201_020/100_000.
- :664 `cache: footer line counts down…` → 13 min after ⇒ `캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%`; near end `곧 만료`; lapsed `전체 재저장`.
- :668 `cache: capsule shows minutes left, alert near the end and once lapsed` → `캐시 47분 남음`.
- :672 `cache: capsule bar fills with the time left; green above 30 minutes, amber above 15, red after, none once lapsed` → fill 47/60 Fresh.
- :679 `cache watch: due 10 minutes before the lapse, not for a small, compacted or 5-minute cache, not once lapsed` → 200k at +51 min ⇒ 9 min.
- :710 `cache watch: across all session logs, only the large uncompacted one near its lapse, told once…` (title or folder name).
- :724 junctioned project folder listed once. :752 ping keeps an old log alive; reported-only compaction does not end the count; notice says a click pings.
- :761 `.ping` gets a fresh id, session ids only. :770 plugin "running" only while some report is fresh.
- :789/:792 plugin state On/Off/OtherFolder; steps `plugin marketplace add <f>`, `plugin install tokenoverlay-cache@tokenoverlay`; reverse to disable.
- :798/:802 build carries the plugin; `ModCode` equals register.ts `code`.
- :812/:819/:838 window rows: `확장 없음`; old build ⇒ `/reload-plugins` text; 유지 8 h, `HH:mm 자동 핑 예정`.
- :849/:887/:899 bridge fields `code`, `ping.auto`, `busy`, `compactHandled`, `attempt` parsed.
- :873 `압축` asks only on a second press within 5 s; then waiting / after the reply / running / failed.
- :906 attempt Running ≤ 10 min, Checking 3 min, then Failed; later request or log compaction ends it.
- :965 unconfirmed compaction retried once (not while answering, not after skipped/stopped), stays Failed past lapse.
- :978/:995 tried compaction rows; failed past lapse can be compacted, not pinged.
- :1018 turn end detection (end_turn + stop_hook_summary or 10 s quiet; local_command; never on prompt/tool_result).
- :1091 asks builds 4–7 and ≥ 10 once per turn; 310k yes / 290k no; build 8–9: 380k yes, 420k no; small/answering/pending no.
- :1096 asked after 2 min quiet, held for background work, at once near threshold.
- :1108 background work from its start until the end notification (3 start forms).
- :1141 `지금 /compact 하기 좋음` ⇒ ≥ 150k after 3 min quiet (at once near threshold), not when quoted or said a turn before.
- :1169 stale turn-end request withdrawn after a later request (> 2 s) or compaction; kept while waiting/taken/button.
- :1172/:1178 register.ts contains `staleTurnEnd`, `STALE_AFTER_MS = 2_000`, `overtaken(` veto (behaviour test in docs/mod-tests/overtaken.test.ts — not present in the tree).
- :1189/:1193/:1199 after compaction: lapsed ⇒ `캐시 만료 · 압축됨`; alive ⇒ minutes first; next request ⇒ normal countdown.
- :1220 ring window from fresh bridge report beats settings.json; stale report ignored.
- :1315/:1318/:1321 5-min write ⇒ TTL 5; Codex shows only hit share; cache line above weekly lines; capsule lower line layout.
Codex (TurnChecks.cs):
- :144 hit share, no countdown at any age. :148 `99.9%` cap. :153/:168 cache record: one line per request, skipped after restart.
- :258/:260/:262 sub-agent started = background, completed = not, forgotten after 1 h.
- :266-277 `notice: 300k, answered, 2 min quiet, nothing in the background`; no notice below 300k / before 2 min / with a sub-agent / running / stopped turn; ring last line in amber.
Antigravity (AntigravityChecks.cs):
- :239 tail reading; :247 due ≥ 300k, 10 ≤ quiet < 20 min, idle, answered, not just compacted; :254 request body shape.
Weekly Claude (ClaudeChecks.cs :316-620), key ones:
- :316 rise during this PC's activity is this PC's; idle rise is not; first reading nobody's. :321 2-min lag counts. :323 presence alone credits.
- :338 response tokens = input + cache write + cache read + output. :356 real files ⇒ last week + this week.
- :390 `weekly share: another device's busy minutes make a rise "my other device"` ⇒ line `… PC1 0% · LAPTOP 6% · 다른 곳 3% · 계정 9%`.
- :395 device-manager name shows in the line. :407 device with no weights keeps old behaviour. :412 weights 100:200 ⇒ 2%:4%.
- :423 three devices 100:200:300 ⇒ 1%:2%:3%; idle one left off. :426 > 4 devices summed. :445 mid-week joiner takes others' readings.
- :450/:460/:476 people sides; `@` mark; a device name cannot pass for a person.
- :497-:619 usage API parse, reset line `초기화 10-17 (토) 20:00 · 4일 23시간 남음`, `(추정)`, backoff, off switch, stale/login lines.
Weekly Codex + share (TurnChecks.cs :496-786):
- :496 rises right after this PC's requests are this PC's; across quiet stretch elsewhere. :500 line contains `· 나 3% · 다른 곳 11% · 계정 14%`.
- :526/:535/:547 laptop readings join; impossible values skipped; each device own part. :549 names one short line; only plain ids deleted.
- :557/:560/:563 drive link retry 1/min; off shares nothing; status names devices.
- :572/:581 people. :610/:620 drop = new week; stale low reading skipped. :630 split by spend, evenly when unknown.
- :634 weight 100 uncached + 900 cached/10 + 10×8 = 270. :657 shared spend splits a rise. :672 API every 10 min idle, persisted.
- :676 device ID stable per MachineGuid (case/space-insensitive), different per machine.
- :688 files named by device id; old name-based file removed. :706-:724 group join announced once; exclude; names/merges shared; remove deletes files.
- :750 owners: same owner = 나 both sides; merged follows owner; default owner named. :758 shortcut-target found; picking TokenOverlay folder works.
- :765/:770 picked folder used and saved. :772 `방금`/`N분 전`. :782 opening the manager changes nothing. :786 hidden window shown again.
Accounts (AccountChecks.cs :78-181): another account's week leads with its name; only the user's own account goes to the share.
Launch watcher (CodexLaunchWatcher.cs:108-115): opened ⇒ launch; overlay running ⇒ no duplicate; manual exit respected for the same window; reopened ⇒ launch.

Mac port: re-create these as XCTest cases on the Swift core (pure functions: CacheStatus, Due, Outcome, TurnEndState,
Paused, WorkUnderWay, WeeklyUsageMath.Windows, CodexWeeklyMath.Week, DeviceParts, WeeklySplit.Text/ParseLine,
DeviceIdentity hash, DriveShare group logic). Use the same inputs so both platforms give identical lines.

---------------------------------------------------------------------------------------------------------------------

## 7. Risks: actions on the user's behalf / token spend

- R1 Ping (plugin, `$.model.fork`): one Claude request over the whole session context, read from cache (e.g. 300k cache
  read ≈ 30k input-equivalent) + a one-word answer. Counts against the Claude plan's limits. When: each press of 핑; with
  유지 on, automatically at 50 min idle and once more at 54 min if it failed, per idle hour, for up to 8 h ⇒ ≤ ~16 forks
  per kept session.
- R2 Auto compaction before lapse (plugin, autonomous, no overlay needed once installed): any session ≥ 150k idle 55 min,
  once per idle stretch. Generates a summary (reads context from cache, writes summary). Changes the conversation.
- R3 Turn-end compaction (overlay asks via `<id>.compact`): every Claude session with the plugin, ≥ 300k after each answered
  turn + 2 min quiet (or ≥ 150k when the answer says `지금 /compact 하기 좋음`, after 3 min; at once within 30k of threshold).
  Once per turn. Can delay a message sent meanwhile (it queues behind a running /compact).
- R4 Retry: one extra compaction attempt per failed attempt (the other way: API vs typed `/compact`).
- R5 Antigravity: POSTs Antigravity's own `/compact` to its local server for chats ≥ 300k quiet 10–20 min, once per quiet
  spell; spends Gemini quota. Uses the app's CSRF token from its hub file (never logged).
- R6 Plugin install runs `claude plugin marketplace add/install` (changes `~/.claude/settings.json` and Claude's plugin
  store). Only on explicit menu click with confirm dialog. The Mac's settings.json also feeds the CLI and the desktop
  app's Code tab: one install affects both.
- R7 Bundled path: "loads in place" means Claude reads the plugin from the app bundle; a Mac app run from Downloads is
  App-Translocated (random read-only path) and moving the app breaks the registration. Prefer copying to
  `<data>/claude-mod/` on each launch/update and registering that folder (keeps updates flowing). Design decision, open.
- R8 Cross-platform plugin change: register.ts is shared with Windows; making it Mac-aware means a new `code` (14) and
  bumping `CacheWatch.ModCode` (and maybe `ReloadHintCode`) in the Windows C# too, else Windows check :802 fails and
  Windows sessions are told to reload. Needs user approval (touches Windows sources).
- R9 Drive share writes numbers + device name to a Google Drive folder others may share; `group.json` is rewritten by every
  device (Mac must round-trip all fields: `version`, `devices{name,excluded,mergedInto,owner}`, `defaultOwner`). A Mac
  join announces itself on the Windows PCs (`새 기기 연결됨`).
- R10 Related, outside this group but spends tokens: `ClaudeTokenRenewal` (WeeklyUsage.cs:493-517) runs `claude auth status`
  then, if the token is still not renewed, one tiny Haiku request (`-p "Reply with OK." --model haiku …`, ~5k tokens) when
  the OAuth token is within 10 min of expiry, at most every 30 min. The Mac port says it never refreshes (ClaudeUsage.swift).
- R11 Usage API cadence mismatch: Windows asks Claude's usage API every 110 s while active / 20 min idle because 1-minute
  polling "drew refusals with two devices on one account" (WeeklyUsage.cs:646-651); Mac UsageStore asks every 60 s.
  With the Mac as a third device this risks HTTP refusals.
- No requests at all: cache countdown, notices, Codex `압축 좋음`, weekly split math, device manager, `codex app-server`
  rate-limit read (no model call).

---------------------------------------------------------------------------------------------------------------------

## 8. Mac app today vs missing

Already in `macos/Sources` (read 2026-12-05):
- Weekly/5h percent for Codex (app-server + log fallback), Claude (OAuth usage API via keychain item
  `Claude Code-credentials`), OpenCode Go; capsules following ChatGPT/Claude/OpenCode windows; Codex token log monitor
  (has `cached_input_tokens`, context); data folder `~/Library/Application Support/TokenOverlay`; login item.
- Nothing of this group: no grep hit for cache countdown, compaction, bridge, share, device.

Missing (all of F1–F14):
1. Claude session log reader with cache facts (TTL from `ephemeral_1h/5m`, last request, last context, compact_boundary)
   for the Claude Code sessions (desktop Code tab + CLI share `~/.claude/projects`).
2. Capsule lower-left cache note + bar + alert colour; footer lines (menu or panel).
3. CacheWatch scan + lapse notification + per-session bridge I/O (ping/keep/compact requests, report parsing,
   outcome/retry, turn-end scan every 5 s with log-tail rules).
4. "Claude 캐시 세션" window and the session rows (핑/유지/압축 with double-press arm).
5. Plugin: Mac-aware register.ts (bridge path, `/`, pid), bundling, install/uninstall via `claude plugin …`, state read
   from `~/.claude/settings.json`, reload hint by `code`.
6. Codex: hit-share note `캐시히트 x.x%`, `codex-cache.jsonl`, sub-agent tracking, `압축 좋음` ring line (needs a ring/note
   slot on the Mac capsule, which today shows only `컨텍스트 N%`).
7. Antigravity compactor (needs Antigravity reading first: SQLite conversations + hub file) and `압축됨`.
8. Weekly split for Claude and Codex: log scanning with weights, presence minutes, readings store, attribution math,
   split line + reset/stale lines, bar parsing.
9. Drive share (detect, read/write files, group.json), device ID from IOPlatformUUID, new-device notice,
   `내 기기 관리` window, share switch + status line, folder override.
10. Codex launch watcher: not needed on Mac (login item already).

Could not determine:
- Whether Claude desktop app Code-tab sessions on macOS load user plugins from `~/.claude/settings.json` and whether
  `$.session.compact` / `$.command.run('compact')` / `$.model.fork` behave there as on Windows (needs a live trial).
- Whether the mod engine exposes the platform or `HOME` reliably via `$.env.get` on macOS, and whether `$.process.run`
  of `/bin/sh` is permitted.
- Whether Google Drive File Provider preserves mtimes closely enough for the 9-day freshness rule and whether
  temp+rename is atomic there (likely, untested).
- docs/mod-tests/overtaken.test.ts referenced by ClaudeChecks:1176 is not in the tree.
