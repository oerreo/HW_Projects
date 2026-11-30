# 측정 정의: ARM baseline과 오프로드 비교 (N3, 시스템 프로젝트 방식 2~5단계)

- 작성: 2026-11-30, N3. 측정 프로그램 `fpga/sw/`, 로그 해석 `fpga/sw/tools/parse_log.py`, 실행 절차 `fpga/README.md`. 계획의 원본은 `scope.md` 7절이고 이 문서는 그 2단계(ARM 프로파일)의 정의와 4~5단계(오프로드, Amdahl)에서 쓸 식을 고정한다.
- 이 문서에는 ARM 측정값이 없다. 보드 실행 전이다. 아래 PC 값은 같은 프로그램을 호스트 플랫폼 계층으로 돌린 것(로직 확인용)이며 baseline이 아니다.
- 표기: [정의] = 이 프로그램이 재는 방식. [계산] = 식이나 구조에서 센 값. [추정] = 가정이 들어간 값. [측정, PC] = 이 서버의 호스트 실행.

## 1. 측정 대상과 조건 [정의]
| 항목 | 값 |
|---|---|
| code | 주 code m128 (9216, 8192), 8 x 72 base, Z 128, edge 34,944 (`model/code/qc_m128.txt`, 프로그램에 텍스트로 내장) |
| 채널 | TLC fit [R5] P/E 3000, 30일, LSB page(hard 경계 1개), σ 배율 α(자체 knob), 감지 격자 15점 x 2.0, soft 간격 2 step. 표(T, read map, LLR LUT)는 PC에서 만들어 C 배열로 내장(보드에서 double/libm으로 다시 만들지 않는다) |
| 조건 | 아래 표 6개. hard ±15와 +6 soft(7 level, LUT scale 3, w 6) 각각 raw BER 3점 |
| decoder | IP1 기본 형식(결정 추가 2): 고정소수점 layered min-sum EXACT (6, 7, 8), NMS 12/16, ET-A, 상한 20. 참조: float(double) NMS layered 0.75, 상한 20, syndrome 정지 |
| BCH | GF(2^14), t = 73, (9207, 8192) (D9: C만). hard 조건에서만 |
| frame | 조건마다 LDPC 200(float 50), BCH 200. frame f = `rng_seed(seed ^ (point << 48), f)`(`model/tools/fer.c`와 같은 frame) |
| CPU | Cortex-A9 core 0 하나, bare-metal(Xilinx standalone), 인터럽트 사용 안 함 |
| 캐시 | BSP 기본(L1 I/D, L2 켜짐, DDR cacheable). 각 실행(E, P, F, B) 직전 `Xil_DCacheFlush` |
| 컴파일 | `-O2`와 `-O3` 두 빌드, `-mfpu=neon -mfloat-abi=hard -ffp-contract=off`, `-ffast-math` 없음, `PLAT_ARENA`(model 메모리 = 정적 8 MB 블록) |

| 조건 | 입력 | α | raw BER [계산, 해석식] | seed, point | 같은 frame의 RTL 벡터 |
|---|---|---|---|---|---|
| H1 | hard | 1.4 | 2.626e-3 | 501, 0 | `r_h1` |
| H2 | hard | 1.6 | 5.428e-3 | 501, 1 | `r_h2` |
| H3 | hard | 1.7 | 7.163e-3 | 501, 2 | `r_h3` |
| S1 | +6 soft | 1.9 | 1.111e-2 | 507, 0 | `r_s1` |
| S2 | +6 soft | 2.0 | 1.326e-2 | 507, 1 | `r_s2` |
| S3 | +6 soft | 2.1 | 1.546e-2 | 507, 2 | `r_s3` |
- raw BER 점은 N2/N2b의 FER 곡선에서 FER이 0에 가까운 점, 중간, 1e-2 가까운 점을 고른 것이다(평균 iteration이 2~5로 바뀌게). 200 frame의 실패 수는 H1~S2 0개, S3 3개 [측정, PC 생성기]로, 이 측정은 FER이 아니라 시간이 목적이다.

## 2. 시간 기준 [정의]
- 구간은 Cortex-A9 global timer(`XTime_GetTime`, 64비트)로 잰다. 단위 tick, 초당 tick은 `COUNTS_PER_SECOND`(BSP 값, CPU 클럭의 1/2)이며 로그의 `CLK tps`에 찍힌다.
- PMU cycle counter(PMCCNTR, 32비트)는 (1) global timer 0.1초 동안의 cycle 수로 CPU 클럭 확인(`CLK cyc_per_100ms`), (2) probe 비용(`OVH avg_cyc`)에만 쓴다. 667 MHz에서 약 6.4초에 넘친다 [계산].
- timer 읽기 비용: `OVH kind=timer_pair`(연속 두 번 읽은 차의 최소와 평균), probe 한 번: `OVH kind=lap`.
- 초기화(code 파싱, decoder와 BCH 표 생성)는 어떤 run에도 넣지 않는다(`MEM init_ticks`로 따로 보고).

