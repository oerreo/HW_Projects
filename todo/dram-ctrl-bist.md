# dram-ctrl-bist: DRAM 컨트롤러 + programmable MBIST / repair 서브시스템

상태: 후보 (2026-12-09 사용자 제안: "DRAM 관련 컨트롤러나 테스트 회로, DRAM BIST"). `memory-design-areas.md`의 C, D, E 항목을 하나의 시스템 프로젝트로 묶은 안.

## 동기
- 메모리 회사(DRAM 설계, DFT, controller IP)와 SoC 회사의 memory subsystem 직무에 직접 닿는 주제.
- 앞선 프로젝트(PQC 산술, PIM, NAND ECC)와 분야가 겹치지 않는 control 중심 설계: 명령 스케줄러와 timing 제약, 테스트 시퀀서, 수리 알고리즘.

## 난이도 판단
- 쉬운 부분: SRAM에 고정 March C-를 돌리는 BIST(교과서 수준, 며칠 분량). 이것만으로는 약하다.
- 깊이가 생기는 부분:
  1. DRAM 컨트롤러: 초기화 순서, refresh, bank별 timing 제약(tRCD, tRP, tRAS, tRC, tFAW, tWR, tRFC 등)을 지키는 명령 스케줄러, DFI 형태의 PHY 경계. 제약 위반 0을 protocol checker로 증명.
  2. programmable MBIST: March 요소를 micro-code로 적재하는 시퀀서, data background와 address 순서(fast-row / fast-column, 2^i jump), 고장 bitmap 수집.
  3. BIRA / repair: 여분 row/column 배정(일반 문제는 NP-complete, must-repair + 탐색 heuristic), 수리율과 면적의 trade-off. 수학적 내용이 있는 부분.
  4. DRAM 고유 고장: retention(refresh 주기 의존), row hammer(인접 row 활성 횟수), coupling. 완화 회로(활성 횟수 counter 기반 targeted refresh)까지 포함 가능.
  5. on-die ECC(SEC)와 scrub을 BIST와 함께 운용.

## 보드 제약과 축소 방법
- Zybo Z7-20의 DDR3는 PS에만 연결되어 있어 PL에서 실제 DRAM PHY를 다룰 수 없다. training(write leveling, read gate)은 실물 검증이 불가하므로 범위에서 뺀다.
- 대신 PL 안에 **DRAM 에뮬레이터**(BRAM 기반 array + timing 제약 검사기 + 고장 주입: stuck-at, coupling, retention, row hammer)를 두고 컨트롤러와 BIST를 그 위에서 돌린다. NAND 프로젝트의 채널 에뮬레이터와 같은 방식.
- 시스템 프로젝트 흐름: C golden(DRAM 모델 + 고장 모델 + March + BIRA) → ARM에서 SW 테스트 시간 측정 → PL로 오프로드 → 고장 검출률, 수리율, 테스트 시간 비교.

## RTL / HLS 분담
- 전부 control 중심이라 RTL 직접 작성이 본체(스케줄러, 시퀀서, 에뮬레이터, CSR). BIRA 탐색만 HLS와 RTL 비교 후보.

## test data 출처 후보
- JEDEC DDR 표준의 timing parameter(공개 datasheet의 speed bin 표), 공개 March 알고리즘의 고장 검출표(van de Goor), 공개 row hammer 측정 논문의 분포. 벤더 시뮬레이션 모델은 라이선스 확인 전에는 쓰지 않는다.

## 예상 산출물
- C golden과 고장 주입 모델, IP 3~4개(컨트롤러, 에뮬레이터, MBIST, BIRA), 보드 측정(테스트 시간, 검출률, 수리율), 문서와 viewer(명령 timeline 재생).

## 미정
- 대상 규격(DDR3 / DDR4 / LPDDR4 중 timing 모델 기준), array 축소 크기, row hammer 완화까지 넣을지.
