# IP1 `ldpc_dec_core` 구조 (구현 후): nand-ecc-subsystem

**이 문서의 그림은 `ldpc_dec_core`(L2)가 G4(golden 대비 mismatch 0, 2026-12-02 N4-6)를 통과한 RTL에서 옮긴 것이다.** 계획 단계의 그림은 `ip1_plan.md`다. 이 문서는 L2 core와 그 하위(L0/L1)만 다루며, `llr_load`, `out_pack`, CSR, top(N4-7, N4-8)은 아직 없어 그리지 않았다.

- 근거 RTL: `rtl/l2/ldpc_dec_core.sv`, `rtl/l1/{dec_ctrl,cnu_array,vnu_array,et_unit}.sv`, `rtl/l0/{cyc_shift,dec_rom,ram_sdp}.sv`, `rtl/pkg/ldpc_pkg.sv`, `rtl/gen/ldpc_code_pkg_m128.sv`. 스펙 대조: `docs/spec/ip1_arch.md` 6.2, 6.4.1, 6.7, 6.8.
- 비트폭 표기는 parameter 식이다. 기본값은 `ldpc_pkg`의 W_CH 6, W_M 7, W_A 8, QD 64, SH_PIPE 1, ET_LAT 3과 m128 code(Z 128, MB 8, NB 72, E 273)이며 P = Z = 128일 때의 값이다. 이 값은 RTL parameter에서 읽은 것이고 합성이나 측정 결과가 아니다.
- latency의 cycle 표기(A, B, L)는 `dec_ctrl.sv` 헤더와 `ip1_arch.md` 6.2의 것이다. A = SH_PIPE + 2(기본 3), B = 2, L = A + 1 + B(기본 6).
- 이 문서에 측정값은 없다. 검증 수치는 `docs/log.md`의 2026-12-02 N4-6 항목을 본다.

## 1. Block diagram

`ldpc_dec_core`의 인스턴스와 주요 연결이다. 인스턴스 이름은 RTL 그대로다. `u_ctrl`(`dec_ctrl`) 안에 `dec_rom`(`u_rom`)이 있다(`dec_ctrl.sv` 221행). 점선은 control, 실선은 data다. 폭은 한 word 전체(P lane)의 폭이다.

```mermaid
flowchart LR
  subgraph EXT["core 외부 포트"]
    LW["llr_we_i / llr_waddr_i / llr_wdata_i<br/>(P*W_CH)"]
    HR["hd_re_i / hd_raddr_i<br/>hd_rdata_o (P)"]
    CFG["run_i, iter_max_i, et_mode_i<br/>llr_rdy_i, hd_free_i"]
    RES["cw_done_o, st_iters_o, st_ok_o,<br/>st_nunsat_o, st_hchg_o, st_half_o"]
  end

  subgraph CORE["ldpc_dec_core"]
    CTRL["u_ctrl: dec_ctrl<br/>(dec_rom u_rom 포함)"]
    LLR[("u_llr ram_sdp<br/>W = P*W_CH, DEPTH 2*NB*D")]
    APP[("u_app ram_sdp<br/>W = P*W_A, DEPTH NB*D")]
    R[("u_r ram_sdp<br/>W = P*W_M, DEPTH E*D")]
    Q[("u_q ram_sdp (Q ring)<br/>W = P*(W_A+2), DEPTH QD")]
    HD[("u_hd ram_sdp<br/>W = P, DEPTH 2*NB*D")]
    RSH["u_rsh: cyc_shift 읽기<br/>N=P, W=W_A, SRC2=1, PIPE=SH_PIPE"]
    CNU["u_cnu: cnu_array"]
    VNU["u_vnu: vnu_array"]
    WSH["u_wsh: cyc_shift 쓰기 역회전<br/>N=P, W=W_A+1, PIPE=0<br/>(generate g_wrot, D>1 즉 P&lt;Z일 때만)"]
    ET["u_et: et_unit"]
    RQ["rold_q[SH_PIPE]<br/>R_old 정렬 레지스터"]
  end

  LW --> LLR
  CFG -.-> CTRL
  LLR -- "llr_rdata (P*W_CH)<br/>부호 확장 llr_ext (P*W_A)" --> RSH
  APP -- "app_rdata (P*W_A)" --> RSH
  R -- "r_rdata (P*W_M)" --> RQ
  RSH -- "a_sh (P*W_A)" --> CNU
  RQ -- "rold (P*W_M)" --> CNU
  CNU -- "q_o = q_new<br/>(P*(W_A+2)) {ha, d}" --> Q
  CNU -- "res_f1/res_f2 (P*(W_M-1))<br/>res_idx (P*IDX_W), res_sgn (P)" --> VNU
  Q -- "q_rdata (P*(W_A+2))" --> VNU
  VNU -- "rnew_o (P*W_M)" --> R
  VNU -- "app_o (P*W_A), h_o (P)" --> WSH
  WSH -- "app_wdata (P*W_A)" --> APP
  WSH -- "hd_wdata (P)" --> HD
  VNU -- "h_o, dlt_o (P)" --> ET
  CNU -- "res_valid_o, par_any_o" --> ET
  HD --> HR
  HR -.-> HD
  CTRL -.-> LLR & APP & R & Q & HD
  CTRL -.-> RSH & CNU & VNU & WSH & ET
  ET -- "dec_valid_o -> et_dec<br/>stop_o -> et_stop" --> CTRL
  ET -- "synd_zero_o, hchg_o,<br/>nunsat_valid_o, nunsat_o" --> RES
  CTRL -- "cw_done, cw_iters, cw_half" --> RES
```

