# FER loop top 마이크로아키텍처: `fer_loop` (N4-13)

상태: **stream/제어 top G4 통과(수퍼바이저 재실행 확인: 회귀 605 run fails 0, lint 0)** (2026-12-09, N4-13; 결과 7절). 이 문서가 PL 안의 Monte Carlo FER loop(`scope.md` 5.1)의 구조, 포트, latency, 계수기 정의, 검증 계획의 원본이다. 모듈 목록은 `hierarchy.md` 6.4. AXI-Lite CSR과 top(`fer_csr`, `fer_top`, N4-14)은 10절: G4 통과(수퍼바이저 재실행 확인 2026-12-09: 회귀 623 run fails 0, lint 0, mutation 24/24 검출. 검수에서 done_sticky 우선순위를 고침, 10.2).

- 근거: `scope.md` 5.1(FER loop), `ip5_arch.md` 8절(N4-13에 넘기는 것), `ip3_arch.md`(IP3 stream core), `ip2_arch.md`(형식 2), `ip1_arch.md`/`hierarchy.md` 3.4(decoder core), `numeric.md` 2절(난수 소비 순서).
- golden: `model/tools/fer.c`의 frame 루프 하나(점 하나, decoder 하나), frame = `g_frame`(`gd_frame`), 복호 = `g_decode`(`gd_decode`), seed = `rng_seed`(`gd_rng_state`, `gd_rng_words`). DPI 함수는 새로 추가하지 않았다. `model/src`는 바꾸지 않았다.
- 표기: **[계산]** 식이나 RTL 구조에서 센 값, **[측정]** Questa 시뮬레이션에서 잰 값, **[추정]** 가정이 들어간 값. 합성 수치는 없다.
- 그림(draw.io, 2026-12-09, RTL에서 읽어 그림): `docs/diagrams/architecture.drawio` 23쪽 `fer_top`, 24쪽 `fer_loop`, 25쪽 `fer_csr`, 26쪽 `dp_gen`, 27쪽 `sm_seed`, 28쪽 `fer_cmp`(`svg/architecture_p23.svg` .. `p28.svg`). 생성: `docs/diagrams/gen/arch.py`. `fer_csr`의 run 제어 상태와 busy 중 쓰기 규칙은 Mermaid(`docs/diagrams/fer_csr_run.md`). IP5(`chan_emu_core`)는 `ip5_arch.md`의 그림 참조.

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
- (N4-14에서 완료, 10절) AXI-Lite CSR `fer_csr` + `fer_top`. frame 결과(`fr_*`)는 CSR로 읽지 않는다(C replay용 출력이 필요해지면 FIFO와 창을 더한다).
- `fer.c`의 `hist`, `cls_err`, `okh/udh`, raw BER 계수. raw BER는 IP5 출력 q와 cw bit가 필요하다(hard LUT 부호 대 cw).
- 보드 C replay(`scope.md` 5.1).

## 10. AXI4-Lite CSR와 top: `fer_csr`, `fer_top` (N4-14)

- 파일: `rtl/l3/fer_csr.sv`(레지스터와 규칙), `rtl/l3/fer_top.sv`(`axil_slave` + `fer_csr` + `fer_loop` 인스턴스와 배선만, 자기 로직 없음). `fer_loop`와 그 하위, `axil_slave`는 수정하지 않았다.
- 틀은 IP1/IP3 CSR(`ip1_arch.md` 8.1, 8.6, `ip3_arch.md` 6)과 같다: `axil_slave`의 strobe(한 cycle에 쓰기 하나, 읽기 하나), 같은 cycle의 읽기는 쓰기 전 상태, 정의되지 않은 주소는 0을 읽고 쓰기는 무시, 주소 [1:0]과 WSTRB 무시, 응답 OKAY, 예약 bit는 저장하지 않고 0을 읽음, ERR은 W1C(같은 cycle이면 set 우선), done_sticky와 `irq_o = done_sticky`(레벨).
- parameter: `fer_top` = `FCLK_MHZ`(100), `ADDR_W`(12, 12..32: TAB 창이 0x800..0xFFF), `G`, `DW`, `SFD`, `ENC_OFD`, `CE_OFD`, `P`, `SH_PIPE`, `QD`, `ET_LAT`(`fer_loop`로 전달). `fer_csr` = `ADDR_W`, `FCLK_MHZ`(1..255), `G`(CONFIG 표시용 1..15), `W_CH`(2..8). 잘못된 값은 elaboration 실패.

