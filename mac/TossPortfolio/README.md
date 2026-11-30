# Toss 포트폴리오 (macOS, SwiftUI)

웹 앱(`client/` + `server/`)의 화면을 SwiftUI 네이티브 맥 앱으로 옮긴 **로컬 전용** 버전입니다.
Node 서버 없이 앱이 토스 Open API 를 직접 호출합니다. 배포용이 아닙니다.

## 요구 사항

- macOS 14+, Xcode 26+ (Swift 6.x toolchain, 언어 모드는 Swift 5)
- 레포 루트의 `.env` (웹 서버와 같은 파일): `TOSS_CLIENT_ID`, `TOSS_CLIENT_SECRET`, `TOSS_ACCOUNT_SEQ`(비어 있으면 첫 계좌 사용)
- **토스 Open API 허용 IP** 에 이 맥의 공인 IP 가 등록되어 있어야 합니다(아니면 `403 IP address not allowed`).

## 빌드 / 실행

```bash
cd mac/TossPortfolio
swift run                      # 개발 실행
./build-app.sh                 # dist/TossPortfolio.app 생성 (ad-hoc 서명)
./build-app.sh --install       # /Applications 로 복사
```

`.env` 경로는 빌드할 때 `Info.plist`(`TossEnvFile`)에 기록됩니다. 환경변수 `TOSS_ENV_FILE` 이나
`~/.config/toss-portfolio/.env` 로도 지정할 수 있습니다. 앱 안에 자격증명을 넣지 않습니다.

## 기능

| 영역 | 내용 |
|---|---|
| 포트폴리오 | 요약(주문가능·총계좌·총투자·손익), 보유 종목(숨기기), 미체결 주문(취소), 2초 갱신 |
| 차트 | 캔들(1·5·10·15·30분/일/주/월), 거래량, 평단·현재가선, 봉 마감 카운트다운, 0.5초 갱신 |
| 차트 부가 | 볼린저밴드·슈퍼트렌드·매물대, 미체결 주문선(드래그 정정), 그리기, 장 상태·지표 패널 |
| 주문폼 | 가격/수익률/금액 주문, 지정가·현재가·시장가, 비율 수량, 확인창 후 접수 |
| 호가창 | 토스형 3열 사다리, 체결강도, 가격 클릭 → 지정가 입력, 주문폼과 높이 분할 |
| 종목 검색 | 티커/한글·영문명 자동완성, 최근 검색, 마지막 종목 복원 |
| 단축키 | A/S, 1~5, W, `[` `]`, `/`, ⌥1~9 (입력창 포커스 중에는 무시) |
| 주문내역·알림 | 누적 주문 조회, 오늘 실현 손익(평균단가법), 접수/체결/취소 토스트·맥 알림 |
| 테마 | 시스템/라이트/다크 |

웹과 다르게: 주문 접수 전에 **확인창**을 띄우고, 주문 생성 요청은 5xx 에서 재시도하지 않습니다(중복 주문 방지).
**제외:** 백테스트, AI(브리핑·자동매매).

레이아웃은 창 폭에 반응합니다: ≥1320pt 3열(차트|주문+호가|포트폴리오), ≥900pt 2열, 그 아래는 탭.

## 검증용 CLI 옵션 (UI 없이 실행 후 종료, 주문은 절대 전송하지 않음)

```bash
APP=/Applications/TossPortfolio.app/Contents/MacOS/TossPortfolio
$APP --check                      # 포트폴리오 API 호출·매핑
$APP --check-chart AAPL           # 봉 단위별 캔들 조회·집계
$APP --check-order ZYBT           # 주문 페이로드 생성·계산 (전송 없음)
$APP --check-book AAPL            # 호가·체결·스프레드·체결강도
$APP --check-search 애플          # 종목 인덱스·검색 점수
$APP --check-history              # 누적 주문 조회 + 실현 손익 합성 검산
$APP --check-context AAPL         # 장 캘린더·경고·지표 불변식
$APP --check-poll AAPL            # 0.5초 폴링 응답시간·실패 실측
$APP --render-chart AAPL 5m out.png          # 차트 오프스크린 렌더
$APP --render-window 1440 880 out.png [tab]  # 전체 화면 렌더(레이아웃 검증)
```
