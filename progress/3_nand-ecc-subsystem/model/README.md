# model: NAND ECC 서브시스템 C golden model (N2)

C99, 표준 라이브러리만. `src/`는 PC와 ARM bare-metal에서 같은 소스로 컴파일되는 라이브러리다(파일 I/O 없음, 메모리는 `plat.c` 한 곳: PC는 malloc, `-DPLAT_ARENA`이면 정적 arena). 수치 규칙은 `docs/spec/numeric.md`, 결과는 `docs/spec/n2_results.md`.

## 구조
| 파일 | 내용 | kernel |
|---|---|---|
| `src/plat.c` | 메모리 할당 계층(`PLAT_ARENA`이면 정적 블록, `plat_arena_used`: N3) | - |
| `src/rng.c/h` | xoshiro128** [R50], splitmix64 seed, Box-Muller(검증용) | K_RNG(채널 안) |
| `src/code.c/h` | QC 표(`code/qc_*.txt`)와 alist 파서, H 전개(CSR), dual-diagonal 구조 검사, syndrome | K_SYND |
| `src/enc.c/h` | QC dual-diagonal encoder(선형 시간), 임의 H의 GF(2) 소거 encoder(외부 code, rank) | K_ENC |
| `src/chan.c/h` | TLC fit 모델([R5] 표, α, 평균 이동 d `chan_tlc_shift`: 자체 knob), MLC 해석 모델([R3], 격자 위 수치 convolution), 최적 기준 전압 | 표 생성(측정 제외) |
| `src/sense.c/h` | 감지 격자, 정수 누적확률 표, 이산 역CDF 샘플러(정수만), read 설정(hard, retry offset, soft L), 해석/표 raw BER | K_CHAN, K_SENSE |
| `src/llr.c/h` | LLR LUT(double → int8), hard ±A, `llr_map` | K_LLR |
| `src/dec_ref.c/h` | float 참조: SPA, NMS, OMS × flooding, horizontal layered. 임의 H | 비교용 |
| `src/dec_fix.c/h` | 고정소수점 layered min-sum(RTL golden), 형식 parameter, ET-A/B, APP 갱신 규칙 `aupd`(0 SAT, 1 EXACT, N2b), dump hook | K_DEC |
| `src/bch.c/h` | GF(2^14) BCH t = 73 (9207, 8192): LFSR encoder, syndrome, iBM, Chien | K_BCH_* |
| `src/policy.c/h` | read retry 상태 기계(hard → retry → soft 단계, soft 중심 offset `soft_off`), 지연 모델 | K_POLICY |
| `src/gapi.c/h` | golden kernel 경계 API(N3): RTL TB(DPI-C), 벡터 생성기, ARM이 쓰는 평평한 C 함수. 아래 "golden API" 절 | - |
| `tools/io.c/h` | PC 전용: 파일, 설정(`key value`, 같은 이름의 환경변수가 우선), 시계 | - |
| `tools/fer.c` | Monte Carlo FER 시뮬레이터(설정 파일, 오류 frame 수 정지, checkpoint 재시작, 실패 frame 통계, kernel 시간) | - |
| `tools/xdump.c`, `tools/fixref.py`, `tools/xcheck.sh` | 고정소수점 decoder의 kernel 경계 trace와 독립 Python 구현 비교 | - |
| `tools/rtab.c` | raw BER, 기준 전압, retry offset 표 | - |
| `tools/dexp.c/h` | N2b 실험용 decoder 변형(APP 갱신, R 상한, 2의 보수 포화, 반올림, 고정소수점 flooding). golden 아님. fer의 `exp:` decoder | - |
| `tools/dtr.c` | N2b 메커니즘 탐침: frame 탐색, layer별 포화/뒤집힘 통계, 변수 하나의 값 수준 기록 | - |
| `tools/pol.c` | read retry 정책 Monte Carlo(최종 FER, 평균 read 횟수, 지연) | - |
| `tools/gsum.py` | N2b 표(iteration 상한별 FER, 메모리 bit) | - |
| `tools/prof.c` | kernel별 PC 시간 | - |
| `tools/qc2alist.py` | 자체 code를 alist로(AFF3CT 입력) | - |
| `tools/queue.sh`, `tools/aff.sh`, `tools/summ.py` | FER 설정 순차 실행(checkpoint 재시작), AFF3CT 실행, 결과 표(95% Wilson 구간) | - |
| `tests/t.c`, `tests/tg.c`, `tools/det.sh` | `make test`(tg: golden API를 `dfix_decode` trace와 값 단위로 대조) | - |
| `tests/tn4.c` | `make test`(N4-0): golden 추가 API G1~G4, G6, G7, G9 시험과 Questa DPI smoke 기대값(`DPIREF`) | - |
| `tests/perm.c` | `make test`(N4-0, G8): 열 순서 독립성 시험(`docs/spec/ip1perm.c`를 이관), m128/s32/t8 | - |
| `tools/ldsched.py`, `tools/romgen.py`, `tools/schedchk.py`, `tools/n4.sh`, `cfg/rom.cfg` | N4-0(G5): IP1 스케줄 기준 모델(`ip1calc.py`에서 이관), ROM package/ROM text/사건 목록 생성, `ip1calc.txt` 대조, `make test`의 N4 부분 | - |
| `tools/vgen.c`, `tools/vec.sh`, `cfg/vec.cfg` | test vector 생성(방향성 + random, `../data/vec/`, `data/README.md`)과 checksum 비교 | - |
| `cfg/` | 실행 설정(`r*` 외부 기준과 AWGN, `n*` NAND, `aff/*.args` AFF3CT 인자) | |
| `results/` | 실행 결과 텍스트 | |
| `code/`, `tools/gen.py`, `chk.py`, `qclib.py` | N1의 code 구성과 검증 | |

