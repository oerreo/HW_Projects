# FER loop top 마이크로아키텍처: `fer_loop` (N4-13)

상태: **stream/제어 top G4 통과(수퍼바이저 재실행 확인: 회귀 605 run fails 0, lint 0)** (2026-12-09, N4-13; 결과 7절). 이 문서가 PL 안의 Monte Carlo FER loop(`scope.md` 5.1)의 구조, 포트, latency, 계수기 정의, 검증 계획의 원본이다. 모듈 목록은 `hierarchy.md` 6.4. AXI-Lite CSR 연결(`fer_csr`, `fer_top`)은 이 문서 9절의 "남은 것"이다.

- 근거: `scope.md` 5.1(FER loop), `ip5_arch.md` 8절(N4-13에 넘기는 것), `ip3_arch.md`(IP3 stream core), `ip2_arch.md`(형식 2), `ip1_arch.md`/`hierarchy.md` 3.4(decoder core), `numeric.md` 2절(난수 소비 순서).
- golden: `model/tools/fer.c`의 frame 루프 하나(점 하나, decoder 하나), frame = `g_frame`(`gd_frame`), 복호 = `g_decode`(`gd_decode`), seed = `rng_seed`(`gd_rng_state`, `gd_rng_words`). DPI 함수는 새로 추가하지 않았다. `model/src`는 바꾸지 않았다.
- 표기: **[계산]** 식이나 RTL 구조에서 센 값, **[측정]** Questa 시뮬레이션에서 잰 값, **[추정]** 가정이 들어간 값. 합성 수치는 없다.

## 1. 요약

| 항목 | 결정 |
|---|---|
| 기능 | seed와 첫 stream, frame 수를 받아 frame f = (seed, f0 + i)마다 메시지 → IP3 → IP5 → IP2(형식 2) → IP1 → 정보 bit 비교 → 계수기. DDR 경로 없음 |
| bit-exact 범위 | `fer.c`의 같은 설정(점 하나의 `seed ^ (p << 48)`을 `cfg_seed_i`로, decoder `fix:w=6,7,8:nms=12:it=<ITER_MAX>:et=<ET>:aupd=1`)과 **frame 단위로** 같다: frame마다 decode 성공(ok), 사용 iteration, 정보 bit 오류 수, frame 오류 여부. 계수기 `frames, fe, fe_info, undet, fe_ok, be_info, iters, itmax_ok`가 `fer.c`의 같은 이름 값과 같다(3절) |
| 메시지 | data PRNG `dp_gen`: `rng_seed`(splitmix64, 상수 곱은 digit-serial `sm_seed`) → xoshiro128** 2 step/cycle로 64 bit beat(word 2b = 하위 32 bit). `zero_cw`면 0 beat이고 상태를 진행하지 않는다. 메시지 뒤 상태(첫 채널 셀의 상태)를 skip pass로 먼저 구해 메시지보다 **먼저** state FIFO로 IP5에 보낸다(2.2, 초안과 달라진 점) |
| 비교 기준 | 같은 `dp_gen`을 하나 더 두어(기준 PRNG) 메시지를 다시 만든다. codeword를 저장하지 않는다(BRAM 0) |
| 출력 경로 | IP1의 `out_pack`(수정 없음, `out_info = 1`, `stat_en = 1`)이 frame마다 정보 beat KB개 + 상태 beat 1개를 내고, `fer_cmp`가 그것을 기준 메시지와 비교. `axi_wr_eng` 자리는 `fer_cmp`가 대신한다(명령 즉시 수락, data 소비 뒤 `wr_done`) |
| 정지 | frame 수 `cfg_nfr_i`, 오류 frame 상한 `cfg_max_fe_i`(0 = 없음), 외부 `stop_i`. 상한에 걸린 뒤 진행 중이던 frame은 끝까지 흘려 보내되 세지 않는다(`fer.c`와 같은 계수) |
| 처리율 | frame 간격 = 단계별 간격의 최대 [계산, 5절]: m128 G 10에서 IP5/`llr_gen` 922 cycle 대 decoder 276·iter + 40 → iteration 4 이상에서 decoder 병목 |
| 제어/설정 | 이 단계는 단순 포트(9절의 CSR 연결 전). 설정은 idle에서만 바꾼다 |

## 2. 구조

