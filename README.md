<p align="center">
  <img src="assets/banner.png" alt="TokenOverlay — AI가 방금 쓴 토큰·시간·속도를 앱 화면 위에서 바로" width="100%">
</p>

<p align="center">
  <a href="https://github.com/igayowai/TokenOverlay/releases/latest/download/TokenOverlay-win-Setup.exe">
    <img src="assets/download-button.svg" alt="다운로드 (Windows용 설치 파일)" width="380">
  </a>
  <br>
  <sub>Windows 10 · 11 (64비트) &nbsp;·&nbsp; 무료 &nbsp;·&nbsp; 설치 1분</sub>
</p>

<br>

<p align="center">
  <img src="assets/preview.png" alt="한 턴이 끝난 뒤의 캡슐, Ctrl을 누른 채 올리면 펼쳐지는 최근 턴 표와 이번 주 사용량" width="100%">
</p>

<p align="center">
  <img src="assets/features.svg" alt="한 턴 통계 · 주간 한도 · 내 기기 합치기 · 자동 업데이트" width="100%">
</p>

## 설치

1. 위의 **초록 다운로드 버튼**을 누름
2. 받은 `TokenOverlay-win-Setup.exe`를 실행함
3. 끝. Codex나 Claude 앱을 켜면 창 위에 캡슐이 붙음

OpenCode·DeepSeek Harness·Antigravity 데스크톱 앱 위에도 캡슐이 뜸. 셋 다 턴마다 속도·모델 이름·컨텍스트까지 채워짐.

> [!TIP]
> **실행할 때 경고가 뜨면?** 개인이 만든 프로그램이라 처음 한 번 뜨는 정상 경고임.
> - 파란 창 **"Windows의 PC 보호"** → **추가 정보** 글자 누르기 → **실행**
> - 브라우저가 파일을 막으면 → 다운로드 목록에서 **⋯ → 유지**(Edge) 또는 **계속**(Chrome)

## 쓰는 법

- 트레이(화면 오른쪽 아래 시계 옆 `^`)에 있는 아이콘을 누르면 설정 메뉴가 나옴.
- 캡슐을 누르면 방금 끝난 턴을 자세히 보여 줌.
- **Ctrl**을 누른 채 캡슐에 마우스를 올리면 최근 5턴 표와 이번 주 사용량이 펼쳐짐. Claude에서 아래 확장을 켰으면 최근 턴 아래에 캐시 세션 목록도 뜸. 화면에 자리가 모자라면 반대쪽으로 열리거나 목록만 뜸.
- 토큰 수는 1억 아래는 만 단위(예: 4826만), 그 위는 억 단위(예: 1.2억)로 씀.
- 이번 주 칸: 위 막대는 이번 주에 쓴 양, 아래 시계 줄은 초기화까지 7일 중 흐른 시간. 막대가 시계보다 앞서 있으면 평소보다 빨리 쓰는 중임.
- 캡슐 아래 줄: **모델** = 도구 실행 시간을 뺀 속도, **생성** = 첫 토큰 대기까지 뺀 속도. Codex의 빠른 모드 턴은 속도 앞에 ⚡, Ultrafast 턴은 ⚡⚡ 가 붙음.
- Codex 채팅이 30만 토큰을 넘고 답이 끝난 뒤 2분 동안 조용하면 원 옆에 주황색 **압축 좋음** 이 뜸. 그때 Codex에서 압축해 두면 다음 질문부터 사용량이 덜 나감.
- 설정 → **CPU·램·GPU 표시** 를 켜면 캡슐 왼쪽 위에 막대 세 개가 생김: 파랑 CPU·보라 램은 사용률(%), 초록은 NVIDIA 그래픽카드의 팬 속도(아래 숫자는 온도). 맨 위 얇은 줄에는 CPU를 가장 많이 쓰는 프로그램 묶음 두 개가 그 프로그램을 띄운 앱의 아이콘과 함께 뜸. 기본은 꺼짐.
- PC와 노트북을 같이 쓰면 메뉴의 **내 기기 공유 (구글 드라이브)** 를 켜 둠. 두 기기 사용량을 합쳐서 "나"로 셈. 이번 주 줄에는 기기마다 쓴 몫이 따로 나옴. Codex는 두 기기를 같은 시간에 쓴 몫을 그때 쓴 토큰 비율로 나눔. 두 기기 모두 최신 버전이어야 두 화면이 같게 나옴.
- 업데이트는 자동임. 새 버전이 준비되면 메뉴 맨 위에 **업데이트 적용 · 재시작** 이 생김.

## Claude 캐시 지키기 (선택)

<p align="center">
  <img src="assets/cache-sessions.png" alt="Ctrl을 누른 채 올리면 뜨는 Claude 캐시 세션 목록, 세션마다 압축·유지·핑 버튼" width="100%">
