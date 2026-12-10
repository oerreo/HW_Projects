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
| N4 | IP(G3/G4): bottom-up, 모듈마다 golden 대비 mismatch 0. decoder(스케줄러와 메모리는 RTL, node datapath는 RTL 또는 HLS 비교), LLR 생성, encoder | 모듈별 회귀 통과 | 진행 중. 스펙 `spec/hierarchy.md`, `spec/ip1_arch.md`(결정 13절, 2026-11-30). 구현 순서 N4-0~N4-9는 `hierarchy.md`. N4-0 완료(2026-12-01): `make test` 전 단계 PASS, 회귀 78 run fails 0 (수퍼바이저 재실행). N4-1, N4-2 완료(2026-12-01): leaf 4종, 회귀 147 run fails 0, lint 경고 0 (수퍼바이저 재실행). N4-3, N4-4, N4-5 완료(2026-12-02): `cnu_array`, `vnu_array`, `dec_rom`, `dec_ctrl`, `et_unit`, 회귀 272 run fails 0, lint files 18 tops 14 경고 0, `make test` rc 0 (수퍼바이저 재실행). N4-6 완료(2026-12-02): `ldpc_dec_core` G4, 회귀 346 run fails 0, lint files 19 tops 15 경고 0 (수퍼바이저 재실행). N4-7 완료(2026-12-02): `llr_load`, `out_pack`, 회귀 381 run fails 0, lint files 21 tops 17 경고 0 (수퍼바이저 재실행). N4-8 완료(2026-12-02): `ldpc_dec_csr`, `ldpc_dec_top`, IP1 top G4, 회귀 416 run fails 0, lint files 23 tops 19 경고 0 (수퍼바이저 재실행). N4-9 완료(2026-12-04): 다이어그램 `diagrams/ip1_core.md`, `ip1_top.md`, viewer `viewer/dec_player.html`, 회귀 418 run fails 0, lint 경고 0 (수퍼바이저 재실행). IP1은 시뮬레이션 범위 완료(합성 수치 없음). N4-10 IP3 `ldpc_enc`(`spec/ip3_arch.md`), N4-11 IP2 `llr_gen`(`spec/ip2_arch.md`, IP1 top의 입력 형식 선택 포함) 완료(2026-12-08): 회귀 523 run fails 0, lint files 28 tops 24 경고 0 (수퍼바이저 재실행). N4-12 IP5 `chan_emu` stream core(`spec/ip5_arch.md`) 완료(2026-12-09): frame 단위 q mismatch 0, 회귀 565 run fails 0, lint files 33 경고 0, mutation 30/30 검출 (수퍼바이저 실행). 자원은 [추정] 6.5k~10k LUT로 초안보다 큼(G 축소안은 `ip5_arch.md` 7.2). N4-13 FER loop stream/제어 top `fer_loop`(`spec/fer_arch.md`: `sm_seed`, `dp_gen`, `fer_cmp`, `fer_loop`) 완료(2026-12-09): C `fer`와 frame 단위 mismatch 0(s32는 native `fer` 계수기와도 일치), 회귀 605 run fails 0, lint files 37 경고 0, mutation 31 중 30 검출 + 동치 1 (수퍼바이저 재실행). loop 전체 자원 [추정] 33k~45k LUT(XC7Z020의 62~85 %). N4-14 완료(2026-12-09): `fer_csr` + `fer_top`, 회귀 623 run fails 0, lint files 39 경고 0, mutation 24/24 검출, 검수에서 done_sticky 우선순위 수정 (수퍼바이저 재실행). N4 시뮬레이션 범위 완료, 다음 N5 |
| N5 | 시스템 통합(G5): AXI wrapper, 드라이버, 시스템 TB, Vivado/XSCT 스크립트 | 시스템 TB에서 golden과 일치, 사용자 빌드 요청 | 진행 중(2026-12-09 계획, 아래 "N5 sub job") |
| N6 | 보드 측정(G6, 사용자) | mismatch 0, 측정 표 | 대기 |
| N7 | 정리 | 문서, 다이어그램, viewer, `done/` 이동 | 대기 |