## 실행
명령행 인자를 쓰지 않는다(`process-privacy.md`). 설정은 `CFG` 환경변수가 가리키는 파일과 같은 이름의 환경변수.
```sh
sh ../data/scripts/fetch.sh && sh ../data/scripts/build_aff3ct.sh   # 프로젝트 디렉토리 기준 경로는 data/README.md
make                     # build/t, tg, fer, xdump, rtab, prof, dtr, pol, vgen  (gcc, -O2 -ffp-contract=off, -j1)
make ext                 # C2 alist와 자체 code alist
make test                # 단위 50항목 + golden API 9항목 + N4 golden 12항목 + ROM/스케줄 5항목 + 순서 독립성 3 code
                         #  + fer 결정성 + 고정소수점 교차 검사 + 벡터 재현
make vec                 # test vector 생성(../data/vec/)과 ../data/scripts/vec.sha256 비교
make rom                 # IP1 ROM package와 ROM text를 ../rtl/gen에 생성(make test는 생성 결과가 rtl/gen과 같은지만 검사)
Q="cfg/r1.cfg ..." sh tools/queue.sh      # FER 실행 (job 파일로)
sh tools/aff.sh                            # AFF3CT 교차 실행 (cfg/aff/*.args)
CFG=cfg/tab.cfg ./build/rtab; CFG=cfg/prof.cfg ./build/prof
CFG=cfg/p1.cfg ./build/pol; CFG=<dtr 설정> ./build/dtr          # N2b
```

## fer 결과 줄 형식
`pt <x> sigma <σ> rber_ana <해석> rber_tab <정수 표> rber_meas <측정 hard> frames <N> sec <초>`, 이어서 decoder마다
`d<i> fe <frame 오류> fer <FER> fe_info <정보 비트 frame 오류> ber_info <정보 BER> undet <ok인데 틀린 frame> avg_it <평균 iteration> dec_ms <frame당 ms> cls <실패 frame 오류 비트: 정보 열, p0 열, dual-diagonal 열> hist <실패 frame 오류 수 분포: 1-2, 3-5, 6-10, 11-20, 21-50, 51+> itmax_ok <ok frame의 최대 iteration> okh <맞게 ok된 frame 수, iteration 1..> udh <undetected 수, iteration 1..>`, BCH는 `fer_binom`(이항 꼬리) 추가, `prof_ms`(frame당 msg, enc, chan, llr ms).
- decoder spec 추가 키(N2b): `aupd=0|1`(APP 갱신 규칙), `sc=<scale>`/`A=<hard 크기>`(그 decoder 전용 LLR 표, 폭 = w_ch), `exp:`(tools/dexp.h 변형: `appw=1`, `rcap=`, `asym`, `rnd=`, `flood`).
- frame 오류는 codeword 전체 비교(정보 비트만 비교한 값은 `fe_info`). AFF3CT는 정보 비트 기준이다.

