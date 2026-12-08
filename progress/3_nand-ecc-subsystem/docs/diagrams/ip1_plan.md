# IP1 `ldpc_dec` 구조 (계획): nand-ecc-subsystem

> 구현 후 그림은 `ip1_core.md`(L2 `ldpc_dec_core`, 2026-12-02). 이 문서는 구현 전 "계획" 그림이다.

**이 문서의 모든 그림은 "계획"이다. RTL은 아직 없다(2026-11-30, N4 시작 전).** 근거는 `docs/spec/ip1_arch.md`(2026-11-30, 13절 결정 반영), `docs/spec/hierarchy.md`, `docs/spec/ip1sched.txt`, `docs/spec/ip1calc.txt`이고, 이 그림들은 그 문서의 구조를 옮긴 것이지 구현 결과가 아니다. 신호 이름, 비트폭, latency는 `hierarchy.md`와 일치시켰고 확인하지 않은 구조는 그리지 않았다. 각 모듈이 G4(golden 대비 mismatch 0)를 통과하면 실제 RTL에 맞춰 이 문서를 갱신한다(`visual-docs.md`).

- 표기: [계산] `ip1calc.py`의 출력(`ip1calc.txt`) 또는 식으로 구한 값(합성, 시뮬레이션이 아님). [계획] 구현 전에 정한 목표값. [추정] 가정이 든 값. 이 문서에 측정값은 없다.
- 형식과 조건: (W_CH, W_M, W_A) = (6, 7, 8), EXACT(`AUPD = 1`), NMS 12/16, ET-A, P = Z = 128 lane, 주 code m128 (9216, 8192), MB 8, NB 72, E 273. 100 MHz 가정.
- 이 그림은 `hierarchy.md`가 아직 "초안"인 시점의 것이라 포트 이름이 바뀌면 같이 고친다.

## 1. IP1 block diagram (계획)

계층 L3 `ldpc_dec_top` 안의 모듈과 데이터 방향이다. 굵은 흐름은 LLR 입력(HP read), hard 출력(HP write), AXI4-Lite 제어다. 메모리 이름과 폭은 `hierarchy.md` 3.2절 `ram_sdp` 다섯 개 표의 인스턴스 이름(`u_llr`, `u_app`, `u_r`, `u_q`, `u_hd`)을 따랐다.