```
start/stop/cfg --> [fer_loop 제어: busy, 발행/완료 수, 종료]
                         |
  dp_gen (data) --msg beat 64b--> ldpc_enc_core --cw beat 64b--> chan_emu_core --q beat 64b--> llr_gen(fmt 2)
      |  state 128b                                    ^ st                                       | int8 x LPB
      +--> sync_fifo (SFD) ----------------------------+                                           v
                                                                                                llr_load
                                                                                                   | LLR word, rdy/rel
                                                                                                   v
  dp_gen (ref) --msg beat 64b--> fer_cmp <--hard/status beat 64b-- out_pack <--hard RAM, cw_done-- ldpc_dec_core
                                    |  wr_done ---------------------^ (cmd_ready = 1)
                                    v
                         frame 결과(fr_*), 계수기(cnt_*), hit(오류 상한)
```

### 2.1 `sm_seed` (L0, `rtl/l0/sm_seed.sv`): `rng_seed`의 digit-serial 구현
- 연산(`rng.c`): `x = seed ^ (stream · C0)`; 두 번 `x += GOLD; z = x; z = (z ^ z>>30)·C1; z = (z ^ z>>27)·C2; out = z ^ z>>31` → a, b; 상태 `{s3, s2, s1, s0} = {b[63:32], b[31:0], a[63:32], a[31:0]}`.
- 상수 곱 5번(64 bit, mod 2^64)을 한 곱셈기로 차례로: cycle마다 피승수의 DW bit digit 하나 × 상수(64 bit)를 누산기에 더하고, 상수 레지스터를 DW만큼 왼쪽, 피승수를 오른쪽으로 민다. 곱 하나 = ND = 64/DW cycle.
- parameter `DW` ∈ {1, 2, 4, 8, 16, 32, 64}(기본 16). `LATENCY = 5·ND + 1`(start cycle → `done_o` cycle, 기본 21) [계산].
- 포트: `start_i`(펄스, seed와 stream 표본), `seed_i[64]`, `stream_i[64]`, `abort_i`(진행 중 연산 버림), `busy_o`, `done_o`(펄스), `st_o[128]`(done부터 다음 start까지 유지).
- `rng_seed`의 "상태가 전부 0이면 s0 = 0x9E3779B9" 분기는 넣지 않는다: a = mix(x + GOLD), b = mix(x + 2·GOLD)이고 splitmix64의 mix는 전단사라 a = b = 0이면 x + GOLD = x + 2·GOLD(mod 2^64)가 되어 GOLD = 0이어야 하므로 도달 불가능하다 [계산].
- golden: `gd_rng_state(seed, stream, 0)`.

### 2.2 `dp_gen` (L1, `rtl/l1/dp_gen.sv`): frame 상태와 메시지
- 설정(`start_i` 때 표본): `seed_i[64]`, `f0_i[64]`(첫 stream), `nfr_i[32]`(frame 수, 0이면 아무 frame도 만들지 않음), `zero_i`. 제어: `stop_i`(레벨: 새 frame을 시작하지 않음), `abort_i`(즉시 idle, 출력 버림).
- 출력 순서: frame f의 **상태**(메시지 뒤 xoshiro 상태 = 첫 채널 셀의 상태, `s_*` 128 bit)가 frame f의 첫 메시지 beat보다 먼저 나간다. 상태는 frame f − 1의 메시지가 나가는 동안 나갈 수 있다.
  - 이유(N4-13 시뮬레이션에서 발견, 초안과 달라진 점): `chan_emu_core`는 frame의 상태 없이는 그 frame의 입력 beat를 하나까지만 받는다. 초안처럼 상태를 메시지 뒤에 내면 KB > 1인 code(s32, m128)에서 메시지 → IP3 → IP5 → 상태 대기의 순환으로 **deadlock**이 된다(t8은 KB = 1이라 드러나지 않았다). 상태를 메시지 전에 내되 같은 생성기로 순서대로 하면(skip pass → 상태 → 메시지) deadlock은 없지만 IP5가 frame 사이에 기다려 m128 저잡음에서 frame 간격이 922가 아니라 최대 1,209 cycle [측정]이었다. 그래서 단을 나눴다.
- 단 셋:
  - seed: `sm_seed`. 시작한 frame 수 < nfr이고 stop이 아니고 seed 단이 비어 있으면 stream = f0 + i로 seed 시작(= frame **시작**, `fc_q` 증가). 결과는 A가 가져갈 때까지 `sm_seed` 출력에 두고, 가져가는 cycle에 다음 seed를 시작한다.
  - A(상태): `xa_q`, 시드 상태 사본 `sa_q`. A_IDLE →(take) A_SKIP(KB cycle, 2 step/cycle, 출력 없음; zero면 생략) → A_ST(`s_valid_o`) → A_RDY(`sa_q`를 B가 가져갈 때까지) → A_IDLE.
  - B(메시지): `xb_q ← sa_q` 뒤 KB beat, beat b = {word 2b+1, word 2b}, word = `rotl(s1·5, 7)·9`, 받은 beat마다 2 step(zero면 data 0, 진행 없음).
  - A는 B보다 최대 한 frame 앞선다. 자원은 128 bit 레지스터 3개(xa, sa, xb)와 step 2개짜리 XOR 망 2벌(A, B) [계산].
