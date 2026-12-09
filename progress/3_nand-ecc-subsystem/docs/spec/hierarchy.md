# 계층 구조: nand-ecc-subsystem (N4)

상태: **초안** (2026-11-30, N4 시작 전). 구현은 아직 없다. 구조 결정, 스케줄, 수치 근거는 `ip1_arch.md`가 원본이고, 이 문서는 모듈 트리, 모듈 경계(포트, parameter, latency), golden 대응, TB 방식, 구현 순서를 고정한다. 포트와 latency는 `ip1_arch.md` 12절 열린 결정의 **권고안**을 기준으로 적었다. 결정이 바뀌면 해당 행을 고친다.

- 규칙: `design-methodology.md`의 hierarchical design(한 모듈 = 한 파일 = 한 책임, leaf부터, 모듈마다 전용 TB와 golden 대응 함수, 상위는 인스턴스/배선/자기 계층 control만), reset 규칙(control만 `rst_n`, datapath는 enable), TB 규칙(posedge 입력, negedge 검사, 끝에 mismatch 수와 `TB_RESULT: PASS/FAIL`).
- golden: `model/src/dec_fix.c`(RTL golden), N3에서 추가 중인 kernel 경계 API `model/src/gapi.h`(`g_decode`, `g_decode_trace`, `g_tr_lane`, `g_tr_cn`, `g_tr_iter`, `g_shift_fwd`, `g_cnu`, `g_rsel`, `g_app_upd`, `g_syndrome`, `g_encode`, `g_ch_*`, `g_frame` 등. 2026-11-30 시점 헤더 기준, 다른 agent가 작업 중). golden에 없는 경계는 5절에 요구 사항으로 적는다(이 문서 작성 중 `model/`은 수정하지 않았다).
- 형식: IP1 기본 (w_ch, w_m, w_a) = (6, 7, 8), NMS 12/16, EXACT, ET-A, `ITER_MAX` 레지스터(기본 20).
- 표기: [계산] 식이나 `docs/spec/ip1calc.py`로 구한 값, [추정] 가정이 들어간 값, [계획] 구현 전에 정한 목표값(구현 후 확정).

## 1. 트리

L0 = 하위 모듈이 없는 leaf, L1 = L0 조합 또는 단일 기능 블록, L2 = kernel core(로컬 인터페이스, AXI 없음), L3 = AXI가 붙은 IP top, L4 = 시스템(N5).

```
L3  ldpc_dec_top      IP1 top: axil_slave + ldpc_dec_csr + axi_rd_eng + llr_load + ldpc_dec_core + out_pack + axi_wr_eng,
                      call 순서기(read 명령 1개, codeword마다 write 명령 2개), 종료 판정, 오류/stall event         RTL
      L1  axil_slave        AXI4-Lite 5채널 -> 레지스터 strobe (llm-pim-soc에서 복사, 수정 없음)                 RTL
      L3  ldpc_dec_csr      레지스터 맵, descriptor 검사(C_CHK 2, 상수 곱은 shift-add), 결과/통계 레지스터, 카운터   RTL
      L1  axi_rd_eng        AXI4 read master (복사, 수정 없음). LLR 읽기                                        RTL
      L1  axi_wr_eng        AXI4 write master (복사, 수정 없음). hard, 상태 쓰기                                RTL
            L0  sync_fifo   (engine 내부, 복사)
      L1  llr_gen           (IP2, N4-11) DDR 64b beat(형식 0 int8 x 8 / 1 region 4b x 16 / 2 grid 6b x 10) -> LUT ->
                            gearbox -> LPB lane int8 beat                                                             RTL
      L1  llr_load          LPB lane beat(int8 x LPB, LPB 8 또는 16) -> W_CH 포화 -> P lane 열 조립 -> LLR buffer 쓰기, 반쪽 credit   RTL
      L1  out_pack          hard RAM 열 읽기 -> unload 회전 -> 64b beat, 상태 레코드 beat, 반쪽 해제               RTL
            L0  cyc_shift   (N = Z, W = 1, 출력 회전기; P < Z면 없음)
      L2  ldpc_dec_core     decoder core: 메모리 5개 + 읽기 shifter + CNU/VNU 배열 + 스케줄러 + ET 단                RTL
            L1  dec_ctrl        스케줄러: ROM 순서, scoreboard, Q ring, iteration/ET 대기/추측/중단, codeword 전환, credit   RTL
                  L0  dec_rom   생성된 ROM(읽기 엔트리, 쓰기 엔트리, unload shift), code 표마다 package 생성           RTL(생성)
            L0  ram_sdp x 5     LLR buffer, APP, R, Q ring, hard (복사; BRAM 강제 방법은 ip1_arch.md 4.6)             RTL
            L0  cyc_shift       읽기 shifter: N = P, W = W_A, source 선택(LLR/APP) 겸함, PIPE = SH_PIPE                RTL
            L0  cyc_shift       쓰기 역회전 (P < Z일 때만 generate)                                                  RTL
            L1  cnu_array       P x cnu_lane, 공통 control 방송, par OR                                              RTL (HLS 비교 후보)
                  L0  cnu_lane  phase 1: d = a - R_old, sat, |Q|, min1/min2/idx/sgn/par 누산, 보정 f, 결과 레지스터 F   RTL
            L1  vnu_array       P x vnu_lane                                                                         RTL (HLS 비교 후보)
                  L0  vnu_lane  P2 레지스터, phase 2: R_new 선택, APP = sat(d + R_new), hard, 변화 δ                   RTL
            L1  et_unit         ET-A incremental syndrome S, ET-B flag, hard 변화 수, 불만족 check 수, 판정            RTL
                  L0  cyc_shift (N = P, W = 1) x OTH  다른 layer 행으로의 상대 회전 (P < Z: check set 단위, ip1_arch.md 6.4.1)
                  L0  popcnt x 2                      δ의 popcount(hchg, N = P), S snapshot 행의 popcount(nunsat, N = Z)
```

- 패키지: `rtl/pkg/ldpc_pkg.sv`(형식 parameter와 공통 상수), `rtl/gen/ldpc_code_pkg_<code>.sv`(code 표마다 생성, package 이름은 모두 `ldpc_code_pkg`, 파일 목록으로 하나를 고름: m128, s32, t8).
- HLS(Catapult) 병행: 후보는 `cnu_array`/`vnu_array`(같은 포트, 같은 벡터). IP1 G4 뒤(결정 D4, `ip1_arch.md` O16). v1에서는 하지 않는다.
- 디렉토리: `rtl/l0`, `rtl/l1`, `rtl/l2`, `rtl/l3`, `rtl/pkg`, `rtl/gen`, `tb/<module>/`, `tb/common/`, `tb/dpi/`, `sim/<module>/`, `sim/tests/<module>.cfg`, 회귀 `sim/run.sh`(llm-pim-soc에서 복사해 수정, 3.6절).

## 2. 구현 순서 (bottom-up)와 통과 기준

모든 TB는 posedge에서 non-blocking으로 입력, negedge에서 검사, 끝에 mismatch 수와 `TB_RESULT: PASS/FAIL`. 상위 검증에서 하위를 고치면 하위 TB를 다시 돌린다. 각 단계 끝에 `./sim/run.sh all` 회귀.

