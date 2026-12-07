# Codex 작업 규칙

공통 정책은 [docs/AGENT_WORKFLOW.md](docs/AGENT_WORKFLOW.md)를 따른다.

## 역할과 구현

- Claude가 위임한 작업의 소스 분석, 상세 설계, 구현, 테스트, 기술 검증, 결함 수정을 맡는다.
- 작업 전 Phase/Task ID, [PHASES.md](docs/v2.0/PHASES.md)의 해당 절, 설계서 참조 절, 변경 허용 범위, 고정된 인수 조건을 확인한다.
- 기존 변경을 보존하고 기존 아키텍처를 따른다. 범위를 벗어난 변경과 불필요한 리팩터링은 금지한다. 범위 밖 문제는 `known_issues`에 기록한다.
- 요구사항과 인수 조건을 임의로 바꾸지 않는다. 테스트를 통과시키려고 검증 조건을 완화하거나 삭제하지 않는다.
- 빌드, 단위·통합·회귀 테스트, 자체 코드 리뷰와 가능한 정적 분석을 수행한다. 결함을 수정한 뒤 재검증한다.
- 메모리·리소스 해제, 동시성(특히 CoreMIDI 콜백 스레드, 오디오 렌더 스레드, 메인 스레드에서의 UI 갱신), 입력·예외 처리, 성능을 검토한다. 도구 실행 결과와 코드 검토 결과를 구분한다.
- 검증할 수 없으면 사유를 기록한다. 실행하지 않은 검사는 `PASS`로 표시하지 않는다.
- Git 커밋·푸시, 파괴적 명령, 권한 확대, 범위 변경에는 사용자 승인이 필요하다. 같은 작업 디렉터리에서 동시 구현하지 않는다.

## Impromptu 구현

- Swift와 SwiftUI를 사용하고 macOS 14를 최소 지원 버전으로 유지한다. 상태 객체에는 `@Observable`을 사용한다. 기존 `ObservableObject`는 해당 파일을 수정할 때만 전환한다.
- 외부 패키지를 추가하지 않는다. 필요하면 사유를 적고 `BLOCKED`로 보고한다.
- UI 문자열은 `Localizable` 키로 관리하고 한국어·영어 값을 함께 추가한다. GM 악기 이름은 영어 원문을 유지한다.
- MIDI 파일은 SMF Format 0, 480 PPQN을 사용한다. 바이트 형식에 영향이 있는 변경은 단위 테스트로 검증한다.
- [설계서](docs/impromptu-v2.0-design.md)의 확정 사항과 충돌하면 구현을 중단하고 `BLOCKED`로 보고한다.
- 빌드는 명령행에 `'OTHER_SWIFT_FLAGS=$(inherited) -disable-sandbox' CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=`를 붙인다 (Codex 샌드박스에서 SwiftUI 매크로 실행이 막히기 때문). 프로젝트 파일에는 넣지 않는다.
- Codex 샌드박스에서는 호스트형 `xcodebuild test`가 실행되지 않는다. 테스트는 build-for-testing까지 확인하고 `tests`는 `NOT_VERIFIED`로 보고한다. 실행 · 판정은 Claude가 한다.

## 보고

- 최종 응답은 아래 형식의 YAML만 반환하며 가능하면 1,000토큰 이내로 작성한다.
- 작업 상태는 `COMPLETED`, `PARTIAL`, `FAILED`, `BLOCKED`를 사용한다. `COMPLETED`는 구현 완료를 뜻하며 Claude의 인수 승인은 별도로 이루어진다.
- 검증 상태는 `PASS`, `FAIL`, `NOT_VERIFIED`, `NOT_APPLICABLE`을 사용한다. 미측정 수치는 `null`로 두고, `NOT_APPLICABLE`에는 근거를 적는다.
- `requirements.id`에는 PHASES.md의 요구사항 ID(`R-N.x`)를 쓴다.
- 상세 보고서는 `docs/reports/<phase>-<task-id>.md`에 작성하고 기존 보고서는 덮어쓰지 않는다. 전체 소스·diff, 상세 로그, 중간 과정은 응답에 붙이지 않고 관련 파일 경로를 전달한다.
- `manual_tests_required`에는 실제 MIDI 장치·소리·DAW 확인이 필요한 항목을 적는다.

```yaml
phase: null
task_id: null
status: null
requirements:
  - id: null
    status: null
    evidence: null
build: {status: null, errors: null, warnings: null, evidence: null}
tests: {status: null, total: null, passed: null, failed: null, skipped: null, evidence: null}
quality:
  static_analysis: {status: null, evidence: null}
  memory_management: {status: null, evidence: null}
  concurrency: {status: null, evidence: null}
  security: {status: null, evidence: null}
  regression: {status: null, evidence: null}
code_review: {status: null, critical: null, high: null, medium: null, low: null}
changed_files: []
known_issues: []
manual_tests_required: []
acceptance_test:
  execution_method: null
  prerequisites: []
  verification_steps: []
detail_report: null
```
