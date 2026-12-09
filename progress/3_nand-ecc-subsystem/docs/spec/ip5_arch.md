# IP5 마이크로아키텍처: PL 채널 에뮬레이터 `chan_emu` (N4-12)

상태: **stream core G4 통과** (2026-12-09, N4-12: 새 TB 42 run mismatch 0, 전체 회귀 565 run fails 0, lint 0, mutation 30/30 검출. 처리율과 LAT0는 시뮬레이션 [측정]이 [계산]과 일치, 6.2). 이 문서가 IP5 stream core의 구조, 포트, latency, 처리율, 표 적재 방식, lane 수, 자원, 검증의 원본이다. 모듈 목록은 `hierarchy.md` 6.3. CSR/AXI wrapper와 FER loop top은 N4-13이다(8절).

- 근거: `hierarchy.md` 6.3(초안), `scope.md` 4.7(자원 [추정]), 5.1(FER loop), `channel.md` 7절(xoshiro128\*\* + 이산 역CDF, 권고 G4), `numeric.md` 2절(난수 소비 순서), 3.1~3.2(격자, 표, 셀 샘플).
- golden: `model/src/gapi.c` `g_frame`(frame), `chan_sample`(`sense.c`, 셀), `g_rng_words`, `g_ch_state`, `g_ch_q`, `g_ch_T`. DPI(`tb/dpi/gdpi.c`, 이번에 함수만 추가): `gd_rng_words`, `gd_rng_state`, `gd_ch_T`, `gd_ch_state`, `gd_ch_q`. `model/src`는 바꾸지 않았다.
- 표기: **[계산]** 식이나 RTL 구조, 스크립트(`docs/spec/ip5calc.py` → `ip5calc.txt`)에서 센 값, **[측정]** Questa 시뮬레이션에서 잰 값, **[추정]** 가정이 들어간 값(LUT 매핑 등). 합성 수치는 없다.
- 그림(draw.io, 2026-12-09, RTL에서 읽어 그림): `docs/diagrams/architecture.drawio` 19쪽 `chan_emu_core`(`svg/architecture_p19.svg`), 20쪽 `xo_gen`, 21쪽 `ce_lane`(`ce_state` 포함), 22쪽 `ce_tmem`. 생성: `docs/diagrams/gen/arch.py`. 1쪽 system의 IP5 상자는 아직 계획 상자다.

## 1. 요약

| 항목 | 결정 |
|---|---|
| 기능 | codeword bit 스트림(IP3 출력 형식) → 셀마다 xoshiro128\*\* 두 word(r1, u) → state 선택 → 이산 역CDF(6단 이진 탐색) → grid region q 스트림(IP2 `llr_gen` 형식 2) |
| bit-exact 범위 | **frame 단위로 C golden `g_frame`의 q와 같다.** 난수 소비 순서도 C와 같다: frame마다 하나의 xoshiro128\*\* stream, 셀 i가 frame stream의 word 2i, 2i+1을 쓴다(2절) |
| 난수 구조 | lane마다 독립 발생기(초안)가 **아니라** 하나의 sequential stream을 cycle당 NW = 2G word씩 만드는 발생기 `xo_gen`. 다음 상태는 GF(2) jump 행렬 J = step^NW(elaboration 시 상수 함수로 계산)의 XOR 트리, word는 파이프라인(3.1) |
| lane 수 G | parameter, 1 / 2 / 5 / 10(10의 약수: 출력 beat 하나가 group R = 10/G개). 기본 **G = 10**: cycle당 출력 beat 하나 |
| 처리율 | **NGR = ceil(N/G) cycle/codeword** [계산 = 측정, 6.2]: m128 G 10 922, G 5 1,844 |
| latency | 첫 입력 beat → 첫 출력 beat LAT0 = R + XL + LL + 1 [계산 = 측정, 6.2]: G 10 15 cycle |
| 표 | T[s][j](uint32, s < 8, j < 63) lane마다 사본 1벌, 이진 탐색 단계별 메모리 6개로 나눔(3.3). 적재는 단순 write 포트 `tw_*`(cycle당 한 항목, idle에서), 설정 `cfg_npt_i`, `cfg_ob_i`, `cfg_sof_i`는 정적 입력 → N4-13에서 CSR에 연결 |
| 프레임 상태 | state channel(valid/ready, 128 bit): frame의 첫 셀 시점 xoshiro 상태(= C에서 rng_seed 뒤 메시지 word ceil(K/32)개를 쓴 상태). seed 처리(splitmix64)와 메시지 word는 N4-13의 data PRNG가 맡는다 |
| 자원 (G 10) | FF 약 7.3k [계산], 표 161,280 bit(16,128 x 10) [계산], LUT 약 6.5k~10k [추정](표 메모리 매핑에 따라, 7.2). DSP 0 |