| 단계 | 모듈 | 계층 | 검증 방식과 벡터 | 통과 기준 |
|---|---|---|---|---|
| N4-0 | 기반: 공용 leaf와 TB 복사(3.6절), `sim/run.sh` 수정, DPI wrapper(`tb/dpi`, gapi), ROM 생성기와 생성 package(m128, s32, t8), `ldpc_pkg` | - | 복사한 TB 5개(`sync_fifo`, `ram_sdp`, `axi_rd_eng`, `axi_wr_eng`, `axil_slave`)를 이 프로젝트에서 재실행. 생성 package의 순서/shift가 `ip1calc.txt` [3]과 같은지 비교. gapi `tg`(model 쪽 시험) PASS 확인 | 복사 TB 전 run PASS(원본과 같은 run 수), ROM 대조 불일치 0 |
| N4-1 | `cyc_shift`, `popcnt` | L0 | `cyc_shift`: shift 전부 x one-hot 입력(경로 전수), random, N 8/32/128, W 1/8, PIPE 0..2, SRC2. `popcnt`: N ≤ 16 전수, N 128 random 10^6 + 경계 | mismatch 0 |
| N4-2 | `cnu_lane`, `vnu_lane` | L0 | `vnu_lane`: (d, f1, f2, idx==rpos, sgn, ha) 전수 9.4M(AUPD 0, 1). `cnu_lane`: 한 edge 단계 전수(a x R_old x 임의 상태), random 시퀀스 10^6(동점, 전부 포화, Q = 0 포함), golden `g_cnu`(RTL 순서로 입력) | mismatch 0 |
| N4-3 | `cnu_array`, `vnu_array` | L1 | golden trace 재생: m128과 s32 frame의 모든 layer(LI, R_old → Q, CN; CN, Q → RN, LO), 동점 규칙(4절) | mismatch 0 |
| N4-4 | `dec_rom`, `dec_ctrl` | L0, L1 | ROM 전 엔트리 대조. `dec_ctrl`: datapath 없이 단독. `ip1calc.py` 모델의 사건 목록(cycle별 읽기/쓰기 주소)과 cycle 단위 비교(stall 주입 없음), random stall(LLR 준비, 출력 반쪽 해제, ET 판정 결과) 아래에서 TB shadow 버전 검사(모든 읽기가 golden layered 순서의 버전을 봄) | 사건 불일치 0, hazard 0, port 충돌 0, cycle 식(`ip1_arch.md` 6.5) 일치 |
| N4-5 | `et_unit` | L1 | trace에서 만든 δ 흐름(LI/LO 부호)으로 iteration별 S = H · hard(요구 G1), hchg(요구 G2), ET-B flag(요구 G3), random δ 흐름 + TB 참조 모델 | mismatch 0 |
| N4-6 | `ldpc_dec_core` | L2 | codeword 단위: m128(방향성 + random), s32(빠른 random), t8(단일/이중 오류 전수 96 + 4,560). 내부 monitor로 layer별 lane 값, iteration별 APP(열 회전 되돌림), 최종 hard/iters/ok/nunsat/hchg. 연속 codeword(ET 정지, 상한 정지 섞음), LLR 준비/출력 해제 random 지연 | 전 값 mismatch 0, CYCLES가 `ip1_arch.md` 6.5 식과 일치 |
| N4-7 | `llr_load`, `out_pack` | L1 | `llr_load`: int8 전 범위, 포화와 flag, credit, backpressure random. `out_pack`: random hard 반쪽 + 상태 → byte image(요구 G6), WSTRB, out_info, backpressure | mismatch 0 |
| N4-8 | `ldpc_dec_csr`, `ldpc_dec_top` | L3 | CSR 단독(매 cycle 참조 모델 대조, ERR 각 bit, 경계 버퍼). top: AXI-Lite BFM + `axi_mem_slave`, NCW 1/2/7/64, m128/s32, stall 프로파일, ERR 원인별, 오류 응답, out_en/stat_en/out_info 조합 | mismatch 0, CSR 대조 0, CYCLES = e − s |
| N4-9 | 전체 회귀, lint(`vlog/vopt -lint=full` 경고 0), mutation, 다이어그램(G4 통과 모듈), viewer | - | `./sim/run.sh all` | 전 run PASS, 로그 보관 |

- 순서 근거: leaf(N4-1, 2)와 control(N4-4)은 서로 독립이라 병행 가능하다(agent 2개 한도 안에서). `dec_ctrl`을 datapath 없이 먼저 통과시키는 이유는 스케줄 오류와 산술 오류를 분리하기 위함이다.
- IP2, IP3, IP5는 IP1이 G4(N4-6)를 통과한 뒤(6절).

## 3. 모듈 경계 인터페이스

### 3.1 공통
| 이름 | 값 | 의미 |
|---|---|---|
| `W_CH`, `W_M`, `W_A` | 6, 7, 8 | 채널 LLR, Q/R, APP 폭. 검사: `W_CH ≤ W_M ≤ W_A ≤ 15` |
| `NMS_NUM` | 12 | NMS 계수 /16(elaboration). 1..16 |
| `AUPD` | 1 | 1 EXACT, 0 SAT(비교/회귀용) |
| `IDX_W` | 6 | read slot 폭, `≥ clog2(DC_MAX)` 검사 |
| `ITER_W` | 6 | ITER_MAX 1..63 |
| `MB`, `NB`, `Z`, `E`, `DC_MAX`, `DV_MAX` | 8, 72, 128, 273, 35, 4 (m128) | `ldpc_code_pkg`(생성). s32: Z 32, t8: 4, 12, 8 |
| `P`, `D` | 128, 1 | lane 수(Z의 약수, 2의 거듭제곱), `D = Z / P` |
| `QD` | 64 | Q ring 깊이(`ip1_arch.md` 4.4) |
| `SH_PIPE` | 1 | 읽기 shifter 레지스터 수(1..2) |
| `ET_LAT` | 3 [계획] | 마지막 쓰기 → ET 판정 cycle |
- 모든 모듈: `clk`, `rst_n`(active-low, 비동기 assert, 동기 deassert). control(valid, FSM, 카운터, credit, scoreboard, S, 통계)만 reset, datapath 레지스터(lane 값, d, f, 주소 레지스터)는 enable로만 받고 대응 valid로 의미를 한정한다.
- lane 배열은 packed vector, lane i = `[i*W +: W]`. 부호 있는 값은 2의 보수(포화는 대칭, `−2^(w−1)`은 쓰지 않음).
- L0 산술 leaf는 고정 latency(`localparam LATENCY`)와 valid만 갖고 backpressure가 없다(포트 주석에 명시). core 내부는 `dec_ctrl`이 모든 단을 고정 시간에 구동한다. 외부와는 credit 펄스(LLR 반쪽, hard 반쪽)로 연결한다. AXI 쪽만 valid/ready다.
- 잘못된 parameter(P가 Z의 약수가 아님, 2의 거듭제곱이 아님, `IDX_W` 부족, 폭 순서)는 elaboration에서 실패시킨다.

