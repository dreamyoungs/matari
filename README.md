# MATARI

MATARI는 macOS 메뉴바에서 Codex 사용 한도, Codex와 Antigravity 데스크톱의 로컬 토큰 사용량,
그리고 Mac의 시스템 상태를 보여주는 읽기 전용 앱입니다.

> [!IMPORTANT]
> MATARI는 비공식 커뮤니티 프로젝트이며 OpenAI가 개발·보증하거나 지원하는 제품이
> 아닙니다. Codex의 로컬 JSONL 내부 형식은 안정된 공개 API가 아니므로 향후 변경될 수
> 있습니다.

## 요구 사항

- macOS 13 이상
- Xcode 16 이상
- Codex Desktop 또는 CLI의 로컬 세션 기록
- 계정 잔여율 자동 조회: 호환되는 Codex 실행 파일과 기존 ChatGPT 로그인

계정 잔여율은 앱 시작·30분 간격·수동 갱신·잠자기 복귀 시 조회합니다.
같은 응답에서 계정 크레딧 잔액과 사용 가능한 리셋권 수, 가장 가까운 리셋권 만료일도 표시합니다.
조회가 실패해도 기존 관측값과 로컬 토큰 집계는 유지합니다.
자세한 동작은 [주기 조회 설계](docs/quota-polling.ko.md)를 참고하세요.

메뉴바 팝업과 독립창 모두 Codex, Antigravity, 내 컴퓨터 순서로 3열을 표시합니다.
너비는 최대 1020pt, 높이는 최대 640pt이며 현재 모니터에 맞춰 줄어듭니다.
헤더·하단은 고정하고 긴 본문은 각 열에서 스크롤합니다.
앵커 버튼으로 독립창을 열면 기본적으로 다른 창 뒤로 보낼 수 있습니다.
앵커 왼쪽의 압정 버튼으로 ‘항상 위에 표시’를 켜거나 끌 수 있으며, 다음 실행에도 선택이 유지됩니다.

Antigravity 열은 이 Mac의 데스크톱 대화 로그에서 완료된 모델 응답을 집계합니다.
오늘(한국 시간 자정부터)과 최근 7일(168시간)의 합계에 입력·캐시 읽기·출력 토큰을 포함합니다.
Antigravity 잔여율과 초기화 시각은 별도로 설치하고 로그인한 Antigravity CLI(`agy`)에서 확인합니다.
마타리는 갱신할 때마다 CLI의 `/usage`를 한 번 실행합니다.
각 모델 그룹의 5시간·주간 잔여율 추이를 최근 2일 범위에서 선택해 볼 수 있습니다.
갱신에 실패하면 마지막 확인값과 확인 시각을 표시하고, 초기화 시각이 지난 잔여율은 새 확인을 기다립니다.
CLI 로그인 계정의 관측값으로 추이를 시작합니다.

메뉴바에는 Codex, Antigravity Gemini, Antigravity ETC(Claude·GPT)를 순서대로 표시합니다.
각 항목은 유효한 한도 중 가장 낮은 잔여율을 사용합니다.

## 이 Mac의 시스템 상태

사용량 패널에서 전체 Mac의 CPU 사용률, 메모리 사용량, 발열 상태, 읽을 수 있는 온도와 팬 RPM을
함께 표시합니다. 패널이 보일 때만 3초마다 수집하며, CPU는 첫 구간 측정 후 표시합니다.
메모리는 회수 가능한 페이지를 제외한 앱·유선·압축 메모리의 합계입니다.

온도는 부품별 유효 센서의 최고값으로 요약하고 펼치면 센서별 값을 표시합니다. 확인된 Intel 및
Apple M1~M5 센서 키는 CPU·GPU·메인보드로 분류하고, 그 밖의 항목은 미분류로 키 그대로 표시합니다.
SMC 온도 항목에는 가공된 값 등이 포함될 수 있으므로 항목 수가 물리 센서 개수를 뜻하지는 않습니다.
센서는 코어별 온도와 일치하지 않을 수 있으며 보드 센서가 없는 모델도 있습니다.
온도·팬은 비공개 AppleSMC 인터페이스를 읽으므로 기종·macOS에 따라 제공되지 않을 수 있습니다.
CPU 온도는 참고용으로 80°C 미만 보통(초록), 80°C 이상 90°C 미만 따뜻함(노랑),
90°C 이상 100°C 이하 높음(주황), 100°C 초과 매우 높음(빨강)으로 표시합니다.
이는 Apple의 안전 한계나 고장 판정 기준이 아니며 macOS 발열 상태와 별개입니다.
GPU·보드·미분류 온도에는 CPU 기준을 적용하지 않습니다.
팬 개수는 펌웨어에서 읽으며, 0개와 읽기 실패를 구분합니다. 팬 속도 제어는 하지 않습니다.
수치는 Codex 프로세스만의 사용량이 아니며 저장·전송하지 않습니다.