## 2. 연산과 소비 순서 (`numeric.md` 2절, 3.2)

frame(codeword) 하나, N = NB·Z 셀, 셀 i = codeword bit c_i:
```
r1 = next(); u = next();                                          (셀 i: frame stream의 word 2i, 2i+1)
s  = state_of[c_i][ob ? r1 >> (32 - ob) : 0]                      (ob = other_bits: TLC 2, MLC 1)
q  = #{ j in 0 .. npt-1 : u >= T[s][j] }                           (0 .. npt, npt <= 63)
```
- C의 frame(`g_frame`, `tools/fer.c`): `rng_seed(seed, stream)` → 메시지 word ceil(K/32)개(`zero_cw`면 0개) → encoder → 셀 샘플 → LLR. IP5는 셀 샘플만 하고, 그 시작 상태를 state channel로 받는다. TB는 이 상태를 `gd_rng_state(seed, stream, skip)`(skip = `zero_cw` ? 0 : ceil(K/32))로 만든다.
- G개 셀을 한 cycle(group)에 처리하므로 group g는 word 2Gg .. 2Gg + 2G − 1을 쓴다. 마지막 group의 셀이 G보다 적어도 2G word를 소비하지만, 다음 frame은 새 상태로 시작하므로 결과에 영향이 없다.
- 이진 탐색: A[j] = T[s][j] (j < npt), +∞ (j ≥ npt). q = 0에서 시작해 단계 k = 0..5마다 j = q + 2^(5−k) − 1을 보고 `j < npt && u >= A[j]`이면 q += 2^(5−k). T[s][0..npt−1]이 단조 비감소이면 선형 계수와 같다(`numeric.md` 3.2, C 표는 증가하는 격자 위의 CDF라 단조). 단조가 아닌 표의 결과는 정의하지 않는다(호출자 책임, TB는 단조 표만 씀). `u = T[s][j]`는 위 구간으로 간다(C와 같음).

## 3. 구조

```
st (128b) --> [nst 버퍼] --ld--+
                               v
in beat 64b --> [bit buffer 64+G-1] --group G bit--> issue --adv--> xo_gen (NW = 2G word, XL cycle)
                                          |                               | word 2l, 2l+1
                                          +-- sideband (bit, mask, push, last) 지연선 PL단 --+
                                                                          v
                                                          ce_lane x G (state 선택 + 6단 탐색, LL = 7)
                                                                          v
                                                    pack (R = 10/G group/beat) --> sync_fifo OFD --> out beat 64b
```