### 10.1 레지스터 맵 (AXI4-Lite, 32 bit)
| offset | 이름 | 접근 | reset | 내용 |
|---|---|---|---|---|
| 0x000 | ID | R | 0x46450001 | [31:16] 0x4645("FE"), [15:0] 버전 1 |
| 0x004 | CONFIG | R | | [7:0] FCLK_MHZ, [11:8] W_CH, [15:12] G, [23:20] log2 Z |
| 0x008 | CTRL | W | | bit0 start, bit1 stop. 읽으면 0 |
| 0x00C | STATUS | R | 0 | bit0 busy(`fer_loop` busy 또는 done cycle), bit1 done_sticky, bit2 err_any(ERR ≠ 0) |
| 0x010 | ERR | R/W1C | 0 | bit0 START_BUSY, bit1 BAD_CFG, bit2 CFG_BUSY, bit3 TAB_BUSY, bit4 LUT_BUSY, bit5 LLR_RANGE |
| 0x014 | RUNS | R | 0 | 끝난 run 수(`done_o` 수) |
| 0x024 | CODE_ID | R | | [7:0] MB, [15:8] NB |
| 0x028 | CODE_HASH | R | | IP1/IP3와 같은 shift 표 FNV-1a 32 |
| 0x040 / 0x044 | SEED_LO / SEED_HI | RW | 0 | `cfg_seed`[31:0] / [63:32] (`fer.c`의 점 seed `seed ^ (p << 48)`) |
| 0x048 / 0x04C | F0_LO / F0_HI | RW | 0 | 첫 stream `cfg_f0` |
| 0x050 | NFR | RW | 0 | frame 수(0이면 frame 없이 끝남) |
| 0x054 | MAX_FE | RW | 0 | 오류 frame 상한(0 = 없음) |
| 0x058 | ITER_MAX | RW | 20 | 32 bit 그대로 저장(IP1과 같은 aliasing 방지). 유효 1..63, loop에는 [5:0] |
| 0x05C | FLAGS | RW | 0x1 | [1:0] et(0 none, 1 ET-A, 2 ET-B, 3 = BAD_CFG), [2] zero_cw. [31:3]은 저장하지 않음 |
| 0x060 | CH_CFG | RW | 0 | [5:0] npt, [9:8] ob(other bits). 나머지 저장하지 않음 |
| 0x064 | SOF | RW | 0 | [23:0] state_of 표(`ip5_arch.md` 3.2) |
| 0x080 | FRAMES | R | 0 | `cnt_frames` |
| 0x084 | FE | R | 0 | `cnt_fe` |
| 0x088 | FE_INFO | R | 0 | `cnt_fe_info` |
| 0x08C | UNDET | R | 0 | `cnt_undet` |
| 0x090 | OK | R | 0 | `cnt_ok` |
| 0x094 | ITMAX_OK | R | 0 | [5:0] `cnt_itmax_ok` |
| 0x098 | RANGE | R | 0 | `cnt_range`(LUT가 포화 저장되므로 항상 0이어야 함) |
| 0x0A0 / 0x0A4 | BE_LO / BE_HI | R | 0 | `cnt_be`(48 bit) 쌍 |
| 0x0A8 / 0x0AC | ITERS_LO / ITERS_HI | R | 0 | `cnt_iters`(40 bit) 쌍 |
| 0x0B0 / 0x0B4 | CYC_LO / CYC_HI | R | 0 | `cyc`(48 bit, run의 busy cycle 수) 쌍 |
| 0x100 + 4 i | LUT[i] | RW | 0 | i = 0..63, IP2 형식 2 표 `full[q]`. 쓰기는 [7:0]을 int8로 받아 golden 포화(`g_llr_sat`) 저장, 범위 밖이면 LLR_RANGE. 읽기는 부호 확장(`ip2_arch.md` 3과 같음) |
| 0x800 + 4 (64 s + j) | TAB[s][j] | W | | s = 0..7, j = 0..62: IP5 표 항목(`tw_*`, `ip5_arch.md` 5). 쓰기 전용, 읽으면 0. j = 63은 항목이 아니므로 정의되지 않은 주소(무시, 오류 없음) |
- 계수기는 `fer_loop`의 것을 그대로 읽는다(start에서 `fer_loop`가 0으로, done부터 최종). 표 값의 read-back이 없는 이유: 표는 `ce_tmem`(lane마다 한 벌, 쓰기 포트만)에 있고 CSR에 사본을 두면 16,128 bit가 늘어난다 [계산]. 표가 맞는지는 결과(계수기)로 확인한다.