### 3.2 L0
| 모듈 | parameter | 입력 | 출력 | latency | golden |
|---|---|---|---|---|---|
| `cyc_shift` | `N`(2의 거듭제곱 ≥ 2), `W`(≥ 1), `SRC2`(0/1), `PIPE`(0..2) | `valid_i`, `d_i[N*W]`, `d2_i[N*W]`(SRC2), `sel2_i`, `sh_i[clog2 N]` | `valid_o`, `q_o[N*W]`: lane i = src[(i + sh) mod N] | `LATENCY = PIPE`. PIPE 0 조합, 1 마지막 단 뒤 출력 레지스터, 2 = 1 + 단 MID−1 뒤 중간 레지스터(MID = ceil(log2 N / 2), 뒤쪽 단의 shift bit를 같은 레지스터에 실음) (N4-1 구현) | `g_shift_fwd(Z = N, s)`. backpressure 없음 |
| `popcnt` | `N`(≥ 2), `PIPE`(0..2) | `valid_i`, `x_i[N]` | `valid_o`, `cnt_o[clog2(N+1)]` | `LATENCY = PIPE`. PIPE 0 조합, 1 출력 레지스터, 2 = 아래/위 절반(N/2, N − N/2)을 각각 세어 레지스터에 둔 뒤 합을 출력 레지스터에 (N4-1 구현) | 정수 popcount |
| `cnu_lane` | `W_A`, `W_M`, `IDX_W`, `NMS_NUM` | `valid_i`(edge 하나), `first_i`(unit 첫 edge: 누산 초기화 m1 = m2 = mmax, idx 0), `last_i`(unit 마지막 edge), `mask_i`(R_old = 0), `a_i[W_A]` s, `rold_i[W_M]` s, `slot_i[IDX_W]` | `dv_o`, `d_o[W_A+1]` s(= a − R_old), `ha_o`(a < 0); 결과 `res_valid_o`(펄스), `f1_o[W_M-1]`, `f2_o[W_M-1]`(보정 크기 0..FMAX, 부호 없음, 폭 W_M − 1: N4-2 구현), `idx_o[IDX_W]`, `sgn_o`, `par_o`(F 레지스터, 다음 `res_valid_o`까지 유지) | `LAT_D = 1`, `LAT_RES = 2`(마지막 edge → res_valid) | `g_cnu`(RTL 순서 입력 시 idx까지 일치), d는 `a − rold` |
| `vnu_lane` | `W_A`, `W_M`, `IDX_W`, `AUPD` | `load_i`(P2 ← f1, f2, idx, sgn. `valid_i`와 같은 cycle이면 그 edge는 이전 P2를 쓴다: 레지스터 의미, N4-2 구현), `f1_i`, `f2_i`, `idx_i`, `sgn_i`, `valid_i`, `d_i[W_A+1]` s, `ha_i`, `rpos_i[IDX_W]` | `valid_o`, `rnew_o[W_M]` s, `app_o[W_A]` s, `h_o`(app < 0), `dlt_o`(h ^ ha) | `LATENCY = 1` | `g_rsel(f1, f2, idx, sgn, d<0, rpos)`, `g_app_upd` |
| `dec_rom` | `IDX_W`(+ `ldpc_code_pkg`) | `rd_a_i[EW]`, `wr_a_i[EW]`, `un_a_i[CW]` (EW = clog2 E, CW = clog2 NB) | 읽기: `rd_col_o[CW]`, `rd_shf_o[LZ]`(`RD_SHF`), `rd_shr_o[LZ]`(`RD_SHR`), `rd_fst_o`. 쓰기: `wr_col_o`, `wr_rpos_o[IDX_W]`, `wr_noth_o[clog2(OTH+1)]`, `wr_ol_o[OTH x LW]`, `wr_osh_o[OTH x LZ]`(k번째 = `[k*LW +: LW]`, `[k*LZ +: LZ]`). `un_sh_o[LZ]`. 표 밖 주소는 0 | `LATENCY` 1(레지스터 출력, reset 없음, LUT ROM) | 생성 package 값과 생성 ROM text(`rtl/gen/ldpc_rom_<code>.txt`, TB가 파싱)의 전 엔트리. package 대 golden 표는 `tb/rom_chk` |
| `ram_sdp` | `W`, `DEPTH`, `RD_LAT`(1) | `we_i`, `waddr_i`, `wdata_i`, `re_i`, `raddr_i` | `rdata_o` | `RD_LAT`, read-first | (memory) 복사 |
| `sync_fifo` | `W`, `DEPTH` | `in_valid_i`, `in_data_i`, `out_ready_i` | `in_ready_o`, `out_valid_o`, `out_data_o`, `level_o` | FWFT | (control) 복사, engine 내부 |

core가 쓰는 `ram_sdp` 다섯 개 (P = 128) [계산]:
| 인스턴스 | W | DEPTH | 쓰기 | 읽기 |
|---|---|---|---|---|
| `u_llr` | P·W_CH = 768 | 2·NB·D = 144 | `llr_load` | `dec_ctrl`(iteration 1 첫 읽기) |
| `u_app` | P·W_A = 1024 | NB·D = 72 | phase 2 | phase 1 |
| `u_r` | P·W_M = 896 | E·D = 273 | phase 2(주소 = layer base + rpos) | phase 1(base + slot), iteration 1은 mask |
| `u_q` | P·(W_A+2) = 1280 | QD = 64 | phase 1 {ha, d} | phase 2(rpos slot) |
| `u_hd` | P = 128 | 2·NB·D = 144 | phase 2 h | `out_pack` |