- P = Z(기본)이면 `g_wrot`가 없고(`g_nowrot`) VNU 출력이 APP/hard RAM 쓰기 데이터가 된다. 이 경우 APP word는 마지막으로 쓴 layer의 lane 순서로 저장된다(`ldpc_dec_core.sv` 헤더, `ip1_arch.md` 5.1).
- `u_et`의 `ha_i`는 `h ^ dlt`다(`ldpc_dec_core.sv` 268행 부근의 연결). `u_cnu`의 `dv_o`, `res_par_o`, `u_vnu`의 `valid_o`는 이 레벨에서 쓰지 않는다(`unused`).
- `dec_ctrl` 출력의 상세(주소, `src_o`, `sh_o`, `cnu_*`, `q_*`, `vnu_*`, `et_*`)는 `dec_ctrl.sv` 포트 목록과 같다. 위 그림은 묶어서 점선으로만 그렸다.
- 결과 레코드(`cw_done_o`, `st_*`)는 `ldpc_dec_core` 자체의 control(`dok_q`, `pend_q`, `done_q` 등)이 만든다. 판정마다 ok 후보 = (mode = `ET_NONE`) ? `synd_zero_o` : `stop_o`를 잡는다.

## 2. Data flow

한 block column의 읽기(phase 1)와 쓰기(phase 2) 경로다. cycle 표기는 `ip1_arch.md` 6.2와 `dec_ctrl.sv` 헤더 그대로이며, 읽기 주소 cycle을 t, 쓰기 cycle을 w로 둔다. 기본값 SH_PIPE 1이면 A = 3이다.

### 2.1 읽기: LLR/APP -> shifter -> CNU, Q ring 쓰기

```mermaid
flowchart LR
  T0["t<br/>llr_re / app_re + raddr<br/>r_re + raddr<br/>(R1 scoreboard 검사)"]
  T1["t+1<br/>RAM data<br/>src_o로 source 선택<br/>(1 = LLR buffer)"]
  T2["t+1 .. t+A-1<br/>u_rsh cyc_shift<br/>SH_PIPE 레지스터<br/>R_old도 SH_PIPE 레지스터"]
  T3["t+A-1<br/>cnu_valid / first / last<br/>mask / slot<br/>cnu_array 입력 a_sh, rold"]
  T4["t+A<br/>q_we_o, q_waddr_o<br/>Q ring 쓰기 {ha, d}<br/>(P*(W_A+2))"]
  T5["layer(unit) 마지막 읽기 뒤<br/>CNU 결과 F<br/>f1, f2, idx, sgn, par<br/>(cnu_lane LAT_RES 2)"]
  T0 --> T1 --> T2 --> T3 --> T4
  T3 --> T5
```

- 확인한 것: RAM 읽기(`RD_LAT 1`), `rd_v1_q`가 t+1의 읽기 valid, shifter의 `SRC2 = 1`, `d2_i` = LLR word의 W_A 부호 확장(`ldpc_dec_core.sv` 153~183행). R_old는 `SH_PIPE`개 레지스터로 지연되어 shifter 출력과 만난다(185~197행). `cnu_array`의 latency는 `LAT_D = 1`(edge -> `dv_o`, `q_o`), `LAT_RES = 2`(`last_i` -> `res_valid_o`)이다(`cnu_array.sv` 헤더). `et_unit_it_o`, `et_par_first_o`는 t+A+1에 나간다(`dec_ctrl.sv` 헤더).
- `ip1_arch.md` 6.2 표는 "r_end + A + 1"에 F 레지스터 적재를 적는다. 이 그림의 T5는 그 서술을 따랐다(RTL에서 `cnu_lane` 내부 cycle까지는 확인하지 않았다).