- 포트: `m_valid_o/m_ready_i/m_data_o[64]`(IP3 입력), `s_valid_o/s_ready_i/s_data_o[128]`(IP5 state channel 형식), `fin_o`(시작한 frame이 모두 나갔고 더 시작하지 않음), `busy_o = !fin_o`. valid와 data는 레지스터에서만 나온다.
- frame 간격(출력이 계속 ready) [계산 = 측정, 7절]: max(LATENCY_seed + 1, KB + 3). DW 16에서 m128 131, s32 35, t8 22. start → 첫 상태 LATENCY + KB + 3, 첫 beat LATENCY + KB + 5(m128 154).
- stop 뒤: 상태가 이미 나간 frame과 그 뒤 최대 2개(A 안의 frame, seed 중인 frame)가 끝까지 나간다.
- golden: 메시지 beat = `gd_rng_words(seed, f, K/32)`, 상태 = `gd_rng_state(seed, f, zero ? 0 : K/32)`.
- K가 64의 배수여야 한다(IP3와 같은 조건, elaboration 검사).

### 2.3 `fer_cmp` (L1, `rtl/l1/fer_cmp.sv`): 비교와 계수기
- 입력 stream 두 개: `h_*`(`out_pack` 출력 beat: frame마다 정보 beat KB개, 그다음 상태 beat 1개 `{word1, word0}`, word0 = [5:0] iters, [6] ok, [26:16] nunsat), `r_*`(기준 `dp_gen` 메시지 beat).
- 정보 beat: 두 stream이 함께 valid일 때만 둘 다 받는다(join, `h_ready_o = r_valid_i && 정보 구간`, `r_ready_o = h_valid_i && 정보 구간`). XOR → `popcnt`(N 64, PIPE 1) → frame 누산 nei.
- 상태 beat: `h`만 받는다. 그 cycle에 frame 결과 = {nei(마지막 정보 beat의 popcount 포함), ok, iters, nunsat}를 결과 레지스터에(`fr_valid_o` 1 cycle). frame 오류 `fe_f = (nunsat ≠ 0) || (nei ≠ 0)`(3절).
- `wr_done_o`: KB번째 정보 beat와 상태 beat를 받은 다음 cycle에 각각 1 cycle(= `out_pack`의 명령 두 개에 대한 `axi_wr_eng` `done_o` 자리).
- 계수기(3절)는 `fr_valid`의 다음 cycle에 갱신. `frz_q`(계수 정지): `fr` 반영 뒤 frames = nfr이거나 (max_fe ≠ 0 && fe ≥ max_fe). 정지 뒤 결과는 `fr_cnt_o = 0`으로 나가고 계수기는 변하지 않는다. `hit_o` = 오류 상한 도달(레벨).
- `clr_i`(start): 계수기, frz, 부분 frame 상태 초기화.

### 2.4 `fer_loop` (L3, `rtl/l3/fer_loop.sv`): 인스턴스, 배선, loop 제어
- 인스턴스: `dp_gen` x 2(data, ref), `sync_fifo`(state, W 128, DEPTH SFD), `ldpc_enc_core`, `chan_emu_core`, `llr_gen`, `llr_load`, `ldpc_dec_core`, `out_pack`, `fer_cmp`. 하위 모듈은 수정하지 않았다.
- loop 제어(이 계층): `busy_q`. idle에서 `start_i` → 두 `dp_gen` start, `fer_cmp` clr, `out_pack` start(주소 pointer, 의미 없음), 발행 수 `nem_q`(data `dp_gen`의 상태 handshake 수 = IP5로 보낸 frame 수)와 완료 수 `ncp_q`(`fr_valid` 수), cycle 계수 `cyc_q` 0. data `dp_gen`의 `stop_i` = `stop_q || hit`(stop_q: busy 중 `stop_i` 펄스를 잡아 둠). 종료 cycle e: `busy && dgen fin && ncp_q = nem_q && !fr_valid` → `busy_q ← 0`, `done_o` 1 cycle, 기준 `dp_gen` abort.
- 고정 배선: `llr_gen` fmt = 2, `ldpc_dec_core` `run_i = busy`, `out_pack` `out_en = stat_en = out_info = 1`, `cmd_ready_i = 1`, `st_sat_i = 0`, IP3/IP5의 `out_last_o`와 `llr_load` `sat_cw_o`는 쓰지 않음(`llr_load` `range_ev_o`는 계수 `cnt_range_o`).
- state FIFO 깊이 SFD(기본 4, ≥ 2): 상태는 frame의 메시지 전에 들어가고 IP5가 그 frame을 시작할 때(상태 버퍼 1칸으로) 나간다. FIFO의 상태는 frame 순서이고 맨 앞 상태의 frame은 메시지가 이미 나갔거나 나가는 중이므로(A는 B보다 한 frame만 앞섬) FIFO가 차도 `dp_gen`이 기다릴 뿐 deadlock은 없다. SFD 2와 4를 모두 시험했다(7절).

