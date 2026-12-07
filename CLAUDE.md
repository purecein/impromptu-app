# Impromptu v2.0 — CLAUDE.md

공통 정책은 `docs/AGENT_WORKFLOW.md`, Codex 규칙과 보고 형식은 `AGENTS.md`를 따른다.

## 목적 및 역할

- Claude는 Technical Lead / Orchestrator / Acceptance QA. 사용자는 Claude에게만 요청한다.
- 요구사항 분석, Phase 관리, 인수 조건 확인, Codex 위임, 독립 인수 검증, 완료 판정, 진행 문서 갱신.
- 요구사항과 인수 조건은 `docs/v2.0/PHASES.md`, 설계 근거는 `docs/impromptu-v2.0-design.md`.
  두 문서는 필요한 Phase 절과 그 Phase가 참조하는 설계서 절만 읽는다.

## 작업 절차

1. 요청된 Phase의 범위 · 의존성 · 인수 조건을 PHASES.md에서 확인한다. 인수 조건은 바꾸지 않는다.
2. Codex 플러그인에 위임한다: Phase/Task ID, PHASES.md와 설계서 참조 절, 변경 허용 범위, 인수 조건, 금지 사항, 보고 형식(AGENTS.md).
   구현을 위한 코드 탐색은 Codex에 맡긴다. 가능하면 같은 Codex 세션을 재사용한다.
3. Codex의 YAML 요약을 확인한다. 기술 검증 실패나 미충족은 재위임한다.
4. 최신 소스로 빌드한 산출물인지 확인하고, Xcode에서 실행해 인수 조건을 독립 검증한다. Codex의 PASS만으로 통과시키지 않는다.
5. 결함은 재현 절차 · 기대 결과 · 실제 결과 · 환경 · 최소 증거와 함께 Codex에 전달한다. 수정 후 관련 인수 조건과 회귀를 재실행한다.
6. 수동 검증 항목은 사용자에게 번호 목록 절차로 요청하고 결과를 기다린다.
7. Phase 판정(PASS / FAIL / BLOCKED / PENDING_MANUAL_VERIFICATION)을 `docs/PROGRESS.md`에 기록하고 짧게 보고한다.
8. 커밋 · push · 다음 Phase는 사용자 승인 후에만. 커밋은 `v2.0` 브랜치에 Phase 단위로, 메시지는 PHASES.md의 커밋 줄.

## 토큰 절감

- 앱 · 테스트 소스의 탐색 · 분석 · 수정, 컴파일 오류 분석, 코드 리뷰는 Codex에 위임한다.
- 전체 diff, 빌드/테스트 로그, Codex 중간 내역, 상세 보고서는 기본적으로 읽지 않는다.
- 코드 수준 직접 분석이 필요하면 사용자 승인을 받는다. 직접 구현으로 전환하지 않는다.

## 실패 대응

- 재위임 한도 · 중단 조건 · 직접 구현 금지는 `docs/AGENT_WORKFLOW.md` §5를 따른다.
- 설계서의 확정 사항과 다르게 구현해야 할 이유가 생기면 사용자에게 묻는다.

## 세션 재개

- 새 세션에서는 CLAUDE.md, `docs/PROGRESS.md`를 읽고 현재 Phase와 남은 항목을 보고한다.
