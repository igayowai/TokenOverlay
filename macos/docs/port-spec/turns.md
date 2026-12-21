# Porting spec: turn statistics, model-rate telemetry, context ring, prompt cache (Codex + Claude)

Source: `~/Projects/TokenOverlay/src/TokenOverlay/*.cs` working tree (v0.10.13 + uncommitted WIP). Paths below are
relative to that folder. Mac port: `~/Projects/TokenOverlay/macos/Sources/**`.

WIP caveat: working-tree `OverlayContext.cs:491` calls `CodexDetails(snapshot)` and `StartPaseo/PollPaseo`, but no file
defines them (Paseo files are not in the tree). The Codex assembly logic is therefore taken from `HEAD:OverlayContext.cs:486-505`
(quoted in section 3.6). Port that, not the WIP call.

---------------------------------------------------------------------------------------------------------------------
## 1. What the user sees

### 1.1 Capsule (collapsed) — `TurnPresentation.Create` (TurnStatistics.cs:550-616), drawn by TokenStripForm.Drawing.cs:178-345

Layout, one capsule per host window (Codex = ChatGPT app, Claude = Claude desktop "Code" tab):

```
 [app icon] [● running dot] 소모 472만   4분 11초   ⚡ 22.06 TPS      <- main row
 [cache note / bar, lower-left]           모델 71.50 TPS             <- SubLine
                                          생성 100.67 TPS            <- SubLine2 (lowest line; cache note sits on it)
 ring module above capsule's right end:  "Opus 5.5\n600K" + ring "88%"
```

Main row (always the *displayed* turn = last completed turn, see 3.1/3.3):
- Primary: label `"소모"`, or `"직전"` while a new turn is running (`t.Running`); value `FormatTokenCount(t.Total)` else `"—"`.
- Middle (`CompactMiddle`): `FormatDuration(t.Seconds)` else `"—"`.
- Secondary: value `t.TokensPerSecond.ToString("0.00")` else `"—"`; label after value (`LabelAfterValue=true`):
  `"TPS"` / Fast `"⚡ TPS"` / Ultrafast `"⚡⚡ TPS"` / mixed `"⚡* TPS"` (FastMode on/ultra/mixed). Drawn as prefix `⚡…` left
  of the number, unit `TPS` right of it (`AutoCapsule.SplitLabel`, checks: `("⚡⚡","TPS")`, `("⚡*","TPS")`).
- Running dot: filled circle in palette Accent before the numbers while `Running` (a turn runs; numbers are the previous turn).
- Value color: palette Value; label color palette Label.

Sub lines (only when `status` is null, i.e. a turn with `Seconds` exists):
- `SubLine`  = `$"모델 {ModelTokensPerSecond:0.00} TPS"` else `"모델 —"`.
- `SubLine2` = `$"생성 {PureTokensPerSecond:0.00} TPS"` else `"생성 —"`; only for App ∈ {Claude, Codex, OpenCode, DeepSeekHarness,
  Antigravity, Paseo}, null for None. Rate lines cannot be switched off (ChooseLines keeps them).
- Each sub line is drawn right-aligned: label (Label color) + bold value + unit; `"생성 —"` keeps the dash in the number
  column and leaves the unit slot empty so it lines up (Drawing.cs:212).

Status-only capsule (no numbers): `StatusText` centred in Label color, with app icon:
- `t is null` → `"현재 채팅 · 집계 대기"`; `t.Seconds` null → `"작업 중 · 완료 후 표시"` (TurnStatistics.cs:588).
- OverlayContext waiting states: `"현재 채팅 확인 중…"` (startup), `$"채팅 {ShortThreadId} 집계 대기…"` (session switched,
  `ShortThreadId` = first 4 + `…` + last 6 when >12 chars, else whole), `"현재 채팅 확인 대기"` (route not connected).

Lower-left cache note (`SubLineLeft`, from `CacheStatus.CapsuleNote`, CacheStatus.cs:60-69):
- Codex (HitOnly): `"캐시히트 {HitPercent}"` e.g. `"캐시히트 99.1%"` — drawn as label + bold value, no bar, never alert.
- Claude: alive → `"캐시 {ceil(left)}분 남음"` inside a bar; lapsed & compacted → `"캐시 만료 · 압축됨"`; lapsed with
  LastContext>0 → `"캐시 만료 {FormatContextCount(LastContext)}"` (e.g. `"캐시 만료 101.0k"`; the count is right-aligned
  under the token count in the value font); else none.
- Alert (`SubLineLeftAlert`, Accent color) when minutes left ≤ 15 (incl. lapsed). Bar (`CacheBar`) only while alive:
  Fill = left/ttl clamped 0..1; Level Fresh (>30 min) green `#2E9E63` (46,158,99), Middle (>15) amber `#C9861A` (201,134,26),
  Soon red `#D9443B` (217,68,59). Bar: rounded track (ProgressTrack) + filled part in level color, text white over fill,
  Value color over the empty part.

Context ring (`ContextFill`, `RingNote`) — module drawn on top of the capsule's right end:
- Ring: track ProgressTrack; arc clockwise from 12 o'clock, sweep = 360·clamp(fill,0,1), stroke = max(2, box/9);
  color by `ContextUsage.Level(fill)`: <0.5 green, <0.8 amber, ≥0.8 red (same 3 colors); text inside `$"{round(fill*100)}%"`.
- Ring note lines (centred, label font): line 1 model short name (Label color), last line limit (Value color) e.g.
  `"Opus 5.5\n600K"`, `"6 Astra\n272K"`, `"1M"` (no model). Codex: last line replaced by `"압축 좋음"` drawn amber
  (`RingNoteAlert`). (`RingNoteDone` = green "압축됨" is Antigravity only.)
- Hidden entirely when setting "컨텍스트 원 표시" is off.

### 1.2 Details panel (click capsule) — `ExpandedRows` of TurnPresentation.Create (TurnStatistics.cs:560-587)
Rows `label: value` in order (Count = `N0` invariant, e.g. `1,234`; `—` when null):
1. `채팅` = ThreadTitle ?? `"현재 채팅 확인 중"`
2. `상태` = `"집계 대기"` | (Running && Seconds) `"진행 중 · 직전 완료 턴"` | t.State (`완료`/`중단`/`기록 불완전`/`집계 대기`/`로그 읽기 대기`)
3. `Fast 설정` = on `"⚡ ON"`, ultra `"⚡⚡ Ultrafast"`, off `"OFF"`, mixed `"⚡* 혼합 · 턴 도중 변경"`, else `"확인 불가"`
4. `전체 소모 토큰` Count(Total) 5. `입력 토큰` Count(Input) 6. `입력 중 캐시` Count(Cached) 7. `출력 토큰` Count(Output)
8. `소요 시간` FormatDuration
9. (no label) `$"{Count(Output)} ÷ {FormatDuration(Seconds)} = {rate:0.00} TPS"` else t.Problem ?? `"완료 기록을 기다리는 중"`
10. (no label) `"도구·대기 포함 · 본 에이전트 · 로그 기준"`
11. `모델 (도구 제외)` `$"{rate:0.00} TPS"` / `—`
12. (no label) `$"{Count(RatedOutput)} ÷ 요청 {ModelRequests}건 {FormatDuration(ModelSeconds)} · 도구 대기 제외 · 첫 응답 대기 포함"`
    else ModelNote ?? `"계측 수집 대기"`