## 3. kernel 경계 [정의]
lap 방식: probe마다 timer를 한 번 읽고 직전 probe 이후 시간을 한 범주에 더한다. 기대값 비교, hash, 다른 run용 frame 재생성은 `bench_skip`(기준점만 옮김)으로 빼므로, 한 run의 범주 합 = 그 run의 시간이다(파서가 `KERN` 합과 `RUN` ticks를 다시 확인).

| 범주 (`KERN k=`) | model 함수 | 오프로드 대상 | 비고 |
|---|---|---|---|
| `msg` | 정보 비트 8,192개(xoshiro 256 word) | IP5 FER loop의 data PRNG | 측정 도구(workload B)만 |
| `enc` | `enc_qc` | IP3 `ldpc_enc` | |
| `chan` | `chan_sample`(셀 9,216개, 난수 2 word + 15점 비교) | IP5 `chan_emu` | 측정 도구(workload B)만 |
| `sense` | `sense_read`(grid region → read region) | IP2 `llr_gen` | |
| `llr` | read region → int8 LLR 표 조회 | IP2 `llr_gen` | `sense`와 합치면 `llr_map` 한 표 |
| `dec_init` | `dfix_decode` 진입 ~ 초기화 끝(`DF_EV_START`) | IP1 | check 상태 0, APP = LLR |
| `dec_iter` | iteration 끝마다(`DF_EV_ITER_END`)와 종료(`DF_EV_DONE`) | IP1 | ET-A의 syndrome 검사(iteration 끝)는 다음 iteration 또는 종료 구간에 들어간다. `us_iter` = 합 / 전체 iteration 수 |
| `synd` | 출력의 `code_syndrome` | IP1의 상태 출력 | read 경로의 마지막 검사 |
| `flt_llr`, `flt_dec` | `llr_map_f`, `dref_decode` | - | 참조(형식 손실의 시간 측면) |
| `bch_msg`, `bch_enc`, `bch_chan` | BCH frame 생성 | - | |
| `bch_dec` | `bch_decode` 전체(복사본에) | - | |
| `bch_synd`, `bch_bm`, `bch_chien`, `bch_fix` | 같은 단계를 나눠서(같은 실패 규칙) | - | 두 결과 모두 기대값과 비교 |
- decoder hook 호출: layer마다 2번(빈 함수로 바로 돌아옴)과 iteration마다 1번. 실행 P의 decoder 시간에는 이 비용과 probe 비용이 들어간다. 실행 E(아래)와의 차로 확인한다.

## 4. 실행 [정의]
| 실행 | 측정 | 비교 |
|---|---|---|
| E | frame마다 LDPC chain 전체(msg..synd) 앞뒤 time stamp 한 쌍. decoder hook 없음 | 고정소수점 출력 hash, iteration 수, ok, syndrome |
| P | 3절의 lap probe(chain + decoder 내부) | E와 같음 |
| F | float 참조(llr_map_f + dref_decode). frame 생성은 시간에서 뺌 | float 출력 hash, iteration 수, ok, syndrome |
| B | BCH frame 생성, 전체 복호, 단계별 복호 | 복호 결과 hash, 실패 flag(전체와 단계 각각) |
- 계측 비용: `(P − E) / E`. probe 수 x `OVH lap`으로도 추정한다. 두 값이 크게 다르면 계측이 코드 배치나 cache 동작을 바꾼 것이다.

## 5. throughput [정의]
정보 bit k = 8,192, frame 수 N, 각 시간은 3절 범주의 합.
| 이름 (`DEC` 키) | 식 | 의미 |
|---|---|---|
| `dec_mbps` | k N / (T_dec_init + T_dec_iter) | decoder 단독 |
| `read_mbps` | k N / (T_sense + T_llr + T_dec + T_synd) | workload A(SSD read 경로: 감지 결과 → LLR → 복호 → 검사) |
| `chain_mbps` | k N / T_chain(msg..synd) | workload B(FER 시뮬레이션 한 frame) |
| `RUN mbps` | k N / 그 run의 시간 | run별 |
| `us_iter` | T_dec_iter / Σ iteration | iteration당 ARM 시간 |
- ARM 값은 iteration 수에 비례한다. 조건 사이 비교는 `us_iter`로, 시스템 비교는 같은 조건의 `read_mbps`로 한다.