### 3.3 L1
| 모듈 | parameter | 포트 요약 | latency | golden |
|---|---|---|---|---|
| `cnu_array` | `P`, 폭 | 공통 `valid_i`, `first_i`, `last_i`, `mask_i`, `slot_i`; `a_i[P*W_A]`, `rold_i[P*W_M]` → `dv_o`, `q_o[P*(W_A+2)]`(lane마다 {ha, d}, Q ring 엔트리), `res_valid_o`, `res_f1_o[P*(W_M-1)]`, `res_f2_o`, `res_idx_o[P*IDX_W]`, `res_sgn_o[P]`, `res_par_o[P]`(lane par, N4-3에서 추가: trace 비교용), `par_any_o`(lane par의 OR, ET-B, F와 같이 유지). lane i = check i(P = Z) 또는 check set g의 check g + D·i(P < Z). `dv_o`, `res_valid_o`는 lane 0의 것(모든 lane이 같은 control) | `cnu_lane`과 같음(`LAT_D = 1`, `LAT_RES = 2`) | `g_tr_layer`(LI, ROLD, Q), `g_tr_cn`, `g_tr_par`(ROM 순서 golden, idx까지) |
| `vnu_array` | `P`, 폭, `AUPD` | `load_i`, F 묶음 입력, `valid_i`, `q_i[P*(W_A+2)]`, `rpos_i` → `valid_o`, `rnew_o[P*W_M]`, `app_o[P*W_A]`, `h_o[P]`, `dlt_o[P]`. F 묶음 = `f1_i`, `f2_i[P*(W_M-1)]`, `idx_i[P*IDX_W]`, `sgn_i[P]`(`cnu_array` 결과와 같은 배치), `q_i` lane = {ha, d}, `rpos_i[IDX_W]`는 모든 lane 공통. `load_i`와 `valid_i`가 같은 cycle이면 그 edge는 이전 P2(`vnu_lane`과 같음) | `LATENCY = 1` | `g_tr_layer`(RNEW, LO), P2 = `g_tr_cn` |
| `dec_ctrl` | `P`(Z의 약수, 2의 거듭제곱), `QD`(≥ DC_MAX), `SH_PIPE`(1..2), `ET_LAT`(1..14), `ITER_W`, `IDX_W`. 검사: MB·D ≥ 3, layer 열 수 ≥ 3 | 설정 `run_i`, `iter_max_i[ITER_W]`(0은 1로), `et_mode_i[2]`: codeword의 첫 읽기에서 표본. credit: `llr_rdy_i`(반쪽 적재 완료 펄스), `llr_rel_o`(iteration 1 마지막 읽기 다음 cycle, 반쪽 해제 펄스), `hd_free_i`(출력 반쪽 해제 펄스). 읽기 t: `llr_re_o/raddr[clog2(2·NB·D)]`(반쪽 = codeword 짝홀), `app_re_o/raddr[clog2(NB·D)]`, `r_re_o/raddr[clog2(E·D)]`(= (LAYER_BASE + slot)·D + g). t+1: `src_o`(1 = LLR), `sh_o[clog2 P]`. t+A−1: `cnu_valid/first/last_o`, `mask_o`(iteration 1), `slot_o`. t+A: `q_we_o/waddr`. 쓰기 w−B: `q_re_o/raddr`, `vnu_load_o`(unit 첫 쓰기). w−1: `vnu_valid_o`, `rpos_o`. w: `app_we_o/waddr`, `r_we_o/waddr`, `hd_we_o/waddr`, `wsh_o[clog2 P]`(P < Z 쓰기 역회전 양). ET(w에 정렬): `et_w_valid_o`, `et_layer_o`, `et_first_o`, `et_noth_o`, `et_ol_o[OTH x LW]`, `et_osh_o[OTH x LZ]`, `et_iter_end_o`, `et_cw_clr_o`(codeword 첫 쓰기: S ← 0 후 갱신), `et_set_o[clog2 D]`(쓰기의 check set g, N4-6), `et_w_it_o`(쓰기의 iteration tag, N4-6); `et_unit_it_o`(unit 마지막 읽기 + A + 1, CNU 결과 unit의 iteration tag), `et_par_first_o`(같은 시점, 그 unit이 iteration의 첫 unit(layer 0, set 0), N4-6); `et_mode_o[2]`(가장 오래된 미판정 iteration의 codeword ET mode → et_unit `mode_i`, N4-6); 판정 입력 `et_dec_i`(iteration 끝마다 하나, 순서대로), `et_stop_i`. tag(N4-6): 읽기 pointer가 새 iteration으로 넘어갈 때마다(다음 iteration, 상한에서 다음 codeword, 'stop' 뒤 다음 codeword, cycle당 한 번) 바뀌는 전역 1 bit(et_unit 규약 (1)). iteration LSB는 상한 N(홀수) codeword와 다음 codeword의 iteration 1이 같은 값이라 규약을 어긴다. unload: `un_a_i` → `un_sh_o`(dec_rom 통과, 1 cycle). 상태: `cw_start_o`(첫 읽기 t), `cw_done_o`/`cw_half_o`/`cw_iters_o[ITER_W]`(최종 판정 다음 cycle, iters는 N4-6 추가), `busy_o`, `in_wait_o`(RD_STALL event), `hd_wait_o`(WR_STALL event) | A = SH_PIPE + 2, B = 2, L = A + 1 + B(SH_PIPE 1: 6). 규칙 R1~R6(`ip1_arch.md` 6.2, RTL 구현은 6.7) | `model/tools/ldsched.py` `Sim`의 사건 목록(`model/build/rom/ev_*.txt`, stall 없을 때 cycle 단위 일치) + TB shadow 모델 |
| `et_unit` | `Z`, `MB`, `P`(2의 거듭제곱, 2 ≤ P ≤ Z), `OTH`(= DV_MAX − 1), `ET_LAT`(3..8), `NUNSAT_W`(11), `HCHG_W`(24) | `cw_clr_i`, `mode_i[2]`. 쓰기(phase 2의 열 하나): `w_valid_i`, `w_layer_i[clog2 MB]`, `w_set_i[clog2 D]`(check set, D = 1이면 무시), `w_first_i`, `h_i[P]`, `ha_i[P]`, `noth_i[clog2(OTH+1)]`, `ol_i[OTH x clog2 MB]`, `osh_i[OTH x clog2 Z]`(ROM `WR_OSH`, mod Z), `iter_end_i`(iteration의 마지막 쓰기와 같은 cycle), `w_it_i`(그 iteration의 tag). unit 결과(ET-B): `par_valid_i`(CNU `res_valid`), `par_bad_i`(`par_any`), `par_first_i`(iteration의 첫 unit: bank를 덮어씀), `unit_it_i`(tag) → `dec_valid_o`, `stop_o`, `synd_zero_o`, `etb_ok_o`, `hchg_o[24]`(그 iter_end 쓰기까지의 누적), `nunsat_valid_o`, `nunsat_o[11]`. 규약: (1) 동시에 진행 중인(첫 unit부터 판정까지) 두 iteration은 tag가 달라야 한다(권고: iteration을 시작할 때마다 바뀌는 전역 tag, codeword 경계와 버리는 추측 iteration 포함) (2) `cw_clr_i`는 앞 codeword의 마지막 `dec_valid_o` cycle 이후, 새 codeword의 첫 쓰기와 같은 cycle 가능 (3) 판정 간격 ≥ MB + 2 cycle (4) 다음 iteration의 쓰기는 iter_end 쓰기 다음 cycle부터 가능(판정, snapshot, hchg는 iter_end 쓰기까지만 반영) (5) `mode_i`는 codeword의 마지막 판정까지 고정. 구조와 P < Z의 S 배치는 `ip1_arch.md` 6.4.1 | `LATENCY = ET_LAT`(iter_end 쓰기 → `dec_valid_o`, 내부 3 + 출력 지연 ET_LAT − 3), `NUNSAT_LAT = MB + 4`(iter_end 쓰기 → `nunsat_valid_o`; ET_LAT 3에서 판정 + MB + 1, m128 판정 + 9) (N4-5 구현) | `g_syndrome_vec`(G1, bit 단위), `g_tr_etb`(G2, G3), `g_tr_par`(G3) |
| `llr_load` | `P`, `Z`(LPB의 배수), `NB`, `W_CH`(2..8), `LPB`(8 기본, 16: N4-11), D = Z / P (N4-7 구현) | 입력 스트림 `in_valid_i/in_ready_o/in_data_i[LPB*8]`(valid/ready, top에서는 `llr_gen` 출력), `rel_i`(반쪽 해제) → `llr_we_o`, `llr_waddr_o`, `llr_wdata_o[P*W_CH]`, `rdy_o`(반쪽 적재 완료 펄스), `sat_cw_o`(그 codeword의 포화 여부, rdy와 함께, 다음 rdy까지 유지), `range_ev_o`(범위 밖 byte가 있던 beat 다음 cycle의 1 cycle 펄스). credit(N4-7): 적재 가능한 반쪽 수 reset 2, codeword 첫 beat가 하나를 잡고(0이면 `in_ready_o` = 0), `rel_i`가 하나를 돌려준다. 반쪽 h = codeword 번호 mod 2(core와 같이 reset부터 셈) | 열의 마지막 beat + 1 + b에 그 열의 word b 쓰기(P = Z: `col_q`에서 바로 1개, P < Z: staging 레지스터에서 D개, staging이 남아 있으면 다음 열의 마지막 beat만 대기). `rdy_o`는 codeword의 마지막 word 쓰기와 같은 cycle(core가 허용). P = Z는 credit 대기 외에 beat를 막지 않음(1 beat/cycle) | 포화 `gd_llr_sat`(G7, 범위 밖 = \|x\| > 2^(W_CH−1)−1, −2^(W_CH−1)도 범위 밖), flag `gd_llr_sat_vec` > 0, 입력 배치 `g_frame` LLR(`fr_rnd`) |
| `llr_gen` | `Z`(LPB의 배수), `NB`, `W_CH`(2..8), `LPB`(8 또는 16, top: Z % 16 = 0이면 16) (N4-11 구현) | `fmt_i[2]`(0 int8, 1 read region 4 bit x 16, 2 grid region 6 bit x 10; call 동안 고정), `lut_i[64*W_CH]`(CSR LUT), 입력 `in_valid_i/in_ready_o/in_data_i[64]`(DDR beat, codeword = ceil(N/K) beat, 마지막 beat의 남는 lane과 형식 2의 [63:60] 무시), 출력 `out_valid_o/out_ready_i/out_data_o[LPB*8]`(int8 lane, 셀 순서, codeword 사이 빈칸 없음) → `llr_load` 입력. 구조와 근거 `ip2_arch.md` 4 | gearbox(lane 쌍 단위, BL = LPB + 14 lane): out_valid = n ≥ LPB, in_ready = (n − LPB·out_hs) < LPB(out_ready에 조합 의존). 입력 handshake t → 출력 t + 1. m128 입력 한계 형식 0/1/2 = 1,152/576/922 cycle/codeword [계산] | 형식 2 `gd_ch_llr(q)`(`full[q]`), 형식 1 `gd_ch_lut(r)`(`lut[r]`), index `gd_frame` q / `gd_ch_reg(q)`, 기대 lane = `gd_frame` llr(`llr_map`). random LUT는 `sext(LUT[idx])` |
| `out_pack` | `P`(2 이상), `Z`(2의 거듭제곱 ≥ 8), `NB`, `MB`, `AW`, `LEN_W` (N4-7 구현) | `cw_done_i` + `st_half_i`, `st_iters_i`, `st_ok_i`, `st_nunsat_i`, `st_hchg_i`, `st_sat_i`(core `st_*`; llr_sat는 호출자가 `llr_load` `sat_cw_o`를 codeword 순서로 맞춰 줌: top에 깊이 3 이상의 bit FIFO 필요, N4-8), `hd_re_o/hd_raddr_o/hd_rdata_i[P]`, `un_a_o`/`un_sh_i`(core `un_a_i`/`un_sh_o`, 읽기와 같은 cycle/1 cycle 뒤), `hd_free_o`, 설정(`start_i`(call 시작, idle에서 주소 pointer 적재), `out_addr_i`, `stat_addr_i`, `out_en_i`, `stat_en_i`, `out_info_i`: call 동안 고정), `axi_wr_eng` 명령(`cmd_valid/ready/addr/bytes`)과 데이터(`wd_valid_o/wd_ready_i/wd_data_o[64]`), `wr_done_i`(engine `done_o`) → `done_o`(codeword마다 1 펄스, 그 codeword 마지막 명령의 B. 출력이 모두 꺼져 있으면 `hd_free_o`와 같은 cycle). 레코드 FIFO 2개(core가 끝난 반쪽을 최대 2개 가짐). codeword마다 명령 순서 hard(켜졌을 때) → 상태(켜졌을 때), 데이터 beat도 같은 순서. hard 명령 주소 = OUT_ADDR + k·OS, OS = OB를 8의 배수로 올림(m128 1152/1024, s32 288/256은 OB와 같음, t8은 OB 12 → OS 16, OB 8 → 8: engine이 8 B 정렬 주소만 받기 때문, N4-7 결정), 부분 마지막 beat의 OB 밖 byte는 0(WSTRB가 가림). `hd_free_o`는 명령이 모두 받아지고 마지막 beat가 출력 레지스터에 들어간 cycle | 읽기 RD_LAT 1 → P = Z면 `cyc_shift`(N = Z, W = 1, PIPE 0, 회전량 `un_sh`)로 자연 순서, P < Z면 D word를 strided로 모음 → pack 레지스터(max(Z, 64) bit, Z < 64면 64/Z 열, 모자란 group은 0) → 64 bit 출력 레지스터. 열 하나 = beat 2개(m128). P = Z m128: 2 beat / 3 cycle [RTL 구조에서 계산, 따로 측정 안 함](다음 열 읽기는 마지막 chunk가 나가는 cycle) | 요구 G6(`gd_pack_bits`, `gd_status`), G2(상태) |
| `axi_rd_eng`, `axi_wr_eng`, `axil_slave` | llm-pim-soc `hierarchy.md` 3.3, 3.6과 같음 | 같음 | 같음 | (프로토콜) |