13. (apps above) `생성 (대기 제외)` `$"{rate:0.00} TPS"` / `—`
14. (no label) `$"{Count(RatedOutput)} ÷ {FormatDuration(PureSeconds)} · 요청마다 첫 응답 대기 제외"` else PureNote ?? `"계측 수집 대기"`
15. only when ModelPartial set and model rate shown: e.g. `"요청 4건 중 3건 기준 · 나머지는 계측 누락"`.
Problem strings that can appear in row 9: `"종료 기록 없음"`, `"손상된 기록 포함"`, `"턴 경계를 넘긴 지연 기록"`,
`"누적 카운터 변경 · 집계 불완전"`, `"유효한 소요 시간 없음"`, `"파일 접근 대기"`.
Model notes: `"계측 수집 대기"`, `"계측 일부 누락 ({found}/{total})"`, `"계측 일부 누락 (요청 {n} · 응답 {m})"`,
`"첫 토큰 대기 계측 없음 ({missing}/{found})"`, `"첫 토큰 대기 계측 없음"`.

### 1.3 Recent-turn list (Ctrl held + pointer over capsule; click pins 60 s, title gets `" · 고정됨"`)
- Title `"최근 턴"`; header `["", "소모", "시간", "전체", "모델", "캐시", "모델명"]` (OverlayPresentation.cs:62).
- Up to `TurnHistory.Size = 5` completed turns newest first; row (`HistoryRows`, TurnStatistics.cs:537-547):
  When `"{i+1}턴 전"`; 소모 FormatTokenCount(Total)|`—`; 시간 FormatDuration|`—`; 전체 = Fast mark (`"⚡ "`,`"⚡⚡ "`,`"⚡* "`) +
  TPS `0.00` (drawn Accent); 모델 = ModelTokensPerSecond `0.00`|`—`; 캐시 = (`"↻ "` if Restored) + `CacheStatus.Percent(Cached,Input)`
  (`"{100·c/i:0}%"`)|`—`; 모델명 = `ModelNames.Short(Model)`|`—`. Column parts `[11,14,21,18,14,15]` of 95 + name column.
- Footer lines under the table: `CacheStatus.Line(...)` then the weekly line(s) (`JoinLines`, newline-joined).
  Claude/Codex footer examples: `"캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%"`, `"캐시 곧 만료 · 8분 남음 · …"`,
  `"캐시 만료(추정) · 다시 보내면 101.0k 전체 재저장 · …"`, `"캐시 만료(추정) · 압축됨 · 다시 보내면 요약부터 새로 저장 · …"`,
  `"… · 압축됨 · 다음 요청 때 새로 저장 · …"`, Codex `"마지막 요청 캐시히트 99.1% · 세션 캐시 읽기 50%"`.
- IMPORTANT current Windows behaviour (OverlayContext.cs:650): when any OpenCode Go key exists the list's turn rows are
  replaced by the Go tables (`History = []`); turns show only on a PC without Go keys. For Claude with the mod running, a
  "Claude 캐시 세션" list is appended (other group).

### 1.4 Formatting helpers (OverlayPresentation.cs:162-206)
- `FormatTokenCount`: <10,000 → `N0` ("4,800"); else man = round(v/1e4, half away from zero); man<10,000 → `"{man}만"`;
  else `round(v/1e8,1)` → `"{0.0}억"`. Step chosen on the rounded value (99,995,000 → "1.0억").
- `FormatContextCount`: ≥1e6 `"{v/1e6:0.00}M"`; ≥1e3 `"{v/1e3:0.0}k"`; else `N0`.
- `FormatDuration`: total = round(max(0,s)) half-away; h>0 `"{h}시간 {m}분"`; m>0 `"{m}분 {s}초"`; else `"{s}초"`.
- `ModelNames.Short` (TurnStatistics.cs:507): strip trailing `+` (re-append), cut at `[`, drop prefix `claude-`/`gpt-`,
  split on `-`, drop 8-digit date parts, join digit-digit with `.` else space, capitalise first letter of words.
- `ContextUsage.Note(model, limit)`: limit≤0 → null; `(Short(model)+"\n")? + Limit`; Limit: k=round(limit/1000);
  k≥1000 → `"{k/1000:0.#}M"` else `"{k:0}K"`.
- `CacheStatus.HitPercent(c,i)`: i>0 → `min(c<i ? 99.9 : 100, round(100c/i, 1, away))` as `"0.0%"`.
- All number formatting uses invariant culture (`.` decimal, `,` grouping).

---------------------------------------------------------------------------------------------------------------------
## 2. Data sources

| What | Windows | macOS (checked on this Mac 2026-12-05) |
|---|---|---|
| Codex session logs | `%CODEX_HOME%` or `%USERPROFILE%\.codex\sessions\**\rollout-<ts>-<threadId>[ _<otherId>].jsonl` | `~/.codex/sessions/YYYY/MM/DD/*.jsonl` (exists; originators seen: `Codex Desktop`/source `vscode` 17 files, `codex_cli_rs`, `codex_exec`, object sources = sub-agents) |
| Codex titles | `~/.codex/session_index.jsonl` (`{"id","thread_name"}`, stale since 2026-10-15) + highest `state_<n>.sqlite` table `threads` | `~/.codex/session_index.jsonl`, `~/.codex/state_5.sqlite` (has `id,title,name,archived,rollout_path,model,…`) |
| Claude session logs | `%CLAUDE_CONFIG_DIR%` or `~\.claude\projects\<dir>\<cliSessionId>.jsonl` | `~/.claude/projects/<dir>/<id>.jsonl` (exists) |
| Claude desktop title↔id | `local_*.json` under `%LOCALAPPDATA%\Claude-Data\<family>\claude-code-sessions\**`, `%LOCALAPPDATA%\Packages\Claude_*\LocalCache\Roaming\Claude\…`, `%APPDATA%\Claude\…` | `~/Library/Application Support/Claude/claude-code-sessions/<uuid>/<uuid>/local_*.json` (exists; keys incl. `cliSessionId`,`title`,`isArchived`,`model`,`cwd`) |
| Claude auto-compact window | `~/.claude/settings.json` → `modelSettings.<model>.autoCompactWindow` (number) | same file (has `modelSettings`, no `env` → telemetry not connected on this Mac) |
| Claude mod bridge (window, ping) | `%APPDATA%\TokenOverlay\cache-bridge\<sessionId>.json` (`aliveAt` ms, `window`, `lastAt`, …; fresh < 2 min) | mod (`claude-mod/.../register.ts:303`) uses `$APPDATA` only → writes nothing on Mac; needs a Mac path (e.g. `~/Library/Application Support/TokenOverlay/cache-bridge`) in both mod and app |
| Model-rate cache | `%APPDATA%\TokenOverlay\model-rate-cache.json` | `~/Library/Application Support/TokenOverlay/model-rate-cache.json` |
| Codex request record | `%APPDATA%\TokenOverlay\codex-cache.jsonl` (rotates to `.old.jsonl` at 16 MB) | same folder under Application Support |
| OTLP receiver | `http://127.0.0.1:43189` POST `/v1/traces`, `/v1/logs`, JSON only | same port/paths |

