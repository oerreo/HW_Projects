# Log: nand-ecc-subsystem

## 2026-11-25: 프로젝트 시작  [notion: synced]
- `todo/`의 brief와 서베이를 `progress/3_nand-ecc-subsystem/docs/`로 옮기고 로드맵(`plan.md`)을 만듦.
- 결정(오케스트레이터): `llm-pim-soc`와 `pqc-ntt-ip`가 사용자 보드 실행을 기다리는 동안 병행한다. 근거: 프로젝트 순서는 2026-11-18 사용자 결정(llm-pim-soc 다음 nand-ecc-subsystem), 앞 프로젝트에 시뮬레이션으로 남은 일이 없음.
- 서베이 요약과 잠정 결정은 `brief.md` "사전 조사" 절.
- 다음: N1(범위와 시스템 스펙).

## 2026-11-25: N1 범위와 시스템 스펙 (G0)  [notion: synced]
- 한 일(hw-worker): `spec/code.md`와 code 구성/검증 스크립트(`model/tools/gen.py`, `chk.py`, `qclib.py`), shift 표 3개(`model/code/`: 주 code Z 128, 축소판 Z 32, 4x12 Z 8). `spec/channel.md`(MLC 해석 모델, 3D TLC fit 표, soft read와 LLR LUT, 정수 표 기반 난수). `spec/scope.md`(C 구성, decoder 형식 후보, IP 분할, 인터페이스, 자원 계산, test data, 측정 계획, 열린 결정 23개). `spec/s1calc.py`.
- 결과 [측정, 수퍼바이저 재실행 `chk.py`]: 주 code (9216, 8192), 8 x 72 base, Z 128: 4-cycle 0, girth 6(6-cycle 54,528), GF(2) rank 1024, rate 0.8889, random 정보 1,000개 encoding 후 H c = 0 1,000/1,000, 한 bit 뒤집기 검출 1,000/1,000, layer 안 열 충돌 없음. 축소판 2개도 PASS.
- agent 보고: seed 1~32 탐색에서 base 6-cycle 426이 최소(seed 20). 같은 base의 Z 16은 구성 실패(존재 불가 증명은 아님). 재현성 확인(sha256 일치).
- [계산, 100 MHz 가정, 합성 전]: iteration당 273 cycle(열 순서를 읽기/쓰기로 나눠 stall 0), 10 iteration 2,771 cycle = 정보 296 Mbps. BRAM36 42/140. LUT는 [추정] 시스템 27k~40k. BCH 비교 기준 GF(2^14), t = 73, (9207, 8192). PL 채널 에뮬레이터 36k~87k codeword/s.
- 결정(오케스트레이터): 열린 결정 23개를 권고대로 확정(`spec/scope.md` 11절). girth 6은 조건부 수용(N2 FER에서 error floor가 1e-5 위에 보이면 code 구성을 다시 연다).
- 미확인: 이 code의 최소 거리와 trapping set, FER(아직 한 번도 돌리지 않음), TLC fit 표의 다른 P/E·retention 격자 값(서베이에 없음), 외부 파일의 재배포 조건, 자원 수치 전부(합성 전).
- 다음: N2(C 전체 구현, G1).

## 2026-11-27: N2 C 전체 구현 (G1)  [notion: synced]
- 한 일(hw-worker): `model/src`(code loader, encoder, 채널 모델 TLC/MLC, 감지, LLR, float 참조 decoder(SPA flooding/layered, NMS/OMS), 고정소수점 layered min-sum, BCH GF(2^14) t 73, read retry 정책), FER 시뮬레이터와 도구, `docs/spec/numeric.md`(고정소수점 bit-exact 규칙), `docs/spec/n2_results.md`, `data/`(받는 스크립트, checksum, 문헌 parameter 표).
- 결과 [측정, 수퍼바이저 재실행]: `make test` 49항목 failed 0, 결정성 PASS(checkpoint 재시작 포함), 고정소수점 C 대 독립 Python 구현의 kernel 경계 값 대조 8구성 mismatch 0.
- 외부 기준 비교(agent 보고, `n2_results.md`): 802.3an (2048,1723)과 CCSDS C2 (8176,7156)를 같은 decoder로 복호해 오픈소스 참조 구현(직접 빌드)과 공개 참조 곡선에 비교. 비교 약 25개가 통계 오차 안. 4.0 dB 부근(FER 1e-4~1e-5)의 차이는 모두 이 구현이 약간 좋은 방향(z -1.1~-2.2)이며 원인은 확인하지 않음.
- 자체 code FER(agent 보고): AWGN 3.8 dB 5.4e-3, 4.0 dB 1.4e-5(오류 1개). NAND(TLC fit, P/E 3000, 30일, LSB page, (6,7,8)): FER 1e-2가 되는 raw BER이 hard 7.2e-3, +2 1.05e-2, +4 1.35e-2, +6 1.55e-2. raw BER 5.43e-3에서 BCH 7.2e-4 대 LDPC hard 2.6e-5(오류 2개). 낮은 FER 점은 오류 수가 50개 기준에 못 미침(0~22개).
- 발견: 고정소수점 (6,6,8)과 (5,6,7)은 FER이 2e-3~1e-2에서 내려가지 않고 undetected 오류가 다수(AWGN 4.2 dB에서 오류 961개 중 591개). (6,7,8)은 같은 조건에서 오류 0. C와 Python이 그 frame에서도 값 단위로 같아 구현 오류가 아니라 포화 규칙의 성질로 판단. 메커니즘은 미분석.
- 결정(오케스트레이터): 형식 후보를 w_m = w_ch + 1, w_a = w_m + 1로 변경, 기본 (6,7,8). undetected 수를 평가 지표에 추가. 메커니즘 분석을 N2b에 포함(`spec/scope.md` 결정 추가).
- 프로파일 [측정, PC]: hard 0.75 ms/codeword(decoder 84%), +6 soft 1.79 ms(decoder 94%). BCH 복호 0.89 ms.
- 미확인: FER 1e-5 아래(error floor), MLC 모델과 MSB/CSB page의 곡선, read retry 정책의 곡선, 참조 구현과의 frame 단위 비교, 외부 파일의 재배포 조건(저장소에 넣지 않음).
- 기록상 주의: N2 파일 대부분은 검수 전에 문서 커밋 `ddcc0d9`에 함께 들어갔다(오케스트레이터가 `git add -A`로 범위를 넓게 잡은 실수). 검수는 이 항목의 재실행으로 사후에 했다. 함께 들어간 `__pycache__`는 제거.
- 다음: N2b(형식 평가와 (6,6) 불안정 분석), N3(ARM baseline).