### 3.4 L2: `ldpc_dec_core`
| 구분 | 포트 | 비고 |
|---|---|---|
| parameter | `P`, `QD`, `SH_PIPE`, `ET_LAT`(+ `ldpc_pkg`, `ldpc_code_pkg`). N4-6 추가: `W_CH`, `W_M`, `W_A`, `NMS_NUM`, `AUPD`(기본값 `ldpc_pkg`, lane 배열로 전달). 검사: `W_CH ≤ W_M ≤ W_A`, `ET_LAT` 3..min(8, MB + 2) | ET_LAT 하한 3과 상한 8은 et_unit, MB + 2는 아래 결과 순서 조건 |
| 설정 | `run_i`, `iter_max_i[6]`, `et_mode_i[2]` | call 동안 고정(latch는 CSR). 구현은 codeword마다 첫 읽기에서 표본(dec_ctrl)하고 판정의 mode는 그 codeword의 것이라 codeword마다 바뀌어도 맞다(TB가 codeword마다 바꿔 확인) |
| LLR 쓰기 | `llr_we_i`, `llr_waddr_i[clog2(2·NB·D)]`, `llr_wdata_i[P*W_CH]`, `llr_rdy_i`(펄스) → `llr_rel_o`(펄스) | credit, 반쪽 2개. 반쪽 h의 word h·NB·D + c·D + b, lane u = 변수 c·Z + b + D·u(P = Z면 lane i = 변수 c·Z + i). `llr_rdy_i`는 마지막 word 쓰기와 같은 cycle도 가능 |
| hard 읽기 | `hd_re_i`, `hd_raddr_i[clog2(2·NB·D)]` → `hd_rdata_o[P]`(RD_LAT 1); `hd_free_i`(펄스) | credit, 반쪽 2개. 배치는 LLR과 같은 word 번호, P = Z면 열 c의 lane i = 변수 c·Z + (i + S[LAST_L[c]][c]) mod Z(`un_sh_o`만큼 돌려 자연 순서), P < Z면 자연 순서 strided |
| unload shift | `un_a_i[clog2 NB]` → `un_sh_o[LZ]`(UNL_SH, LATENCY 1) | N4-6 추가: dec_ctrl/dec_rom 통과, `out_pack`용 |
| 결과 | `cw_done_o`(펄스), `st_iters_o[6]`, `st_ok_o`, `st_nunsat_o[11]`, `st_hchg_o[24]`, `st_half_o` | codeword 순서대로, 다음 `cw_done_o`까지 유지. ok = (그 codeword의 mode = ET_NONE) ? `synd_zero_o` : 최종 판정의 `stop_o`(core가 판정마다 후보를 잡음). `cw_done_o` = 최종 판정(et_unit `dec_valid_o`) + MB + 5 − ET_LAT(nunsat 뒤 1 cycle) |
| 사건 | `busy_o`, `in_wait_o`, `hd_wait_o` | RD_STALL, WR_STALL 원천. `busy_o`는 `cw_done_o`까지 |
- cycle [계산, `ip1_arch.md` 6.5]: ET 정지 N iteration codeword의 주기 276 N + 40, 상한 정지 276 N, 첫 읽기부터 최종 판정까지 276 N + 40, `cw_done_o`는 그 뒤 MB + 5 − ET_LAT(m128 ET_LAT 3: 10) cycle. 측정은 `ip1_arch.md` 6.8.
- 내부 배선(N4-6): 읽기 shifter의 d2 = LLR word를 W_A로 부호 확장, R_old는 SH_PIPE개 레지스터로 shifter 출력(t + A − 1)에 맞춤, et_unit `ha_i` = `h_o ^ dlt_o`, `par_valid_i`/`par_bad_i` = `cnu_array`의 `res_valid_o`/`par_any_o`. P < Z 쓰기 역회전은 {h, APP}를 W_A + 1 bit lane으로 묶은 `cyc_shift`(PIPE 0) 하나, 회전량 (P − `wsh_o`) mod P.

### 3.5 L3
| 모듈 | parameter | 포트 | 비고 |
|---|---|---|---|
| `ldpc_dec_csr` | `ADDR_W`(12), `FCLK_MHZ`, `C_CHK`(2, 허용 2..15), CONFIG용 `P`, `W_CH`, `W_M`, `W_A`, `NMS_NUM`, `AUPD` (N4-8 구현) | `axil_slave` 레지스터 인터페이스(`wr_en/addr/data`, `rd_en/addr/data`), `start_o`(v), `busy_o`(v + 1 .. e), `done_sticky_o`, `call_end_i`, latch된 descriptor `op_in_addr_o`, `op_out_addr_o`, `op_stat_addr_o`, `op_ncw_o[16]`, `op_iter_max_o[6]`, `op_et_o`, `op_out_en_o`, `op_stat_en_o`, `op_out_info_o`, `op_fmt_o[2]`(N4-11), `op_in_bytes_o`(N_B(fmt) · NCW, shift-add, s + 2부터), `lut_o[64*W_CH]`(LLR 표, N4-11), event 입력(`cw_done_i` + `st_iters/ok/nunsat/hchg/sat_i`, `rd_resp_ev_i`, `wr_resp_ev_i`, `llr_range_ev_i`, `rd_stall_ev_i`, `wr_stall_ev_i`) | 레지스터 맵 `ip1_arch.md` 8.1, 호출 규칙 8.2, 구현 보충 8.6 |
| `ldpc_dec_top` | `FCLK_MHZ`, `P`, `SH_PIPE`, `QD`, `ET_LAT`, `ADDR_W`(12, ≥ 9: LUT 창), `IDW`(6), `MAX_BURST`(16), `OUTS`(4), `RD_FIFO`, `WR_FIFO`, `SATF_D`(4, ≥ 3) (N4-8 구현) | `clk`, `rst_n`, `s_axi_*`(AXI4-Lite), `m_axi_*`(AXI4 master 64 bit, read/write 묶음, HP 포트 하나), `irq_o`(done_sticky 레벨) | 인스턴스, 배선, call 순서기(read 명령 1개, 끝난 codeword/적재된 반쪽 계수), 종료 판정, llr_sat bit FIFO(`sync_fifo` W 1, 깊이 근거 `ip1_arch.md` 8.6)만 |