### 3.1 `xo_gen` (L0, `rtl/l0/xo_gen.sv`)
| 포트 | 의미 |
|---|---|
| `ld_i`, `ld_st_i[128]` | base = ld ? ld_st : st_q. `ld_i`만 있으면 상태만 적재 |
| `adv_i` | base에서 NW word(word t = base에서 t번째 step의 출력)를 만들고 st_q ← J·base |
| `wv_o`, `w_o[NW·32]` | adv 뒤 정확히 LATENCY = NW/WPS + 1 cycle에 NW word(word t = `w_o[32t +: 32]`), 다음 adv 결과까지 유지 |
| parameter `NW`, `WPS` | word 수, 파이프라인 단당 step 수(NW의 약수) |
- 상태 형식: `{s[3], s[2], s[1], s[0]}`(`rng_t.s`), step과 출력은 `rng.h` `rng_next`를 줄마다 옮긴 함수.
- **재귀(feedback) 경로**: st_q ← J·base, J = step^NW(128 x 128 GF(2) 행렬)를 elaboration 시 상수 함수 `jmat`이 단위 벡터에 step을 NW번 적용해 만든다. 다음 상태의 bit i = `^(base & J[i])`(균형 XOR 트리). NW = 20에서 J의 1의 수 7,442, 행당 최대 70, 평균 58.1 → LUT6 트리 깊이 3 [계산, `ip5calc.txt` 2절]. step을 20번 이은 사슬(XOR 약 60단)을 재귀 경로에 두지 않기 위한 선택이다.
- **word 경로**: NST = NW/WPS 단. 단 k는 자기 입력 상태(단 0: base, 조합)에서 WPS step을 진행해 그 s[1] 값 WPS개와 step 뒤 상태를 레지스터에 넣고, 앞 단의 s[1] 값을 함께 넘긴다(출력 정렬). 마지막 단 뒤에 scrambler `rotl(s1·5, 7)·9`(상수 곱 = shift + 덧셈 2개) 레지스터. 재귀와 분리되어 있어 WPS로 단 깊이를 고를 수 있다(기본 G 10: WPS 4 → step 4개, XOR 약 12단 [계산]).
- 검사: `XO_X`(X 입력), `XO_NOLD`(첫 적재 전 advance).

### 3.2 `ce_state` (L0, `rtl/l0/ce_state.sv`, 조합)
- `s = sof[3·(4·bit + idx) +: 3]`, idx = ob 0: 0, 1: r1[31], 2: r1[31:30]. ob 3은 예약이고 2처럼 동작한다(정의, TB 확인). 입력은 r1[31:30]만.

### 3.3 `ce_tmem` (L0, `rtl/l0/ce_tmem.sv`): 표 메모리
- 6단 탐색의 단 k는 j + 1 = 2^(5−k)의 홀수 배인 j만 본다(단 0: j = 31, 단 1: 15, 47, ..., 단 5: 짝수 j). 그래서 state 하나의 63항목을 단별 메모리 6개에 나눠 둔다. 메모리 k = NS·2^k word x 32 bit(NS = 8: 8, 16, 32, 64, 128, 256 word, 합 504 word = 16,128 bit [계산]).
- 쓰기(s, j): tz = ctz(j + 1), k = 5 − tz, m = (j + 1) >> (tz + 1), 메모리 k의 word {s, m}. j = 63과 s ≥ NS는 쓰지 않는다(`CE_TW` 경고성 오류).
- 읽기 포트 k: word {s, m}, m = 이미 정한 q의 상위 k bit. `ram_sdp`(RD_LAT 1, read-first) 6개, 수정 없이 인스턴스.
- lane마다 한 벌(읽기 포트가 단마다 하나씩 필요하므로). 쓰기 포트는 모든 lane에 broadcast.

### 3.4 `ce_lane` (L1, `rtl/l1/ce_lane.sv`)
- cycle c: 입력(`in_v_i`, bit, r1, u) → `ce_state` → 메모리 0 읽기. cycle c + k(k = 1..5): 메모리 k−1의 word와 u 비교 → q bit 5−k+1, 메모리 k 읽기. c + 6: 마지막 비교 → q 레지스터. **LATENCY 7**, stall 없음(1 셀/cycle).
- 단마다 레지스터: u 32, s 3, 부분 q 6, valid → lane당 259 FF [계산].
- 검사: `CE_X`, `CE_OB`(ob = 3으로 셀 입력).