## golden API (`src/gapi.h`, N3)
RTL TB가 DPI-C로 golden을 직접 부르고, 벡터 생성기(`tools/vgen.c`)가 같은 함수로 기대값을 만든다. decoder 결과와 중간 값은 `dfix_decode` 자체에서 온다(trace는 그 dump hook으로 기록). 단위 kernel 함수(shifter, CNU, R 선택, APP 갱신, 셀 하나)는 `numeric.md` 3.2, 4.2~4.4를 check 하나/셀 하나 단위로 옮긴 것이며 `tests/tg.c`가 m128/s32/t8, NMS/OMS, SAT/EXACT, ET none/A/B 4구성에서 trace와 모든 값을 대조한다(1,000만 값 이상, mismatch 0; 일부러 틀린 APP 갱신과 shifter를 넣으면 FAIL함을 확인).

| 경계 | 함수 | 입력 → 출력 | RTL 대응 |
|---|---|---|---|
| 문맥 | `g_new(qc_text)`, `g_del`, `g_cfg(wc, wm, wa, corr, par, iters, et, aupd)`, `g_cfg_default` | QC 표 텍스트 → 문맥(기본 = IP1 형식 (6,7,8) NMS 12 ET-A 20 EXACT) | parameter, CSR |
| 구조 | `g_info(G_N/K/M/MB/NB/Z/NEDGE/...)`, `g_shift(r, c)`, `g_layer_cols(L, cols)` | code 크기, shift 표, layer의 block 열(오름차순) | shift/순서 ROM |
| decoder 전체 | `g_decode(llr, hard, &iters, &synd)` → ok | int8 LLR n개 → hard n개, iteration 수, 출력의 불만족 check 수, ok flag | IP1 codeword 단위 비교 |
| syndrome, encoder | `g_syndrome(x)`, `g_encode(u, cw)` | bit → 불만족 check 수 / 정보 → codeword | IP1 상태, IP3 |
| 중간 dump | `g_decode_trace(...)` 후 `g_tr_layer(it, L, G_LI/G_Q/G_ROLD/G_RNEW/G_LO, out)`, `g_tr_lane(it, L, kind, j, out[Z])`, `g_tr_cn(it, L, f1, f2, idx, sgn)`, `g_tr_iter(it, app, hard)` | layer edge 순서 배열, block 열 j의 lane word(Z개), check 상태(보정 후 min1/min2, idx, sign), iteration 끝 APP와 hard | shifter 출력, CNU, R, APP write-back, iteration 끝 |
| shifter | `g_shift_fwd(Z, s, blk, lane)`, `g_shift_inv(Z, s, lane, blk)` | `lane[i] = blk[(i + s) mod Z]`와 역 | 읽기/쓰기 순환 shifter |
| CNU (phase 1) | `g_cnu(g, dc, a, rold, q, st)` | lane 값 a, R_old → Q(포화), st = {f1, f2, idx, sgn, par} | check node unit |
| R 선택 | `g_rsel(f1, f2, idx, sgn, sq, j)` | 압축 상태 → edge j의 R | R 복원 |
| VNU (phase 2) | `g_app_upd(g, a, rold, q, rnew)`, `g_corr(g, m)` | 규칙(aupd)에 따른 새 APP, 보정 f(m) | APP 갱신 |
| 채널/감지/LLR | `g_ch_new(tlc_text, days, pe, alpha, page, G, step, levels, dstep, w, scale, hardA)`, `g_ch_T(s, j)`, `g_ch_state(bit, r1)`, `g_ch_q(bit, r1, u)`, `g_ch_reg(q)`, `g_ch_llr(q)`, `g_ch_llr_f(q)`, `g_ch_rber` | 셀 하나(난수 word 두 개) → grid region, region → read region → int8 LLR | IP5 `chan_emu`, IP2 `llr_gen` |
| frame | `g_frame(g, h, seed, stream, zero_cw, u, cw, q, llr)`, `g_rng_words(seed, stream, w, nw)` | `tools/fer.c`와 같은 frame(seed ^ (point << 48), frame index) | FER loop, DDR batch 입력 |
| 기타 | `g_hash(bits, n)`(FNV-1a 32), `g_bits_hex` | 비교용 hash, 벡터 파일의 bit 압축 | - |

- DPI-C 형 대응: `gctx_t*`/`gch_t*` = `chandle`, `const char*` = `string`, `int` = `int`, `int8_t`/`uint8_t` 배열 = `byte` 배열, `int16_t` 배열 = `shortint` 배열, `uint32_t` = `int unsigned`, `uint64_t` = `longint unsigned`, `double` = `real`. 배열은 호출자가 크기만큼 잡는다(n, Z, layer edge 수 = Z x dc).
- `src/`는 파일 I/O를 하지 않으므로 QC 표와 TLC 표는 텍스트로 넘긴다. 파일 경로를 받아 텍스트를 읽는 작은 shim은 N4의 TB 쪽(`tb/`)에 둔다.
- trace 메모리: iteration x mb x layer edge x 10 B + iteration x (m x 6 + n x 3) B(m128, 20 iteration 약 8 MB).