### 2.2 쓰기: Q ring -> VNU -> APP/R/hard RAM, et_unit

```mermaid
flowchart LR
  Y["plan 단<br/>w - (L-1)<br/>쓰기 plan, Q slot 해제"]
  W2["w - B (B = 2)<br/>q_re_o, q_raddr_o<br/>vnu_load_o (unit 첫 쓰기: F -> P2)"]
  W1["w - 1<br/>vnu_valid_o, rpos_o<br/>R_new 선택, d + R_new<br/>vnu_array LATENCY 1"]
  W0["w<br/>app_we / r_we / hd_we + waddr<br/>(P&lt;Z: wsh_o, 역회전)<br/>et_w_valid, et_layer, ..."]
  ETU["w .. w+ET_LAT<br/>et_unit<br/>iter_end 쓰기 + ET_LAT에 판정<br/>(dec_valid_o)"]
  Y --> W2 --> W1 --> W0 --> ETU
```

- 확인한 것: 쓰기 파이프라인 단 배치는 `dec_ctrl.sv` 헤더(w-B, w-1, w, plan cycle y = w - (L - 1))와 `vnu_array` `LATENCY = 1`. `u_wsh`는 `{h, APP}`(W_A + 1 bit/lane)를 회전량 `(P - wsh) mod P`로 역회전한다(`ldpc_dec_core.sv` 228~242행).
- et_unit 내부 단(`iter_end_i` 쓰기 t 기준: t 회전과 popcount, t+1 S 갱신, t+2 S 확정, t+3 내부 판정, `dec_valid_o`는 t + ET_LAT, `nunsat_valid_o`는 t + NUNSAT_LAT)은 `et_unit.sv` 헤더 서술이다. NUNSAT_LAT = MB + 4는 `ldpc_dec_core.sv`의 localparam이다.
- `cw_done_o` = 최종 판정 + MB + 5 - ET_LAT(`ldpc_dec_core.sv` 헤더). 스펙 6.8은 m128/s32에서 판정 + 10(ET_LAT 3)을 적었다(agent 보고, N4-6).

## 3. Control flow

`dec_ctrl`은 FSM enum이 아니라 규칙 기반(R1..R6)이다. RTL에는 `rd_it_q`, `rd_r_q`, `rd_g_q`, `rd_j_q`, `rd_e_q`(읽기 pointer), `dec_cnt_q`(판정 대기 수), `sb_q`(scoreboard), `qlive_q`/`qdef_q`(Q slot), `fbusy_q`, `p_act_q`/`p_wait_q`/`p_skip_q`/`p_gfirst_q`(plan 쪽) 등의 상태가 있을 뿐 "state 이름"을 가진 FSM은 없다. 그래서 아래 그림의 노드 이름은 **스펙 서술 기준**(`dec_ctrl.sv` 헤더, `ip1_arch.md` 6.2, 6.7)이며 RTL state 이름이 아니다.

### 3.1 codeword/iteration 진행과 ET 판정 대기 (스펙 서술 기준)

```mermaid
flowchart TD
  S0["대기<br/>(run_i = 1 이고 LLR half 적재 완료일 때 codeword 시작)"]
  S1["codeword 첫 읽기<br/>iter_max_i, et_mode_i 표본<br/>iteration 1: LLR buffer에서 읽기"]
  S2["iteration i 읽기<br/>layer 0..MB-1, check set g, ROM 순서<br/>R1 scoreboard, R3 Q ring 조건"]
  S3["iteration i 쓰기<br/>unit 쓰기는 연속, unit 순서대로<br/>마지막 쓰기에 et_iter_end_o"]
  S4{"i 가 iter_max 인가"}
  S5["R6: 추측 없이<br/>다음 codeword 읽기 시작"]
  S6["R5: 다음 iteration 읽기는 추측으로 시작<br/>첫 쓰기는 ET 판정 뒤<br/>(예측 plan, 3.2)"]
  S7{"ET 판정 et_dec_i<br/>et_stop_i = 1 인가"}
  S8["codeword 종료<br/>cw_done (판정 + 1)<br/>다음 codeword 읽기 시작"]
  S0 --> S1 --> S2 --> S3 --> S4
  S4 -- "예 (상한)" --> S5
  S4 -- "아니오" --> S6
  S3 -. "et_iter_end_o" .-> S7
  S6 --> S7
  S7 -- "예 (stop)" --> S8
  S7 -- "아니오" --> S2
```