### 3.6 앞 프로젝트에서 재사용하는 파일 (llm-pim-soc, 같은 워크스페이스의 자작 코드)
| 원본 (`progress/2_llm-pim-soc/`) | 이 프로젝트 | 수정 | 근거 |
|---|---|---|---|
| `rtl/l0/sync_fifo.sv` | `rtl/l0/` | 없음(헤더 주석의 출처 한 줄만) | 의존 package 없음 |
| `rtl/l0/ram_sdp.sv` | `rtl/l0/` | 기본은 없음. BRAM 강제가 Tcl/XDC로 안 되면 `STYLE` parameter + generate 분기 추가(그 경우 TB 재실행) | `ip1_arch.md` 4.6 |
| `rtl/l1/axi_rd_eng.sv`, `axi_wr_eng.sv` | `rtl/l1/` | 없음 | `sync_fifo`만 씀, package 없음 |
| `rtl/l1/axil_slave.sv` | `rtl/l1/` | 없음 | pqc-ntt-ip에서 llm-pim-soc로 온 그대로 |
| `tb/sync_fifo`, `tb/ram_sdp`, `tb/axi_rd_eng`, `tb/axi_wr_eng`, `tb/axil_slave` 와 `sim/tests/` 같은 이름의 `.cfg` | 같은 위치 | 없음 | N4-0에서 재실행해 같은 결과 확인 |
| `tb/common/tb_util_pkg.sv`, `axi_mem_slave.sv`, `axil_bfm.sv` | `tb/common/` | 없음 | 위 TB와 top TB가 씀 |
| `sim/run.sh`, `sim/common/batch.do` | `sim/` | **있음**: DPI golden 소스 목록(`MODEL_C`: `kern.c` 등 → 이 프로젝트의 `model/src` 파일과 `tb/dpi` wrapper), 주석의 예시 이름 | 실행 방식(인자 파일, 환경변수 T)은 그대로 |
- 재사용하지 않는 것: `llm_pkg`, `umul_seq`/`udiv_seq`(runtime 곱/나눗셈이 없다: 범위 검사의 곱은 상수 곱), 산술 leaf 전부.
- 복사는 N4-0의 첫 작업이며, 복사본은 이 프로젝트 파일이 된다(원본 프로젝트는 수정하지 않는다).

## 4. golden 대응과 TB 방식

| 모듈 | golden 함수(kernel 경계) | 전수 가능? | random / 벡터 수 [계획] | 비교 단위와 주의 |
|---|---|---|---|---|
| `cyc_shift` | `g_shift_fwd` | 경로 전수: shift N개 x one-hot N개(N 128에서 16,384) | random 10^4/구성 | lane 값 |
| `popcnt` | 정수 popcount | N ≤ 16 | 10^6 | 값 |
| `cnu_lane` | `g_cnu`(한 check, RTL 순서), d = a − R_old | 한 edge 단계: a 255 x R_old 95 x 상태 표본 | 시퀀스 10^6(dc 2..35) | f1, f2, idx, sgn, par, d, ha |
| `vnu_lane` | `g_rsel`, `g_app_upd` | 예: 9.4M(d 511 x f1 48 x f2 48 x 8) | - | rnew, app, h, δ |
| `cnu_array`, `vnu_array` | `g_decode_trace` → `g_tr_lane`(LI, ROLD, Q, RN, LO), `g_tr_cn` | 아니오 | m128 200 frame + s32 1,000 frame의 모든 layer | **동점 규칙**: golden은 열 오름차순, RTL은 ROM 순서라 f1 = f2인 check의 idx가 다를 수 있다(`ip1_arch.md` 7.2). f1 ≠ f2인 check만 idx(열로 환산)를 비교하거나 RTL 순서 golden(G4)을 쓴다 |
| `dec_rom` | 생성 package와 생성 ROM text(둘 다 `romgen.py`), package 대 golden(`g_shift`, `g_layer_cols`)은 `tb/rom_chk` | 예(전 주소 + 표 밖 주소) | 무작위 주소 20,000 | 엔트리 필드 전부, latency 1 |
| `dec_ctrl` | `ldsched.py` `Sim` 사건 목록(G5, `cfg/rom.cfg`의 시나리오 22개) + TB shadow(프로그램 순서, 버전, Q ring, F/P2, credit) | 아니오 | 사건 목록 시나리오(stall 없음, 닫힌 식) + random codeword 200개(m128) x stall 프로파일 3, 방향성(상한 1, 첫 iteration ET 정지, ET 끔, 중간 reset) | cycle별 읽기/쓰기 사건, hazard 0, port 0, Q overflow 0, deadlock 없음 |
| `et_unit` | `g_syndrome` + G1(행 벡터), G2(hchg), G3(ET-B flag) | 아니오 | trace 300 frame + random δ 10^5 | S, 판정 cycle, nunsat, hchg |
| `ldpc_dec_core` | `g_decode`, `g_decode_trace`, `g_tr_iter` | t8: 단일/이중 오류 전수(96 + 4,560, hard ±A) | m128: 방향성(`scope.md` 6.2) + random(hard p 4e-3~8e-3, soft +2/+6, `g_frame`) 약 1,000 frame, ET-B 100, 정지 없음 40 iteration 20, AUPD 0 빌드 50. s32: 2,000 | hard, iters, ok, nunsat, hchg, 내부 lane/iteration 값 |
| `llr_load` | 포화 규칙(TB), `g_frame` LLR | int8 256값 전부 | 10^4 beat | LLR buffer word |
| `llr_gen` (N4-11) | `gd_frame`(q, llr), `gd_ch_llr`, `gd_ch_lut`, `gd_ch_reg` | index 값 전부 x LUT 값 전부(sweep 표) | segment(형식 x 표 종류) 수십~수백, codeword 1~8개씩 | 출력 lane, out_valid/in_ready 매 cycle |
| `out_pack` | G6 byte image, 상태 word | 아니오 | 10^3 codeword | DDR byte, WSTRB |
| `ldpc_dec_csr` | 참조 모델(TB, `ip1_arch.md` 8.1~8.2) | 아니오 | random strobe 10^5 cycle | 매 cycle 읽기 값 |
| `ldpc_dec_top` | `g_decode`(codeword마다), `g_encode`, `g_frame` | 아니오 | NCW 1/2/7/64 x m128/s32 x stall 프로파일 | DDR 출력/상태, CSR, CYCLES = e − s, AXI 주소 범위 |

- 시뮬레이션 시간 [추정]: m128 core 한 codeword 약 1,200 cycle. Questa 속도를 수천~수만 cycle/s로 보면 1,000 frame에 수 분~수십 분. 반복 회귀는 s32/t8 중심, m128은 quick tier에 소수만.
- 벡터 출처: N3의 `tools/vgen.c`(진행 중)와 DPI 직접 호출(파일 없이 frame 생성). 시드와 개수를 cfg와 로그에 남긴다.

## 5. golden에 요구하는 추가 API (`model/src`는 수정하지 않았다. 다른 agent에 요청)

| ID | 대상 | 필요한 것 | 이유 |
|---|---|---|---|
| G1 | `et_unit`, core | `g_syndrome_vec(g, x, s[m])`: check별 syndrome bit(현재 `g_syndrome`은 개수만) | S 레지스터(1,024 bit)를 iteration마다 bit 단위로 비교 |
| G2 | core, `out_pack`, top | `g_decode`(또는 확장 함수)가 `hard_changes`를 돌려줌, 가능하면 iteration별 값도 | 상태 레코드 hchg가 golden 값이어야 함 |
| G3 | `et_unit` | trace에 iteration별 ET-B flag(`etb_sat`, `etb_chg`)와 layer별 `par` 기록 | ET-B 판정 비교 |
| G4 | `cnu_array`, core | 열 순서를 지정하는 golden: `g_cfg_order(g, L, cols[])`(edge 순서만 바꾼 H로 `dfix`를 만듦, `docs/spec/ip1perm.c`의 `build_perm`과 같은 방법) | idx까지 정확히 비교(동점 규칙 없이) |
| G5 | `dec_ctrl` | 스케줄 기준 모델을 `model/tools/`로: `romgen.py`(code 표 → `ldpc_code_pkg_<code>.sv` + 텍스트, `code.md` 8절의 계획) 와 사건 목록 생성(설정 파일/환경변수 입력, 인자 없음). `ip1calc.py`의 `orders`, `Sim`, `check`를 옮김 | golden(model/)에 스케줄 경계가 없다. ROM과 사건의 원본을 한 곳에 |
| G6 | `out_pack`, top | `g_pack_bits(bits, n, bytes)`: bit j → byte j/8 bit j%8. 상태 word 인코딩 `g_status(iters, ok, nunsat, hchg, sat, w[2])` | DDR image 비교와 ARM 프로그램이 같은 정의를 씀 |
| G7 | `llr_load`, top | `g_llr_sat(x, wc)`(범위 밖 int8의 포화 규칙) 또는 `numeric.md` 4.1에 규칙 한 줄 추가 | 범위 밖 입력의 정의를 golden 쪽에 고정 |
| G8 | (회귀) | `docs/spec/ip1perm.c`의 순서 독립성 시험을 `make test` 항목으로 옮김 | 같은 성질을 model 회귀에서 계속 확인 |
| G9 | core TB | `g_tr_layer`/`g_tr_lane`가 s32, t8 표에서도 동작함을 `tg`에서 확인 | 빠른 TB용 code |