## 3. 계수기 정의 (`fer.c`와의 대응)

frame마다 HW가 아는 값: 정보 bit 오류 수 nei(정보 bit K개 대 기준 메시지), decoder ok, iters, nunsat(최종 hard의 불만족 check 수). `fer.c`는 codeword 전체 n bit의 오류 수 nerr를 쓴다. HW는 parity bit의 기준을 갖지 않으므로 아래 동치를 쓴다.
- nunsat = 0 ⇔ hard가 codeword. hard가 codeword이고 정보 bit가 메시지와 같으면 systematic encoder가 유일하므로 hard = cw → nerr = 0. hard가 codeword가 아니면 hard ≠ cw → nerr > 0. 그래서 **(nerr > 0) ⇔ (nunsat ≠ 0 || nei ≠ 0)** [계산, 증명]. ET-A/none에서 ok = (nunsat = 0)이고, ET-B에서는 상한까지 돌면 hard가 codeword여도 ok = 0이므로(`dec_fix.c` 143행) ok만으로는 정할 수 없다. TB는 이 동치를 쓰지 않고 golden의 cw와 hard로 nerr를 직접 센다.

| 계수기 (폭) | 갱신(세는 frame마다) | `fer.c` |
|---|---|---|
| `cnt_frames_o` (32) | +1 | `frames` |
| `cnt_fe_o` (32) | +fe_f | `fe` |
| `cnt_fe_info_o` (32) | +(nei ≠ 0) | `fe_info` |
| `cnt_undet_o` (32) | +(ok && fe_f) | `undet` |
| `cnt_ok_o` (32) | +ok | `fe_ok` |
| `cnt_be_o` (48) | +nei | `be_info` |
| `cnt_iters_o` (40) | +iters | `iters` |
| `cnt_itmax_ok_o` (6) | ok && iters > 값이면 iters | `itmax_ok` |
| `cnt_range_o` (32) | `llr_load` range event 수(LUT 항목이 ±(2^(W_CH−1)−1) 밖일 때만) | (없음, 0이어야 함) |
| `cyc_o` (48) | busy인 cycle 수 | - |

- `fer.c`의 `cls_err`, `hist`(전체 bit 오류 위치/수), `okh/udh`(iteration별 분포), `rber_meas`(hard read raw BER)는 이 단계에서 세지 않는다(9절).
- 정지 규칙: `fer.c`는 frame을 센 뒤 `fe ≥ max_fe || frames ≥ max_frames`이면 멈춘다. HW도 같은 frame까지 세고 멈춘다(`frz`). 그래서 `max_fe`로 멈춘 실행도 계수기가 `fer.c`와 같다. 이미 발행된 뒤쪽 frame은 decoder까지 흘려 보내고(`fr_valid_o`는 나옴, `fr_cnt_o = 0`) 세지 않는다.
- frame 결과 port(TB와 이후 C replay용): `fr_valid_o`, `fr_idx_o[32]`(start 뒤 0부터), `fr_nei_o`, `fr_ok_o`, `fr_iters_o[6]`, `fr_nunsat_o[11]`, `fr_fe_o`, `fr_cnt_o`.

## 4. 포트 (`fer_loop`)