### 2.1 Codex rollout JSONL lines used (one JSON object per line, `\n`)
```json
{"timestamp":"2026-10-05T00:00:00.123Z","type":"session_meta","payload":{"id":"<thread>","originator":"Codex Desktop","source":"vscode","cli_version":"…"}}
{"timestamp":"…","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.2-sol",…}}
{"timestamp":"…","type":"event_msg","payload":{"type":"thread_settings_applied","thread_id":"<thread>","thread_settings":{"service_tier":"priority|fast|ultrafast|default"}}}
{"timestamp":"…","type":"event_msg","payload":{"type":"task_started"|"turn_started","turn_id":"t1","started_at":<unix s>}}
{"timestamp":"…","type":"event_msg","payload":{"type":"token_count","turn_id":"t1"?,"info":{"total_token_usage":{"input_tokens":..,"cached_input_tokens":..,"output_tokens":..,"reasoning_output_tokens":..,"total_tokens":..},"last_token_usage":{…same…},"model_context_window":272000},"rate_limits":{…}}}
{"timestamp":"…","type":"event_msg","payload":{"type":"task_complete"|"turn_completed"|"turn_aborted","turn_id":"t1","duration_ms":44034,"completed_at":<unix s>}}
{"timestamp":"…","type":"event_msg","payload":{"type":"item_completed","item":{"type":"SubAgentActivity","agent_thread_id":"…","kind":"started|interacted|completed"}}}
{"timestamp":"…","type":"response_item","payload":{"type":"reasoning|function_call|custom_tool_call|local_shell_call|web_search_call|message","role":"assistant",…}}
```
Codex counts cached input inside `input_tokens`. `info` may be `null` (turn start).

### 2.2 Claude Code session JSONL lines used
```json
{"type":"user","uuid":"u1","promptId":"p1","timestamp":"…","isSidechain":false,"isMeta":false,"cwd":"/…","message":{"role":"user","content":"hi" | [{"type":"text","text":"…"},{"type":"tool_result",…}]}}
{"type":"assistant","uuid":"u2","requestId":"req_…","timestamp":"…","isSidechain":false,"message":{"id":"msg_…","model":"claude-opus-5-5","stop_reason":"end_turn|tool_use|pause_turn|stop_sequence|null","usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000,"output_tokens":50,"speed":"fast|standard","cache_creation":{"ephemeral_1h_input_tokens":..,"ephemeral_5m_input_tokens":..}},"content":[{"type":"tool_use","input":{"command":"…"}}]}}
{"type":"system","subtype":"turn_duration","durationMs":…,"timestamp":"…"}
{"type":"system","subtype":"compact_boundary","timestamp":"…","compactMetadata":{"trigger":"manual","preTokens":300000,"postTokens":10000}}
```
Also: `isCompactSummary:true` user record; `origin:{"kind":"peer"}` on a meta user record; model `"<synthetic>"` stand-in reply.

### 2.3 OTLP telemetry (ModelRateTelemetry.cs)
Receiver (`TelemetryReceiver`, :486-586): HttpListener prefix `http://127.0.0.1:43189/`; never falls back to another port
(error text `"계측 수신 포트를 열 수 없음: …"`). Accept only `POST /v1/traces|/v1/logs` (else 404); Content-Type main part must be
`application/json` (else 415 — blocks browser text/plain CSRF); body ≤ 32 MiB (413); `Content-Encoding: gzip` decompressed;
bad JSON 400; reply `{}` `application/json`. Nothing written to disk by the receiver.

Spans/logs read (allow-list, nothing else kept):
- Claude span `name=="claude_code.llm_request"`: attrs `request_id`, `duration_ms`, `ttft_ms` → `RememberClaude(overwrite:true)`.
  Other `claude_code.*` spans ignored.
- Claude log record attr `event.name` ∈ {`api_request`,`claude_code.api_request`}: `request_id`, `duration_ms`, `ttft_ms`
  → `RememberClaude(overwrite:false)` (span duration wins; whichever carries ttft keeps it).
- Codex spans (any other name): `spanId`, `parentSpanId`, `startTimeUnixNano`, `endTimeUnixNano` (string or number), attr
  `turn_id` or `turn.id`. Request = name ends with `.stream_request` (e.g. `responses_websocket.stream_request`);
  `run_sampling_request`/`try_run_sampling_request`/`run_turn` include tool waits and only carry `turn_id`.
- Codex log `event.name=="codex.sse_event"` && `event.kind=="response.completed"`: `ttft_ms`, `output_token_count`,
  time = `timeUnixNano` if >0 else `observedTimeUnixNano` → CodexWait.
Attribute values: OTLP `{"key":k,"value":{"stringValue"|"intValue"|"doubleValue"|"boolValue":…}}`; first property used.

How the apps are pointed at it (`TelemetrySetup`, :592-812):
- Claude: `$CLAUDE_CONFIG_DIR/settings.json` or `~/.claude/settings.json`, object `env` gets exactly these 12 keys:
  `CLAUDE_CODE_ENABLE_TELEMETRY=1`, `CLAUDE_CODE_ENHANCED_TELEMETRY_BETA=1`, `OTEL_TRACES_EXPORTER=otlp`, `OTEL_LOGS_EXPORTER=otlp`,
  `OTEL_METRICS_EXPORTER=none`, `OTEL_EXPORTER_OTLP_PROTOCOL=http/json`, `OTEL_EXPORTER_OTLP_ENDPOINT=http://127.0.0.1:43189`,
  `OTEL_TRACES_EXPORT_INTERVAL=1000`, `OTEL_LOGS_EXPORT_INTERVAL=1000`, `OTEL_LOG_USER_PROMPTS=0`, `OTEL_LOG_TOOL_DETAILS=0`,
  `OTEL_LOG_TOOL_CONTENT=0`. Ownership record `token-overlay.telemetry.json` beside settings.json
  (`{"endpoint","createdEnv":bool,"added":{k:v}}`), written BEFORE settings.json. Only keys absent before are added/recorded.
  State: dir missing → AppMissing; all 12 equal → On; any `OTEL_*`/our key with a different value → Conflict; else Off.
  Disconnect removes recorded keys still holding our value; removes `env` if we created it and it is empty; without a record
  only removes `OTEL_EXPORTER_OTLP_ENDPOINT` if it equals ours. JSON parsed with comments + trailing commas allowed; written
  indented, UTF-8 no BOM, relaxed escaping, trailing `\n`.
- Codex: `$CODEX_HOME/config.toml` or `~/.codex/config.toml`, appended managed block (newline style of the file kept,
  one blank line before):
  ```toml
  # >>> TokenOverlay telemetry (managed block; turn off from the overlay tray menu)
  [otel]
  log_user_prompt = false
  exporter = { otlp-http = { endpoint = "http://127.0.0.1:43189/v1/logs", protocol = "json" } }
  trace_exporter = { otlp-http = { endpoint = "http://127.0.0.1:43189/v1/traces", protocol = "json" } }
  # <<< TokenOverlay telemetry
  ```
  Conflict if outside the block a line matches `^\s*(\[\s*otel\s*[\].]|otel\s*[.=])`; block w/o our traces URL → Conflict.
  Disconnect removes only the block's own lines (Codex may insert its own tables inside; those stay) plus the blank line.
- Apps must be restarted to pick it up (balloon: `"… Codex와 Claude를 한 번 껐다 켜면 '모델' 줄이 나옴."`).
- First run: auto-connect; every later start: `EnsureTelemetry` reconnects any app in state Off (Conflict left alone).
- CLI: `TokenOverlay --telemetry on|off|status <result.json>` writes `{Success,Claude,Codex,Endpoint,ClaudeSettingsPath,CodexConfigPath}`.

