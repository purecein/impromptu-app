# Impromptu

**즉흥 연주, 악상을 놓치지 마세요 — MIDI 키보드에서 바로 파일로.**

Impromptu는 macOS 메뉴바에 상주하는 경량 MIDI 레코더입니다. MIDI 키보드 연주를 녹음해 표준 MIDI 파일(`.mid`)로 저장하고, Logic Pro · Ableton · GarageBand 등 DAW에 바로 가져다 쓸 수 있습니다.

---

## 기능

- 🗂️ **레코딩 템플릿** — BPM · 박자 · 메트로놈 · 시작 방식 · 사운드폰트 프리셋 · 실시간 악보 모드를 한 번에 저장하고, 자주 쓰는 템플릿을 기본으로 지정
- 🎹 **빠른 레코딩** — 메뉴바, 키보드 단축키, MIDI Learn 트리거로 조작. 즉시 시작하거나 대기했다가 첫 노트를 감지하면 녹음 시작
- ⏱️ **메트로놈 · BPM 노브** — 첫 노트 감지 모드에서 메트로놈을 켜면 첫 노트가 속한 마디의 시작에 녹음을 정렬. MPK mini IV의 BPM 노브 같은 MIDI 컨트롤러 노브로 녹음 전 BPM 조절
- 🎚️ **MIDI 포트** — 설정 → MIDI에서 입력 활동을 확인하고, 포트별로 켜기·끄기와 시작·종료 트리거 지정
- 💾 **표준 MIDI 파일** — SMF Format 0, 480 PPQN으로 박자표를 함께 기록. 저장 시 BPM · 박자를 확인하거나 세션 설정으로 자동 저장하고, 저장 후 두 값 모두 편집 가능
- 🎵 **사운드폰트 · 앱 내 재생** — SF2 폴더를 지정하고 템플릿 편집기에서 프리셋 선택 · 미리듣기. 기본 음원은 macOS 내장 DLS이며, 저장한 녹음은 앱에서 바로 재생
- 🎼 **실시간 악보 · 내보내기** — 연주 중 미니 · 전체 악보 표시. 저장한 녹음은 악보 뷰어에서 여러 줄 · 여러 페이지의 A4 PDF 또는 MusicXML로 내보내기
- 🎶 **노트 정리** — 악보 뷰어에서 음을 격자에 맞추고 양손으로 분리. 정리 결과는 악보 내보내기에 반영되며 MIDI 원본은 유지
- 🔇 **메뉴바 전용** — Dock 아이콘 없음. 필요할 때만 꺼내 쓰는 방해 없는 구조

---

## 스크린샷

> *준비 중*

---

## 요구 사항

| 항목 | 요구 사양 |
|---|---|
| macOS | **최소 macOS 14 (Sonoma)** |
| 아키텍처 | Universal (Apple Silicon + Intel) |
| Xcode | 15 이상 |
| MIDI 기기 | USB 연결 클래스 컴플라이언트 MIDI 컨트롤러 |

---

## 설치