## 실행

Xcode에서 `Matari.xcodeproj`를 열고 `MATARI` scheme을 실행합니다. 앱은 Dock에 나타나지 않으며 화면 상단 메뉴바에 MATARI 심볼과 현재 잔여율을 표시합니다.

터미널에서 검증용 Release 빌드를 만들려면:

```sh
./scripts/build-release.sh
```

생성 위치:

```text
.build/ReleaseDerivedData/Build/Products/Release/MATARI.app
```

스크립트는 로컬 실행 검증을 위해 앱에 ad-hoc 서명을 적용합니다. 외부 배포에는 Apple Developer 인증서와 notarization 설정이 별도로 필요합니다.

로컬 CODEX_HOME 호환성 smoke test:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift run matari-smoke
```

smoke 도구는 파일 수와 파생 숫자만 출력하며 원본 대화, 프롬프트, 응답 또는 tool payload를 출력하지 않습니다.

## 개인정보와 데이터 범위

- `$CODEX_HOME/sessions`와 `$CODEX_HOME/archived_sessions`를 읽기 전용으로 확인합니다.
- `session_meta`와 `token_count`에서 필요한 식별·숫자 필드만 파싱합니다.
- 원본 JSONL, 대화 본문 및 인증 정보는 MATARI 데이터베이스에 저장하지 않습니다.
- quota는 계정 전체 사용량일 수 있지만 토큰 합계는 현재 Mac의 로컬 관측값입니다.
- 오늘·최근 7일의 API Standard 환산액은 이 Mac의 모델별 토큰을 기준으로 계산합니다.
  최근 7일은 현재 시각부터 과거 168시간이며, 오늘은 한국 시간 자정부터입니다.
  실제 청구액·크레딧 차감액이 아니며 미확인 모델·요청은 미산정으로 표시합니다.
  적용 기준은 [기술 설계 §22](docs/technical-design-v0.1.ko.md#22-api-환산액-2026-09-30)를 참고하세요.

자세한 내용은 [개인정보 안내](PRIVACY.md)와 [보안 정책](SECURITY.md)을 참고하세요.

## 기여하기

작은 버그 수정, telemetry schema 호환성 검증, 접근성 개선과 보안 리뷰를 환영합니다.
[CONTRIBUTING.md](CONTRIBUTING.md)의 개발·검증 절차를 먼저 확인해 주세요.
[행동 강령](CODE_OF_CONDUCT.md)은 issue, pull request와 프로젝트 커뮤니티 공간에 모두
적용됩니다.

저장소 공개와 공식 바이너리 배포는 별개의 단계입니다. 유지관리 절차는
[공개·릴리스 체크리스트](docs/public-release-checklist.ko.md)에 정리되어 있습니다.

## 라이선스와 상표

MATARI의 source code와 문서는 별도 표기가 없는 한 [Apache License 2.0](LICENSE)으로
공개됩니다. `OpenAI`와 `Codex`는 각 권리자의 상표이며, 이 저장소의 라이선스는 해당
상표에 대한 권리를 부여하지 않습니다. 메뉴바 아이콘은 OpenAI의 Codex 확장과
Google의 공식 Antigravity 프레스 자산에서 가져왔습니다.

## 문서

- [제품 기획](docs/product-plan-v0.1.ko.md)
- [UX 상태 명세](docs/ux-state-spec-v0.1.ko.md)
- [텔레메트리 실험 기록](docs/telemetry-experiments-v0.1.ko.md)
- [기술 설계](docs/technical-design-v0.1.ko.md)
- [변경 기록](CHANGELOG.md)