### 10.2 규칙
- 그림: run 제어 상태(IDLE/BUSY/DONE_CYCLE), `done_sticky`, 주소별 쓰기 규칙(busy 중 무시와 ERR)은 `docs/diagrams/fer_csr_run.md`(Mermaid). 블록 배선은 `architecture.drawio` 25쪽.
- "busy" = `fer_loop` `busy_o`(start cycle s의 다음 cycle s + 1부터 마지막 busy cycle e까지). STATUS.busy는 여기에 done cycle(e + 1)을 더한 값이다: done cycle에는 `busy_o` = 0이지만 done_sticky가 아직 0이라, 이렇게 해야 "STATUS.busy = 0이면 done_sticky = 1"이 성립한다(PS polling이 끝과 done을 한 번에 본다).
- **start**: idle에서 CTRL bit0 = 1이면 그 쓰기 cycle s에 `start_o`(조합). ITER_MAX ∉ 1..63 또는 et = 3이면 시작하지 않고 BAD_CFG(초안에 없던 검사: `ldpc_dec_csr`의 BAD_DESC 중 같은 두 조건). busy 중 start는 START_BUSY, 무시(`fer_loop` FL_START가 나지 않음).
- **stop**: busy 중 CTRL bit1 = 1이면 `stop_o` 1 cycle(`fer_loop` 3절: 새 frame을 시작하지 않고, 시작한 frame은 끝까지 세어 끝냄). idle의 stop은 무시(오류 없음). start와 stop이 같은 쓰기면 idle에서는 start만, busy에서는 stop과 START_BUSY.
- **done_sticky**: `fer_loop` `done_o`에서 set, busy가 아닐 때의 CTRL 쓰기(값 무관)로 clear. done cycle에는 set이 우선하고, 그 cycle에 받아들여진 start(`start_o`)만 clear한다(새 run의 시작). 이유: stop이나 CTRL = 0 쓰기가 우연히 done cycle에 도착하면 done_sticky가 지워져 irq가 오르지 않기 때문이다(2026-12-09 수퍼바이저 검수에서 수정, 처음 구현은 clear 우선). irq 응답(ack)은 CTRL = 0 쓰기 또는 다음 start.
- **busy 중 쓰기**: 설정 레지스터(0x040..0x064), LUT, TAB 쓰기는 무시하고 각각 CFG_BUSY, LUT_BUSY, TAB_BUSY를 세운다(`ip2_arch.md` 3의 LUT 규칙을 설정 전체로 넓힘). 그래서 `cfg_*`, `lut_o`, 표는 run 내내 고정이고(`fer_loop` FL_CFG, FL_TWBUSY가 나지 않음) 진행 중 run의 결과는 바뀌지 않는다. busy 중 범위 밖 LUT 쓰기는 LUT_BUSY만 세운다. seed/f0/nfr/max_fe는 `fer_loop`가 start에서 표본하므로 busy 중 써도 run에는 영향이 없지만, 규칙을 하나로 두기 위해 같이 막았다(다음 run 설정은 done 뒤에 쓴다).
- ERR의 모든 원인이 쓰기이므로(쓰기 strobe는 cycle당 하나) 같은 bit의 W1C와 set이 한 cycle에 겹치는 일은 없다. RTL은 그래도 set 우선으로 쓴다.
- **계수기 읽기와 일관성**: 32 bit 계수기는 읽기 한 번이 한 cycle의 표본이다. 32 bit를 넘는 값(BE 48, ITERS 40, CYC 48 bit)은 X_LO, X_HI 쌍으로 읽는다. **X_LO 읽기가 그 strobe cycle의 전체 값을 잡고 상위 부분을 shadow 레지스터에 둔다. X_HI는 그 shadow를 돌려준다.** 그래서 LO → HI 순서로 읽으면 run 중에 계수기가 바뀌어도 {HI, LO}는 한 cycle의 값이다(HI만 읽으면 마지막 LO 읽기 시점의 값, reset 뒤 0). 쌍마다 shadow가 따로 있어 쌍을 섞어 읽어도 된다. 서로 다른 레지스터는 다른 cycle의 표본이다: 계수기 전체를 한 시점으로 보려면 done 뒤(done_sticky = 1)에 읽는다. 읽기의 부작용은 `axil_slave`가 AR마다 strobe를 한 번만 내므로 R 채널이 밀려도 한 번이다.
- reset: 레지스터 전부 0(ITER_MAX 20, FLAGS 0x1 제외). ID/CONFIG/CODE_ID/CODE_HASH는 상수. 시뮬레이션 검사 `FC_DONE`(busy 중 done).