```mermaid
flowchart TB
    cpu["PS: AXI4-Lite (s_axi_*)"]
    ddr_r[("DDR: LLR int8")]
    ddr_w[("DDR: hard + 상태 8 B")]

    subgraph TOP["ldpc_dec_top (L3)"]
        direction TB
        axil["axil_slave<br/>(복사)"]
        csr["ldpc_dec_csr<br/>CTRL, STATUS, descriptor,<br/>CYCLES, 통계, ERR"]
        rde["axi_rd_eng<br/>m_axi 읽기, 64b"]
        wre["axi_wr_eng<br/>m_axi 쓰기, 64b"]
        ld["llr_load<br/>64b beat (int8 x 8) -> 포화 W_CH<br/>-> P lane 열 조립<br/>rdy_o / rel_i (반쪽 credit)"]
        op["out_pack<br/>hard 열 읽기 -> unload 회전<br/>-> 64b beat, 상태 레코드<br/>hd_free_o"]

        subgraph CORE["ldpc_dec_core (L2)"]
            direction TB
            llrbuf[("u_llr: LLR buffer<br/>768 b x 144 (cw 2개)")]
            appram[("u_app: APP<br/>1024 b x 72")]
            rram[("u_r: R (edge별)<br/>896 b x 273")]
            qring[("u_q: Q ring<br/>1280 b x 64<br/>{ha, d}")]
            hdram[("u_hd: hard<br/>128 b x 144 (cw 2개)")]
            sh["cyc_shift (읽기 shifter)<br/>N = P, W = W_A, 상대 shift<br/>source 선택(LLR / APP) 겸함"]
            cnu["cnu_array<br/>P x cnu_lane<br/>phase 1"]
            vnu["vnu_array<br/>P x vnu_lane<br/>phase 2"]
            et["et_unit<br/>incremental syndrome S (1024 b)<br/>ET-B flag, hchg, nunsat"]
            ctrl["dec_ctrl + dec_rom<br/>스케줄 ROM + scoreboard<br/>iteration, ET 대기, codeword 전환"]
        end
    end

    cpu --> axil --> csr
    csr -- "descriptor, start_o" --> rde
    rde --> ld
    ddr_r --> rde
    ld -- "llr_we_i, llr_waddr_i,<br/>llr_wdata_i" --> llrbuf
    ld -- "llr_rdy_i" --> ctrl
    ctrl -- "llr_rel_o" --> ld

    llrbuf -- "첫 읽기 (iteration 1)" --> sh
    appram --> sh
    sh -- "a_i" --> cnu
    rram -- "rold_i" --> cnu
    cnu -- "q_o = {ha, d}" --> qring
    cnu -- "res_f1/f2/idx/sgn" --> vnu
    qring -- "q_i" --> vnu
    vnu -- "app_o" --> appram
    vnu -- "rnew_o" --> rram
    vnu -- "h_o" --> hdram
    vnu -- "h_o, dlt_o" --> et
    et -- "et_dec_i, et_stop_i" --> ctrl
    ctrl -. "주소, 제어" .-> sh
    ctrl -. "주소, 제어" .-> cnu
    ctrl -. "주소, 제어" .-> vnu
    ctrl -. "주소, 제어" .-> et

    hdram -- "hd_rdata_o" --> op
    ctrl -- "cw_done_o, st_*_o" --> op
    op -- "hd_free_i" --> ctrl
    op --> wre --> ddr_w
    ctrl -- "cw_done + 상태, 사건" --> csr
```

- 점선은 control 신호(주소, valid, first/last, mask 등 `dec_ctrl` 포트의 묶음)이고 실선은 데이터다. 개별 포트 이름은 `hierarchy.md` 3.3절 `dec_ctrl` 행을 본다.
- APP 메모리는 "마지막으로 쓴 layer의 lane 순서 그대로" 저장하는 상대 shift 방식이라 쓰기 shifter가 없다(`ip1_arch.md` 5.1절, O1). 그림에 쓰기 shifter가 없는 이유다. P < Z(parameter `P`)일 때만 쓰기 역회전 `cyc_shift`가 붙는다(그림에는 그리지 않음).
- BRAM36 [계산, `ip1_arch.md` 4.1절]: LLR buffer 12 + APP 16 + hard 2 + R 14 + Q ring 20 = **64 / 140**(parity bit 미사용 기준, 사용 시 59). LUT [추정] 22.3k~27.8k, DSP 0(합성 전, 근거 약함).

## 2. 한 layer의 pipeline 단계와 메모리 접근 시점 (계획)

`ip1_arch.md` 6.2절의 표를 시간 축으로 그린 것이다. 읽기 주소 cycle을 t로 둔다. A = 3, B = 2, `L = A + 1 + B = 6`(`SH_PIPE` 1) [계획]. 이 단 배치는 **추정이 아니라 `ip1_arch.md`의 계획값**이지만 RTL 구현 전이라 cycle 수는 구현으로 확인되지 않았다(스케줄 모델과 RTL의 cycle 일치는 N4에서 검사). 아래 "한 iteration" 값은 [계산, `ip1calc.txt`]이다.