## 2026-11-30: N2b 형식 평가와 (6,6) 불안정의 원인  [notion: synced]
- 원인(hw-worker, 값 수준 추적과 변형 실험): layered 갱신에서 `APP = sat_a(sat_m(APP - R_old) + R_new)`를 쓰면, Q가 포화된 edge에서 잘린 양(다른 layer들의 R 기여)을 그 layer들이 자기 차례에 다시 빼서 저장 APP이 `ch + ΣR`보다 작아진다. 포화 영역에서 한 check의 R이 약해지면 |Q|가 무너지고 그것이 이웃 약 33개의 R을 낮추는 되먹임으로 한 iteration에 수천 비트가 뒤집힌다. 추적 예(AWGN 4.2 dB): 오류 수 75, 27, 4, 1, 6, 8,200. 맞는 비트의 정확한 값은 85에서 48로 양수인데 저장 APP은 51에서 -3으로 내려감.
- 변형 실험(agent 보고, FE(undetected), AWGN 20,000 frame / NAND hard 5,000 frame): 기준 (6,6,8) 132(76) / 391(108). 포화 전 차이로 갱신(EXACT) 0 / 0. 고정소수점 flooding 0 / 0. 포화 대칭 방식, 반올림 방식은 무관. undetected 11개는 모두 보낸 codeword와 거리 8,192(정보 비트 전체 반전 codeword).
- (6,7,8) SAT도 같은 메커니즘을 가짐: 조기 종료 없이 40 iteration을 돌리면 맞게 수렴한 frame의 16~92%가 무너짐. EXACT는 0~2개.
- 구현: `dec_fix`에 `aupd`(0 SAT, 1 EXACT) 추가, `numeric.md` 4절 갱신, 독립 Python 구현과 대조 구성 12개. `fer.c`의 checkpoint 경쟁 버그 수정(중단 조건 두 개가 같은 frame에서 걸리면 재개 실행이 frame 하나를 더 처리).
- 결과 [측정, 수퍼바이저 재실행]: `make test` 50항목 failed 0, 결정성 PASS, 대조 12구성 mismatch 0. 새 항목: SAT (6,6,8) 오류 17(undetected 3), EXACT (6,6,7) 0.
- 형식 평가(agent 보고, TLC P/E 3000, 30일, LSB): FER 1e-4 근처 오류 수(약 32만~38만 frame): hard에서 float 36, (6,7,8) EXACT 39, SAT 46, (5,6,7) 99, (4,5,6) 116. +6 soft에서 float 46, (6,7,8) EXACT 50, SAT 63, (5,6,7) 55, (4,5,6) 252. iteration 상한 10은 상한 20 대비 FER 2.4~5.3배. 오류 50개 미달인 점 있음(39, 32).
- read retry(agent 보고, 자체 knob으로 경계 약 2 step 이동): raw BER 9.2e-3에서 평균 read 1.55, 1.33e-2에서 5.06(FER 0 / 15,458), 1.55e-2에서 FER 7.6e-5, 2.0e-2에서 0.44.
- 결정(오케스트레이터): EXACT를 기본 규칙으로, IP1 기본 형식 (6,7,8), NMS 12/16, ET-A, 상한 레지스터 기본 20(`spec/scope.md` 결정 추가 2). BRAM36 [계산] 44.
- 미확인: FER 1e-5 아래, 차수 2 열 실패 모드의 값 수준 추적, NAND frame에서 SAT 붕괴의 값 수준 추적, MSB/CSB page와 MLC 모델의 곡선, LUT 불일치 실험, offset을 모르는 상태의 read retry 탐색.
- 다음: N3(test data 정리와 ARM baseline 프로그램), N4 시작 전 hierarchy 스펙.

## 2026-11-30: N3 test data(G2)와 ARM baseline 프로그램  [notion: synced]
- 한 일(hw-worker): golden kernel 경계 API(`model/src/gapi.c`: layer 단위, CNU, shifter, decoder 전체, DPI 형 대응 표), 벡터 생성기와 세트 25개(방향성 13종, random, 표 2종. 파일은 커밋하지 않고 checksum만), `data/README.md`(외부, 방향성, random 세 종류), ARM bare-metal baseline 프로그램 `fpga/sw/`(기능 검사와 kernel별 프로파일, 조건 H1~H3, S1~S3), 호스트 테스트, XSCT 스크립트, `fpga/README.md`, `docs/spec/measure.md`.
- 결과 [측정, 수퍼바이저 재실행]: `make test` 기존 50항목과 새 API 9항목 failed 0, 결정성 PASS, 대조 PASS, 벡터 25개가 커밋된 checksum과 일치. 호스트 테스트 `HOSTTEST items=20 fail=0`.
- agent 보고: 64비트와 `-m32` 6조건 frame 비교 3,900개 mismatch 0, 결함 주입 3종 검출, XSCT stub 15 시나리오 PASS. PC 프로파일(참고): hard 0.755 ms/frame(decoder 84.8%), +6 soft 1.890 ms(93.9%), read 경로에서 decoder 비중 0.983~0.994.
- 새 사실 [측정, agent]: dual-diagonal 열 p1..p7의 같은 lane에 오류 7개를 사슬로 넣으면 hard 입력에서 상한 20에 실패(잔여 8 bit, 불만족 check 1개). 차수 2 열 실패 모드를 재현하는 방향성 frame(`d_deg2`). random 탐색 3,000 frame(+6 soft)에서는 parity 열에만 남는 실패 0개.
- ARM 시간 [추정, 미측정]: decoder 5~10 ms/iteration, frame당 12~59 ms. N1의 추정보다 5~10배 느린 쪽(`measure.md` 10절). 보드 측정으로 대체할 값.
- UNVERIFIED: ARM 컴파일, Xilinx API, XSCT 명령, float decoder의 ARM/PC bit 일치, 스택 크기. Vivado/XSCT는 실행하지 않음.
- 미확인: 벡터 checksum은 이 서버의 libm 기준(채널 표가 double로 생성됨. 다른 libm에서 달라질 수 있음).
- 다음: N4(IP1 hierarchy 스펙 검토 후 RTL).