## 6. Amdahl 추정 식 (4~5단계에서 쓸 것)
- 비중: workload A의 decoder 비중 `f_A = T_dec / T_A`, `T_A = T_sense + T_llr + T_dec + T_synd`. workload B: `f_B = T_dec / T_chain`. 파서가 조건마다 출력한다.
- 모듈 하나(IP1) 오프로드 후 시간: `T_A' = (T_A − T_dec) + T_IP1 + T_move + T_call`.
  - `T_IP1` = IP의 순수 연산 시간 = `CYCLES` 레지스터 / f_PL. [계산] 모델: codeword당 `iters x 273 + (L + 35)` cycle(`scope.md` 4.6, L = 6), 100 MHz면 iteration당 2.73 us.
  - `T_move` = 데이터 이동: LLR 9,216 B 쓰기 + cache flush, 출력 1,032 B 읽기 + invalidate, HP 포트 전송(입력 한계 711 Mbps [계산]).
  - `T_call` = CSR 쓰기, start, polling.
- 가속비 `S = T_A / T_A'`. 이상적 상한(이동과 호출 0, IP 무한 속도) `1 / (1 − f_A)`.
- 여러 IP: `S = 1 / ((1 − Σ f_i) + Σ f_i / s_i + (T_move + T_call) / T_A)`, `s_i = T_i(ARM) / T_i(IP)`. workload B는 IP3(enc), IP5(msg, chan)를 더한다.
- 추정(위 식에 ARM 실측 비중과 IP 단독 실측 s_i를 넣은 값)과 end-to-end 실측을 표에서 분리하고, 차이를 `T_move`, `T_call`의 실측으로 설명한다(`scope.md` 7절 5단계).
- [계산, PC 비중을 넣은 예시, ARM 아님] PC에서 f_A = 0.983(H1) ~ 0.994(H3, S3)라 상한 `1/(1 − f_A)`가 60~165배다. 즉 IP1 하나로 read 경로의 대부분이 사라지고, 결과는 `T_move + T_call`과 나머지 kernel(sense, llr, synd)이 정한다. ARM에서의 비중은 다를 수 있다.

## 7. 보드에서 잴 조건 [정의]
| 항목 | 값 |
|---|---|
| 빌드 | `-O2`(기본 실행), `-O3`(같은 로그 형식, 비교용) |
| 조건 | H1, H2, H3, S1, S2, S3 (1절 표) |
| 실행 | 조건마다 E, P(200 frame), F(50 frame), B(hard 조건 200 frame) |
| 출력 | ms/frame(E, P), kernel 비중, `us_iter`, `avg_it`, `dec_mbps`, `read_mbps`, `chain_mbps`, float ms/frame, BCH 단계별 ms/frame, 기능 검사 mismatch |
| 통과 기준 | `RESULT mismatches=0 errors=0 result=PASS`(모든 frame에서 hard decision hash, iteration 수, ok, syndrome이 PC와 같음, float 포함), `TAB`과 `CODE` status=ok |
- float 참조는 IEEE double 연산만 쓰고 FMA가 없어(`-ffp-contract=off`, VFPv3) PC와 bit가 같아야 한다. FPSCR의 flush-to-zero는 시작할 때 끈다. 다르게 나오면 그 사실 자체가 결과다(고정소수점 결과에는 영향 없음).