```mermaid
flowchart LR
    t0["t<br/>APP 또는 LLR buffer 주소<br/>R RAM 주소<br/>scoreboard 검사"]
    t1["t + 1<br/>RAM 데이터 -> source 선택<br/>+ 읽기 shifter"]
    t2["t + 2<br/>shifter 출력 레지스터<br/>R_old 정렬, lane:<br/>d = a - R_old, sat, mag"]
    t3["t + 3 (= t + A)<br/>CNU 누산 레지스터 갱신<br/>Q ring 쓰기 {d, ha}"]
    f["r_end + A + 1<br/>layer 마지막 읽기 뒤<br/>f = (3m) >> 2 -> 결과 레지스터 F"]
    w2["w - 2 (= w - B)<br/>Q ring 읽기 (rpos slot)<br/>F -> P2"]
    w1["w - 1<br/>R_new 선택<br/>d + R_new, 포화"]
    w["w<br/>APP, R, hard RAM 쓰기<br/>(같은 cycle, 같은 열 c)"]
    t0 --> t1 --> t2 --> t3 --> f --> w2 --> w1 --> w
```

메모리별 접근 시점:

| 메모리 | 읽기 | 쓰기 | 근거 |
|---|---|---|---|
| `u_llr` | t (iteration 1에서 열의 첫 읽기만, ROM flag) | `llr_load` (적재, 반쪽 credit) | `ip1_arch.md` 4.2절 |
| `u_app` | t | w (phase 2) | 6.2절 |
| `u_r` | t (iteration 1은 mask로 0) | w (phase 2) | 6.2절 |
| `u_q` | w - 2 (phase 2, 쓰기 순서의 rpos slot) | t + 3 (phase 1, 읽기 slot 순서) | 4.4절, 6.2절 |
| `u_hd` | `out_pack` (codeword 완료 뒤) | w (phase 2) | 4.5절 |

control 규칙(`ip1_arch.md` 6.2절 R1~R6): R1 scoreboard(열마다 pending bit, 읽기가 set, 쓰기가 clear), R2 읽기 1개/cycle과 쓰기 1개/cycle, R3 Q ring slot 점유, R4 CNU 누산기 F P2 각 1벌, R5 다음 iteration의 첫 쓰기는 ET 판정 뒤, R6 상한 정지는 추측 없이 다음 codeword.

### 2.1 한 iteration의 흐름 [계산, `ip1calc.txt`, `ip1sched.txt`]

조건: P = Z = 128, split 순서, L 6, Q ring 64, ET_LAT 3 [계획], 273 = block edge 수(읽기 1개/cycle의 하한).

```mermaid
gantt
    dateFormat  X
    axisFormat  %s
    title 한 iteration의 읽기 stream (ET off 273 cycle, ET on 276 cycle) [계산]
    section 읽기 (1 열/cycle)
    layer 0 (34 열)  : 0, 34
    layer 1 (34 열)  : 34, 68
    layer 2 (34 열)  : 68, 102
    layer 3 (34 열)  : 102, 136
    layer 4 (35 열)  : 136, 171
    layer 5 (34 열)  : 171, 205
    layer 6 (34 열)  : 205, 239
    layer 7 (34 열)  : 239, 273
    section ET
    판정 대기 3 cycle (ET on)  : 273, 276
```

- 위 막대는 layer별 edge 수(`ip1calc.txt` 헤더의 `dc per layer [34, 34, 34, 34, 35, 34, 34, 34]`)를 읽기 cycle로 누적한 것이다. 쓰기는 같은 길이로 L cycle 뒤따른다(읽기와 쓰기가 겹침).
- 여러 codeword [계산, `ip1calc.txt`]: ET로 N iteration에 정지하면 한 codeword의 주기는 **276 N + 40**, 상한 정지는 **276 N**이다(예: N 4에서 1,144 / 1,104, N 20에서 5,560 / 5,520). hazard 0, port 충돌 0.
- scoreboard를 끄면 split 순서에서도 ET 판정 대기에서 hazard 71개가 생긴다(음성 대조, L 6 ET on). 그래서 scoreboard를 생략하지 않는다(`ip1_arch.md` 13절).
- 처리량 [계산, 100 MHz 가정, 효율 1 가정]: 평균 4.23 iteration에서 정보 약 678 Mbps(HP 입력 한계 711 Mbps).