[GitHub Releases](https://github.com/purecein/impromptu-app/releases)에서 DMG를 내려받아 열고, Impromptu를 응용 프로그램 폴더로 드래그하세요.

---

## 빌드 방법

### 1. 저장소 클론

```bash
git clone https://github.com/purecein/impromptu-app.git
cd impromptu-app
```

### 2. Apple Developer Team ID 설정

로컬 설정 파일을 생성하고 본인의 Team ID를 입력합니다:

```bash
cp Local.xcconfig.template Local.xcconfig
```

`Local.xcconfig`를 열고 `YOUR_TEAM_ID_HERE`를 본인의 Team ID로 교체하세요.  
Team ID 확인: [developer.apple.com](https://developer.apple.com) → 계정 → 멤버십

### 3. 빌드

**Xcode:** `Impromptu.xcodeproj`를 열고 *Impromptu* 스킴 선택 후 `⌘B`

**커맨드라인 (코드 서명 있음):**

```bash
xcodebuild -scheme Impromptu -configuration Debug build \
  DEVELOPMENT_TEAM=$(grep DEVELOPMENT_TEAM Local.xcconfig | awk -F= '{print $2}' | tr -d ' ')
```

**커맨드라인 (코드 서명 없음 — CI 등):**

```bash
xcodebuild -scheme Impromptu -configuration Debug build \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

### 4. 테스트 실행

```bash
xcodebuild -scheme Impromptu -configuration Debug test \
  CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO
```

> **주의:** `Local.xcconfig`는 `.gitignore`에 포함되어 있으므로 커밋되지 않습니다.

### 5. pre-commit 훅 설치 (기여자 전용)

Xcode는 서명 설정을 변경할 때마다 `project.pbxproj`에 Team ID를 기록합니다. pre-commit 훅을 설치하면 커밋 직전에 자동으로 제거되어 저장소에 올라가지 않습니다.

```bash
cat > .git/hooks/pre-commit << 'EOF'
#!/usr/bin/env bash
PBXPROJ="Impromptu.xcodeproj/project.pbxproj"
if git diff --cached --name-only | grep -q "$PBXPROJ"; then
    if grep -q "DEVELOPMENT_TEAM = [^\"\"]*[^;]" "$PBXPROJ" 2>/dev/null; then
        sed -i '' 's/DEVELOPMENT_TEAM = [^;]*;/DEVELOPMENT_TEAM = "";/g' "$PBXPROJ"
        git add "$PBXPROJ"
        echo "ℹ️  pre-commit: DEVELOPMENT_TEAM을 project.pbxproj에서 제거했습니다."
    fi
fi
exit 0
EOF
chmod +x .git/hooks/pre-commit
```

---

## 사운드폰트

기본 음원은 macOS 내장 DLS입니다. SF2를 쓰려면 **설정 → 사운드폰트**에서 폴더를 지정하고, 안내된 사이트에서 내려받은 `.sf2` 파일을 폴더에 넣은 뒤 **다시 스캔**을 누르세요.

| 사운드폰트 | 용량 | 라이선스 | 특징 |
|---|---|---|---|
| **GeneralUser GS** | 약 30 MB | 무료, 상업 배포 가능 | GM 128종 악기 전체 포함 |
| **Salamander Grand Piano** | 약 800 MB | CC BY 3.0 | 고품질 그랜드 피아노 전용 |

템플릿 편집기에서 사운드폰트와 프리셋을 고르세요. 저장하기 전에 MIDI 건반을 연주해 선택한 프리셋을 미리 들을 수 있습니다.

---

## MIDI 트리거 설정 (MIDI Learn)

**설정 → MIDI**의 입력 표시로 컨트롤러 신호가 들어오는 포트를 확인하세요. 포트마다 입력을 켜거나 끄고, MIDI Learn으로 트리거를 따로 지정할 수 있습니다.

1. **설정 → MIDI**에서 사용할 포트를 찾으세요.
2. *시작* 또는 *종료* 옆의 **감지**를 누르세요.
3. 컨트롤러에서 원하는 버튼 또는 건반을 누르면 CC 또는 노트 번호가 자동으로 저장됩니다.

BPM을 조절하려면 해당 포트의 *BPM 노브* 옆에서 **감지**를 누르고 노브를 돌리세요. 예를 들어 MPK mini IV의 BPM 노브(CC 31)를 지정할 수 있습니다.

---

## 아키텍처

```
CoreMIDI 입력
    └─▶ MIDIManager          — 패킷 파싱, 장치 핫플러그 감지
           └─▶ AppServices   — 라우팅 허브 (오디오 + 레코딩 + 트리거)
                  ├─▶ AudioEngine        — AVAudioUnitSampler (라이브 + 재생 이중 구조)
                  ├─▶ RecordingStore     — 세션 상태 · SMF 저장
                  │      ├─▶ RecordingMIDIInput — 트리거 · 이벤트 캡처
                  │      └─▶ 실시간 악보 — LiveScoreEngine으로 노트 입력 렌더링
                  └─▶ MIDIPlayer         — 백그라운드 Task 재생 스케줄러

SMF 파일
    └─▶ MIDIFileReader       — tick 이벤트 · BPM · 박자 · 프리셋 메타데이터 파싱
           └─▶ ScoreRenderer — MIDI tick → 악보 데이터
                  ├─▶ ScoreView (WKWebView) — SVG 악보 · PDF 렌더링
                  └─▶ MusicXMLWriter       — MusicXML 내보내기
```

**주요 기술 결정사항:**

- **SMF Format 0** — 단일 트랙 병합으로 DAW 호환성 최우선
- **480 PPQN** — Logic Pro 기본 그리드 해상도와 동일
- **이중 AVAudioUnitSampler** — 라이브 입력용과 파일 재생용을 분리해 재생 중에도 라이브 악기 설정이 유지됨
- **양자화 이전 화음 그룹핑** — raw tick 공간(30 tick 임계값)에서 화음을 묶은 뒤 양자화 수행. 순서가 바뀌면 양자화 후 모든 onset이 120의 배수가 되어 화음 감지가 깨짐
- **VexFlow 4 UMD 번들** — `WKWebView`에서 로드하고 악보 JSON은 JavaScript 인자로 전달

---

## 기술 스택

| 구성 요소 | 기술 |
|---|---|
| 언어 | Swift 5 |
| UI | SwiftUI (macOS 14+) |
| MIDI I/O | CoreMIDI |
| 오디오 엔진 | AVFoundation — `AVAudioUnitSampler` |
| 악보 렌더링 | [VexFlow 4](https://www.vexflow.com) + WebKit |
| 설정 저장 | UserDefaults · JSON 템플릿 |
| 외부 패키지 | 없음 (Swift Package 미사용) |

---

## 프로젝트 구조

```
Impromptu/
├── ImpromptuApp.swift       # @main, MenuBarExtra + Window 씬 정의
├── AppServices.swift        # 전역 서비스 연결, MIDI 라우팅
│
├── MIDIEvent.swift          # MIDIEvent enum (noteOn/Off/CC/…)
├── MIDIManager.swift        # CoreMIDI 클라이언트, 패킷 파싱
├── MIDIFileWriter.swift     # SMF Format 0 바이너리 빌더
├── MIDIFileReader.swift     # SMF 파서
│
├── AudioEngine.swift        # 이중 AVAudioUnitSampler
├── MIDIPlayer.swift         # 파일 재생 스케줄러
├── SoundFontManager.swift    # SF2 폴더 스캔 · 프리셋 목록
├── InstrumentList.swift     # GM 악기 카탈로그
│
├── RecordingStore.swift     # 레코딩 상태, 파일 저장 흐름
├── RecordingItem.swift      # 레코딩 항목 모델 + 메타데이터
├── TemplateManager.swift    # 레코딩 템플릿 · 기본 템플릿 지정
├── Metronome.swift          # 메트로놈 클릭 스케줄링
│
├── ScoreRenderer.swift      # MIDI tick → VexFlow JSON
├── ScoreView.swift          # WKWebView NSViewRepresentable
├── ScoreWindow.swift        # 녹음별 악보 · 내보내기
├── LiveScoreEngine.swift    # 실시간 악보 생성
├── ScoreCleanup.swift       # 격자 맞춤 · 손 분리
├── MusicXMLWriter.swift     # MusicXML 내보내기
│
├── StudioView.swift         # 메인 스튜디오 창
├── SettingsView.swift       # 설정 창 (NavigationSplitView)
├── AppMenu.swift            # 메뉴바 드롭다운
├── BPMSaveSheet.swift       # BPM 입력 시트
└── SettingsStore.swift      # UserDefaults 기반 설정 저장소
```

---

## 라이선스

MIT License — 자세한 내용은 [LICENSE](LICENSE)를 참고하세요.

**서드파티 라이선스:**

- [VexFlow](https://github.com/0xfe/vexflow) — MIT License
- [GeneralUser GS](http://www.schristiancollins.com/generaluser.php) — 무료, 상업 배포 가능 (S. Christian Collins)
- [Salamander Grand Piano](https://freepats.zenvoid.org/Piano/acoustic-grand-piano.html) — CC BY 3.0 (Alexander Holm)

---

## 기여

버그 리포트나 Pull Request는 언제든 환영합니다. 큰 변경사항은 먼저 Issue를 열어 논의해 주세요.

빌드 시 반드시 본인의 `Local.xcconfig`를 생성하세요 ([빌드 방법](#빌드-방법) 참고). 이 파일은 gitignore에 포함되어 있으므로 커밋하지 않습니다.

---

*만든 사람: [Hojun Lee](mailto:purecein@gmail.com)*