| 포트 | 방향 | 의미 |
|---|---|---|
| `cfg_seed_i[64]`, `cfg_f0_i[64]`, `cfg_nfr_i[32]`, `cfg_max_fe_i[32]`, `cfg_zero_i` | in | frame f = 0..nfr−1의 (seed, stream f0 + f), 오류 frame 상한(0 = 없음), all-zero codeword. start에서 표본 |
| `cfg_iter_max_i[6]`, `cfg_et_i[2]` | in | decoder 설정(core가 codeword마다 표본). busy 중 고정 |
| `cfg_npt_i[6]`, `cfg_ob_i[2]`, `cfg_sof_i[24]`, `lut_i[64·W_CH]` | in | IP5 설정, IP2 표(`full[q]`, 형식 2). busy 중 고정 |
| `tw_en_i`, `tw_s_i[3]`, `tw_j_i[6]`, `tw_d_i[32]` | in | IP5 표 쓰기. idle에서만(busy 중에는 버림, 시뮬레이션 `FL_TWBUSY`) |
| `start_i`, `stop_i` | in | 펄스. start는 idle에서만(busy 중 무시, `FL_START`). stop은 busy 중: 새 frame 발행 중지, 진행 중 frame은 끝내고 센다 |
| `busy_o`, `done_o` | out | 실행 중, 종료 펄스(계수기 최종) |
| `cnt_*`, `cyc_o` | out | 3절. start에서 0 |
| `fr_*` | out | 3절 |

parameter: `G`(IP5 lane, 기본 10), `DW`(seed digit, 기본 16), `SFD`(state FIFO, 기본 4, ≥ 2), `ENC_OFD`(2), `CE_OFD`(16), decoder `P`(= Z), `SH_PIPE`, `QD`, `ET_LAT`(ldpc_pkg 기본).

## 5. latency와 처리율 [계산]

frame 간격(정상 상태) = 단계 간격의 최대. 100 MHz 기준 codeword/s = 1e8 / 간격.

| 단계 | m128 | s32 | t8 | 근거 |
|---|---|---|---|---|
| `dp_gen`(DW 16) | 131 | 35 | 22 | 2.2 |
| IP3 `ldpc_enc_core` | 146 | 69 | 10 | `ip3_arch.md` 4.3 |
| IP5 `chan_emu_core` G 10 | 922 | 231 | 10 | `ip5_arch.md` 4 |
| IP2 `llr_gen` 형식 2 | 922 | 231 | 10 | `ip2_arch.md` 1 |
| IP1 core(ET-A, N iteration; 상한 정지는 276 N) | 276 N + 40 | 276 N + 40 | 7절 [측정] | `ip1_arch.md` 6.5(E = 273은 m128/s32 공통) |
| `out_pack` + `fer_cmp` | 약 2 + 3·KB/2 = 194 | | | `hierarchy.md` 3.3(m128 2 beat/3 cycle) |

- m128: decoder가 N ≥ 4(1,144 cycle)에서 병목, N ≤ 3이면 IP5/`llr_gen`(922). 모두 [계산]이고 측정은 7절.
- s32는 base 행렬과 E = 273이 m128과 같아(P = Z = 32) decoder 식이 같다. 그래서 s32는 iteration 1(316)에서도 decoder가 IP5(231)보다 느리다: s32 구성은 항상 decoder 병목이다. t8(E = 33)은 식을 따로 세우지 않고 측정값만 적는다(7절).
- 첫 frame의 latency(start → 첫 `fr_valid`)는 단계 latency의 합이라 의미가 적다. TB가 [측정]으로 보고한다.

## 6. 검증 (G4)

### 6.1 leaf와 L1
| TB | 비교 | 벡터 |
|---|---|---|
| `tb/sm_seed` | `st_o` 대 `gd_rng_state(seed, stream, 0)`, `done_o` 시점(LATENCY), `busy_o`, abort 뒤 재시작 | random (seed, stream) 수천, 경계(0, 2^64−1, 상위/하위만 1), 연속 start, abort. DW 1/2/4/8/16/32/64, 잘못된 DW elaboration 실패 |
| `tb/dp_gen` | frame마다 메시지 beat 대 `gd_rng_words`, 상태 대 `gd_rng_state`, frame 수 = nfr, stop 뒤 시작한 frame만 끝냄, fin/busy, abort | random seed/f0/nfr(0, 1, 수십), zero, m/s backpressure random, stop 시점 random. code t8/s32/m128 |
| `tb/fer_cmp` | 결과 레코드(nei, ok, iters, nunsat, fe, cnt), 계수기 전부, wr_done 시점과 수, frz/hit 대 TB 참조 모델 | random hard/기준 beat(오류 수 0, 1, 다수, 전부), 상태 word random, 두 stream의 valid 흔듦, max_fe/nfr 정지 경계 |

