# Plan: nand-ecc-subsystem

## 목표
NAND/SSD용 ECC 서브시스템 전체(채널 모델, LLR 생성, LDPC encoder/decoder, BCH 비교, read retry 정책)를 C로 구현해 golden이자 SW baseline으로 삼고, Zybo Z7-20의 ARM에서 프로파일한 뒤 모듈을 IP로 만들어 하나씩 오프로드해 측정한다. 정정 성능(FER 대 raw BER)과 throughput, ARM 대비 가속, 추정(Amdahl)과 end-to-end 실측의 차이를 낸다. 상세는 `brief.md`, 조사는 `survey/survey.md`.

## 로드맵
| 단계 | 내용 | 통과 기준 | 상태 |
|---|---|---|---|
| N0 | 서베이(G0): 오류 모델, SSD ECC, 공개 code 행렬, decoder 구조와 FPGA 사례, 범위 제안 | `survey/survey.md`, 출처 확인 구분 | 완료 (2026-11-24) |
| N1 | 범위와 시스템 스펙(G0): code 구성(QC-LDPC, 구성 알고리즘과 girth/rank 검증), 채널 모델과 LLR 형식, decoder 알고리즘과 고정소수점 형식의 후보, IP 분할과 자원 계산, HW/SW 인터페이스 초안, test data 계획, 측정 계획 | `spec/scope.md`, `spec/code.md`, `spec/channel.md`, 열린 결정 목록과 권고. 오케스트레이터 검토 후 확정 | 완료 (2026-11-25). 주 code `model/code/qc_m128.txt`: 4-cycle 0, girth 6, rank 1024, encoding 1,000/1,000 (수퍼바이저 재실행). 열린 결정 23개 확정(`spec/scope.md` 11절) |
| N2 | C 전체 구현(G1): code 생성기, encoder, 채널 모델(MLC 해석, TLC fit), LLR 생성, decoder(float BP/min-sum 참조, 고정소수점 layered min-sum), BCH, FER 시뮬레이터 | 외부 기준(CCSDS C2, 802.3an 행렬과 오픈소스 참조 구현)과 교차 검증, 자체 code의 FER 곡선, 단위 테스트 | 완료 (2026-11-27, G1). `make test` 49항목 PASS, 결정성 PASS, 고정소수점 독립 구현 대조 mismatch 0 (수퍼바이저 재실행). 외부 기준(802.3an, CCSDS C2, 오픈소스 참조 구현) 비교는 통계 오차 안(agent 보고, `spec/n2_results.md`). FER 1e-5 아래는 미확인 |
| N2b | 형식 평가: LLR 비트폭 4/5/6, 감지 레벨 수, normalized/offset min-sum 계수, iteration 수, 조기 종료 | 형식 결정과 근거(FER 손실 대 비용) | 완료 (2026-11-30). (6,6) 불안정의 원인 확인(layered APP 갱신에서 포화된 Q를 쓰면 정보가 두 번 지워짐), APP 갱신 규칙 EXACT 추가. `make test` 50항목 PASS, 대조 12구성 mismatch 0 (수퍼바이저 재실행). IP1 기본 형식 확정(`spec/scope.md` 결정 추가 2) |
| N3 | Test data(G2)와 ARM baseline 프로그램, 프로파일 방법 | `data/README.md`, baseline 실행 파일(사용자 보드 실행) | 준비 완료 (2026-11-30). `make test` 50 + 9 항목 PASS, 벡터 25개 checksum 재현, 호스트 테스트 20/20 (수퍼바이저 재실행). ARM 실행은 사용자 보드 대기(`fpga/README.md`) |
| N4 | IP(G3/G4): bottom-up, 모듈마다 golden 대비 mismatch 0. decoder(스케줄러와 메모리는 RTL, node datapath는 RTL 또는 HLS 비교), LLR 생성, encoder | 모듈별 회귀 통과 | 진행 중. 스펙 `spec/hierarchy.md`, `spec/ip1_arch.md`(결정 13절, 2026-11-30). 구현 순서 N4-0~N4-9는 `hierarchy.md`. N4-0 완료(2026-12-01): `make test` 전 단계 PASS, 회귀 78 run fails 0 (수퍼바이저 재실행). N4-1, N4-2 완료(2026-12-01): leaf 4종, 회귀 147 run fails 0, lint 경고 0 (수퍼바이저 재실행). N4-3, N4-4, N4-5 완료(2026-12-02): `cnu_array`, `vnu_array`, `dec_rom`, `dec_ctrl`, `et_unit`, 회귀 272 run fails 0, lint files 18 tops 14 경고 0, `make test` rc 0 (수퍼바이저 재실행). N4-6 완료(2026-12-02): `ldpc_dec_core` G4, 회귀 346 run fails 0, lint files 19 tops 15 경고 0 (수퍼바이저 재실행). N4-7 완료(2026-12-02): `llr_load`, `out_pack`, 회귀 381 run fails 0, lint files 21 tops 17 경고 0 (수퍼바이저 재실행). N4-8 완료(2026-12-02): `ldpc_dec_csr`, `ldpc_dec_top`, IP1 top G4, 회귀 416 run fails 0, lint files 23 tops 19 경고 0 (수퍼바이저 재실행). N4-9 완료(2026-12-04): 다이어그램 `diagrams/ip1_core.md`, `ip1_top.md`, viewer `viewer/dec_player.html`, 회귀 418 run fails 0, lint 경고 0 (수퍼바이저 재실행). IP1은 시뮬레이션 범위 완료(합성 수치 없음). N4-10 IP3 `ldpc_enc`(`spec/ip3_arch.md`), N4-11 IP2 `llr_gen`(`spec/ip2_arch.md`, IP1 top의 입력 형식 선택 포함) 완료(2026-12-08): 회귀 523 run fails 0, lint files 28 tops 24 경고 0 (수퍼바이저 재실행). N4-12 IP5 `chan_emu` stream core(`spec/ip5_arch.md`) 완료(2026-12-09): frame 단위 q mismatch 0, 회귀 565 run fails 0, lint files 33 경고 0, mutation 30/30 검출 (수퍼바이저 실행). 자원은 [추정] 6.5k~10k LUT로 초안보다 큼(G 축소안은 `ip5_arch.md` 7.2). N4-13 FER loop stream/제어 top `fer_loop`(`spec/fer_arch.md`: `sm_seed`, `dp_gen`, `fer_cmp`, `fer_loop`) 완료(2026-12-09): C `fer`와 frame 단위 mismatch 0(s32는 native `fer` 계수기와도 일치), 회귀 605 run fails 0, lint files 37 경고 0, mutation 31 중 30 검출 + 동치 1 (수퍼바이저 재실행). loop 전체 자원 [추정] 33k~45k LUT(XC7Z020의 62~85 %). 다음: N4-14 `fer_csr` + `fer_top`(AXI-Lite CSR: 표/LUT 창, `cfg_*`, 계수기 읽기, busy 중 쓰기 규칙, RTL 직접 작성). 통과 기준: AXI-Lite BFM으로 설정·실행·계수기 읽기 한 결과가 `fer_loop` TB와 같은 golden 비교에서 mismatch 0, busy 중 쓰기 규칙 검사, 회귀 전체 fails 0, lint 경고 0, mutation 전부 검출(동치는 근거 기록) |
| N5 | 시스템 통합(G5): AXI wrapper, 드라이버, 시스템 TB, Vivado/XSCT 스크립트 | 시스템 TB에서 golden과 일치, 사용자 빌드 요청 | 대기 |
| N6 | 보드 측정(G6, 사용자) | mismatch 0, 측정 표 | 대기 |
| N7 | 정리 | 문서, 다이어그램, viewer, `done/` 이동 | 대기 |

## 방침
- 라이선스는 eval 환경과 bm06만. Questa만 사용. Vivado는 사용자 실행.
- 외부 행렬과 데이터는 저장소에 넣지 않는다(받는 스크립트와 checksum만).
- 컨트롤러, 스케줄러, top, 버스 인터페이스는 RTL 직접 작성.