- 상한에서는 `et_unit`의 마지막 판정이 최종 판정이며, ET 끔(`ET_NONE`)에서도 et_unit이 판정을 낸다(`stop_o` = 0). 판정은 iteration 끝마다 하나씩 순서대로 온다(`ip1_arch.md` 6.7).
- `llr_rel_o`는 iteration 1의 마지막 읽기 다음 cycle에 pulse한다(`dec_ctrl.sv` 헤더).
- codeword k는 LLR 버퍼 half와 hard RAM half를 `k mod 2`로 쓴다(헤더). hard half가 비어 있어야 첫 쓰기가 나간다(`hd_free_i`).

### 3.2 ET 판정 대기: 예측 plan과 취소, 'stop' 중단 (스펙 서술 기준)

```mermaid
sequenceDiagram
  participant RD as 읽기 pointer
  participant PL as plan / 쓰기
  participant ET as et_unit
  Note over PL: gate가 걸린 unit = ET 켬 iteration>=2 첫 unit,<br/>둘째 이후 codeword 첫 unit (ET_LAT > 0)
  PL->>ET: 앞 iteration 마지막 쓰기 + et_iter_end_o (cycle t)
  RD->>RD: 다음 iteration 읽기를 추측으로 진행
  PL->>PL: 예측 plan: 첫 쓰기 = t + ET_LAT + 1 로 계획<br/>Q slot 해제는 판정이 올 때까지 미룸 (qdef_q)
  ET-->>PL: dec_valid_o = t + ET_LAT (et_dec_i)
  alt 판정이 첫 쓰기 cycle 전에 도착, stop = 0
    PL->>PL: 예정대로 쓰기, 미뤘던 해제 실행
  else 판정이 첫 쓰기 cycle까지 안 옴
    PL->>PL: 그 unit의 쓰기 모두 취소 (P2 유지, Q slot 살아 있음)
    ET-->>PL: 판정 도착 후 다시 plan
  else stop = 1 (ET 켬, iteration < 상한)
    PL->>RD: 추측 읽기 중단: d+1부터 다음 codeword 읽기
    PL->>PL: scoreboard, Q ring, F/P2 상태, plan, 쓰기 파이프라인 비움
    Note over PL: 이미 나간 추측 읽기의 phase 1은 끝까지 흐르고 결과는 쓰지 않음
  end
```

- 근거: `dec_ctrl.sv` 헤더 R5와 `ip1_arch.md` 6.7(R5, 'stop'). "첫 쓰기 = 마지막 쓰기 + ET_LAT + 1 = 판정 + 1"은 6.7의 서술 그대로다. 위 sequence의 순서는 스펙 서술을 옮긴 것이며, 파형이나 trace에서 뽑은 것이 아니다.
- iteration tag: 읽기 pointer가 새 iteration으로 갈 때마다(다음 iteration, 상한에서 다음 codeword, stop 뒤 다음 codeword) 바뀌는 1 bit(`rd_tag_q`)가 unit과 함께 `et_unit_it_o`, `et_w_it_o`로 나가 ET-B bank를 고른다(헤더, 6.8). 같은 iteration의 LSB를 쓰면 안 되는 이유는 `docs/log.md` 2026-12-02 N4-6 항목과 6.8에 있다.

## 4. 이 문서에서 뺀 것 (확인하지 못함)

- `dec_ctrl`의 RTL state 이름 기반 FSM 그림: 규칙 기반이라 enum이 없다. 3절은 스펙 서술 기준으로 대체했다.
- 파형 형태의 timing 그림: 실제 시뮬레이션 trace를 이 작업에서 뽑지 않았다(`visual-docs.md`: 손으로 추정한 파형 금지).
- `cnu_lane`/`vnu_lane` 내부의 단별 배치, `et_unit` 내부 datapath(S 갱신 회전 3개, popcnt)의 비트폭이 붙은 상세 그림: 이 문서는 모듈 경계까지만 그렸다. 필요하면 draw.io로 별도 작성한다.
- `dec_rom`의 포트와 출력 필드, `ram_sdp`의 내부 구조.
- 상위(`llr_load`, `out_pack`, CSR, AXI, top)는 RTL이 없다.