### 3.5 `chan_emu_core` (L2, `rtl/l2/chan_emu_core.sv`)
| 포트 | 방향 | 의미 |
|---|---|---|
| `cfg_npt_i[6]`, `cfg_ob_i[2]`, `cfg_sof_i[24]` | in | npt(0..63), other bits(0..2), state_of(entry (b, i) = `[3(4b + i) +: 3]`). idle에서만 바꿈 |
| `tw_en_i`, `tw_s_i[3]`, `tw_j_i[6]`, `tw_d_i[32]` | in | 표 쓰기 T[s][j], cycle당 하나, idle에서만 |
| `st_valid_i`, `st_ready_o`, `st_i[128]` | in | frame 상태(frame당 하나). 버퍼 1칸, `st_ready_o` = 버퍼 빔(레지스터) |
| `in_valid_i`, `in_ready_o`, `in_data_i[64]` | in | codeword beat. NOB = ceil(N/64)개, 셀 i = beat i/64의 bit i%64, 마지막 beat의 N 밖 bit 무시. framing 신호 없음(core가 셈, IP3 `ldpc_enc_core`와 같은 규약) |
| `out_valid_o`, `out_ready_i`, `out_data_o[64]`, `out_last_o` | out | q beat(`llr_gen` 형식 2, `ip2_arch.md` 2절): NQB = ceil(N/10)개, 셀 i = beat i/10의 `[6(i%10) +: 6]`, [63:60] = 0, 마지막 beat의 N 밖 셀 = 0. `out_last_o` = codeword의 마지막 beat |
| `idle_o` | out | 진행 중인 frame도 파이프라인 안의 group도 없음(표와 설정을 바꿔도 되는 때). 출력 FIFO에 beat가 남아 있어도 1일 수 있다 |
| parameter `G`, `WPS`, `OFD` | | lane 수(1, 2, 5, 10), `xo_gen` 단당 step(기본 2G가 4의 배수면 4, 5의 배수면 5, 아니면 2G), 출력 FIFO 깊이(≥ 2, 기본 16) |
- **bit buffer** `bb_q`(64 + G − 1 bit), 유효 bit 수 `nb_q`(현재 frame의 bit만). group 발행은 하위 G bit(마지막 group은 gv = 남은 셀 수), beat 삽입 위치는 nb_a(이번 cycle 발행 뒤의 수). `in_ready_o = nb_a < G && (frame 중간 || nb_a = 0)`: 다음 frame의 첫 beat는 버퍼가 비는 cycle(= 앞 frame 마지막 group 발행 cycle)에만 받아 버퍼에 두 frame이 섞이지 않는다. 이 조건에서도 frame 사이 빈 cycle은 없다.
- **발행(issue)**: 셀이 있고(nb ≥ G 또는 nb = 남은 셀 수), 첫 group이면 상태 버퍼가 찼고, credit이 있을 때. 발행 = `xo_gen` advance 1번(첫 group은 ld 포함). `in_ready_o`, `st_ready_o`는 레지스터 상태와 FIFO level만 본다(입력 valid나 `out_ready_i`로의 조합 경로 없음).
- **sideband 지연선**: group마다 {bit G, lane mask G, push, last}를 PL = XL + LL단 끌고 간다. bit는 XL단에서 lane으로, mask/push/last는 PL단에서 pack으로.
- **pack**: R = 10/G group이 beat 하나. R번째 group 또는 frame의 마지막 group에서 FIFO에 push. mask 밖 lane과 마지막 beat의 빈 slot은 0.
- **credit**: 파이프라인은 멈추지 않는다. push할 group은 `FIFO level + 진행 중 push 수 + 1 ≤ OFD`일 때만 발행 → FIFO가 넘칠 수 없다(`CE_OVF` 검사). 출력 ready가 계속 1이면 G 10에서 OFD ≥ PL + 2 = 15가 full rate 조건 [계산]. 기본 OFD 16.
- reset: control(계수기, valid, FIFO pointer, 상태 버퍼 valid)만. bit buffer, 상태 버퍼, 지연선 data, 발생기 상태와 word, lane datapath는 enable로만.
- 검사: `CE_X`, `CE_CFG`(idle 아닐 때 설정 변경), `CE_TWBUSY`(idle 아닐 때 표 쓰기), `CE_OVF`, `CE_ALIGN`(sideband와 lane 출력 정렬).