## 방침
- 라이선스는 eval 환경과 bm06만. Questa만 사용. Vivado는 사용자 실행.
- 외부 행렬과 데이터는 저장소에 넣지 않는다(받는 스크립트와 checksum만).
- 컨트롤러, 스케줄러, top, 버스 인터페이스는 RTL 직접 작성.

## N5 sub job (2026-12-09 계획)
결정(오케스트레이터): 보드 빌드는 둘로 나눈다. FER loop 전체가 XC7Z020의 62~85 % [추정]라 세 top을 한 bitstream에 넣지 않는다.
- **빌드 A**(workload A, DDR batch): `ldpc_dec_top`(IP2 포함) + `ldpc_enc_top`. GP0 AXI4-Lite로 CSR, HP0(decoder)과 HP1(encoder)에 각 IP의 AXI master를 직접 연결, irq 2개.
- **빌드 F**(workload B, FER 깊이): `fer_top` 하나. GP0 AXI4-Lite, irq 1개, DDR 경로 없음.
- 보드의 bit-exact 확인: 빌드 A는 codeword별 출력이 golden과 일치. 빌드 F는 frame 결과를 CSR로 읽지 않으므로, 짧은 run(같은 seed, ARM에서 `fer.c` 루프를 다시 돌릴 수 있는 frame 수)의 계수기 전부가 C와 일치하는 것으로 확인하고 긴 run은 계수만 쓴다.

| # | 내용 | 산출물 | 통과 기준 | 상태 |
|---|---|---|---|---|
| N5-1 | 시스템 스펙과 드라이버, 시스템 TB. 스펙: 두 빌드의 block 구성, 주소 맵, clock/reset/irq, 드라이버 API와 호출 순서, 측정 분해(pl / mv / call, `measure.md`), 로그 형식. 드라이버와 시스템 프로그램은 bare-metal C(hal 계층으로 보드/호스트/시뮬레이션 분리). 시스템 TB는 실제 top RTL + AXI-Lite BFM + AXI slave memory model 위에서 **드라이버 C 코드 자체를 DPI로 실행**(어려우면 근거를 적고 드라이버와 같은 순서의 SV sequence + 호스트 C 레지스터 모델로 대체) | `spec/system.md`, `fpga/sys/sw/`, `tb/sys_a`, `tb/sys_f`, cfg | 빌드 A: encode → 채널(golden) → LLR/구간 index → decode의 codeword별 출력이 golden과 mismatch 0(t8, s32, m128, 입력 형식 0/1/2, batch 여러 크기). 빌드 F: 표와 LUT 적재, run, 계수기 읽기가 `fer.c`와 일치. 회귀 전체 fails 0, lint 0, 새 TB에 watchdog. 호스트 테스트 PASS | 완료 (2026-12-09). 회귀 652 run fails 0, lint 경고 0, 호스트 테스트 16항목 PASS (수퍼바이저 재실행). 드라이버 C의 DPI co-sim 성사 |
| N5-2 | Vivado와 XSCT 스크립트(사용자 실행용, 이 서버에서 실행하지 않음): 빌드 A/F의 project/BD Tcl, Verilog wrapper, XDC, filelist, `xsct_build.tcl`, 실행 안내와 돌려받을 것 | `fpga/sys/*.tcl`, `fpga/sys/src/`, `fpga/sys/README.md` | filelist가 회귀의 RTL 목록과 일치(스크립트로 검사), wrapper가 lint 통과, 문서에 미검증 항목(UNVERIFIED) 명시 | 완료 (2026-12-09). wrapper lint 8구성 경고 0, filelist 검사 25항목 PASS, Tcl stub 검사 45 run PASS (수퍼바이저 재실행). Vivado/XSCT 실행은 없음 |
| N5-3 | 수퍼바이저 검수, 다이어그램 1쪽(system) 갱신, 로그와 Notion, 사용자에게 빌드 요청 | `log.md`, Notion | 회귀와 호스트 테스트 재실행 결과 확인 | 완료(2026-12-09). 사용자 빌드 요청함(`fpga/sys/README.md` 3절), `FER_P=64` 대안은 `fer_top` run으로 확인 |