## 2026-11-30: N4 준비: IP1 hierarchy와 마이크로아키텍처 스펙  [notion: synced]
- 한 일(hw-worker): `spec/hierarchy.md`(L0~L3 모듈, 포트와 latency, golden 대응, TB 방식, 구현 순서 N4-0~N4-9), `spec/ip1_arch.md`(메모리, shifter, 스케줄, 조기 종료, CSR과 DDR 형식, 자원, 열린 결정 O1~O17), `spec/ip1calc.py`(실제 base matrix로 cycle 단위 스케줄 모델), `spec/ip1perm.c`(열 순서 독립성 시험).
- 결과 [계산, 수퍼바이저 재실행으로 출력 일치 확인]: split 순서에서 pipeline 깊이 4~10 모두 hazard 0, port 충돌 0, iteration당 273 cycle(조기 종료 판정 지연 3이면 276). 자연 순서는 311~359. scoreboard를 끄면 조기 종료 판정 대기에서 hazard 71개가 생겨 scoreboard가 필요함. 100 MHz 가정 throughput은 평균 iteration 4.23에서 정보 약 678 Mbps(HP 입력 한계 711 Mbps, 효율 1 가정).
- agent 보고 [측정, golden C]: edge 순서를 바꾼 4가지 순서, 1,303 frame에서 APP, check 상태, 최종 hard, iteration 수가 모두 같음. 단 min1 위치는 동점에서 달라질 수 있음(558만 회).
- 정정: BRAM36 [계산]은 64/140(parity 미사용 기준). 이전의 44는 APP 메모리의 쓰기 포트 요구를 빠뜨린 값. LUT [추정] 22.3k~27.8k(IP1만), DSP 0.
- 결정(오케스트레이터): O1~O17 권고대로 확정(`ip1_arch.md` 13절).
- 미확인: 합성 관련 전부(LUT, 타이밍, BRAM 추론), 스케줄 모델과 RTL의 cycle 일치(N4에서 검사), P < Z일 때의 syndrome 구조 세부.
- 운영(2026-11-30): 루트 볼륨(`/tmp`)이 가득 차 명령 실행이 막혔음. 이 워크스페이스의 `/tmp` 사용은 약 2 MB였고 원인은 다른 작업 디렉토리의 세션 임시 파일(합 90 GB 이상)로 보임. 사용자 지시로 툴 임시 디렉토리를 `~/claude-trace/research/rt/t`로 옮기고(`scripts/env.sh`), 하루 지난 임시 파일을 자동 삭제하게 함.
- 다음: N4-0(golden 추가 API G1~G9, 시뮬레이션 환경, 재사용 leaf 이식).

## 2026-12-01: N4-0 golden 추가 API, 시뮬레이션 환경, 재사용 leaf  [notion: synced]
- 한 일(hw-worker): golden API G1~G9(`model/src/gapi.c` 추가, `tests/tn4.c`, 순서 독립성 시험 `tests/perm.c`), 스케줄 기준 모델과 ROM 생성기(`model/tools/ldsched.py`, `romgen.py`, `schedchk.py`), 생성물 `rtl/gen/ldpc_code_pkg_{m128,s32,t8}.sv`와 ROM text, `rtl/pkg/ldpc_pkg.sv`, DPI shim `tb/dpi/`, `sim/run.sh`와 cfg, llm-pim-soc에서 복사한 leaf 5종(`sync_fifo`, `ram_sdp`, `axi_rd_eng`, `axi_wr_eng`, `axil_slave`)과 TB, 공용 TB 부품.
- 결과 [측정, 수퍼바이저 재실행]: `make test` rc 0(기존 50 + 9 항목, 새 API 12항목, 결정성, 대조 12구성 mismatch 0, 벡터 25개 checksum, ROM 생성물 일치, 스케줄 검사). `./sim/run.sh all` 78 run, fails 0. 회귀 뒤 임시 디렉토리에 남은 파일 0개(새 임시 경로에서의 첫 Questa 실행).
- agent 보고: lint 경고 0. 스케줄 모델 출력이 `ip1calc.txt`와 글자 단위로 일치(273 / 276 cycle, hazard 0). RTL ROM 순서의 golden은 최종 결과가 오름차순과 같고 그 순서에서 min 위치까지 재생됨. 순서 독립성 m128 1,303, s32 1,703, t8 1,703 frame mismatch 0. ROM 검사 TB는 변이 2개를 검출.
- 참고: 축소 code t8은 스케줄에서 scoreboard stall이 생겨 m128의 닫힌 cycle 식이 적용되지 않음(45 cycle/iteration).
- 다음: N4-1(shifter), N4-2(lane datapath leaf).

## 2026-12-01: N4-1, N4-2 IP1 leaf 모듈  [notion: synced]
- 한 일(hw-worker): `rtl/l0/cyc_shift.sv`(cyclic shifter, source 선택, PIPE 0..2), `popcnt.sv`, `cnu_lane.sv`(Q 계산과 포화, min1/min2/idx/sign 누적, 보정), `vnu_lane.sv`(R 선택과 APP 갱신, AUPD parameter)와 전용 TB, cfg. golden은 DPI-C의 kernel 함수.
- 결과 [측정, 수퍼바이저 재실행]: `./sim/run.sh all` 147 run, fails 0(기존 78 + 69). lint files 13, tops 9, 경고 0.
- agent 보고: shifter는 N 128에서 전 shift x one-hot/one-cold lane x 두 source 전수. CNU는 한 edge 단계 전수(65,025 unit)와 작은 형식의 2-edge unit 전수((6,5)에서 3,814,209 unit), random 10^6 unit. VNU는 (8,7) 등 4개 형식에서 입력 전수(9,418,752개), AUPD 0과 1. 고의 결함 17개 모두 검출. latency가 localparam과 일치하는지 TB에서 검사.
- 구조 기준 [계산, 합성 수치 아님]: shifter mux2 8,192(N 128, W 8, 두 source). lane당 FF는 CNU 53, VNU 37.
- 스펙 보충 대상(문서에 없던 구현 선택): shifter PIPE 2의 중간 레지스터 위치, `popcnt`의 PIPE 범위, `cnu_lane`의 f1/f2 폭 W_M - 1, `vnu_lane`에서 load와 valid가 같은 cycle이면 이전 P2 사용. `hierarchy.md` 표에 반영할 것.
- 미확인: 합성(LUT, 타이밍), 기본 외 parameter 조합의 lint, VNU의 실제 (a, R_old) 쌍 구성(N4-3 trace 재생에서 확인).
- 다음: N4-3 이후(lane 배열, 메모리, 스케줄러, syndrome, core).