### 2.4 Timing
- Main tick 350 ms (`OverlayContext.cs:184`): background poll (one in flight), then UI apply. History gesture timer 80 ms.
- Codex log monitor: FileSystemWatcher on `*.jsonl` (recursive), full rescan every 20 s when not following a preferred thread.
- Turn reader read slice: Codex `ReadSliceMs=300` per call; Claude 16 MiB per `Read`, up to 15 extra passes per poll.
- Thread-title DB re-read at most every 3000 ms (only when a title is unknown).
- Telemetry cache saved when dirty, at most every 10 s (background), and on exit.
- Claude telemetry arrival grace `ClaudeArrival = 30 s`.

---------------------------------------------------------------------------------------------------------------------
## 3. Algorithms

### 3.1 Codex: which log (TokenLogMonitor.cs)
- Route (Windows): `VisibleThreadRouteMonitor.Poll` reads the foreground Codex window's UIA Document with AutomationId
  `RootWebArea`, its Name = visible chat title → `ThreadTitleReader.ResolveUniqueTitle` → thread id. Errors:
  `"현재 화면 제목과 일치하는 유일한 로컬 채팅을 확인할 수 없음"`, `"현재 화면 채팅 확인 대기"`. (The named-pipe
  `CodexIpcActiveThreadMonitor` is NOT used by the overlay any more, only by ProbeRunner.)
- Title match (`MatchUniqueTitle`, :651): exact title among merged {index names, DB titles (DB wins)}; if none and title ends
  with `…`, the one title starting with the visible part (trimmed). Two candidates → null (fail closed).
  DB query: `select id, coalesce(nullif(name, ''), title) from threads where archived = 0`, read-only, busy timeout 200 ms.
  Home screen title `"ChatGPT"` or `"Codex"` = no chat (also moves anchor; layout group).
- Root desktop session (`IsRootDesktopSession`, :352): first physical line is `type=session_meta`, `payload.originator`
  contains `"desktop"` (case-insensitive; e.g. "Codex Desktop", "codex_work_desktop"), `payload.source == "vscode"` exactly
  (string; sub-agents have object sources). Failures from an empty/half-written first line are not cached.
- Preferred thread: candidates = files whose NAME CONTAINS the thread id (continuations `<id>_<other>.jsonl`), root only,
  newest write time wins; re-chosen when another file containing the id changes. Snapshot's ThreadId forced to the chosen id.
- Re-parse when write time OR length changed (Codex keeps write time while appending). Tail read 4 MiB blocks with 256 KiB
  overlap; newest complete `event_msg/token_count` with both `total_token_usage` and `last_token_usage` objects wins.
- Snapshot fields: totals from `total_token_usage`; `ContextUsedTokens = last_token_usage.total_tokens`;
  `ContextWindowTokens = info.model_context_window`; ThreadId = last 36 chars of file name w/o extension.

### 3.2 Codex: turn statistics (`TurnStatisticsReader`, TurnStatistics.cs:44-491)
Incremental byte reader; only complete `\n`-terminated lines are processed; offset reset on path change or truncation.
- Large log (> `LargeLogBytes` 256 MiB): read first line (session id), mark settings seen, start at
  `RecentTurnsStart(file, Size+2=7)`: search backward ≤ 1 GiB in 4 MiB blocks (64 KiB overlap) for
  `"payload":{"type":"task_started"` / `turn_started` within the first 256 bytes of a line beginning `{"timestamp":`; start at
  the 7th-latest; fewer → earliest found, or the first line start in the searched stretch.
- `CaughtUp` false until offset reaches file end → return null (never show a half-read history).
- Fast pre-filter `Relevant` (:264): parse only `session_meta`, `turn_context`, `event_msg` of kinds token_count,
  thread_settings_applied, task_started, turn_started, task_complete, turn_completed, turn_aborted, and item_completed whose
  first 512 bytes contain `"item":{"type":"SubAgentActivity"`; anything shaped differently is parsed. `OutputItemAt` (:242):
  for `response_item` of model-output kinds (message only with `"role":"assistant"`) only the timestamp is taken → `_lastOutputAt`.
- Turn start (task_started/turn_started, new id): previous open turn closed with State/Problem `"종료 기록 없음"`; new Turn
  Baseline = last running total (or 0,0,0); records applied tier; `AwaitingFirstSettings` if no settings record seen yet.
- token_count: value = (input, output, cached) of `total_token_usage`; owner = `_turns[turn_id]` if payload has turn_id else
  active. If explicit id ≠ active → active.Problem `"턴 경계를 넘긴 지연 기록"`, ignore. First count of a file with zero
  baseline: baseline = total − `last_token_usage` (continued file). Total decreased → `"누적 카운터 변경 · 집계 불완전"`.
  Output increased → append CountedResponse(at=timestamp, Δoutput, LastItem=_lastOutputAt) (reset `_lastOutputAt` each record).
  Input increased → request: `_lastRequestAt`, `_lastContext = last.input_tokens`, `_lastCached = last.cached_input_tokens`,
  and a CodexRequest(at, session, owner.Model, gapMinutes, prevContext, context, cached) if context>0. owner.End = value.
- Turn end (task_complete/turn_completed/turn_aborted, id or active): State `"완료"` / `"중단"`; Seconds = duration_ms/1000,
  else (completed_at − started); EndedAt = timestamp; Seconds ≤ 0 → Problem `"유효한 소요 시간 없음"`.
  Empty abort (State 중단, no problem, no token change) is never shown if an earlier turn exists and is left out of Recent.
- Damaged line: `_parseFailure`, applied tier reset, active.Problem `"손상된 기록 포함"`; the next turn started before a fresh
  running total also gets that problem; cleared by the next token_count.
- Fast mode: `thread_settings_applied` for this session id only: service_tier `priority|fast`→fast, `ultrafast`→ultra,
  `default`→standard, else unknown. Turn observes tier at start and at its `turn_context`. Result: >1 known kinds → `"mixed"`,
  any unknown → `"unknown"`, else on/ultra/off. The chat's FIRST settings record back-fills earlier turns that saw none;
  later records never relabel. Model = `turn_context.model` while the turn is open.
- Describe: valid iff no Problem and End & Baseline → Input/Output/Cached = End − Baseline; State: problem → `"기록 불완전"`,
  no End → `"집계 대기"`, else state. TPS = Output/Seconds when Seconds>0.
- Snapshot = `_finished ?? _active`, Running = active not closed (so while a turn runs, the last finished turn is shown).
- Sub-agents: started/completed by `agent_thread_id`; live count ignores ones older than 1 h.
- Cache (HitOnly): `CacheState(last.Input, last.Cached, _lastRequestAt, ttl:null, _lastContext, HitOnly:true, LastCached)`.

### 3.3 Claude: turn statistics (`ClaudeTurnReader`, ClaudeDesktop.cs:18-323)
- Only `user|assistant|system`; skip `isSidechain:true`; dedupe by `uuid`; `_folder ??= cwd`.
- system `compact_boundary`: compacted, `_lastContext=0`, `_summary = compactMetadata.postTokens`.
  system `turn_duration`: closes an open turn with ≥1 message (`"완료"`).
- user: skip `isMeta` unless `origin.kind=="peer"`; skip `isCompactSummary`; text starting `<local-command-stdout>`/
  `<local-command-stderr>` closes an empty active turn; `tool_result` → active continues (`"진행 중"`); text starting
  `[Request interrupted` → active `"중단"`, Last = at. Otherwise new prompt id = `promptId ?? uuid`: same id as open active →
  continue; else close active as `"중단"` (Problem `"종료 기록 없음"` if it awaited a tool); push active to previous/earlier
  (keep 16) if it had messages; new Turn(id, at, Notice = text starts `<task-notification>`).