## 3. 계층 트리 (계획)

`hierarchy.md` 1절의 트리를 그림으로 옮긴 것이다. L0 = 하위 모듈이 없는 leaf, L1 = L0 조합 또는 단일 기능 블록, L2 = kernel core, L3 = AXI가 붙은 IP top. 괄호는 방식이다. "복사"는 llm-pim-soc의 자작 코드를 이 프로젝트에 복사해 쓴다는 뜻이다(`hierarchy.md` 3.6절).

```mermaid
flowchart TD
    top["ldpc_dec_top (L3)<br/>RTL, call 순서기, 종료 판정"]

    top --> axil["axil_slave (L1, 복사)"]
    top --> csr["ldpc_dec_csr (L3)<br/>레지스터 맵, descriptor 검사"]
    top --> rde["axi_rd_eng (L1, 복사)"]
    top --> wre["axi_wr_eng (L1, 복사)"]
    top --> ld["llr_load (L1)"]
    top --> op["out_pack (L1)"]
    top --> core["ldpc_dec_core (L2)"]

    rde --> fifo1["sync_fifo (L0, 복사)"]
    wre --> fifo2["sync_fifo (L0, 복사)"]
    op --> cs1["cyc_shift (L0)<br/>N = Z, W = 1, 출력 회전기"]

    core --> ctrl["dec_ctrl (L1)"]
    core --> ram["ram_sdp x 5 (L0, 복사)<br/>u_llr, u_app, u_r, u_q, u_hd"]
    core --> cs2["cyc_shift (L0)<br/>읽기 shifter, N = P, W = W_A"]
    core --> cs3["cyc_shift (L0)<br/>쓰기 역회전, P < Z일 때만"]
    core --> cnu["cnu_array (L1)<br/>HLS 비교 후보"]
    core --> vnu["vnu_array (L1)<br/>HLS 비교 후보"]
    core --> et["et_unit (L1)"]

    ctrl --> rom["dec_rom (L0, 생성)"]
    cnu --> cl["cnu_lane (L0)"]
    vnu --> vl["vnu_lane (L0)"]
    et --> cs4["cyc_shift (L0) x 3<br/>N = Z, W = 1"]
    et --> pc["popcnt (L0) x 2"]
```

- 이 트리의 `ldpc_dec_csr`는 `hierarchy.md`에서 L3로 표기돼 있다(레지스터 맵과 검사를 가진 control 블록이라 L3로 둔 것으로 보이며 그 이유는 문서에 적혀 있지 않다. 확인 필요).
- 패키지: `rtl/pkg/ldpc_pkg.sv`(형식 parameter와 공통 상수), `rtl/gen/ldpc_code_pkg_<code>.sv`(code 표마다 생성: m128, s32, t8).
- 구현 순서(bottom-up): N4-0 기반 -> N4-1 `cyc_shift`, `popcnt` -> N4-2 `cnu_lane`, `vnu_lane` -> N4-3 `cnu_array`, `vnu_array` -> N4-4 `dec_rom`, `dec_ctrl` -> N4-5 `et_unit` -> N4-6 `ldpc_dec_core`(여기가 IP1 G4) -> N4-7 `llr_load`, `out_pack` -> N4-8 `ldpc_dec_csr`, `ldpc_dec_top` -> N4-9 전체 회귀(`hierarchy.md` 2절).

## 4. 갱신 계획

- 모듈이 G4를 통과할 때마다 해당 모듈의 그림을 RTL의 실제 포트, latency, 비트폭으로 다시 그리고 "계획" 표시를 지운다. 2절의 단 배치는 RTL에서 뽑은 trace로 대체한다(손으로 추정한 파형 금지).
- viewer(`docs/viewer/`)는 상위 계층이 추가되면 확장한다(`visual-docs.md`). 시기는 `plan.md`를 따른다.