## 2026-12-02: N4-3, N4-4, N4-5 lane 배열, 스케줄 ROM과 컨트롤러, 조기 종료 유닛  [notion: synced]
- 한 일(hw-worker 2개 병행): `rtl/l1/cnu_array.sv`, `vnu_array.sv`, `et_unit.sv`(N4-3, N4-5), `rtl/l0/dec_rom.sv`, `rtl/l1/dec_ctrl.sv`(N4-4)와 전용 TB, cfg. `hierarchy.md` 보충(leaf 4건, 세 모듈의 행), `ip1_arch.md` 6.4.1(et_unit 구현, P < Z syndrome 배치), 6.7(dec_ctrl 구현 규칙).
- 결과 [측정, 수퍼바이저 재실행 2026-12-02]: `make test` rc 0(xcheck PASS, 벡터 25개 checksum 일치). `./sim/run.sh all` 272 run, fails 0(wall 1,010 s). lint files 18, tops 14, 경고 0, 오류 0. 회귀 뒤 임시 디렉토리 파일 0개.
- agent 보고(dec_ctrl): stall 없을 때 스케줄 모델과 cycle 단위 일치(m128 16 시나리오, 읽기 89,851 / 쓰기 88,179, mismatch 0). iteration당 276(ET 켬), 273(끔), P 64에서 549, P 32에서 1,095. random stall에서 hazard 0, 포트 충돌 0, Q ring overflow 0. mutation 21개 중 19개 검출(2개는 m128에서 미검출, t8에서 검출).
- agent 보고(array, et_unit): golden trace 재생 mismatch 0(cnu/vnu lane 비교 run당 수백만~3.67억 건, 동점 규칙 사용 확인). et_unit 26 run, 판정 약 3만 회, random δ codeword 6,000개 이상, P 2~128, ET_LAT 3~8. mutation 14개 모두 검출(1개는 자극 보강 후).
- 스펙과 다르게 구현한 곳(dec_ctrl, 근거는 `ip1_arch.md` 6.7): R1 scoreboard를 열당 2 bit 계수로, R3 Q slot 해제를 plan 단에서, R5 예측 plan과 취소(판정 전 Q slot 해제 미룸), 중단 시 상태 비움.
- 모델과 의도적으로 다른 구성: t8의 Q ring 깊이 10에서 RTL의 읽기 일부가 모델보다 몇 cycle 늦음(슬롯 해제 미룸 때문). 그 구성의 cycle 단위 비교는 통과 집합에서 뺐고, 스펙 구성(깊이 64)은 일치.
- 모델 수정: `model/tools/ldsched.py`의 R4 경계가 1 cycle 느슨했음(`ws_prev - B - A - 1` → `ws_prev - B - A`). 사건 파일은 재생성해도 같음(agent 보고), `make test` 통과(수퍼바이저).
- 스펙 수정(오케스트레이터): `ip1_arch.md` 6.5의 상한 정지 ok 문장. ET-B는 상한에서 etb 조건이 아니면 S = 0이어도 ok = 0(golden `dec_fix.c`로 확인). ok = (mode = ET_NONE) ? `synd_zero_o` : 마지막 판정의 `stop_o`.
- 통합 때 맞출 것: `et_unit`의 입력 `w_set_i`, `w_it_i`, `par_valid_i`, `par_first_i`를 `dec_ctrl`이 아직 내지 않음(두 agent가 따로 구현). N4-6에서 `dec_ctrl`에 추가하고 dec_ctrl TB를 다시 돌린다.
- 미확인: 합성 수치 전부, `dec_ctrl`과 `et_unit`의 규약 일치(N4-6), 기본 외 parameter 조합의 lint.
- 다음: N4-6(`ldpc_dec_core`).

## 2026-12-02: N4-6 decoder core 통합 (`ldpc_dec_core` G4)  [notion: synced]
- 한 일(hw-worker): `rtl/l2/ldpc_dec_core.sv`(하위 모듈 배선, 메모리 5개, 결과 레코드), `tb/ldpc_dec_core`, cfg 3개. `dec_ctrl`에 et_unit 연결용 출력 추가(`et_set_o`, `et_w_it_o`, `et_par_first_o`, `et_mode_o`, `cw_iters_o`), `et_unit_it_o`를 iteration LSB에서 전역 tag로 변경. `et_unit`은 수정 없음.
- 결과 [측정, 수퍼바이저 재실행]: `make test` rc 0. `./sim/run.sh all` 346 run, fails 0(wall 1,203 s). core run 74개 모두 PASS. lint files 19, tops 15, 경고 0.
- agent 보고 [측정, 시뮬레이션]: golden 비교 mismatch 0. m128 489 codeword(lane 값 비교 6.68억), s32 2,522(9.12억), t8 8,409(단일 오류 96, 이중 오류 4,560 전수 포함). P 128/64/32, ET-A/ET-B/정지 없음, ITER_MAX 1 포함, ET_LAT 3/5/6/8, QD 48/40/35/10/9, random 지연. mutation 18개 모두 검출.
- cycle [측정, agent 보고]: 모델 사건 목록 21 시나리오 102 codeword의 시작과 판정 cycle이 모델과 일치. ET 정지 276 N + 40(N 1~4 확인). `cw_done_o` = 판정 + 10(ET_LAT 3).
- 발견(tag): iteration LSB를 ET-B bank 선택에 쓰면 홀수 N 상한 정지 codeword의 마지막 iteration과 다음 codeword의 iteration 1이 같은 bank를 써서 판정이 깨짐. 전역 tag로 고침(mutation dm1로 검출 확인).
- 스펙 보충(`ip1_arch.md` 6.5, 6.8, 11절 표): 6.5의 닫힌 식은 idle 뒤 또는 같은 종류가 이어지는 정상 상태 값. 상한 정지가 이어지면 지연은 276 N + 53, 상한 정지 바로 뒤의 ET 정지 codeword는 12~13 cycle 김. RTL과 스케줄 모델이 같은 값이라 표의 적용 범위 문제로 판단.
- 스펙과 다르게 한 곳: core parameter 추가(형식, AUPD), ET_LAT 3..min(8, MB + 2), 포트 `un_a_i`/`un_sh_o` 추가(out_pack용).
- 미확인: 합성 수치 전부, core 수준의 중간 reset, 추측 읽기의 lane 값 비교(golden trace 없음), m128 분량은 계획(약 1,000 frame)보다 적은 489 codeword.
- 다음: N4-7(`llr_load`, `out_pack`), N4-8(CSR, top).