## 8. FER을 보드에서 재는 방법과 한계
| 방법 | 내용 | 한 시간에 볼 수 있는 codeword | 한계 |
|---|---|---|---|
| (a) ARM SW만 | 이 프로그램의 frame loop를 frame 수만 늘려 실행 | [추정] ARM chain 15~60 ms/frame이면 6만~24만 | 오류 50개 기준 FER 약 2e-4~8e-4까지. 서버 PC(1~2 ms/frame, core 1개)보다 느리다 |
| (b) IP1 DDR batch | ARM이 채널과 LLR을 만들고 IP1이 복호 | ARM의 msg + enc + chan이 병목 [추정] 약 0.15~0.3 ms x (15~30) / frame | (a)보다 3~10배 [추정]. 정답 비교는 ARM이 보낸 codeword로 |
| (c) FER loop 모드(IP5 + IP3 + IP2 + IP1) | PL 안에서 PRNG → enc → chan → llr → dec → 비교와 계수 | [계산, `scope.md` 5.1] 1.3e8~3.1e8 | FER 1e-7~1e-8까지. 결과는 계수만 |
- bit-exact 확인: (a)는 frame마다 PC 기대값과 비교한다(이 프로그램). (b)는 RTL과 같은 벡터 형식(DDR batch, codeword별 출력)으로 비교한다. (c)는 앞 1e5 codeword의 codeword별 결과 checksum과 실패 index를 C replay(같은 seed)와 비교하고 그 뒤는 계수만 쓴다(`scope.md` 5.1, 위험 표). 1e8개의 C replay는 서버에서 비현실적이다(PC 1~2 ms/frame이면 1e8개에 28~56시간 [계산]).
- 통계: 점마다 오류 frame 50개 이상을 목표로 하고 95% Wilson 구간을 함께 쓴다(N2와 같음). 오류가 적은 점은 상한으로만 쓴다.
- 채널의 한계: 보드 FER도 TLC fit 표 [R5]의 Gaussian 모델에서 뽑은 감지 결과다. 실제 NAND의 꼬리(비 Gaussian, 셀 간 상관)는 들어 있지 않다. 공개 raw NAND 측정 데이터는 찾지 못했다(`data/README.md`). PRNG는 lane마다 xoshiro128**(주기 2^128 − 1)이며 seed 분리는 splitmix64 [R50]이다.
- workload B(FER loop)는 측정 도구의 가속이다. 시스템 결론은 workload A로 쓰고 B는 FER 깊이 결과로만 쓴다(`scope.md` 7절).

## 9. 참고: PC 호스트 실행 [측정, PC, ARM 아님]
`fpga/sw/test/build/logs/t.log`(gcc 8.5 `-O2`, x86-64, Intel Core Ultra 7 265K, 공용 서버에서 다른 작업과 함께 실행, 2026-11-30). 같은 프로그램, 같은 frame, 기능 검사 mismatch 0.

| 조건 | chain ms/frame (E) | decoder 비중 (P) | us/iteration | 평균 iteration | dec Mbps | read Mbps | float ms/frame |
|---|---|---|---|---|---|---|---|
| H1 | 0.755 | 84.8% | 302 | 2.105 | 12.8 | 12.6 | 0.446 |
| H2 | 1.268 | 90.9% | 325 | 3.545 | 7.09 | 7.02 | 0.750 |
| H3 | 1.903 | 94.0% | 332 | 5.370 | 4.58 | 4.55 | 1.033 |
| S1 | 1.029 | 88.9% | 322 | 2.825 | 8.94 | 8.84 | 0.575 |
| S2 | 1.266 | 90.9% | 327 | 3.505 | 7.12 | 7.06 | 0.701 |
| S3 | 1.890 | 93.9% | 333 | 5.315 | 4.62 | 4.59 | 1.001 |
- H1 kernel 비중: msg 0.3%, enc 5.3%, chan 8.1%, sense 0.2%, llr 0.3%, dec 84.8%, synd 1.0%. BCH(H1~H3) ms/frame: 전체 복호 0.88~1.04(syndrome 0.73, BM 0.02, Chien 0.14~0.28), encoder 0.08.
- iteration당 PC 시간 302~333 us는 5.2 GHz에서 edge당 약 45~50 cycle [계산]이다. layer, check, edge의 3중 loop에 edge마다 R 복원(분기), 포화, min 비교가 있는 스칼라 코드다.

## 10. ARM 시간 [추정]
- 근거: PC/ARM 시간 비 = 클럭 비(5.2 GHz / 0.667 GHz = 7.8) x cycle 수 비. 이 decoder는 분기 예측 실패와 의존 load가 많은 스칼라 코드이고 작업 집합(row_var 140 KB, sq 35 KB, APP 18 KB, 그 밖 50 KB)이 A9의 L1(32 KB)보다 크고 L2(512 KB)에 들어간다. Cortex-A9의 cycle 수를 PC의 2~4배로 보면 시간 비는 16~31배다 [추정].
- 그러면 [추정] decoder 5~10 ms/iteration, chain(E) H1 12~23 ms/frame, H3, S3 30~59 ms/frame, decoder 단독 0.4~0.8 Mbps(H1), 0.15~0.3 Mbps(H3, S3). `scope.md` 4.6의 앞선 추정(edge당 10~20 cycle, 10 iteration에 5~10 ms)보다 5~10배 느린 쪽이다. 앞선 추정은 PC 측정 전 값이고, 이 추정도 보드 측정으로 바꾼다.
- 프로그램 전체 실행 [추정] 1.5~3분(6조건 x (E + P 200 frame) + F 50 frame + B 200 frame x 3, UART 출력 약 25 KB는 115200 baud에서 약 2초).