## 4. latency와 처리율 [계산, `ip5calc.txt` 1절; 측정은 6.2]

| 기호 | 값 |
|---|---|
| XL (`xo_gen` LATENCY) | 2G/WPS + 1: G 10 → 6, G 5 → 3, G 2 → 2, G 1 → 2 |
| LL (`ce_lane`) | 7 |
| PL | XL + LL: G 10 → 13 |
| 처리율 | 입력, 상태, 출력이 계속 준비되면 group 1개/cycle, frame 간격 **NGR = ceil(N/G)** |
| LAT0 | 첫 입력 beat handshake t0 → 첫 출력 beat t0 + R + PL + 1 (G 10: 15) |

| code | N | NOB(입력 beat) | NQB(출력 beat) | G 10 | G 5 | G 2 | G 1 |
|---|---|---|---|---|---|---|---|
| m128 | 9,216 | 144 | 922 | 922 | 1,844 | 4,608 | 9,216 |
| s32 | 2,304 | 36 | 231 | 231 | 461 | 1,152 | 2,304 |
| t8 | 96 | 2 | 10 | 10 | 20 | 48 | 96 |
(cycle/codeword = NGR [계산])

- G 10의 출력은 beat/cycle이 1이라 `llr_gen` 형식 2의 입력 한계(m128 922 cycle, `ip2_arch.md` 1절)와 같다. 즉 G를 10보다 키워도 `llr_gen` 입력이 병목이다.
- FER loop 안의 위치(`scope.md` 5.1, 100 MHz [계산]): m128에서 IP5 922 cycle, IP3 146, decoder `276·iter + 40`(ET-A). decoder가 iteration 4 이상이면(1,144 cycle) decoder가 병목, 3 이하에서는 IP5/`llr_gen`(922)이 병목. 초안의 G = 8(1,152 cycle)보다 20 % 빠르다.

## 5. 표 적재와 설정

- T는 C(`grid_build`, double)가 만든 정수 표를 그대로 쓴다(`numeric.md` 3.1). PS가 C로 표를 만들어 write 포트로 넣는다: 항목 8 x 63 = 504번 쓰기(npt 항목만 쓰면 page에 따라 120~480번). N4-13에서 `tw_*`를 AXI-Lite 창(예: `TAB[s][j]`, 주소 = base + 4(64s + j))에, `cfg_*`를 CSR 레지스터에 연결한다(DDR 적재는 두지 않는다: 표는 read 설정/채널 조건마다 한 번).
- 바꾸는 시점: `idle_o = 1`일 때만(시뮬레이션 `CE_TWBUSY`, `CE_CFG`). N4-13의 CSR은 busy 중 쓰기를 무시하고 오류 bit를 세우는 IP2 LUT 규칙(`ip2_arch.md` 3절)을 따르면 된다.
- j ≥ npt 항목의 값은 결과에 영향이 없다(탐색이 npt로 막는다). npt = 0이면 q = 0.
- state 수: 8(3 bit) 고정. TLC 8, MLC 4(state_of가 4개 미만의 state만 가리킴), ob = 0이면 state_of[b][0]만.

## 6. 검증 (G4)