## 2026-12-02: N4-7 입력 적재와 출력 패킹 (`llr_load`, `out_pack`)  [notion: synced]
- 한 일(hw-worker): `rtl/l1/llr_load.sv`(int8 LLR stream → LLR buffer 쓰기, 포화와 flag, half credit), `rtl/l1/out_pack.sv`(hard 반쪽 + 상태 → DDR byte image, WSTRB, out_info), 전용 TB와 cfg 6개. `out_pack` TB는 실제 `axi_wr_eng` + `axi_mem_slave`에 연결.
- 결과 [측정, 수퍼바이저 재실행]: `make test` rc 0. `./sim/run.sh all` 381 run, fails 0(wall 1,054 s), 새 run 35개 모두 PASS. lint files 21, tops 17, 경고 0.
- agent 보고 [측정, 시뮬레이션]: `llr_load` codeword 4,176개, lane 값 4,325,376개 비교, int8 256값 전부 수신. `out_pack` codeword 10,598개, beat 127,314개, 메모리 byte 1,005,052개 비교, out_en/stat_en/out_info 8조합. mismatch 0. mutation 17개 모두 검출.
- 스펙 공백과 결정: t8은 출력 image 12 B라 codeword 간격이 8 B 정렬이 아니어서 쓰기 엔진이 명령을 거부함. 간격 OS = OB를 8의 배수로 올린 값(t8 16 B, m128과 s32는 그대로). `ip1_arch.md` 8.3에 반영(오케스트레이터). CSR의 버퍼 길이 검사도 OS · NCW(N4-8).
- 스펙 보충(`hierarchy.md`): `out_pack` 포트 `start_i`, `st_half_i`, `un_a_o`/`un_sh_i` 추가, `done_o`는 codeword마다 마지막 명령의 B와 같은 cycle, 레코드 FIFO 2. `llr_load`의 `rdy_o`는 마지막 word 쓰기와 같은 cycle.
- N4-8에서 할 것: `llr_load`의 `sat_cw_o`를 codeword 순서로 `out_pack`에 맞춰 주는 bit FIFO(top).
- 운영: agent가 `sim/mut/`(커밋 제외 작업 디렉토리)의 `m.py`, `run.sh`를 덮어썼을 수 있다고 보고. 추적 파일 아님. 이전 mutation 재현 스크립트 일부에 영향 가능.
- 미확인: 실제 core와의 연결(N4-8), `out_pack` 처리율(구조 계산값만), 합성 수치.
- 다음: N4-8(`ldpc_dec_csr`, `ldpc_dec_top`).

## 2026-12-02: N4-8 CSR과 top (`ldpc_dec_csr`, `ldpc_dec_top`, IP1 top G4)  [notion: synced]
- 한 일(hw-worker): `rtl/l3/ldpc_dec_csr.sv`(레지스터 맵, descriptor 검사, 결과와 counter), `rtl/l3/ldpc_dec_top.sv`(`axil_slave`, csr, `axi_rd_eng`, `llr_load`, sat bit FIFO, `ldpc_dec_core`, `out_pack`, `axi_wr_eng` 배선과 call control), TB 2개, cfg 5개. 하위 모듈은 수정 없음. `ip1_arch.md` 8.6(구현 보충) 추가.
- 결과 [측정, 수퍼바이저 재실행]: `make test` rc 0. `./sim/run.sh all` 416 run, fails 0(wall 1,157 s), 새 run 35개 모두 PASS. lint files 23, tops 19, 경고 0.
- agent 보고 [측정, 시뮬레이션]: CSR TB 12 run, 매 cycle 참조 모델 대조(`rd_data` 약 150만 건) mismatch 0, coverage 42항목. top TB 23 run(m128/s32/t8, P 128~2, NCW 1/2/7/64, ET none/A/B, ITER_MAX 1~63, out_en/stat_en/out_info 8조합, 오류 경로)에서 메모리 image, CSR 전 레지스터, ERR, CYCLES, stall counter mismatch 0. mutation 22개 모두 검출(stride 변이 1개는 t8에서만, m128은 OS = OB라 동일).
- codeword당 cycle [측정, agent 보고, NCW 16, AXI stall 없음]: ET-A N 5에서 1,420(= 276·5 + 40), 상한 5 정지 1,380(= 276·5). m128에서 N 1은 1,152로 입력 1,152 beat/codeword가 한계(9.2의 입력 한계와 같음). decoder가 한계일 때는 6.5 식, 입력이 더 느리면 입력 간격.
- 스펙에 없어 정한 것(`ip1_arch.md` 8.6): ITER_MAX 32 bit 저장(64가 0으로 aliasing되지 않게), BAD_DESC와 MISALIGN 독립, descriptor 검사 2단, 종료 시점 e의 정의, RD_STALL 계수 조건, sat FIFO 깊이 4(동시 3개 + 여유 1).
- 미확인: 합성 수치와 타이밍, 보드. top에서 CYCLES_HI ≠ 0과 종료 cycle의 CTRL 쓰기(CSR 단독 TB에서만), m128 P 32의 top(core 수준만). 출력이 꺼진 call의 종료 시점은 구조에서 유도한 값으로 비교.
- 다음: N4-9(top 다이어그램, viewer, Notion), 이후 IP2/IP3/IP5.