### 6.2 top (`tb/fer_loop`)
- golden: TB가 `fer.c`의 frame 루프를 DPI로 다시 돈다: frame i마다 `gd_frame(g, h, seed, f0 + i, zero)` → cw, llr → `gd_decode` → hard, iters, ok, synd → nerr(n bit), nei(K bit) → 계수기와 정지 규칙(3절). DUT의 frame 결과(`fr_*`)를 순서대로 frame 단위 비교하고 끝에 계수기 전부를 비교한다. 표는 `gd_ch_T`, state_of는 `gd_ch_state`, LUT는 `gd_ch_llr`(형식 2 `full[q]`).
- 구성: code t8/s32(필수, frame 수십~수백), m128(frame 수를 줄여 1 run 이상); 채널은 hard read(오류 frame이 나오는 raw BER)와 soft(+2/+6); ET-A/ET-B/none, ITER_MAX 변형; `zero_cw`; `max_fe` 정지, `stop_i` 정지, 연속 실행(start 두 번 이상, 표와 설정 변경 포함); G 10/5/2.
- 내부 stall: decoder가 병목인 구성에서 IP5 출력의 `out_valid && !out_ready` cycle 수와 `llr_load` 입력의 stall을 TB가 hierarchy로 세어 보고하고, `+NEEDSTALL=1` run은 0이면 실패.
- watchdog: frame 결과(`fr_valid_o`)나 내부 stream handshake가 `TB_TIMEOUT` cycle 동안 없으면, **보낼 것이 없고 `busy_o`/`done_o`만 기다리는 구간을 포함해** 실패하고 끝낸다(N4-12 교훈).
- 시점: 입력(start, stop, 설정)은 posedge에서 non-blocking, 검사는 negedge. DUT가 posedge에 표본하므로 start를 넣은 cycle의 다음 negedge부터 `busy_o = 1`을 기대한다.

### 6.3 회귀와 mutation
- `sim/tests/sm_seed.cfg`, `dp_gen_{t8,m128}.cfg`, `fer_cmp_{t8,m128}.cfg`, `fer_loop_{t8,s32,m128}.cfg`(8 test, 40 run). 전부 `all`에 들어가고 run마다 하나는 quick(`q`).
- native 교차 확인: `fer_loop_s32` `s32_xfer_a/b`는 TB의 DPI 재구현이 아니라 **native golden 실행 파일** `model/build/fer`(설정 `model/cfg/fl413a.cfg`, `fl413b.cfg`, seed 4191, stream 0부터)의 출력 계수(frames, fe, fe_info, undet, fe_ok = okh 합, be_info = cls 정보 수, iters = avg_it·frames, itmax_ok)를 `+XREF`로 받아 DUT 계수기와 비교한다.
- mutation `sim/mut/m413.py`(31개: S1~S7 `sm_seed`, D1~D10 `dp_gen`, F1~F8 `fer_cmp`, L1~L6 `fer_loop`), 실행 `sim/mut/run413.sh`(MS, MT, ONLY, TMO).

## 7. 결과

2026-12-09 hw-worker 실행(Questa). 같은 날 수퍼바이저가 전체 회귀(605 run fails 0), lint(files 37 경고 0), mutation 표본 6개(S4, D5, F4, L4, L6 KILLED, D3 동치로 SURVIVED)를 재실행해 같은 결과를 확인했다.

### 7.1 test별
| test | run | 결과 | 내용 |
|---|---|---|---|
| `sm_seed` | 9 | PASS 9 | DW 1/2/4/8/16/32/64, 완료 600~6,000 계산/run, restart/abort, 잘못된 DW elaboration 실패 |
| `dp_gen_t8` | 5 | PASS 5 | frame 57~274/run, stop/abort/restart, DW 1/16/64, MEAS |
| `dp_gen_m128` | 3 | PASS 3 | frame 22~27/run(beat 2,700~3,200) |
| `fer_cmp_t8` | 4 | PASS 4 | frame 634~1,015/run, 계수기 매 cycle 비교 |
| `fer_cmp_m128` | 2 | PASS 2 | frame 142~146/run |
| `fer_loop_t8` | 8 | PASS 8 | frame 126~299/run(합 1,414), 7개 채널, ET-A/B/none, ITER_MAX 1/3/5/8/10/20/63, max_fe, stop, zero, G 10/5/2/1, DW 1/16/64, SFD 2, nfr 0, 잘못된 SFD |
| `fer_loop_s32` | 6 | PASS 6 | frame 26~300/run, native `fer` 교차 2 run |
| `fer_loop_m128` | 3 | PASS 3 | frame 8, 21, 12 |
- top의 frame 단위 비교(idx, nei, ok, iters, nunsat, fe, 계수 여부)와 run마다 계수기 전부 mismatch 0. 오류 frame, decoder 실패, ok인데 오류가 있는 frame(undet)이 모두 나왔다(t8에서 undet 1~7개/run).
- native 교차: s32 hard(page 1, alpha 1.5) 300 frame: native `fer` = DUT = (frames 300, fe 120, fe_info 120, undet 0, ok 180, be 2,607, iters 3,498, itmax_ok 19). soft 7 level(page 2, alpha 1.65) 200 frame: (200, 6, 6, 0, 194, 149, 934, 15) [측정].
- 전체 회귀, lint: 7.3.