### 6.1 TB와 비교 단위
| TB | 비교 | 벡터 |
|---|---|---|
| `tb/xo_gen` | adv마다 NW word 전부 대 `gd_rng_words`, wv_o 시점(LATENCY), 출력 유지 | 상태 {1,2,3,4}의 첫 4 word(`numeric.md` 2절 상수), random (seed, stream, skip 0..40)의 sequence, 적재 방식(adv와 함께/먼저), 덮어쓰는 junk 적재, adv gap. NW 20/10/4/2/1, WPS 1..20 |
| `tb/ce_state` | s 대 `gd_ch_state`(TLC page 0/1/2) / 정의(random state_of, ob 0..3) | (bit, r1[31:30]) 전부 x random 하위 bit |
| `tb/ce_tmem` | 읽기 word 대 TB 모델(read-first, 읽기 없으면 유지) | 전체 적재, random 쓰기/읽기(같은 word 동시 포함), 범위 밖 쓰기(`CE_TW` 수 고정, 내용 불변). NS 8/4/2 |
| `tb/ce_lane` | q 대 `gd_ch_q`(golden 채널 6개, npt 15/30/60/63/28/62) / 정의(random 단조 표), 시점(LATENCY 7) | 채널마다 경계 전수(모든 s, j < npt, u = T − 1, T, T + 1), random u(경계 근처, 0, 2^32 − 1 포함), random 표(동률, 0과 2^32 − 1 연속, npt 0..63, ob 0..2), 입력 gap |
| `tb/chan_emu_core` | frame마다 q 전부(beat 단위, N 밖 셀 0, [63:60] 0, `out_last_o`) 대 `gd_frame` q. golden 자기 검사(`gd_ch_q`(cw_i, word 2i, 2i+1) = `gd_frame` q). random 표 frame은 `gd_rng_words` + 정의 | golden 채널 6개 x random (seed, stream), `zero_cw` 섞음, random 표 frame(전부 0/전부 1/random bit), 상태/입력 gap, 출력 backpressure, G 10/5/2/1, OFD 2..16, WPS 변형, code t8/s32/m128. `+MEAS`: frame 간격 NGR, LAT0 |
- 모든 새 TB에 watchdog이 있다(handshake나 출력이 일정 cycle 없으면 `TB_TIMEOUT`으로 실패하고 끝냄, 조합/메모리 TB는 cycle 상한).

### 6.2 결과
2026-12-09 수퍼바이저 실행(Questa). 새 test 7개 42 run 모두 PASS(mismatch 0), 전체 회귀 565 run fails 0(기존 523 + 42), lint 파일 33 경고 0 오류 0.
- [측정] frame 간격 = NGR, LAT0 = 계산값: t8 G 10 간격 10 / LAT0 15, G 5 20 / 13, G 2 48 / 15, G 1 96 / 20, m128 G 10 922 / 15(`+MEAS` run의 `MEAS` 줄).
- m128은 3 run(frame 수 run당 수 개~수십 개)으로 양이 적다. frame 수를 늘린 장시간 run은 N4-13 FER loop TB에서 한다.
- 검수 중 고친 TB 결함 2건(RTL 변경 없음): (1) `tb_ce_tmem`이 읽기 data를 한 cycle 일찍 검사(입력을 넣은 cycle의 negedge) → 한 cycle 늦춤. (2) `tb_chan_emu_core` watchdog이 "queue는 비었고 `idle_o`만 기다리는" 구간을 보지 않아 mutant C6에서 멈춤 → idle이 아닌 채 handshake가 없으면 `TB_TIMEOUT`.

재현: `export T=<test>; ./sim/run.sh`(`sim/tests/xo_gen.cfg`, `ce_state.cfg`, `ce_tmem.cfg`, `ce_lane.cfg`, `chan_emu_core_{t8,s32,m128}.cfg`).

### 6.3 mutation
`sim/mut/m412.py`(30개: X1~X7 `xo_gen`, S1~S3 `ce_state`, M1~M3 `ce_tmem`, L1~L6 `ce_lane`, C1~C11 `chan_emu_core`), `sim/mut/run412.sh`(MS, MT, ONLY, TMO). 2026-12-09 실행: **30/30 KILLED**(C6는 watchdog 수정 뒤 재실행에서 mismatch로 검출, 6.2).

## 7. 자원 (XC7Z020, G = 10, WPS 4, OFD 16)