- `g_cnu`, `g_rsel`, `g_app_upd`, `g_shift_fwd`, `g_tr_*`는 헤더에 이미 있다(N3 진행 중). 위 표는 그 위에 더 필요한 것이다.

## 6. 이후 IP 개요 (IP1 G4 뒤)

### 6.1 IP2 `llr_gen` (감지 구간 index → LLR)
- 책임: DDR의 감지 결과(셀마다 grid region q, 또는 read region)를 page/read 설정별 정수 LUT로 LLR(W_CH bit)로 바꿔 IP1의 `llr_load` 자리로 넣는다. `numeric.md` 5절의 `llr_map`(`full[q] = lut[map[q]]`)과 같은 표 하나.
- 인터페이스 초안: 입력 beat 64 bit에 index 16개(4 bit, read region) 또는 10개(6 bit, grid region) → codeword당 576 또는 922 beat(int8 LLR 1,152 대비 절반 이하) [계산]. 표(≤ 64 항목 x 6 bit)는 CSR로 적재(`LUT_ADDR`, `LUT_DATA`) 또는 DDR에서 읽음. 출력은 `llr_load`와 같은 열 조립 포트. IP1 descriptor에 입력 형식 bit(`scope.md` D6).
- 구현: RTL. lane 16개/cycle LUT(약 1k LUT 미만 [추정, scope 4.7]).
- golden: `g_ch_reg`, `g_ch_llr`, `g_frame`(q와 LLR을 함께 냄).
- 선행 조건: IP1 G4(N4-6), `llr_load`의 입력 형식 분리.
- N4-11 구현(2026-12-04): `rtl/l1/llr_gen.sv`, 구조는 `llr_load` 앞단(입력 형식 3개가 모두 지남), `llr_load`에 `LPB` 추가, LUT는 CSR 창 0x100. 결정과 근거 `ip2_arch.md`.

### 6.2 IP3 `ldpc_enc` (dual-diagonal encoder) (N4-10 구현, 원본 `ip3_arch.md`)
- 책임: 정보 K bit → codeword N bit(`code.md` 2.3, `numeric.md` 6절). `λ_r = Σ_c P^{s(r,c)} u_c`, `p0 = Σ λ_r`, parity chain. golden `enc_qc`(`gd_encode`).
- 트리(전부 RTL):
```
L3  ldpc_enc_top      IP3 top: axil_slave + ldpc_enc_csr + axi_rd_eng + ldpc_enc_core + axi_wr_eng, call 제어
                      (read 명령 1개, codeword마다 write 명령 1개, 종료 판정, stall event)
      L1  axil_slave, axi_rd_eng, axi_wr_eng   (IP1과 같은 파일, 수정 없음)
      L3  ldpc_enc_csr      레지스터 맵(ip3_arch.md 6.1), descriptor 검사(C_CHK 2), 카운터
      L2  ldpc_enc_core     64 bit valid/ready stream core(FER loop 재사용): 열 조립, IN/WAIT/PAR 상태, 출력 FIFO
            L0  sync_fifo   출력 FIFO (OFD 2)
            L1  enc_acc     λ 누적(MB/RG개 shifter, RG cycle/열) + parity 망(조합, 상수 회전)
                  L0  cyc_shift x MB/RG   (N = Z, W = 1, PIPE 0)
```

| 모듈 | parameter | 포트 요약 | latency | golden |
|---|---|---|---|---|
| `enc_acc` | `RG`(MB의 약수, 기본 1) + `ldpc_code_pkg` | `col_v_i`, `col_c_i[clog2 NI]`, `col_i[Z]`(RG cycle 유지, RG cycle에 한 번 이하) → `last_o`(열 NI−1의 마지막 group 갱신 cycle), `p_o[MB·Z]` = {p_{MB−1}..p1, p0} | `LATENCY = RG` | `gd_encode`의 parity 부분 |
| `ldpc_enc_core` | `OFD`(≥ 2), `RG`(Z ≥ 128이면 Z/64, 아니면 1) | `in_valid_i/in_ready_o/in_data_i[64]`(정보 KB = K/64 beat/codeword) → `out_valid_o/out_ready_i/out_data_o[64]/out_last_o`(KB + NPB beat/codeword, bit j = beat j/64 bit j%64) | 입력 → 출력 1. 주기 `KB·G + RG + NPB`(m128 146, s32 69, t8 10) | `gd_encode`, `gd_syndrome` |
| `ldpc_enc_csr` | `ADDR_W`, `FCLK_MHZ`, `C_CHK` | `axil_slave` 레지스터 인터페이스, `start_o`, `busy_o`, `done_sticky_o`, `call_end_i`, `op_in_addr_o`, `op_out_addr_o`, `op_ncw_o`, `op_in_bytes_o`(IS·NCW), event(`cw_done_i`, `rd/wr_resp_ev_i`, `rd/wr_stall_ev_i`) | 검사 C_CHK | TB 참조 모델 |
| `ldpc_enc_top` | `FCLK_MHZ`, `ADDR_W`, `IDW`, `MAX_BURST`, `OUTS`, `RD_FIFO`, `WR_FIFO`, `OFD`, `RG` | `s_axi_*`, `m_axi_*`(64 bit, HP 하나), `irq_o` | CYCLES = e − s | `gd_encode`, `gd_pack_bits` |
- 검증: `tb/enc_acc`, `tb/ldpc_enc_core`, `tb/ldpc_enc_csr`, `tb/ldpc_enc_top`, cfg `sim/tests/{enc_acc,ldpc_enc_core,ldpc_enc_top}_{t8,s32,m128}.cfg`, `ldpc_enc_csr_{t8,m128}.cfg`. 결과는 `ip3_arch.md` 7절.

### 6.3 IP5 `chan_emu` (PL 채널 에뮬레이터, D8) (N4-12 stream core G4 통과 2026-12-09, 원본 `ip5_arch.md`)
- 책임: codeword bit 스트림 → 셀마다 xoshiro128** 두 출력(r1, u) → state 선택(`state_of[bit][r1 >> (32 − other_bits)]`) → 이산 역CDF로 grid region q(`numeric.md` 3.2). frame마다 하나의 sequential stream(C `g_frame`과 같은 소비 순서), cycle당 G 셀.
- 초안과 달라진 점(N4-12): (1) lane별 독립 발생기 대신 하나의 stream을 cycle당 2G word 만드는 발생기(lane별 seed로는 C frame과 bit-exact가 안 됨). (2) G = 10(기본, parameter 1/2/5/10): 출력 beat(`llr_gen` 형식 2, 10 셀)가 cycle당 하나. (3) seed 처리와 메시지 word는 IP5 밖(N4-13 data PRNG). IP5는 frame의 첫 셀 시점 상태를 state channel로 받는다. (4) 표 적재는 write 포트(CSR 연결은 N4-13), DDR 적재 없음.