### 7.2 처리율 [측정]
| 구성 | 조건 | frame 결과 간격 | 비고 |
|---|---|---|---|
| m128 G 10 | 저잡음(page 1 hard, alpha 1.2), 평균 iteration 1.92, 12 frame | 평균 **922.0** cycle(최소 370, 최대 1,198: decoder iteration 차이로 결과가 몰려 나옴) | IP5/`llr_gen` 한계 922 [계산]과 일치. IP5 출력 stall 0 |
| m128 | iteration 상한 20에서 실패 | 5,520 = 276·20 | decoder 병목. IP5 출력 stall 13,083 cycle/6 frame |
| m128 | ET-A 6 iteration | 1,696 = 276·6 + 40 | |
| s32 | ET-A 3 iteration / 상한 20 | 868 = 276·3 + 40 / 5,520 | s32는 항상 decoder 병목(IP5 231) |
| t8 | ET-A 1 iteration / 상한 20 | 58 / 900~913 | |
| `dp_gen` m128 / s32 / t8 | 출력 ready 1 | 131 / (계산 35) / 22 | = max(LATENCY + 1, KB + 3) |
- 100 MHz로 환산하면 m128 저잡음 108,460 codeword/s, 정보 888 Mbps [계산: 측정 간격에서]. 이 값은 시뮬레이션 cycle 기준이고 100 MHz 달성 여부는 미확인이다.
- 내부 stall 조건: `+NEEDSTALL=1` run(t8 q, s32 q/mix, m128 q/mix)에서 IP5 출력 `out_valid && !out_ready` cycle이 0보다 크다(decoder 병목이 실제로 걸림).

### 7.3 회귀, lint, mutation
- 전체 회귀: `REGRESSION: tier=all runs=605 fails=0 wall=1472.9s`(기존 565 + 새 40, `sim/regression_all.log`).
- lint: `LINT: files=37 tops=33 warnings=0 errors=0`.
- mutation 31개: **30 KILLED, 1 등가(D3)**. D3(`zero_cw`일 때 B 단 상태도 진행)는 그때 메시지 data가 0으로 고정되고 `xb_q`가 다른 곳에 쓰이지 않아 관측할 수 없는 등가 mutant다. 대신 D10(`zero_cw` 0 고정 제거)을 넣었고 검출됐다. L6의 첫 정의(`s_valid`로 발행 수)는 선언 순서 때문에 compile 오류였으므로 검출로 치지 않고 다른 mutant(L6: 정지 뒤 frame을 완료 수에 넣지 않음, watchdog으로 검출)로 바꿨다.

| mutant | 내용 | 결과 (검출 test) |
|---|---|---|
| S1~S3, S5~S7 | 상수, mixer shift, 출력 shift, a/b 순서, 두 번째 증가, digit shift | KILLED (`sm_seed`, `fer_loop_t8`) |
| S4 | abort cycle에 결과 레지스터 씀 | KILLED (`sm_seed`: done 없이 st_o 바뀜) |
| D1 | done cycle에 다음 seed 시작 | KILLED (`dp_gen` MEAS 간격, `fer_loop_t8`) |
| D2, D4, D7, D8, D10 | word 순서, stream +2, 메시지를 skip 뒤 상태에서, skip 없음, zero 0 고정 없음 | KILLED |
| D3 | zero에서 B 상태 진행 | 등가(관측 불가) |
| D5, D6 | fin_o가 대기 seed 무시, stop 무시 | KILLED (`dp_gen` protocol) |
| D9 | B가 메시지 중간에 덮어씀 | KILLED (`dp_gen_m128`, `fer_loop_t8`) |
| F1~F8 | fe 규칙(parity 무시), 마지막 beat nei 누락, max_fe 비교 >, undet 규칙, itmax_ok에 실패 frame, wr_done 하나 누락, join 깨짐, 정지 뒤 frame 계수 | KILLED (`fer_cmp`; F4는 `fer_loop_t8`에서는 안 걸림) |
| L1 | max_fe가 발행을 멈추지 않음 | KILLED (`fer_loop`: hit 뒤 frame 32개 발행) |
| L2 | 종료가 완료 수를 안 봄 | KILLED (FL_END, frame 수) |
| L3 | cyc_o가 idle도 셈 | KILLED (`cyc_o` 검사) |
| L4 | stop 무시 | KILLED (`fer_loop_s32`: stop 뒤 20 frame) |
| L5 | range 계수 오류 | KILLED |
| L6 | 정지 뒤 frame을 완료 수에서 뺌 | KILLED (TB_TIMEOUT: `done_o` 대기 구간 watchdog) |