### 7.1 구조 계수 [계산, `ip5calc.txt` 2~3절]
| 부분 | 구조 |
|---|---|
| `xo_gen` 재귀 | J의 XOR 입력 7,442(행당 최대 70), 상태 128 FF |
| `xo_gen` word 경로 | step 20개 x XOR2 160 = 3,200 XOR2, 덧셈기 32 bit 40개, FF 3,206(상태, 단 상태 4 x 128, s[1] word 누적 1,920, 출력 word 640) |
| `ce_lane` x 10 | 32 bit 비교 60개, 6 bit 비교 60개, state mux 24:3 x 10, FF 2,590 |
| 표 | lane당 16,128 bit(단별 8/16/32/64/128/256 x 32), 합 161,280 bit |
| core | bit buffer 73, 지연선 22 x 13, FIFO 61 x 16 = 976, 상태 버퍼 129, 제어 약 40 FF |
| 합 | FF 약 7.3k |

### 7.2 LUT와 메모리 [추정]
- `xo_gen`: 재귀 XOR 트리 1,680 LUT6(균형 트리를 그대로 셈 [계산]), word 사슬 XOR 약 800~1,100(LUT6당 XOR2 3~4개), 덧셈기 약 1,280(bit당 1 LUT + carry) → 약 3.8k~4.1k LUT.
- `ce_lane` x 10: 비교와 mux 약 120 LUT/lane → 1.2k.
- 표 메모리 두 안: (a) 전부 LUTRAM(RAM32M/RAM64M SDP 기준 lane당 약 490 LUT) → 4.9k LUTM, BRAM 0. (b) 단 4, 5(128, 256 word)를 BRAM18 하나의 두 포트에 두고(쓰기는 idle에서만이라 한 포트를 쓰기와 시분할) 단 0~3만 LUTRAM(lane당 약 110 LUT) → BRAM18 10개(BRAM36 5) + 1.1k LUT. `ram_sdp`는 추론형이라 v1 RTL은 (a)/(b)를 고르지 않는다. (b)는 포트 2개짜리 메모리 wrapper가 필요하다(N4-13 이후, 합성 리포트를 보고 결정).
- core: FIFO(LUTRAM 약 45) + 제어 약 300.
- 합 [추정]: (a) 약 10k LUT(LUTRAM 4.9k 포함), BRAM 0 / (b) 약 6.5k LUT, BRAM36 5. `scope.md` 4.7의 초안 [추정](G 8, 3k~5k LUT, BRAM36 4)보다 크다: 차이는 (1) 하나의 sequential stream을 cycle당 20 word 만드는 발생기(lane별 독립 발생기면 bit-exact frame이 안 된다), (2) lane마다 표 사본, (3) G 10. G 5로 줄이면 발생기와 표가 약 절반(처리율도 절반, 1,844 cycle/codeword) [계산/추정].
- 합성 수치는 없다. Vivado 리포트로 확인할 것(8절).

## 8. N4-13에 넘기는 것과 확인하지 못한 것
- FER loop top: data PRNG(`rng_seed`의 splitmix64(64 bit 상수 곱), 메시지 word ceil(K/32)개 → IP3 정보 beat 64 bit), 그 뒤 상태를 frame 순서대로 IP5 state channel에 넣는 FIFO(IP3 latency만큼 앞서 감), IP5 → `llr_gen`(형식 2) → IP1, 비교와 계수기. CSR: 표 창, `cfg_*`, busy 중 쓰기 규칙.
- timing: `xo_gen` 재귀(XOR 트리 깊이 3 + mux), word 단(step 4개), 덧셈기 2개 단, lane의 32 bit 비교 + 주소 mux(메모리 읽기 → 비교 → 다음 메모리 주소)가 100 MHz에 맞는지 미확인. lane 경로가 길면 단마다 레지스터를 하나 더 두는 안(LL 7 → 13)이 있다.
- 표 메모리 매핑(7.2 (a)/(b))과 LUT 수는 합성 전 추정이다.
- C replay(보드 FER loop의 bit-exact 확인, `scope.md` 5.1)는 N4-13 이후.