### 10.3 PS 순서 (한 run)
1. (채널 조건이 바뀌었을 때) TAB 504번(npt 항목만 쓰면 8 · npt번), CH_CFG, SOF, LUT 64번. ERR.LLR_RANGE 확인.
2. SEED_LO/HI, F0_LO/HI, NFR, MAX_FE, ITER_MAX, FLAGS 중 바뀐 것.
3. ERR W1C(선택), CTRL = 1. ERR.BAD_CFG면 시작하지 않은 것.
4. 끝 대기: STATUS polling(busy = 0이면 done_sticky = 1) 또는 irq. 중간 진행은 FRAMES, FE와 쌍(LO → HI)으로 볼 수 있다. 일찍 끝내려면 CTRL = 2.
5. 계수기 전부, ERR. CTRL = 0으로 irq ack(또는 다음 start).
- `fer.c` 대응: SEED = `seed ^ (p << 48)`(점 p), F0 = 그 점의 첫 stream, NFR = max_frames, MAX_FE = max_fe. 결과의 `frames, fe, fe_info, undet, fe_ok, be_info, iters, itmax_ok`가 3절의 계수기다.
- 걸리는 시간 [계산]: TAB 504 + LUT 64 + 설정 약 10 = 약 580번 쓰기. `axil_slave`는 응답을 기다리는 master에서 3 cycle/쓰기이므로 PL 쪽만 약 1,740 cycle(100 MHz 17 µs). PS의 AXI GP 쓰기 지연은 보드에서 잰다(미측정).