| 모듈 | 계층 | parameter | 포트 요약 | latency | golden |
|---|---|---|---|---|---|
| `xo_gen` | L0 | `NW`(word/advance), `WPS`(단당 step, NW의 약수) | `ld_i`, `ld_st_i[128]`, `adv_i` → `wv_o`, `w_o[NW·32]` | `LATENCY = NW/WPS + 1` | `gd_rng_words`, `gd_rng_state` |
| `ce_state` | L0 | - | `bit_i`, `r1_top_i[2]`, `ob_i[2]`, `sof_i[24]` → `s_o[3]` (조합) | 0 | `gd_ch_state` |
| `ce_tmem` | L0 | `NS`(2, 4, 8) | 쓰기 `we_i`, `ws_i[3]`, `wj_i[6]`, `wd_i[32]`; 단별 읽기 포트 6개 `re_i[6]`, `rs_i[18]`, `rm_i[36]` → `rd_o[192]` (`ram_sdp` x 6) | 1 | TB 모델 |
| `ce_lane` | L1 | - | `cfg_npt_i[6]`, `cfg_ob_i[2]`, `cfg_sof_i[24]`, `tw_*`, `in_v_i`, `bit_i`, `r1_i[32]`, `u_i[32]` → `q_v_o`, `q_o[6]` | `LATENCY = 7`, 1 셀/cycle | `gd_ch_q` |
| `chan_emu_core` | L2 | `G`(1, 2, 5, 10), `WPS`, `OFD`(≥ 2); `ldpc_code_pkg`의 N | `cfg_*`, `tw_*`, state `st_valid_i/st_ready_o/st_i[128]`, 입력 `in_valid_i/in_ready_o/in_data_i[64]`(IP3 출력 형식), 출력 `out_valid_o/out_ready_i/out_data_o[64]/out_last_o`(`llr_gen` 형식 2), `idle_o` | 처리율 NGR = ceil(N/G) cycle/codeword(m128 G 10: 922), 첫 입력 → 첫 출력 R + XL + 8 | `gd_frame`(frame 단위 bit-exact) |
- 남은 것(N4-13): CSR/AXI wrapper(표 창, `cfg_*`, busy 중 쓰기 규칙). FER loop top은 6.4절(N4-13). 보드 FER loop의 bit-exact 확인은 앞쪽 1e5 codeword의 C replay(`scope.md` 5.1).

### 6.4 FER loop top `fer_loop` (N4-13, 원본 `fer_arch.md`)
- 책임: PL 안에서 frame을 스스로 만들어(`fer.c`의 frame: `rng_seed(seed, f0 + f)`, 메시지, encoder, 채널, LLR) IP1로 복호하고 정보 bit를 다시 만든 기준 메시지와 비교해 `fer.c`와 같은 계수기를 낸다. DDR 경로 없음. top, 제어, glue는 전부 RTL. 하위 IP(`ldpc_enc_core`, `chan_emu_core`, `llr_gen`, `llr_load`, `ldpc_dec_core`, `out_pack`, `sync_fifo`)는 수정 없이 인스턴스.
- 트리:
```
L3  fer_loop        인스턴스, 배선, loop 제어(busy, 발행/완료 수, 종료, stop, cycle 계수)          RTL
      L1  dp_gen x 2      data PRNG(frame 상태 → IP5 state FIFO, 메시지 → IP3) / 기준 PRNG(메시지 → fer_cmp)    RTL
                          seed 단 → A 단(skip pass로 메시지 뒤 상태를 먼저 냄) → B 단(메시지), A가 B보다 한 frame 앞섬
            L0  sm_seed     rng_seed(splitmix64) digit-serial, 상수 곱 5번                                   RTL
      L0  sync_fifo       IP5 state FIFO (W 128, SFD)
      L2  ldpc_enc_core, chan_emu_core, ldpc_dec_core;  L1  llr_gen(fmt 2), llr_load, out_pack   (기존, 수정 없음)
      L1  fer_cmp         out_pack beat(정보 KB + 상태 1) 대 기준 메시지, frame 결과, 계수기, 정지 규칙        RTL
            L0  popcnt      (N 64, PIPE 1)
```

| 모듈 | 계층 | parameter | 포트 요약 | latency | golden |
|---|---|---|---|---|---|
| `sm_seed` | L0 | `DW`(1, 2, 4, 8, 16, 32, 64) | `start_i`, `seed_i[64]`, `stream_i[64]`, `abort_i` → `busy_o`, `done_o`, `st_o[128]` | `LATENCY = 5·64/DW + 1`(DW 16: 21) | `gd_rng_state(seed, stream, 0)` |
| `dp_gen` | L1 | `K`(64의 배수), `DW` | `start_i`(seed, f0, nfr, zero 표본), `stop_i`, `abort_i` → 상태 `s_valid/s_ready/s_data[128]`(frame f의 상태는 f의 첫 beat 전, f−1의 메시지와 겹칠 수 있음), 메시지 `m_valid/m_ready/m_data[64]`, `fin_o`, `busy_o`. 단: seed(`sm_seed`) → A(skip pass, 상태 출력) → B(메시지) | frame 간격 max(LATENCY + 1, KB + 3), start → 첫 상태 LATENCY + KB + 3, 첫 beat LATENCY + KB + 5 | `gd_rng_words`, `gd_rng_state` |
| `fer_cmp` | L1 | `K` | `clr_i`(nfr, max_fe 표본), `h_*`(out_pack beat), `r_*`(기준 beat) → `wr_done_o`, `fr_*`(frame 결과), `cnt_*`, `hit_o`, `frz_o` | 상태 beat handshake → `fr_valid_o` 1 cycle, 계수기 그다음 cycle | TB 참조 모델(`fer.c` 계수 규칙) |
| `fer_loop` | L3 | `G`, `DW`, `SFD`(≥ 2), `ENC_OFD`, `CE_OFD`, `P`, `SH_PIPE`, `QD`, `ET_LAT` | `cfg_*`(seed, f0, nfr, max_fe, zero, iter_max, et, npt, ob, sof), `lut_i`, `tw_*`, `start_i`, `stop_i` → `busy_o`, `done_o`, `cnt_*`, `cyc_o`, `fr_*` | frame 간격 = 단계 최대(`fer_arch.md` 5) | `gd_frame` + `gd_decode`(`fer.c` frame 루프) |
- 검증: `tb/sm_seed`, `tb/dp_gen`, `tb/fer_cmp`, `tb/fer_loop`, cfg `sim/tests/sm_seed.cfg`, `dp_gen_{t8,m128}.cfg`, `fer_cmp_{t8,m128}.cfg`, `fer_loop_{t8,s32,m128}.cfg`. 결과는 `fer_arch.md` 7절.
- AXI-Lite top(N4-14, 원본 `fer_arch.md` 10절):
```
L3  fer_top         axil_slave + fer_csr + fer_loop 인스턴스와 배선만, irq_o = done_sticky                    RTL
      L1  axil_slave      AXI4-Lite 5채널 -> 레지스터 strobe (복사, 수정 없음)
      L3  fer_csr         레지스터 맵, start/stop/done_sticky, busy 중 쓰기 무시 + ERR, LUT 창(포화), TAB 창(쓰기 전용),
                          계수기 읽기(LO 읽기가 HI를 shadow로 잡는 쌍)                                               RTL
      L3  fer_loop        (N4-13, 수정 없음)
```

| 모듈 | 계층 | parameter | 포트 요약 | latency | golden |
|---|---|---|---|---|---|
| `fer_csr` | L3 | `ADDR_W`(12, 12..32), `FCLK_MHZ`, `G`(CONFIG 표시), `W_CH` | `axil_slave` strobe(`wr_en/addr/data`, `rd_en/addr`, `rd_data_o`) → `start_o`(CTRL 쓰기 cycle, 조합), `stop_o`(busy 중), `done_sticky_o`; `busy_i`, `done_i`; `cfg_*`(seed, f0, nfr, max_fe, zero, iter_max, et, npt, ob, sof), `lut_o[64·W_CH]`, `tw_en/s/j/d_o`; 계수기 입력 `cnt_*_i`, `cyc_i` | 레지스터 동작은 strobe cycle, `start_o` → `fer_loop` busy s + 1 | TB 레지스터 모델(`fer_arch.md` 10.1, 10.2) |
| `fer_top` | L3 | `FCLK_MHZ`, `ADDR_W`, `G`, `DW`, `SFD`, `ENC_OFD`, `CE_OFD`, `P`, `SH_PIPE`, `QD`, `ET_LAT` | `clk`, `rst_n`, `s_axi_*`(AXI4-Lite), `irq_o` | AXI 쓰기 handshake c → strobe c + 1(`axil_slave`) | `fer.c` frame 루프(DPI) + 레지스터 규칙 |
- 검증: `tb/fer_csr`, `tb/fer_top`, cfg `sim/tests/fer_csr.cfg`, `fer_top_{t8,s32,m128}.cfg`. 결과는 `fer_arch.md` 10.6.
- 남은 것: `fer_arch.md` 9절(`hist`, `cls_err`, `okh/udh`, raw BER 계수, 보드 C replay).