## 2026-12-04: N4-9 다이어그램과 viewer, IP1 시뮬레이션 범위 완료  [notion: synced]
- 한 일: top 다이어그램 `docs/diagrams/ip1_top.md`(doc-writer), viewer `docs/viewer/dec_player.html`과 생성 도구 `docs/viewer/tools/`(hw-worker). core TB에 `+VTRACE` dump 추가(DUT 신호 읽기만, 기본 꺼짐), trace run 2개(`vt_m128` seed 886, `vt_t8` seed 924) 추가.
- 결과 [측정, 수퍼바이저 재실행]: `make test` rc 0. `./sim/run.sh all` 418 run, fails 0(wall 1,234 s). lint files 23, tops 19, 경고 0. 내 회귀의 trace로 viewer를 다시 만들어 대조 검사 56개 통과, HTML md5가 agent 산출물과 같음(trace 재현).
- viewer 내용: m128 장면 1,988 step(cw0 상한 3 정지 ok 0 nunsat 406, cw1 ET-A 4 iteration 정지 ok 1, 추측 읽기 52개 취소), t8 장면 353 step. 값은 RTL 시뮬레이션 trace이고 viewer는 decoder 연산을 다시 하지 않음(개수 세기와 짝짓기만).
- agent 보고: dump 추가 전후 core run 74개의 STATS/CHECKS 줄이 같음. headless Chrome 렌더 검사 18,574건 불일치 0.
- 스펙 수정(오케스트레이터): `ip1_arch.md` 6.5의 "상한 정지 뒤 ET 정지 codeword는 12~13 cycle 길다"를 조건에 따라 다름(13, 9 두 경우만 측정)으로 고침.
- 운영: 2026-12-03 사용자 지시로 `machine-limits.md`에 메모리(available 8 GB)와 SSD(여유 100 GB) 점검 규칙 추가됨. 이번 회귀는 시작 직후 확인(available 77 GB, SSD 여유 431 GB, swap 여유 40 GB). 검수 job 파일에 시작 전 점검을 넣음.
- 미확인: viewer의 쓰기 취소 표시(두 trace에 사례 없음), Firefox/Safari 렌더, P < Z trace. IP1 합성 수치 전부.
- 다음: IP2 `llr_gen`, IP3 `ldpc_enc`(N4 계속), 이후 IP5 `chan_emu`.

## 2026-12-08: N4-10 IP3 `ldpc_enc`, N4-11 IP2 `llr_gen` (G4)  [notion: synced]
- 한 일(hw-worker 2개 병행): IP3 `rtl/l1/enc_acc.sv`, `rtl/l2/ldpc_enc_core.sv`, `rtl/l3/ldpc_enc_csr.sv`, `rtl/l3/ldpc_enc_top.sv`, TB 4개, 스펙 `spec/ip3_arch.md`. IP2 `rtl/l1/llr_gen.sv`(`llr_load` 앞단, `llr_load`에 `LPB` parameter), IP1 CSR/top에 입력 형식 선택(FLAGS[6:5])과 LUT(0x100~) 추가, 스펙 `spec/ip2_arch.md`, `ip1_arch.md` 8.7.
- 결과 [측정, 수퍼바이저 재실행 2026-12-08]: `make test` rc 0. `./sim/run.sh all` 523 run, fails 0(wall 1,518 s). lint files 28, tops 24, 경고 0. 회귀 뒤 agent가 `tb_ldpc_enc_core`에 watchdog을 넣어 core 19 run과 lint를 다시 돌림: 19 PASS, 경고 0.
- IP3 agent 보고 [측정, 시뮬레이션]: 61 run, 181,369 codeword / 186,275,072 bit mismatch 0, RTL codeword syndrome 0, 단일 bit 전수(t8 64, s32 2,048, m128 8,192). core 주기 `KB·G + RG + NPB`: m128 146(RG 2) / 145(RG 1), s32 69, t8 10. mutation 27개 모두 검출(결과 파일 `sim/mut/m410*.txt`는 수퍼바이저가 확인).
- IP2 agent 보고 [측정, 시뮬레이션]: 입력 형식 0 int8(1,152 beat), 1 read region 4 bit x16(576), 2 grid region 6 bit x10(922), 3은 BAD_DESC. mutation 18개 모두 검출. int8 경로 latency +1 cycle(`ip1_arch.md` 8.6의 CYCLES 수치는 그만큼 오래된 값).
- 계획과 달라진 것: IP3에 row group parameter `RG` 추가(Z 128에서 shifter 8 → 4, codeword당 +1 cycle). 자원 추정 [추정, 합성 아님]: IP3 m128 core 약 4.1k LUT(RG 2), IP2 약 1.9k LUT6로 `scope.md`의 추정(약 2k, 1k 미만)보다 큼.
- 사고: IP3 mutation K2(입력을 받지 않는 core)에서 `tb_ldpc_enc_core`에 timeout이 없어 시뮬레이션이 끝나지 않았고, 회귀 lock(`sim/.run.lock`)을 2026-12-07 09:13부터 약 33시간 잡음. 수퍼바이저의 검수 회귀가 그동안 대기. 12-08에 멈춘 job과 남은 대기 loop를 종료. 조치: core TB watchdog(20,000 cycle 무 handshake면 `TB_TIMEOUT`), mutation 스크립트에 시험별 `timeout`. 교훈: 새 TB에는 watchdog을 통과 기준에 넣고, background 회귀는 시작 후 진행 여부를 확인한다.
- 정리: `~/claude-trace/research/rt/t` 비움(툴 임시 파일), `sim/mut/rtl410`(mutant 사본) 삭제.
- 미확인: 합성 자원과 100 MHz timing(IP3 parity XOR 사슬과 beat 선택 경로, IP2 LUT), 보드 HP 포트 대역, `ENC_RATE` 검사 자체의 시험.
- 다음: N4-12 IP5 `chan_emu`, N4-13 FER loop top. IP2/IP3 다이어그램(draw.io, `docs/diagrams/`).