### 10.4 검증 (G4)
| TB | 비교 | 벡터 |
|---|---|---|
| `tb/fer_csr` (`sim/tests/fer_csr.cfg`) | 매 cycle(negedge) 레지스터 모델과 `rd_data_o`, `start_o`, `stop_o`, `done_sticky_o`, `cfg_*` 전부, `lut_o`, `tw_*` | `fer_loop` handshake 모델(start → busy random 길이 → done, stop 뒤 단축), 계수기 입력 random 전폭(LO와 HI 읽기 사이에도 바뀜). strobe 직접(매 cycle random 쓰기/읽기, 모든 상대 시점) 또는 `axil_slave` + BFM(VALID/READY 지연 random 0..8, BFM 읽기 값도 모델과 비교). 주소: 레지스터 전부, 비정렬, 정의되지 않은 주소, LUT 창, TAB 창(j = 63 포함). 값: ITER_MAX 0/1/63/64/2^32−1, et 3, LUT int8 범위 안/밖. coverage 항목 26~28개가 모두 나와야 PASS |
| `tb/fer_top` (`sim/tests/fer_top_{t8,s32,m128}.cfg`) | AXI-Lite BFM만으로 10.3 순서. 끝에 BFM으로 읽은 계수기 전부(FRAMES, FE, FE_INFO, UNDET, OK, ITMAX_OK, BE 쌍, ITERS 쌍) 대 `fer.c` frame 루프 DPI golden(`tb_fer_loop`와 같은 golden), RANGE = 0, CYC 쌍 = busy cycle 수, RUNS, STATUS, ERR(예상 원인과 정확히 같음), 설정 read-back(= run의 값). frame 결과는 hierarchy(`u_loop.fr_*`)로 frame 단위 비교 | 채널 7종(hard/soft), ITER_MAX/ET 목록, zero_cw, max_fe, stop(CTRL), 연속 run(표 재적재와 재사용), busy 중 설정/LUT/TAB/start 쓰기(무시, ERR, 결과 불변), 쌍 읽기(LO 시점 값과 같음, run 중 감소 없음), 거절된 start(BAD_CFG: STATUS 0x4, 계수기 불변), 끝 대기 polling과 irq, irq ack. G 10/5/1, DW 1/16, SFD 2 |
- watchdog: 두 top TB 모두 run이 열려 있는 동안(start_o부터 done_o까지, 보낼 것이 없고 done만 기다리는 구간 포함) frame 결과나 loop 내부 stream handshake가 `+WDOG` cycle 동안 없으면 `TB_TIMEOUT`. BFM은 handshake마다 자체 timeout(AXIL_TIMEOUT).
- 시점: TB 입력은 posedge non-blocking, 검사는 negedge. `fer_csr` TB의 모델은 비교 뒤 한 cycle 진행한다(DUT가 다음 posedge에 표본).
- busy 중 쓰기 시험의 경계: top TB는 "결과가 3개 이상 남았고 stop/max_fe 종료가 없는" 동안에만 busy 중 쓰기와 stop을 보낸다(BFM 쓰기가 run 끝 뒤에 도착하면 그것은 idle 쓰기라 시험 의도와 다름). run의 마지막 cycle에 걸친 쓰기 시점은 `fer_csr` TB(매 cycle random)가 다룬다.

### 10.5 mutation
- `sim/mut/m414.py`(C1~C20 `fer_csr`, T1~T3 `fer_top`), 실행 `sim/mut/run414.sh`(MS, MT, ONLY, TMO). 결과는 10.6.

### 10.6 결과
2026-12-09 hw-worker 실행(Questa). 수퍼바이저 재실행 전.

| test | run | 결과 | 내용 |
|---|---|---|---|
| `fer_csr` | 9 | PASS 9 | 직접 strobe 4 run(10만~30만 cycle, 매 cycle 비교), AXI-Lite BFM 4 run(BFM 읽기 7,582~19,863개 비교, VALID/READY 지연 0..8), W_CH 4/8, G 5, `bad_g0` elaboration 실패. mismatch 0, coverage 항목 전부 |
| `fer_top_t8` | 5 | PASS 5 | 38 run, frame 960(오류 frame 463, decoder 실패 469, undet 14), busy 중 무시된 쓰기 116, stop 8, 쌍 읽기 342, 거절된 start 7, irq 대기 22. G 10/5/1, DW 1/16, SFD 2 |
| `fer_top_s32` | 2 | PASS 2 | 10 run, frame 105(오류 71), busy 중 쓰기 22, stop 4, 쌍 읽기 114 |
| `fer_top_m128` | 2 | PASS 2 | 5 run, frame 30(오류 14), busy 중 쓰기 13, stop 1, 쌍 읽기 54 |
- BFM으로 읽은 계수기(FRAMES, FE, FE_INFO, UNDET, OK, ITMAX_OK, BE, ITERS)가 run마다 `fer.c` frame 루프 golden과 mismatch 0, RANGE 0, CYC = busy cycle 수, frame 단위 비교 mismatch 0. busy 중 쓰기는 ERR 해당 bit를 세우고 결과와 설정 read-back을 바꾸지 않았다.
- 전체 회귀: `REGRESSION: tier=all runs=623 fails=0 wall=2492.3s`(기존 605 + 새 18, `sim/regression_all.log`).
- lint: `LINT: files=39 tops=35 warnings=0 errors=0`.
- mutation 23개(`sim/mut/m414.out`, test `fer_csr`의 q_dir/q_axi/dir_short/axi_fast와 `fer_top_t8`의 q_t8/t8_mix): **23 KILLED, 동치 0**.