- assistant: tool_use whose `input.command` starts the DeepSeek worker → WorkerCalls (other group). Model `<synthetic>` →
  ends the turn, adds nothing. Models list (order of first use). Per `message.id` (dedupe; replace sums): input =
  `input_tokens + cache_creation + cache_read`, cached = cache_read, output, fast = usage.speed fast/standard/null,
  requestId = root `requestId`. Restored if creation·2 > input and input ≥ 20,000. TTL 60 if `ephemeral_1h>0` else 5 if
  `ephemeral_5m>0`. `_lastRequest` = max timestamp. Context: if compacted and summary>0 and input>summary → overhead =
  input − summary (learned); else first request sets overhead; `_lastContext = input`, compacted=false; `_lastModel`.
  Last = at. stop_reason `tool_use|pause_turn` → awaiting tool; other non-null → done `"완료"`; null → stays open.
- Seconds = Last − Started (first prompt to last reply). Fast: all null → unknown; both → mixed; on/off.
  Model = last of Models + `"+"` if >1. Problem `"유효한 소요 시간 없음"` when not running and Seconds ≤ 0.
- Snapshot: running = active not done and not (Notice && no messages); shown = previous ?? active while running or when
  active has no messages; Recent = earlier + active (done, with messages), newest first, 5.
- Context (ring): not caught up → 0; not compacted → lastContext; compacted → summary+overhead if both >0 else 0.
- Cache: `CacheState(sessionInput, sessionCached, lastRequest, ttl, lastContext, Compacted)` when sessionInput>0, merged with
  the mod bridge: bridge.LastAt later than LastRequest replaces it (a ping kept the cache).

### 3.4 Claude: which session (ClaudeDesktopSource.Poll, ClaudeDesktop.cs:541-582)
- Foreground Claude window → all on-screen UIA Documents `RootWebArea` names; session title = name ending `" - Claude Code"`
  minus suffix; a popped-out window whose window name equals the single document name uses it bare.
- Title → `local_*.json` entries (not archived) with exact equal title, unique `cliSessionId` (else
  `"현재 화면 제목과 일치하는 유일한 로컬 Claude 세션을 확인할 수 없음"`); 0 names `"현재 화면 채팅 확인 대기"`; several or
  non-Code `"Claude Code 탭 세션이 아님 · 로컬 턴 기록 없음"`. Log = newest `projects/*/<id>.jsonl` (id must parse as GUID)
  else `"세션 로그를 찾을 수 없음"`. Reader cache: 6 sessions (LRU). Split view panes: titles from button labels
  (`MatchLabelTitle`: longest known title that the label starts with, followed by a non-letter/digit) — layout group.
- Snapshot: `TokenSnapshot(id, log, total, input, cached, output, 0,0,0)` with Turn (+telemetry), Title, App=Claude,
  History (5, each `.With(ClaudeTurn)`), footer `JoinLines(CacheStatus.Line(cache), weekly footer)`, CacheNote/Alert/Bar,
  `ContextFill = ClaudeFill(reader.Context, LastModel, bridgeWindow)`, `RingNote = ClaudeNote(LastModel, bridgeWindow)`.
- Ring window precedence: fresh bridge `window` (<2 min since aliveAt) > `modelSettings[model].autoCompactWindow`
  (also key `model + "["…`) > `DefaultClaudeWindow = 1_000_000`. Fill = context/window (null if context ≤ 0).

### 3.5 Model rates (TelemetryStore)
- `ModelTokensPerSecond = RatedOutput / ModelSeconds`, `PureTokensPerSecond = RatedOutput / PureSeconds`,
  `RatedOutput = ModelOutput ?? Output`. Computed only when the turn has Seconds (completed).
- Claude (`ClaudeTurn`, :270-307): responses grouped by requestId (max output, max at). Sum `Ms` of found ids; pure =
  Σ(ms − min(ttft, ms)) over those with ttft. None found → None (`"계측 수집 대기"`). Missing some → note
  `"계측 일부 누락 (f/n)"`; return empty if any missing response is younger than 30 s (or has no time), or found·2 < n, or
  collected output ≤ 0; else rate over collected requests with `Output` = their output and Partial
  `"요청 {n}건 중 {f}건 기준 · 나머지는 계측 누락"`. Any found without ttft → PureSeconds null, PureNote
  `"첫 토큰 대기 계측 없음 (x/f)"`.
- Codex (`CodexTurn`, :321-394): streams whose ancestor chain (≤64 hops) names `turnId` (resolution memoised on the stream);
  orphans = streams with no known turn. Old cached entries without end time → only exact count match. For each counted
  response in time order: pick the stream with the latest end ≤ at + 200 ms (`ClockSlackMs`); if already used, try an
  orphan ending in (previous response, at+200] whose CodexWait has the same end (±200 ms) and the same output (first response:
  lead window 120 s); else skip. Request time = span ms + clamp(lastItem − spanEnd, 0, at+200 − spanEnd) (span may close
  early while streaming). Pure: CodexWait with AtMs in [spanEnd−200, max(spanEnd,at)+200], matching output if known, nearest.
  Any response unmatched → note `"계측 일부 누락 (m/n)"` (matched/responses), no rate. Spans with no counted response
  (cut-off, compaction) are excluded.
- Memory caps: Claude 20,000 requests; streams 20,000; other spans 400,000; Codex waits 20,000; unresolved list 2,000.
- Disk cache `{"version":1,"claude":[[id,ms,ttft?]],"codexStreams":[[id,turn,ms,endMs]],"codexPending":[[id,parent,turn,stream01,ms,endMs]],"codexWaits":[[atMs,ttftMs,output|-1]]}`;
  limits 20,000 / 2,000 / 300 pending chains / 2,000; temp file + rename; damaged file → start empty.

### 3.6 Codex snapshot assembly (HEAD OverlayContext.cs:486-505; port as `CodexDetails`)
```
reader = TurnReaderFor(snapshot.LogPath)            // LRU of 4 readers
turn = reader.Read(path); CodexCacheLog.Append(reader.TakeRequests())
if turn.Seconds != null: turn = turn.With(telemetry.CodexTurn(turn.TurnId, reader.DisplayedResponses))
history = reader.Recent(5).map(t => t.Seconds==null ? t : t.With(CodexTurn(t.TurnId, responses)))
snapshot += Turn, ThreadTitle = titles.Read(threadId), History,
  HistoryFooter = JoinLines(CacheStatus.Line(reader.Cache, now), codexWeekly.Footer),
  CacheNote/Alert/Bar from reader.Cache, ContextFill = CodexFill(snapshot) (= last.total_tokens / model_context_window,
  null if either ≤0), RingNote = ContextUsage.Note(turn.Model, ContextWindowTokens)
snapshot = CodexCompactHint.Apply(snapshot, reader.LiveSubAgents(now), now)
```
`CodexCompactHint.Show`: context ≥ 300,000 && liveSubAgents == 0 && turn not running && State `"완료"` && EndedAt set &&
now − EndedAt ≥ 2 min → RingNote = `(Short(model)+"\n")? + "압축 좋음"`, RingNoteAlert. (Codex's own backstop:
`model_post_turn_compact_threshold_percent = 70`.)

### 3.7 Codex cache record file (CodexCacheLog.cs)
One line per request, skipped if `at ≤` last written for that session (also across restarts by reading the file):
`{"at":"o-format","session":..,"model":..,"gapMin":round1|null,"prevInput":..,"input":..,"cached":..,"hit":round1|null}`.