## 2026-12-09: N4-12 IP5 `chan_emu` stream core G4 통과  [notion: synced]
- 한 일(hw-worker): 스펙 `spec/ip5_arch.md`, RTL `rtl/l0/{xo_gen,ce_state,ce_tmem}.sv`, `rtl/l1/ce_lane.sv`, `rtl/l2/chan_emu_core.sv`, TB 5개(모두 watchdog), cfg 7개(run 54), DPI 함수 추가(`gd_rng_words`, `gd_rng_state`, `gd_ch_T`, `gd_ch_state`, `gd_ch_q`), mutation 정의 30개(`sim/mut/m412.py`). 커밋하지 않음(미검증).
- 상태: **G4 미실행.** 2026-12-09 00:56부터 Questa vsim이 시작 배너 뒤 CPU 0 %로 멈춤(checkout 대기로 추정). agent 3회(15, 20, 25분)와 수퍼바이저 1회(이미 통과한 `sync_fifo`, 4분) 모두 timeout. 확인된 것은 새 RTL 5개의 `vlog`/`vopt -lint=full` 오류 0, 경고 0(agent 보고)뿐.
- 초안과 달라진 것(agent 결정, 검수 전): golden `g_frame`과 frame 단위 bit-exact가 되려면 lane별 독립 발생기가 아니라 frame마다 하나의 순차 stream이어야 해서, cycle당 2G word를 내는 `xo_gen`(GF(2) jump 행렬)으로 바꿈. 기본 G 10. 자원 [추정]: 약 6.5k~10k LUT로 `scope.md`의 3k~5k보다 큼.
- 조치: 10분 간격으로 작은 시험을 돌려 시뮬레이터가 응답하면 알리는 대기 job을 둠(최대 10시간). 응답하면 새 TB 7개 → lint → 전체 회귀 → mutation 순서로 검수.
- 05:22 시뮬레이터 응답 재개(대기 job 14번째 시도). 수퍼바이저 검수 결과:
  - 새 test 7개(`xo_gen`, `ce_state`, `ce_tmem`, `ce_lane`, `chan_emu_core_{t8,s32,m128}`) 42 run PASS, mismatch 0. 전체 회귀 **565 run fails 0**(wall 1,401 s), `make test` PASS, lint 파일 33 경고 0 오류 0.
  - [측정] frame 간격과 LAT0가 계산과 일치: m128 G 10 922 cycle / 15 cycle.
  - mutation 30/30 검출.
  - 고친 것(TB만, RTL 변경 없음): `tb_ce_tmem` 검사 시점이 한 cycle 일렀음(처음 6 run FAIL의 원인). `tb_chan_emu_core` watchdog이 idle 대기 구간을 보지 않아 mutant C6에서 600 s timeout → 조건을 넓힌 뒤 C6 KILLED, core 19 run 재통과.
- 남은 것: 자원 [추정] 6.5k~10k LUT(합성 수치 없음), timing 미확인. m128 frame 수가 적음 → N4-13 FER loop TB에서 보강.
- 다음: N4-13 FER loop top(data PRNG, IP3 → IP5 → IP2 → IP1, CSR).

## 2026-12-09: N4-13 FER loop stream/제어 top `fer_loop` G4 통과  [notion: synced]
- 한 일(hw-worker): 스펙 `spec/fer_arch.md`, RTL `rtl/l0/sm_seed.sv`(splitmix64 digit-serial), `rtl/l1/dp_gen.sv`(data PRNG, 2단), `rtl/l1/fer_cmp.sv`(비교와 계수기), `rtl/l3/fer_loop.sv`, TB 4개, cfg 8개(40 run), mutation 31개(`sim/mut/m413.py`). 기존 모듈 수정 없음.
- 결과(수퍼바이저 재실행): 전체 회귀 **605 run fails 0**(wall 1,418 s), `make test` PASS, lint files 37 경고 0 오류 0. top은 frame마다 (idx, 정보 bit 오류 수, ok, iteration, unsat 수, frame 오류)를 C golden과 비교해 mismatch 0, 계수기 전부 일치. s32는 native `fer` 바이너리와 교차: hard 300 frame (fe 120, be 2,607, iters 3,498), soft 7 level 200 frame (fe 6, be 149, iters 934) 일치.
- mutation: 31 중 30 KILLED(agent 실행), D3 1개는 동치(`zero_cw`에서 data가 0으로 고정되어 관측 불가). 수퍼바이저 표본 6개 재실행 결과 동일.
- [측정] 처리율: m128 G 10 저잡음 평균 922.0 cycle/frame(IP5/`llr_gen` 한계), iteration 20 실패 시 5,520 = 276·20, ET-A 6 iteration 1,696.
- 결정과 근거(agent 발견, 검수에서 수용): (1) 채널 상태를 메시지 뒤에 보내면 KB > 1(s32, m128)에서 IP5가 상태를 기다리며 encoder가 막혀 deadlock → 상태를 한 frame 앞서 구하는 2단 `dp_gen`. (2) `sm_seed` abort 시 출력 덮어쓰기 bug 수정. (3) 기준 메시지는 codeword 저장 대신 두 번째 `dp_gen`으로 재생성(BRAM 0).
- 한계: CSR 미구현(N4-14). m128은 3 run 41 frame. `fer.c`의 hist, raw BER 계수 없음. 자원 [추정]: 새 RTL 2.6k~4k LUT, loop 전체 33k~45k LUT(XC7Z020의 62~85 %), timing 미확인(후보: `sm_seed` 16x64 곱, `dp_gen` 2 step + scrambler).
- 다음: N4-14 `fer_csr` + `fer_top`.

## 2026-12-09: N4-14 FER loop CSR와 top (`fer_csr`, `fer_top`) G4 통과  [notion: synced]
- 한 일(hw-worker): RTL `rtl/l3/fer_csr.sv`(AXI4-Lite 레지스터 맵, run 제어, busy 중 쓰기 규칙, LUT/TAB window, 계수기 LO/HI 쌍), `rtl/l3/fer_top.sv`(`axil_slave` + `fer_csr` + `fer_loop`, 배선만), TB 2개, cfg 4개(18 run), mutation 정의(`sim/mut/m414.py`), 스펙 `spec/fer_arch.md` 10절, `spec/hierarchy.md` 6.4. `fer_loop` 이하와 `axil_slave`는 수정 없음.
- 결과(수퍼바이저 재실행): 전체 회귀 **623 run fails 0**(wall 2,290 s), `make test` PASS, lint files 39 tops 35 경고 0 오류 0. `fer_top`은 run마다 AXI BFM으로 읽은 계수기(FRAMES, FE, FE_INFO, UNDET, OK, ITMAX_OK, BE, ITERS)가 `fer.c` DPI golden과 mismatch 0(t8 38 run 960 frame, s32 10 run 105 frame, m128 5 run 30 frame [agent 보고 수치]). `fer_csr` 단독 TB는 매 cycle 레지스터 모델과 비교(10만~30만 cycle).
- mutation: agent 23/23 KILLED. 수퍼바이저 표본 6개(C8, C10, C13, C17, T1, T2) 재실행 결과 동일.
- 검수에서 고친 것(RTL 1줄, TB 모델, 스펙): 처음 구현은 busy가 아닐 때의 CTRL 쓰기가 같은 cycle의 done보다 우선이라, stop(CTRL = 2) 쓰기가 우연히 done cycle에 도착하면 done_sticky가 지워져 irq가 오르지 않았다(irq로 끝을 기다리는 드라이버가 멈춤). → done cycle에는 set 우선, 그 cycle에 받아들여진 start만 clear. coverage 항목 2개(`start_in_done_cycle`, `nostart_ctrl_in_done_cycle`)와 mutant C21(처음 동작) 추가, C8 재정의. 수정 뒤 `fer_csr` 9 run, `fer_top` 9 run PASS, lint 0, C8/C21 KILLED. mutation 합계 24/24.
- agent 결정(검수에서 수용): BAD_CFG(ITER_MAX ∉ 1..63 또는 et = 3이면 start 거절), STATUS.busy = busy 또는 done cycle("busy 0이면 done_sticky 1"), busy 중 설정 전체 쓰기 금지, TAB은 쓰기 전용.
- 다이어그램(doc-writer): `docs/diagrams/architecture.drawio` 19~28쪽(IP5 4쪽, FER loop 6쪽)과 SVG, `docs/diagrams/fer_csr_run.md`(Mermaid, 렌더링 미확인). 21, 22쪽은 수퍼바이저가 렌더링 확인.
- 사고: agent의 대기 명령 2개가 명령행에 프로젝트 경로와 모듈 이름을 담고 있었음(agent가 발견 즉시 중단, 이후 포인터 파일 방식).
- 한계: top TB는 run 마지막 cycle 근처의 쓰기를 만들지 않음(단독 TB가 다룸). 자원 [추정] CSR 약 800 FF, 0.5k~0.6k LUT. 100 MHz timing 미확인. 1쪽(system) 그림의 IP5/FER loop는 아직 "plan" 상자.
- 다음: N5 시스템 통합(G5).