| mutant | 내용 | 검출 |
|---|---|---|
| C1, C2 | busy 중 설정 / LUT 쓰기 저장 | `fer_csr` cfg_outputs, `fer_top_t8` |
| C3, C17 | busy 중 TAB 쓰기 전달 / j = 63 전달 | `fer_csr` table_write (C3는 `fer_top_t8`에서 FL_TWBUSY도) |
| C4 | busy 중 start 통과 | `fer_csr`, `fer_top_t8` |
| C5, C6 | ITER_MAX > 63, et 3 허용 | `fer_csr` start, `fer_top_t8`(거절된 start) |
| C7 | idle stop 통과 | `fer_csr`, `fer_top_t8`(예상하지 않은 stop_o) |
| C8 | done cycle에 받아들여진 start가 있어도 done이 우선 | `fer_csr`만(done cycle의 CTRL 쓰기는 top TB에서 만들지 않음) |
| C21 | done cycle의 모든 CTRL 쓰기가 done을 지움(처음 구현의 동작) | `fer_csr`만 |
| C9, C12, C20 | W1C 없음, LUT 범위 경계, busy 중 범위 밖 LLR_RANGE | `fer_csr`, `fer_top_t8` |
| C10, C11 | shadow를 HI 읽기에서 잡음, HI 즉시값 | `fer_csr`만(t8 run의 계수기 상위 bit는 0이라 top에서는 같음) |
| C13, C14, C15, C19 | LUT 부호 확장 없음, zero_cw 0, seed 반쪽 교환, ob bit 위치 | `fer_csr`, `fer_top_t8`(C13, C19는 read-back, C14, C15는 golden) |
| C16 | STATUS.busy에 done cycle 없음 | `fer_csr`, `fer_top_t8`(polling 뒤 done_sticky) |
| C18 | RUNS를 start에서 셈 | `fer_csr`만 |
| T1 | irq가 done 펄스 | `fer_top_t8` |
| T2 | stop 배선 끊김 | `fer_top_t8`(stop 뒤 frame 발행 수) |
| T3 | OK 계수기 배선 | `fer_top_t8`(golden) |

### 10.7 자원 [계산/추정]
| 부분 | FF [계산] | LUT [추정] |
|---|---|---|
| `fer_csr` 설정 | SEED/F0 128 + NFR/MAX_FE/ITER_MAX 96 + FLAGS 3 + CH_CFG 8 + SOF 24 = 259 | 쓰기 enable 디코드 약 30 |
| `fer_csr` LUT | 64 x W_CH(6) = 384 | 포화 약 20, 읽기 mux 64:1 x 6 약 70 |
| `fer_csr` 제어, ERR, RUNS, shadow | done 1 + ERR 6 + RUNS 32 + shadow 16 + 8 + 16 = 79 | RUNS 덧셈 약 32 |
| `fer_csr` 읽기 mux | 0 | 약 45 입력 x 32 bit: 약 300~400 |
| `axil_slave` | 약 85 (주소 2 x 12, data 2 x 32, 상태 5) | 약 20 |
| 합 | 약 800 | 약 0.5k~0.6k |
- FER loop 전체(8절 33k~45k LUT [추정])에 비해 1~2 %. timing: 읽기 mux(6단 정도)와 `start_o` 조합 경로(`axil_slave` 출력 flop → 주소 디코드 → `cfg_ok` → `fer_loop` start → `dp_gen`/`fer_cmp` 표본)가 후보다. 100 MHz 미확인 [추정: 문제 없을 것으로 보지만 합성 전].