</p>

Claude는 한 대화에 1시간 동안 요청이 없으면 그 대화의 캐시를 지움. 그 뒤에 메시지를 보내면 대화 전체를 다시 저장해서, 대화가 길수록 사용량이 크게 나감. 오버레이에 같이 들어 있는 Claude Code 확장을 켜면 이걸 막을 수 있음.

**켜는 법**

1. 트레이 아이콘 → **설정** → **Claude Code 확장 (핑·자동 압축)** 을 누름
2. 확인창에서 **확인** 을 누름
3. 그 뒤에 새로 여는 세션부터 적용됨. 이미 열려 있던 세션은 그 채팅창에 `/reload-plugins` 를 한 번 침

- 15만 토큰이 넘는 세션만 목록에 뜨고, 자동 압축도 그런 세션만 함.
- 목록의 **압축** 을 두 번 누르면 그 세션을 바로 압축함. 답하는 중이면 답이 끝난 뒤에 압축함.
- 핑 한 번은 그 세션의 캐시를 한 번 읽는 만큼 사용량을 씀. 캐시가 지워진 뒤 다시 저장하는 값의 약 20분의 1임.
- 목록에 **새 버전 · /reload-plugins 치면 적용** 이 뜨면 오버레이와 함께 확장이 업데이트된 것임. 그 세션 채팅창에 `/reload-plugins` 를 치면 됨.
- 같은 목록은 트레이 → **설정** → **Claude 캐시 세션…** 에서도 열 수 있음.
- 메뉴가 회색이면 Claude 데스크톱 앱에서 **Code** 탭을 한 번 연 뒤 다시 누름.
- 확장을 켜면 Claude Code 설정에 확장이 등록됨. 같은 메뉴를 다시 누르면 꺼지고 등록도 지워짐.

<details>
<summary><b>안 될 때 (버그 신고)</b></summary>
<br>

1. 트레이 메뉴 → 설정 → **버그 신고용 로그 만들기** 를 누름.
2. 바탕화면에 생긴 `TokenOverlay-log-….zip`을 만든 사람에게 보냄.

로그에 대화 내용과 계정 정보는 들어가지 않음. 채팅 제목은 글자 수만 남고, 사용자 폴더 이름은 가려짐.
</details>

<details>
<summary><b>개인정보</b></summary>
<br>

- 기록은 내 PC(`%APPDATA%\TokenOverlay`)에만 저장됨. 내 기기 공유를 켜면 내 구글 드라이브에도 저장됨. 외부 서버로 보내는 건 없음.
- 앱 연결을 켜면 Codex·Claude 앱의 사용 기록을 이 PC 안에서만 받아 속도를 계산함. 질문 내용은 받지 않음.
- 기기 구별에는 Windows 기기 고유값을 변환한 짧은 ID를 씀. 계정 정보는 쓰지 않음.
- Claude Code 확장은 켰을 때만 이 PC의 Claude Code 안에서 돌고, 오버레이와는 `%APPDATA%\TokenOverlay\cache-bridge` 폴더의 작은 파일로만 주고받음. 핑과 압축은 그 세션 안에서 내 Claude 계정으로 실행됨.
</details>

<details>
<summary><b>지우기</b></summary>
<br>

Windows 설정 → 앱 → 설치된 앱 → **TokenOverlay** 옆 `⋯` → **제거**.
자동 실행, 앱 연결, Claude Code 확장 등록도 함께 원래대로 되돌림. 기록 폴더 `%APPDATA%\TokenOverlay`는 남으니, 필요 없으면 직접 지우면 됨.
</details>

## 소스 코드

전체 소스가 이 저장소에 있음. 누구나 보고, 고치고, 가져다 써도 됨.

- [`src/TokenOverlay`](src/TokenOverlay): 오버레이 본체 (C#, .NET 10, WinForms)
- [`src/claude-mod`](src/claude-mod): Claude Code 확장 (핑·자동 압축)
- [`scripts`](scripts): 이 PC에 반영·배포할 때 쓰는 스크립트
- 빌드: [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)를 설치한 뒤 `dotnet build src/TokenOverlay/TokenOverlay.csproj`

라이선스는 [MIT](LICENSE)임. 코드를 복사해서 쓸 때는 LICENSE의 저작권 표시만 함께 두면 되고, 아이디어나 디자인만 가져가는 건 출처 표시 없이 마음대로 써도 됨.

<br>

<p align="center"><sub>
<a href="https://github.com/soleillevant0125/codex-token-overlay">soleillevant0125/codex-token-overlay</a>(MIT)를 바탕으로 igayowai가 만듦 · <a href="LICENSE">LICENSE</a>
</sub></p>