---------------------------------------------------------------------------------------------------------------------
## 4. Settings and menu items
- `컨텍스트 원 표시` (`ContextRingEnabled`, default true): off → ContextFill/RingNote/alerts dropped (OverlayContext.cs:626).
- `모델 요청 속도 계측 · Claude {켜짐|꺼짐|다른 설정 있음|앱 없음|확인 못 함} · Codex {…}`: always-on, click reconnects;
  tooltip receiver error or `"항상 켜 둠 · 누르면 다시 연결"`; conflict message `"기존 계측 설정이 있어 해당 앱은 바꾸지 않았음."`.
- `프로그램 삭제 준비 (계측·자동 실행·Claude Code 확장 해제 후 종료)`: disconnects telemetry (+ other uninstall steps).
- Session line (top, disabled): `"채팅: {ShortThreadId|확인 중}{ · 여러 창 n | · 연결됨 | · 연결 대기}"`.
- `채팅 고정` / `채팅 고정됨` (Codex only, enabled when a chat is known): `PinActiveSession` — ignore route switches.
- `딥식 캐시히트 줄 표시`, `딥식 제공처 표시` affect only worker rows (other group). `캐시 만료 알림` = CacheWatch (other group).
- Collapsed field settings (`CollapsedPrimaryField/SecondaryField/VisibleFields`) only affect the legacy
  `OverlayPresentationBuilder.Create`, which the turn capsule no longer uses.

---------------------------------------------------------------------------------------------------------------------
## 5. Windows-only dependencies → macOS
| Windows | macOS equivalent |
|---|---|
| UIA `AutomationElement` Document `RootWebArea` Name (Codex chat title, Claude `"<title> - Claude Code"`), window name | AXUIElement of the app pid: `kAXFocusedWindowAttribute` → `kAXTitleAttribute`, or walk to role `AXWebArea` and read `AXTitle`/`AXDescription`. Needs Accessibility permission (`AXIsProcessTrustedWithOptions`). Mac title formats NOT verified (see 7). |
| UIA split panes (`dframe-pane` class, button labels, side/plugin panel rects) | AX has no CSS classes; use `AXGroup` frames + `AXButton` titles, or support single-pane only first |
| `winsqlite3.dll` P/Invoke | `import SQLite3` (system libsqlite3), `sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)`, or `file:…?mode=ro` URI; Codex's `threads.rollout_path` can replace the filename search |
| Named pipe `\\.\pipe\codex-ipc` (unused on Windows now) | Mac already has `CodexIPCMonitor.swift` (unix socket `~/.codex/ipc/ipc.sock`, `$TMPDIR/codex-ipc/ipc-<uid>.sock`, `/tmp/codex-ipc/…`) — on this Mac no such socket exists while ChatGPT runs (lsof shows only `/tmp/codex-app-tools/*.sock`, `/tmp/codex-browser-use/*.sock`), so the Mac route probably never connects; switch to title routing like Windows |
| `FileSystemWatcher` | `DispatchSource.makeFileSystemObjectSource` per dir, or FSEvents (`FSEventStreamCreate`, file-level), or just poll size+mtime each tick (cheap with the 20 s full scan) |
| `HttpListener` on 127.0.0.1:43189 | `NWListener(using: .tcp, on: 43189)` with `requiredLocalEndpoint = .hostPort("127.0.0.1", 43189)` + minimal HTTP/1.1 parser (Content-Length or chunked, Content-Type, Content-Encoding), or SwiftNIO (new dependency). gzip: `Compression` framework (`COMPRESSION_ZLIB` is raw deflate — strip the 10-byte gzip header/8-byte trailer) or libz `inflateInit2(…, 16+MAX_WBITS)`. App must not be sandboxed (or add `com.apple.security.network.server`). |
| `%APPDATA%\TokenOverlay` | `~/Library/Application Support/TokenOverlay` |
| `%LOCALAPPDATA%\Claude-Data`, `Packages\Claude_*`, `%APPDATA%\Claude` | `~/Library/Application Support/Claude/claude-code-sessions/**/local_*.json` |
| Tray balloon tips | `UNUserNotificationCenter` or an NSMenu line |
| `EventWaitHandle Local\TokenOverlayQuit` (save cache on `--quit`) | `applicationWillTerminate` save; `NSWorkspace`/signal handler |
| Process-path app detection (`ClaudeDesktop`/Codex exe) | bundle ids already in Mac: `com.openai.codex`, `com.anthropic.claudefordesktop` |
Everything else (JSON parsing, turn algorithms, telemetry math, formatting) is platform-neutral and should be ported 1:1
into `CodexTokenCore` (Foundation `JSONSerialization` or `Codable`; use ISO-8601 with fractional seconds and timezone).

---------------------------------------------------------------------------------------------------------------------
## 6. Self-tests to port to swift-testing (name → input → expected)
Helpers: `E(type, id, input, output, ms)` = Codex event_msg at 2026-10-05T00:00:00Z with total_token_usage
(cached = input/2, reasoning = output/4). Claude `User(prompt, at, text)`, `Assistant(id, at, stop, input, create, read, output, speed)`.