## 2026-12-09: N5-1, N5-2 시스템 통합(G5) 준비 완료, 사용자 빌드 대기  [notion: synced]
- 결정(오케스트레이터): 보드 빌드를 둘로 나눔. 빌드 A = `ldpc_dec_top` + `ldpc_enc_top`(DDR batch, workload A), 빌드 F = `fer_top`(FER loop). 근거: FER loop 전체가 XC7Z020의 62~85 % [추정]라 한 bitstream에 다 넣지 않는다.
- N5-1(hw-worker): `spec/system.md`, `fpga/sys/sw/`(hal, 드라이버, 빌드 A/F 프로그램), `fpga/sys/test/`(호스트 테스트, IP C 모델), `tb/sys_a`, `tb/sys_f`, cfg 6개(29 run). 보드 프로그램 소스를 수정 없이 DPI로 실제 top RTL 위에서 실행(`io32`가 AXI-Lite BFM을 구동, HP memory model의 저장소는 C cache 모델의 DDR image라 flush/invalidate 누락이 비교에서 드러남). RTL과 `model/src` 수정 없음, 통합 중 RTL bug 없음.
- N5-1 결과(수퍼바이저 재실행): 전체 회귀 **652 run fails 0**(wall 1,919 s), lint files 39 경고 0, `make test` PASS, 호스트 테스트 16항목 PASS. [agent 보고] 빌드 A codeword 6,066개(t8 4,010, s32 760, m128 1,296), 입력 형식 0/1/2, mask 0/1/3/7, batch 1~64. 빌드 F 계수기 8개가 ARM replay와 일치(replay frame 3,363). 음성 시험(결함 주입 4종, 대기 한도, watchdog)이 기대대로 검출.
- N5-2(hw-worker): `fpga/sys/`의 `create_project.tcl`, `build.tcl`, `filelist.tcl`, `src/*_bd.v`(Verilog shell 3개), `sw/xsct_build.tcl`, `README.md`, 검사 스크립트. HP의 AXI4 → AXI3 변환은 master마다 1 → 1 interconnect(앞 프로젝트와 같은 방식).
- N5-2 결과(수퍼바이저 재실행): shell lint 8구성 경고 0 오류 0, filelist 검사 25항목 PASS, Tcl stub 검사 45 run PASS. **Vivado, XSCT는 이 서버에서 실행하지 않았다.** Tcl의 PS7 속성, interrupt 연결, module reference, XSCT 명령은 전부 미검증(`fpga/sys/README.md` 9절, `system.md` 12절). 앞 프로젝트의 스크립트도 사용자가 돌린 결과가 아직 없어 근거가 되지 못한다.
- 드라이버에서 정한 것: run이 끝난 뒤 도착한 stop(CTRL = 2)은 idle의 CTRL 쓰기라 done_sticky와 irq를 지운다. 프로그램은 stop 직후 STATUS가 0이면 "stop 전에 끝남"으로 처리한다(`system.md` 5.3). CSR 규칙은 바꾸지 않음.
- 한계: 빌드 F에서 decoder P < Z(`FER_P=64`) 대안은 `fer_top` 수준의 시뮬레이션 근거가 없다(자원 초과 시 요청 전에 run을 추가해 확인). ARM 컴파일은 stub BSP 헤더의 문법 검사뿐. 100 MHz timing과 자원은 합성 전까지 모름.
- 다음: 사용자 빌드(`fpga/sys/README.md` 3절: 빌드 A → 실행 → 빌드 F → 실행, 리포트와 UART 로그를 `fpga/results/`로). 그동안 다이어그램 1쪽(system) 갱신.

## 2026-12-09: 빌드 F의 decoder lane 축소(P = 64) 대안을 `fer_top` 수준에서 확인  [notion: pending]
- 한 일(수퍼바이저): `tb/fer_top/tb_fer_top.sv`에 parameter `P` 추가(`fer_top`에 전달), `sim/tests/fer_top_m128.cfg`에 run 2개 추가(`m128_p64`: P 64, G 10, 3 run 19 frame / `m128_p64g5`: P 64, G 5, 2 run 12 frame). RTL 수정 없음.
- 결과: `fer_top_m128` 4 run 전부 PASS, frames/counters/registers/protocol mismatch 0. generic 적용은 optimizer 인자와 cycle 수로 확인(iteration당 약 563 cycle, P = Z일 때 약 285 cycle).
- 앞 항목의 한계 "`FER_P=64`는 `fer_top` 수준의 시뮬레이션 근거가 없다"는 해소. 자원과 timing은 여전히 합성 전까지 모름.
- 참고: 시뮬레이터가 17:40경부터 21:54까지 시작 배너 뒤 응답하지 않았다(라이선스 대기로 추정, 원인 미확인). 10분 간격 재시도 17번째에 응답.