## golden API 추가 (N4-0, `docs/spec/hierarchy.md` 5절 G1~G9)
`tests/tn4.c`가 각 함수를 독립 경로로 다시 계산해 대조한다(G1은 QC 규칙으로 syndrome bit, G2는 trace의 layer 출력에서 hard 변화를 다시 셈, G3는 lane 입력에서 par, G4는 ROM 순서 trace를 그 순서의 unit kernel로 재생해 idx까지 일치). 기존 API와 결과는 바뀌지 않는다(`make test`의 기존 50 + 9항목, 벡터 25개 checksum 그대로).

| ID | 함수 | 내용 |
|---|---|---|
| G1 | `g_syndrome_vec(g, x, s[m])` | check별 syndrome bit(check r·Z + i = layer r, 행 i), 반환 = 불만족 수 |
| G2 | `g_hchg(g)` | 마지막 decode의 hard 변화 수(`hard_changes`, 초기 hard = llr < 0 기준). iteration별은 `g_tr_etb` |
| G3 | `g_tr_par(g, it, L, par[Z])`, `g_tr_etb(g, it, st[4])` | layer별 check의 par(phase 1에서 읽은 a 부호의 XOR), iteration 끝 {etb_sat, etb_chg, 그 iteration의 hard 변화, 누적} |
| G4 | `g_cfg_order(g, L, cols)`, `g_layer_order(g, L, cols)` | layer L의 edge(열) 순서 지정(RTL ROM 읽기 순서). 이후 idx는 그 순서의 위치, trace의 edge 순서도 그 순서. L = -1이면 전부 오름차순 |
| G5 | `tools/romgen.py`, `tools/ldsched.py` | 아래 "ROM 생성기" |
| G6 | `g_pack_bits(bits, n, bytes)`, `g_status(iters, ok, nunsat, hchg, sat, w[2])` | DDR byte image(bit j → byte j/8 bit j%8), 상태 word(`ip1_arch.md` 8.3, hchg는 2^24 − 1에서 포화) |
| G7 | `g_llr_sat(x, wc)`, `g_llr_sat_vec(in, n, wc, out)` | 범위 밖 입력 LLR을 ±(2^(wc−1) − 1)로 포화, 범위 밖 개수 반환(`numeric.md` 4.1) |
| G8 | `tests/perm.c` | 열 순서 독립성 시험(`ip1perm.c` 이관). `tools/n4.sh`가 m128, s32, t8에서 실행(s32/t8은 고잡음 조건 2개 추가) |
| G9 | `tests/tn4.c` | s32, t8에서 IP1 기본 구성의 trace 재생(오름차순과 ROM 순서) |

## ROM 생성기 (N4-0, G5)
`ip1calc.py`의 스케줄 부분(`orders`, `Sim`, `check`, `steady`, `cw_period`, `q_live_max`)을 code 표를 객체로 받게 바꿔 `tools/ldsched.py`로 옮겼다. 규칙(R1~R6)과 상수는 같고, `tools/schedchk.py`가 m128에서 `docs/spec/ip1calc.txt`의 [1] 62줄, [2]의 P별 cycle 3줄, [3]의 ORDER/ROM 33줄과 글자 단위로 같음을 확인한다(iteration당 273, ET 켬 276, hazard 0).

실행: `make rom` 또는 `CFG=cfg/rom.cfg python3 -I -B tools/romgen.py`(인자 없음. `cfg/rom.cfg`의 단일 키는 같은 이름의 환경변수가 우선, `ROM_EV`는 사건 시나리오 하나로 `ev` 줄 전체를 대체).

| 출력 | 위치 | 내용 |
|---|---|---|
| `ldpc_code_pkg_<code>.sv` | `rtl/gen/`(커밋) | package `ldpc_code_pkg`(이름은 code와 무관, 파일 목록으로 하나를 고름). 아래 표 |
| `ldpc_rom_<code>.txt` | `rtl/gen/`(커밋) | `ip1calc.txt` [3]과 같은 형식의 ORDER/ROM 줄(`#` 머리줄 뒤). `tests/tn4.c`와 `tests/perm.c`가 ORDER RD 줄을 RTL 순서로 읽는다 |
| `ev_<scenario>.txt` | `model/build/rom/`(커밋 안 함) | cycle 단위 사건 목록(아래) |