### 6.1 TurnChecks.cs (Codex turns, cache, compaction notice, titles)
- turn delta, duration, reasoning not double-counted, duplicate usage: tok(100,10), start a, tok(1100,210)×2, complete a 10000ms → Input 1000, Output 200, Total 1200, Seconds 10, TPS 20
- duplicate turn boundary ignored: start a + complete a 500ms again → Seconds still 10
- previous completed turn visible while running: start b → {TurnId a, Running, TPS 20}
- missing usage is pending, not zero: complete b 1000 → {b, State "집계 대기", Input null}
- late usage after completion updates same turn: tok(1400,310) → Input 300, Output 100, TPS 100
- counter reset does not invent negative usage: start c, tok(10,5), complete → Input null, State "기록 불완전"
- interrupted turn distinguished: start d, tok(20,10), turn_aborted 2000 → State "중단", Output 5, Seconds 2
- zero duration cannot produce infinite rate: complete ms 0 → TPS null
- cross-turn late counters not silently assigned: start old, tok, complete, start new, tok(turn_id old) → Problem "턴 경계를 넘긴 지연 기록"
- independent session state: new reader Snapshot null
- malformed record is flagged: "{ broken event" inside turn → Input null; Cache {SessionInput 100, SessionCached 50}
- turn after a damaged line counts again once the running total was seen → {Problem null, Input 50, Output 20}
- continued file: start next, tok(66,177,282/360,249 last 78,964/244), tok(66,820,917/364,612 last 124,135/2,554) → Input 722,599, Output 4,607
- a new chat's first turn still counts from zero: tok(5000/100 last 5000/100), tok(11000/300) → Input 11000, Output 300
- output items: reasoning@10, custom_tool_call@30, tool output/agent_message/user msg ignored, tok@34, tok@40, assistant msg@50, tok@51 → 3 responses, LastItem 00:30, null, 00:50; same via ProcessLine
- Codex cache last request = last record with new input; TtlMinutes null, HitOnly
- capsule note "캐시히트 99.1%" at +1/+31/+600 min, no bar, no alert; Line "마지막 요청 캐시히트 99.1% · 세션 캐시 읽기 50%" (last 41,082/40,715)
- HitPercent: (41082,41082)"100.0%", (41081,41082)"99.9%", (0,41082)"0.0%", (0,0) null
- TakeRequests: 1 request {Input 41082, Cached 40715, PreviousInput 0, GapMinutes 5}; second take empty
- cache record file: append [first], [first,resumed], restart, [first,resumed,other] → 3 lines; line1 gapMin 540, hit 19.8, cached 237; line0 gapMin null; line2 session "other"
- turn holding the damaged line is flagged; next turn before fresh total stays flagged ("손상된 기록 포함")
- partial appended JSON retained until newline; incremental completion {Total 120, TPS 10}; restart equals incremental; truncation resets cursor
- Fast: priority → "on", compact label "⚡ TPS"; new OFF turn does not relabel; default → "off", label "TPS"; change mid-turn → "mixed", "⚡* TPS"; ultrafast → "ultra", "⚡⚡ TPS", SplitLabel ("⚡⚡","TPS"); ultra then priority in one turn → "mixed"
- finished turn keeps EndedAt; only SubAgentActivity item_completed is Relevant; started→1 live; completed→0; never-ending → counts until 60 min
- CompactHint: (answered, 300,000, 0 subs, +2 min) shows; 299,999 no; 2 min −1 s no; 1 sub no; Running no; State 중단 / no EndedAt no
- hint takes ring note's last line: RingNote "6.2 Sol\n612K" → ends "\n압축 좋음", alert; before 2 min unchanged
- tiers null/"auto"/"new-tier" → "unknown"; foreign session settings and later toggle cannot relabel → "off"
- empty stopped turn keeps previous result {done, Total 1200, TPS 20}; left out of Recent; stopped with tokens shown {중단, Output 60, Seconds 3} and listed; lone stopped turn reported ("집계 대기" or "중단")
- per-response increases [30,55], Output 85 (record without new output is not a response); Recent carries them
- new chat: first turn "unknown" until its first settings record → "on"; foreign chat's settings ignored; later settings never relabel (first,second on; third off); all turns before first record take it (off); unrecognised first record leaves unknown
- Fast history reconstructs after restart (fixture file) → "on"
- Relevant: bulky response_item skipped; item_completed non-subagent skipped; used records kept; odd shapes ("{ broken", payload-first) kept
- slice reading: ReadSliceMs 0 → null, !CaughtUp, Recent empty; after ≤50 reads {new, Output 40, Seconds 2}, Recent [new, old]; equals one-shot read
- large log (LargeLogBytes=1024): RecentTurnsStart(7) == offset of t3; latest {t9, Output 100, Seconds 10} and Recent equal whole read; small search stretch still right
- TokenLogMonitor: one file read (Total 111); continuation `<id>_<other>.jsonl` newer → Total 222, LogPath second, ThreadId same; restart picks newest; grown file with same mtime re-read (500→940); Describe report without content ("log files 1", "app codex_cli_rs", "source cli", "used no", "token count found", no "secret"); originator "codex_work_desktop" accepted
- MatchUniqueTitle: exact wins; unknown null; duplicate null; renamed resolves; "A long chat title that the win…" → long; ambiguous prefix null; no "…" no prefix match
- Codex state DB titles readable read-only (live check; skip in CI)

### 6.2 TelemetryChecks.cs
- no telemetry → Seconds null, Note "계측 수집 대기"; req_a only of [a,b] → Seconds null, Requests 1, Note contains "1/2"
- spans a(1305, ttft 305), b(2919, ttft 919), classifier, null id, a re-sent → ClaudeTurn([a,b,a]) Requests 2, Seconds 4.224, Pure 3.0
- other turn's ids → null; req_nowait(1500) with a → Seconds 2.805, Pure null, PureNote contains "첫 토큰 대기"
- api_request log only (1300, ttft 300) → 1.3 / 1.0; span 1305 replaces → 1.305 / 1.005; event ttft 800 kept when span 2010 has none → 2.01 / 1.21; ttft survives save/load
- Claude turn: t1 m1 req_a 79 out @1.331 (dup), m2 req_b 223 @13.689 → Output 302, Seconds 13.689, TPS 22.06, 모델 71.50, 생성 100.67; while t2 runs both keep t1
- Codex: spans s1(1.0→3.9143498) under w1 under t1(turn) — before ancestor: null; one of two → Requests 1 null; both → Requests 2, Seconds 11.8495316, WorstOffset <5 ms; 222/s = 18.73, 222/16.825 = 13.19; duplicate span ignored; other turn null; extra counted response at 30 s → partial; no responses → null; records lagging 3.7 s still paired (worst 3600-3800); a record whose request is missing does not take an earlier one; record before any end → null
- span closed early: span 1.0→3.7, lastItem 40.2, at 40.9 → 39.2 s; lastItem 2.0 or none → 2.7; lastItem 60 capped → 40.1
- cut-off and compaction spans without counted output add nothing; same request counts once log has a response (3 → 14.3495316)
- Codex waits: none → Pure null with "첫 토큰 대기"; 1 of 2 → "(1/2)"; other chat's wait (output 999) ignored → Pure 9.5495316; re-sent wait not doubled
- orphans: no own wait → not taken; wait with other output → not taken; matching waits → Requests 2, Seconds 5.8, Pure 4.1; not by a response counted before it ended; not when it ended before the previous response
- eviction (maxSpans 40): resolved request survives (Seconds 2); survives save → restart → more eviction
- presentation: SubLine "모델 71.50 TPS", SubLine2 "생성 100.67 TPS", Secondary "22.06"; Pure null → "생성 —"; Codex also has 생성; App None → SubLine2 null; ChooseLines(false,false) keeps both; missing telemetry → "모델 —"; details rows show "계측 수집 대기"/"71.50 TPS"/"100.67 TPS"/"…요청마다 첫 응답 대기 제외"; Seconds null → SubLine null
- lost request: p1..p3 collected (1000/2000/1000 ms, ttft 200/500/300), p4 missing @12 s, now +60 s → Seconds 4.0, Requests 3, Output 400, Pure 3.0, Partial contains "4건 중 3건"; now +20 s → null, note "3/4"; <half → null; all → Output null, Partial null
- rated turn (Input 10,000, Output 450, 30 s) with that rate → "모델 100.00 TPS", "생성 133.33 TPS", "15.00", rows "4건 중 3건", "400 ÷ 요청 3건"
- receiver (test port 43917): trace 200 and reaches store (2 / 1.5); /v1/metrics 404; protobuf 415; text/plain 415; IsJson("application/json; charset=utf-8") true, ("text/plain; x=json") false; broken 400; second listener on same port fails with Error
- Claude setup: Off → On, other keys kept, OTEL_LOG_USER_PROMPTS "0"; Off restores env [MY_VAR]; foreign endpoint → Conflict untouched; missing dir → AppMissing; pre-existing key not recorded (11 recorded), survives disconnect; user-edited value kept; created env removed; pre-existing empty env kept; legacy (no record) → only endpoint removed, 11 keys stay; repeat disconnect no-op
- Codex setup: CRLF original + block; no metrics_exporter; twice no change; disconnect restores exactly; Codex's own `[tui]` inside block kept; existing [otel] → Conflict untouched
- cache file: Dirty after ingest; Codex 생성 survives restart; no "example.com"/"user."/"prompt" in file; Claude rate same after restart; prewarm span not saved as a turn's; mid-turn pending saved then resolved after restart and moved to codexStreams; load twice no change; old cache without end times rates only with equal counts; broken/missing → false
- history: 7 Claude turns, h8 running → Recent [h7..h3]; row0 {"1턴 전","10초","70.00","140.00"}; h4 no telemetry → Model "—"; TurnHistory equality by content; Fast marks "⚡ 70.00", "⚡* 60.00", "50.00", ultra "⚡⚡ 70.00"; Codex 6 turns → Recent [c6..c2] each Output 100, Seconds 2
- FormatDuration: 4.4"4초", 4.5"5초", 59.6"1분 0초", 62.3"1분 2초", 3725"1시간 2분", 3599.4"59분 59초", −1"0초"
- re-sent Codex records not double counted; two real requests with equal tokens both counted (5 s)

