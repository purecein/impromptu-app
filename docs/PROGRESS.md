# Impromptu v2.0 — 진행 현황

> 기준: `docs/v2.0/PHASES.md`. 상태: 대기 / 진행 중 / PASS / FAIL / BLOCKED / PENDING_MANUAL_VERIFICATION
> ● = Level 3 독립 기술 검증 대상

**v2.0.0 릴리스 완료 (2026-12-11):** 태그 `v2.0.0` = `d142ecd` (`release: 2.0.0`), GitHub Release https://github.com/purecein/impromptu-app/releases/tag/v2.0.0 (Impromptu-2.0.0.dmg, 유니버설 · Apple Development 서명 · 미공증, SHA-256 `039929f3…84cbbce2`). v2.0 → main 병합은 하지 않음.

| Phase | 내용 | 의존성 | 상태 | 비고 |
|-------|------|--------|------|------|
| 0 | 환경 · 브랜치 · 규칙 파일 | — | PASS | AC-0.1~0.3 PASS (2026-12-07) |
| 1 | 최소 macOS 14 전환 · 기준선 | 0 | PASS | AC-1.1 PASS (경고 2종 = 기준), AC-1.2 PASS, AC-1.3 PASS (M-1.1 사용자 확인) |
| 2 | 템플릿 모델 · TemplateManager | 1 | PASS | AC-2.1~2.3 PASS (xcodebuild test 11/11, Claude 실행), AC-2.4 PASS. 설계서 liveScoreMode enum 반영 |
| 3 | 템플릿 화면 · 편집기 규칙 | 2 | PASS | AC-3.1~3.5 PASS (UT 21/21, 접근성 조작 관찰). 결함 2건(v2.0 배지, 기본 지정 토글) 재위임 1회로 수정 |
| 4 ● | RecordingSession · 녹음 경로 정리 | 2 | PASS | AC-4.1~4.3 PASS (UT 42/42), Level 3 PASS (리뷰 4회, 수정 위임 3회), AC-4.4 PASS (IAC 2버스, 간격 485틱, Logic 확인) |
| 5 | 스튜디오 재편 · 템플릿 선택기 · 메뉴바 | 3, 4 | PASS | AC-5.1~5.4 PASS (UT 48/48, 접근성 조작 관찰), AC-5.5 PASS (IAC 트리거 + 사용자 MPK mini IV 확인) |
| 6 | 첫 노트 감지 | 4, 5 | PASS | AC-6.1 PASS (UT 57/57 + IAC), AC-6.2 PASS, AC-6.3 PASS (M-6.1 MPK mini IV), AC-6.4 PASS (R-6.6 추가: 스튜디오·BPM 시트 자동 표시, 자동 저장·노트 없음에는 안 뜸) |
| 7 | 메트로놈 · 마디 정렬 · 볼륨 | 6 | PASS | AC-7.1~7.3 PASS (UT 64/64; IAC 3/4·120: 2.3초→768틱, 4.0초→960틱), AC-7.4 · 7.5 PASS (M-7.1 · M-7.2 사용자 확인). 출력 지연 70.6ms 측정, Logic 정렬 정상이라 보정하지 않음 |
| 8 | MPK mini IV 노브 실측 · 노브 BPM | 7 | PASS | 실측: DAW Port ch1 CC 24, 2의 보수 상대값(설계서 §4.4). AC-8.1 PASS (UT 72/72), AC-8.2 PASS (IAC CC 주입: ●, 40~240, 녹음 중 무시, 저장 BPM, 초기화). AC-8.3 PASS (M-8.2 사용자 확인) |
| 9 ● | 사운드폰트 엔진 | 4 | PASS | AC-9.1~9.3 PASS (UT 83/83), AC-9.4 PASS (S90ES 6 · GeneralUserGS 274 프리셋, 독립 파서와 일치), 참조 해석 3단계 · 메타 실제 파일 확인, AC-9.5 PASS (카드 "S90ES · R&B Soft" / "⚠ 폰트 없음 — DLS로 재생 (…)"), Level 3 PASS (리뷰 3회, U1 사용자 수용). R-9.10 재사용 유지. AC-9.6 · 9.7 PASS (M-9.1~9.3 사용자 확인, Nice-Instruments 뱅크 0~3 청취). §8.2 #3 · #7 · #8 확인 |
| 10 | 사운드폰트 화면 · 프리셋 선택 · 미리듣기 | 3, 9 | PASS | AC-10.1 PASS (목업 구성), AC-10.2 PASS (재스캔·대문자 확장자·깨진 파일 1개·하위 폴더 제외·폴더 없음 경고·카드 폴백), AC-10.3 PASS (GM 카테고리 16▸8, 비 GM 뱅크 헤더 · N:P; GM SF2 추가 뱅크 · 프리셋 1개는 UT), AC-10.4 PASS (폰트 변경 첫 프리셋, 버리기 복귀, 세션 중 안내). UT 93/93. AC-10.5 · 10.6 PASS (M-10.1 · M-10.2 사용자 확인). 링크 3개로 변경 (soundfonts4u 원 사이트 폐쇄, 사용자 결정) |
| 11 | MIDI 포트 입력 인디케이터 | 1 | PASS | AC-11.1 PASS (UT 99/99: 진입 연결 · 이탈 해제; IAC: 버스 1 노트만 점등 · 버스 2 Clock/Active Sensing 무시 · 200ms 후 소등 · 비활성 토글에서도 점등). AC-11.2 PASS (M-11.1: DAW 모드 건반=MIDI, 패드=MIDI+DAW, 노브=DAW / PLUGIN 모드 전부 MIDI+Plugin 동시). Task 11.2(F5 수정): AC-11.3 PASS (UT 103/103), AC-11.4 PASS (Plugin Port만 끔 → 다른 포트 유지 · 재시작 유지, 레거시 CC #77 대체 표시, 파일 접미사 포트 전체 이름). UT 109/109, Level 3 PASS (리뷰 3회, 수정 위임 2회). AC-11.5 PASS (M-11.2: PLUGIN 모드 · Plugin Port만 끔 → 노트 한 번씩 저장) |
| 12 | 박자표 | 7 | PASS | AC-12.1 PASS (UT 113/113; 실제 파일 FF 58 03 02 18 08, 3/4→4/4 편집 시 1바이트만 변경), AC-12.2 PASS (저장 · BPM·박자 시트 목업 일치, 악보 3/4 마디 분할). AC-12.3 PASS (M-12.1 Logic 3/4 · 4/4 확인) |
| 13 ● | 실시간 악보 | 5, 12 | PASS | AC-13.1 PASS (UT 145/145), AC-13.2 PASS (WebContent 누수 수정 후 60초 평탄 약 48MB, App +9MiB), AC-13.3 PASS (IAC 주입: 전체 창 화음 표시, 종료 후 파일명 최종 재렌더링 · PDF 활성, 실시간 창이 열린 채 파일 [악보]는 별도 파일 창). Level 3 PASS (리뷰 2회, 수정 위임 2회: 박자 0 나눗셈, 화음 재그룹핑, 파일 [악보] 경로, 히스토리 상한, 레거시 박자 보존). AC-13.4 PASS (M-13.1 사용자 확인: 미니 · 전체 기능 정상). PDF 한 줄 출력은 Task 14.2로 추가 |
| 14 | MusicXML 내보내기 | 12 | PASS | Task 14.1: AC-14.1 PASS (UT 148/148; 실제 파일 내보내기: xmllint 정상, 3/4 · 6마디, 마디별 성부 길이 합 일치, 마디 넘는 음 tie start/stop). 파일 악보 창에 버튼, 기본 파일명 = 녹음 파일명. AC-14.2 PASS (M-14.1 Logic에서 열림, 사용자 확인). Task 14.2: UT 154/154 (PDFKit 여백 검사 포함), 화면 붙임줄 확인, PDF A4 · 제목 · 줄 음자리표 · 줄 경계 반쪽 붙임줄 확인. 결함 2건 재위임(줄 정렬 · 줄 끝 마디선 · 세로 간격 → 정렬 줄 오른쪽 잘림). AC-14.3 · 14.4 PASS (M-14.2 사용자 확인: A4 2페이지, 여백 · 줄 끝 마디선 · 줄 음자리표 · 첫 줄 박자표 · 붙임줄 · 끝세로줄, 화면 한 줄 유지) |
| 15 | 노트 정리 | 14 | PASS | Task 15.1 로직 · 15.2 UI 구현. AC-15.1 PASS (UT 170/170: 격자 맞춤 · 짧은 음 한 칸 · 화음 모음 · 겹침 제거 · 손 분리 15/16반음 경계 · 원본 불변). AC-15.2 PASS (정리 → [원래대로] 표시 · 두 보표, 원래대로 → 한 보표, 16분 선택 즉시 적용 · score.cleanup.grid 저장, 닫고 다시 열면 기본 표시; 정리 상태 PDF 두 보표 A4 2페이지 · MusicXML staff 1/2 배분 90/115음 · 붙임줄 20). 실시간 창은 변경 없음(코드 범위). AC-15.3 PASS (M-15.1 사용자 수용 2026-12-11, 15반음 유지) |
| 16 ● | 지역화 · 검증 목록 · 릴리스 준비 | 1~15 | PASS | AC-16.1 PASS (영어 실행: 메뉴 · 스튜디오 · 설정 6탭 · 템플릿 편집기 · 악보 창 · BPM 시트에 앱 문구 한국어 0, 남은 한글은 사용자 템플릿 이름 · macOS 포트 이름). AC-16.2 PASS (설계서 §8.2 표 12항목 + 설계·구현 차이 표). R-16.3 2.0.0 (빌드 2), README · CHANGELOG. R-16.4 DMG (Release 유니버설, Apple Development 서명, create-dmg). AC-16.4 Level 3: 리뷰 3회 · 수정 위임 5회(fixA~E) — 3회차 High 2건은 사용자 결정(2026-12-11)으로 마지막 수정(fixE) 후 테스트 · 앱 확인으로 판정. UT 198/198, 앱 확인(녹음 중 Learn 비활성, IAC 녹음 저장, 버전 2.0.0). AC-16.3 PASS (M-16.1 사용자 확인: DMG 새 설치 · 첫 실행 · 녹음 · 저장 · 재생 · 악보). 템플릿 편집기 on/off 표기 → On/Off · 켬/끔 (사용자 피드백) |

## Phase 0 세부

| ID | 상태 | 근거 / 남은 일 |
|----|------|----------------|
| AC-0.1 | PASS | 2026-12-07 `codex:codex-rescue`로 위임 · 완료 대기 · 결과 수신 · `--resume` 세션 재사용 확인, 저장소 무변경 |
| AC-0.2 | PASS | `feature/v1.5` 로컬 · origin 모두 없음, `origin/v2.0` = `f1b1ef3` = 태그 `v1.0.1` (2026-12-07 push, `git ls-remote` 확인) |
| AC-0.3 | PASS | 6개 파일 모두 있음, 규칙 파일 간 중복 정리. 설계서 §9 ↔ PHASES.md 각 Phase `참조:` 줄의 "설계서 단계 N"으로 연결 (재판정 2026-12-07) |

## 알려진 문제

| 출처 | 심각도 | 내용 | 처리 |
|------|--------|------|------|
| Phase 4 (F5) | **해결 (Task 11.2, 2026-12-10)** | 표시 이름의 마지막 토큰이 같은 MIDI 포트는 한 소스로 합쳐진다 (v1.0부터). MPK mini IV는 모드에 따라 같은 입력을 두 포트(MIDI+DAW 또는 MIDI+Plugin)로 동시에 보내므로 노트가 중복 기록되고, 활성 토글도 합쳐진 이름 기준이라 한 포트만 끌 수 없다 | 소스를 포트 이름 전체로 구분, 포트별 토글 · 트리거 · 노브 |
| Phase 4 (R5) | Medium | 여러 기기 저장 중 일부 실패 후 재시도하면 앞서 쓴 파일이 번호 접미사로 중복 생성될 수 있다 | 보류 |
| Phase 4 | Medium | 템플릿 편집 직후(메인 반영 전) MIDI로 녹음을 시작하면 직전 템플릿 스냅샷을 쓸 수 있다 | Phase 5에서 해소 (선택·편집 시 콜백 스냅샷 동기 교체, UT 확인) |
| Phase 4 | Low | 정지 처리 뒤 늦게 도착한 정지 이전 타임스탬프 입력은 버린다 (v1.0과 같은 정책) | 수용 |
| v1.0부터 (§4.6) | High | 사운드폰트가 GeneralUser GS일 때 녹음 중 두 기기에서 노트가 들어오면 CoreAudio 렌더 스레드에서 EXC_BAD_ACCESS로 종료. 1.0.1에서도 재현, 내장 DLS에서는 재현 안 됨 (2026-12-08 IAC 시험) | 설계서 §4.6 "대책 없음" 결정. Phase 9에서 기본 DLS 전환 |
| Phase 4~ | Low | 복수 기기 녹음 시 스튜디오 목록에 기기별 파일이 같은 이름(접미사 없이) 두 줄로 보임 | 검토 필요 (v1 동작인지 확인) |
| Phase 8 | Low | 내용 변경 없이 템플릿을 [저장]하면 노브로 바꾼 BPM이 초기화되지 않음 (템플릿 재선택 시 초기화) | 수용 |
| Phase 9 (U1) | Low | 템플릿 전환 직후 사운드뱅크 로드(수 ms) 안에 녹음 시작 · 종료가 모두 끝나고 그 로드가 실패하면, 그 테이크 메타가 실제 들린 이전 음색이 아니라 DLS 폴백으로 기록됨. 노트 · 타이밍 영향 없음 | 사용자 수용 (2026-12-09, Level 3 리뷰 High → Low) |
| Phase 9 | Info | 폴더의 S90ES는 프리셋 6개 — Phase 10 "프리셋 1개" 화면 확인용 SF2가 없음. 비 GM 다중 프리셋 확인용으로 Nice-Steinway 권장 | Phase 10 전 준비 |
| Phase 10 | Low | 사운드폰트 폴더 안의 심볼릭 링크 .sf2는 "읽을 수 없는 파일"로 집계됨 (일반 파일 · 하드 링크는 정상) | 수용 |
| Phase 13 (L3) | Low | 마디선을 넘는 음의 붙임줄이 표시되지 않음 (v1 렌더러 동작, 실시간 · 파일 악보 공통) | 해결 (Task 14.2) |
| Phase 13 | Low | 악보 PDF가 한 줄로만 나옴 (v1 렌더러 동작) | 해결 (Task 14.2) |
| Phase 13 (L5) | Low | 실시간 피드 분기에서 원점 · 제외 확인을 녹음 경로와 중복 수행 (기능 영향 없음) | 보류 |
| Phase 13 | Low | 실시간 엔진에서 서로 다른 held key가 4,096개를 넘으면 일부 Note Off 짝이 어긋날 수 있음 | 수용 |
| Phase 16 (L3) | Low | 편집 파일 비교와 교체(rename) 사이 외부 쓰기 경쟁, 교체 중 프로세스 종료 시 일부 파일만 갱신, 편집 직전 권한 변경 유실, 같은 이름 다른 경로 편집 오류, Off 없는 음은 마지막 이벤트 tick에서 종료, BPM 편집 시트의 일반 저장 실패 문구 | 수용 |
| Phase 16 | Low | 기존 AudioEngine.swift:137 CFString 포인터 경고, quantizeTick UInt32 최대 tick 부근 오버플로 가능성 | 수용 |
| Phase 15 | 해결 | LiveScoreWindowTests 등 테스트 UserDefaults 정리 추가 (removePersistentDomain 후 빈 plist는 남음, 누적 1871개 삭제) | Phase 16 |