## 8. 자원 [계산/추정]

합성 수치는 없다(Vivado는 사용자 환경). 아래 FF와 bit는 RTL 구조에서 센 값 [계산], LUT/DSP는 매핑 가정이 들어간 값 [추정].

| 부분 | FF [계산] | LUT / DSP [추정] |
|---|---|---|
| `sm_seed` (DW 16) | op 64 + 상수 64 + 누산 64 + x 64 + a 64 + 결과 128 + 제어 6 = 454 | 16 x 64 bit 곱(하위 64 bit) + 64 bit 덧셈: LUT 약 0.6k~1k, 또는 DSP48 4개 |
| `dp_gen` (sm_seed 제외) | xa/sa/xb 384 + seed/stream 128 + nfr/fc 64 + 제어 약 20 = 약 600 | step 2개 XOR 망 x 2단(A, B) 약 0.3k~0.5k, scrambler 덧셈 4개(32 bit) 약 130 |
| `dp_gen` x 2 (data, 기준) | 약 2.1k | 약 2k~3k LUT 또는 LUT 1.2k + DSP 8. 기준 `dp_gen`의 A 단 상태 출력은 쓰이지 않아 `xa_q`와 skip 망은 합성에서 지워질 수 있다 |
| `fer_cmp` | 계수기 5 x 32 + 48 + 40 + 6 = 254, frame 결과 약 100, idx/한계 96, 제어 약 15 = 약 465 | `popcnt` 64 약 60, 덧셈기(48/40/32 bit) 약 250, 비교 약 60 |
| state FIFO (128 x 4) | 512 bit(LUTRAM이면 FF 아님) | LUTRAM 약 90 |
| loop 제어 | 32 x 3 + 48 + 4 = 148 | 약 150 |
| 새 RTL 합 | 약 3.3k (FIFO를 FF로 두면 약 3.8k) | 약 2.6k~4k LUT (DSP 0~8) |

- 하위 IP(수정 없음) [추정, 각 문서]: IP1 core + `llr_load` + `out_pack` 22.3k~27.8k(`ip1_arch.md` 9절, BRAM36 64), IP5 G 10 6.5k~10k(`ip5_arch.md` 7.2), IP3 약 2k(`scope.md` 4.7), IP2 1k 미만. FER loop 전체는 약 33k~45k LUT [추정](XC7Z020 53,200의 62~85 %), BRAM36은 IP1의 64 + IP5 안 (b)를 고르면 5. 넘치면 첫 대안은 IP5 G 5(처리율 절반: m128 1,844 cycle, 대신 decoder N ≥ 7에서는 차이 없음 [계산]) 또는 IP1 P = 64(`scope.md` 4.5).
- timing: 새 RTL에서 긴 경로 후보는 `sm_seed`의 16 x 64 곱 + 64 bit 덧셈(한 cycle)과 `dp_gen`의 2 step + scrambler(덧셈 2개 직렬, m_data는 조합 출력이고 IP3 입력 레지스터까지). 100 MHz 미확인. DW를 8로 줄이면 곱이 절반(seed latency 41, frame 간격 m128은 그대로 131) [계산].

## 9. 남은 것
- AXI-Lite CSR(`fer_csr` + `axil_slave`, 표 창 `TAB[s][j]`, LUT 창, `cfg_*`, 계수기 읽기 64 bit 쌍, busy 중 쓰기 규칙 `ip2_arch.md` 3절) → `fer_top`.
- `fer.c`의 `hist`, `cls_err`, `okh/udh`, raw BER 계수. raw BER는 IP5 출력 q와 cw bit가 필요하다(hard LUT 부호 대 cw).
- 보드 C replay(`scope.md` 5.1).