### 6.3 ClaudeChecks.cs (turn/cache/context parts)
- ModelNames.Short: "claude-opus-5-5"→"Opus 5.5", "claude-haiku-4-5-20251001"→"Haiku 4.5", "gpt-6-astra"→"6 Astra", "claude-fable-5-1[1m]+"→"Fable 5.1+", null→null, "<synthetic>"→"<synthetic>"
- empty → null; first running turn {Running, Seconds null, "집계 대기"}; tool call + sidechain don't end turn
- usage counted once, cache in input: m1(2,100,1000,50)×2, m2(3,0,1100,150) end @10 → Input 2205, Cached 2100, Output 200, Total 2405, Seconds 10, TPS 20, "완료", FastMode "off"
- meta not a prompt; previous turn visible while running; "[Request interrupted…" → "중단", Output 5, Seconds 2, Fast "on"; null stop keeps open; turn_duration closes, mixed speed; missing speed → "unknown"; zero duration → TPS null, "기록 불완전"
- peer message starts own turn (Output 40, Seconds 4); damaged line spoils only its turn; turn w/o end doesn't leak
- /compact: last real turn stays; command adds no history row; auto compaction mid-turn doesn't split (Output 20, Seconds 4)
- task notice unanswered not running; synthetic 8 h later adds nothing (Cache.LastRequest stays @10); answered notice timed from notice (Output 20, Seconds 5); synthetic after real work ends turn at last real reply (Seconds 3)
- uuid replay read once (r2 Output 20, Seconds 300, Recent 2)
- file: partial line kept; Total 120 TPS 5; restart equal; truncation resets
- SessionTitleFromDocument("작업 - Claude Code")="작업"; ("일반 채팅 - Claude") null; (" - Claude Code") null; MatchUniqueTitle unique/duplicate/unknown
- cache: r1 create 100k (1h) dup, r2 read 100k create 1k → SessionInput 201,020, SessionCached 100,000, TTL 60, LastContext 101,010, LastRequest 00:01:02; turn2 not restored, turn1 Restored; rows Cache "99%", "↻ 0%"
- Line at +13 "캐시 유지 · 47분 남음 · 세션 캐시 읽기 50%", +52.5 "캐시 곧 만료 · 8분 남음 · …", +61 "캐시 만료(추정) · 다시 보내면 101.0k 전체 재저장 · …"
- CapsuleNote +13 "캐시 47분 남음" no alert; +52.5 "캐시 8분 남음" alert; +61 "캐시 만료 101.0k" alert; no LastRequest → null
- Bar +13 Fresh fill 47/60; +30 Middle; +44.5 Middle; +45 Soon; +61 null
- compacted then lapsed: Note "캐시 만료 · 압축됨", alert, no bar, Line "캐시 만료(추정) · 압축됨 · 다시 보내면 요약부터 새로 저장 · 세션 캐시 읽기 100%"; alive: "캐시 46분 남음", Fresh bar, Line "캐시 유지 · 46분 남음 · 압축됨 · 다음 요청 때 새로 저장 · 세션 캐시 읽기 100%"; next request → Compacted false, LastContext 30,010
- ring settings {opus:400k, "claude-sonnet-5-5[1m]":800k, bad:"x"} → Limit 400k, 800k (suffix match), default 1M, missing file 1M; Fill(200k)=0.5; Fill(0)=null
- Notes: "Opus 5.5\n400K", null model "1M", ("gpt-6-astra",272000) "6 Astra\n272K", limit 0 null, 999,400 "999K", 1,048,576 "1M", 1,500,000 "1.5M"
- bridge window 600k fresh → fill(528k)=0.88, note "Opus 5.5\n600K"; 5 min later stale → null
- Level 0.49 Fresh, 0.5 Middle, 0.8 Soon
- context: 151,010 & model; after compaction without postTokens → 0; learned overhead: 70,000 → 74,000 → 76,000, synthetic keeps 76,000
- CodexFill(64k/256k)=0.25; window 0 → null
- defaults ContextRingEnabled true; ring switch survives save
- 5-min write → TTL 5; Line(empty) null; Line(1000,960) "세션 캐시 읽기 96%"; JoinLines("a",null,"b\nc")="a\nb\nc", (null,"") null
- capsule lower line: SubLine "모델 —", SubLineLeft "캐시 47분 남음", not alert, bar Fresh
- TelemetryMenuText(On, AppMissing) = "모델 요청 속도 계측 · Claude 켜짐 · Codex 앱 없음"; (Conflict, null) = "… · Claude 다른 설정 있음 · Codex 확인 못 함"

### 6.4 AutoCapsuleChecks.cs (format)
- FormatTokenCount: 72,000,000"7200만", 48,263,448"4826만", 150,000,000"1.5억", 2,071,100"207만", 15,000"2만", 11,040,170"1104만", 99,994,999"9999만", 99,995,000"1.0억", 100,000,000"1.0억", 1,049,999,999"10.5억", 125,000,000"1.3억", 4,800"4,800"; FormatContextCount(109,000)"109.0k"

---------------------------------------------------------------------------------------------------------------------
## 7. Mac app today vs. missing
Already there (macos/Sources):
- `TokenLogMonitor.swift`: root-session detection, preferred-thread selection, tail parse of latest token_count →
  `TokenSnapshot` (session totals, context used/window). Differences to fix: originator must equal `"Codex Desktop"` exactly
  (Windows: contains "desktop"); preferred thread matches `hasSuffix("<id>.jsonl")` so continuation files
  `<id>_<other>.jsonl` are missed; change detection by mtime only (Windows: mtime OR size); full rescan every 5 s (Windows 20 s);
  no re-choice when a sibling file of the thread changes.
- `CodexIPCMonitor.swift`: unix-socket route (socket not present on this Mac; see 5).
- Capsule shows only weekly %, 5-hour %, and Codex `컨텍스트 NN%`; menu shows session totals (`TokenFormatter`, K/M units).
Missing (everything in this spec): Codex `TurnStatisticsReader` (turns, Fast mode, sub-agents, large-log start, per-response
records, Codex cache state, CodexCacheLog); Claude `ClaudeTurnReader`, `ClaudeSessionIndex`, Claude title routing via AX;
Codex title routing via AX + `state_N.sqlite`/`session_index.jsonl`; `TelemetryStore` + OTLP receiver + `TelemetrySetup`
(settings.json env / config.toml block, ownership file) + disk cache; `TurnPresentation` (capsule rows 소모/시간/TPS,
모델/생성 lines, details panel, recent-turn list with Ctrl gesture and pin); `CacheStatus` note/bar/footer; `ContextUsage`
ring + note + Claude window resolution; `CodexCompactHint`; Korean formatters (만/억, 분/초); `ModelNames.Short`;
menu items (계측 state, 컨텍스트 원 표시, 채팅 고정 exists as "Codex 현재 작업 고정").
Could not determine (need a live check on the Mac): the AX title/structure of ChatGPT(Codex) and Claude windows on macOS
(whether the Claude Code tab document is still titled `"<title> - Claude Code"`), the current Codex Desktop IPC socket path
on macOS, and whether Claude desktop on macOS passes `~/.claude/settings.json` `env` to its embedded Claude Code (likely, as on
Windows, but unverified here).