package 내용(모두 `localparam int`, 엔트리 e = `LAYER_BASE[r]` + slot):
| 이름 | 크기 | 값 |
|---|---|---|
| `CODE_NAME`, `MB`, `NB`, `Z`, `LZ`, `N`, `K`, `E`, `DC_MAX`, `DV_MAX`, `OTH` | - | code 크기, `LZ = clog2 Z`, `E` = block edge 수, `OTH = max(DV_MAX − 1, 1)` |
| `CODE_HASH` | 32 bit | shift 표(mb x nb, int16 little-endian, 행 우선)의 FNV-1a 32(`ip1_arch.md` 8.1) |
| `LAYER_DC`, `LAYER_BASE` | [MB] | layer의 block 열 수, ROM 시작 엔트리 |
| `FIRST_L`, `LAST_L`, `UNL_SH` | [NB] | 열을 가진 첫/마지막 layer, unload 회전 `(Z − S[LAST][c]) mod Z` |
| `SHIFT` | [MB][NB] | QC 표(−1 = 0 block) |
| `RD_COL`, `RD_SHF`, `RD_SHR`, `RD_FST` | [E] | 읽기 slot의 열, LLR buffer에서 읽을 때 shift `S[r][c]`, APP에서 읽을 때 상대 shift `(S[r][c] − S[prev][c]) mod Z`(prev = 그 열의 직전 layer, 순환), 첫 읽기 flag(r = FIRST_L) |
| `WR_COL`, `WR_RPOS`, `WR_NOTH` | [E] | 쓰기 slot의 열, 그 열의 읽기 slot(Q ring slot), 그 열을 가진 다른 layer 수 |
| `WR_OL`, `WR_OSH` | [E][OTH] | 다른 layer(오름차순)와 syndrome 상대 shift `(S[r2][c] − S[r][c]) mod Z`. 쓰지 않는 칸 0 |

사건 목록 `ev_<scenario>.txt`(시나리오 = `cfg/rom.cfg`의 `ev` 줄: code, D(P = Z/D, D > 1이면 abs 저장), L, B, ET, ET_LAT, QD, codeword 순서 `<iteration 수><e: ET 정지 | m: 상한 정지>`):
```
CHECK hazard <n> port <n>                     독립 검사기(ldsched.check) 결과
C <cw> <start> <last_read> <last_write> <decision>         codeword별 시점(decision = last_write + ET_LAT, ET 끔이면 last_write)
R <t> <cw> <it> <layer> <g> <col> <word> <qslot> <src> <shift>   읽기(APP 또는 LLR buffer와 R): src 1 = LLR buffer,
                                                          shift = 읽기 shifter 양(rel: LLR이면 S[r][c], APP면 상대 shift;
                                                          abs: ((g + S[r][c]) div D) mod P)
W <t> <cw> <it> <layer> <g> <col> <word> <rpos> <qslot>         쓰기(APP, R, hard). Q ring 읽기는 t − B, slot = qslot
```
- t = 첫 읽기 주소 cycle을 0으로 한 cycle 번호, it는 1부터. ET 정지 codeword 뒤의 추측 읽기(it = N + 1, 쓰기 없음)도 R 줄로 남는다(판정 뒤 버려짐).
- 같은 t 안에서는 R이 W보다 먼저(read-first RAM). 각 시나리오의 줄 수와 hazard/port는 `make test` 출력(`romgen: events ...`).
- N4-4(`dec_ctrl` TB, `sim/tests/dec_ctrl_*.cfg`): `cfg/rom.cfg`에 시나리오 16개를 추가했다(닫힌 식용 정상 상태 12 iteration ET 켬/끔, 같은 codeword 8개 `1e`/`4e`/`1m`/`4m`, P 64/32 정상 상태와 혼합, L 7(SH_PIPE 2), ET_LAT 5, s32 `2e` x 8과 P 16, t8 ET 끔과 P 4), 이어서 Q ring 48, 40(m128) 2개. 사건 목록 형식은 그대로다.
- N4-4: `ldsched.Sim`의 R4 경계를 `ws_prev − B − A − 1`에서 `ws_prev − B − A`로 고쳤다(F가 덮인 다음 cycle의 P2 load를 허용하던 1 cycle 오차, `cnu_lane` LAT_RES 2 기준). 어느 시나리오에서도 묶이지 않아 `schedchk.py` 대조와 사건 목록은 바뀌지 않는다.
