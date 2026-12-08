# IP1 `ldpc_dec_top` 구조 (구현 후): nand-ecc-subsystem

**이 문서의 그림은 `ldpc_dec_top`(L3)이 G4(2026-12-02 N4-8)를 통과한 RTL에서 옮긴 것이다.** L2 core 내부는 `ip1_core.md`, 계획 단계 그림은 `ip1_plan.md`다.

- 근거 RTL: `rtl/l3/ldpc_dec_top.sv`, `rtl/l3/ldpc_dec_csr.sv`, `rtl/l1/{llr_load,out_pack,axi_rd_eng,axi_wr_eng,axil_slave}.sv`. 스펙 대조: `docs/spec/ip1_arch.md` 8.1~8.6, `docs/spec/hierarchy.md`.
- 신호 이름은 RTL 그대로다. 비트폭은 RTL 포트 선언의 parameter 식이다. 값이 필요한 곳은 `ldpc_pkg`의 `W_CH = 6`, AXI 데이터 폭 64, `AW = 32`, `IDW = 6`(기본)이다.
- 이 문서에 측정값은 없다. 검증 수치는 `docs/log.md`의 2026-12-02 N4-8 항목을 본다.
- 파형은 그리지 않았다. cycle 표기(s, v, e)는 CSR과 top 헤더 주석의 정의다.

## 1. Block diagram

`ldpc_dec_top`의 인스턴스(이름은 RTL 그대로)와 주요 연결이다. 실선은 data, 점선은 control이다.

```mermaid
flowchart LR
  PS["PS (AXI4-Lite master)<br/>s_axi_* , ADDR_W 12, 데이터 32"]
  DDRR["AXI4 read port m_axi_ar* / r*<br/>데이터 64, AW 32, IDW 6"]
  DDRW["AXI4 write port m_axi_aw* / w* / b*<br/>데이터 64, AW 32, IDW 6"]
  IRQ["irq_o"]

  subgraph TOP["ldpc_dec_top"]
    AXIL["u_axil : axil_slave<br/>wr_en/wr_addr/wr_data<br/>rd_en/rd_addr/rd_data"]
    CSR["u_csr : ldpc_dec_csr<br/>descriptor 검사, 결과, counter<br/>start_o, busy_o, done_sticky_o"]
    CC["call control (top 안의 logic)<br/>rcmd_q, ndone_q, nrdy_q<br/>call_end, RD/WR stall event"]
    RD["u_rd : axi_rd_eng<br/>cmd_addr_i / cmd_bytes_i"]
    LD["u_ld : llr_load<br/>in_data_i 64<br/>llr_wdata_o P*W_CH"]
    SATF["u_satf : sync_fifo<br/>W 1, DEPTH SATF_D (기본 4)"]
    CORE["u_core : ldpc_dec_core<br/>(ip1_core.md)"]
    OP["u_op : out_pack<br/>hd_rdata_i P, un_a_o, un_sh_i"]
    WR["u_wr : axi_wr_eng<br/>cmd_addr_i AW / cmd_bytes_i 32<br/>in_data_i 64"]
  end

  PS --> AXIL
  AXIL -- "wr_*, rd_*" --> CSR
  CSR -- "reg_rd (rd_data)" --> AXIL
  CSR -.-> |"start_o, busy_o, op_*"| CC
  CC -.-> |"rcmd_q"| RD
  CSR -- "op_in_addr_o, op_in_bytes_o 32" --> RD
  DDRR <--> RD
  RD -- "rd_data 64 (valid/ready)" --> LD
  LD -- "llr_we / llr_waddr / llr_wdata" --> CORE
  LD -- "ll_rdy -> llr_rdy_i" --> CORE
  CORE -.-> |"llr_rel_o -> rel_i"| LD
  LD -- "rdy_o 으로 push, sat_cw_o (1)" --> SATF
  SATF -- "st_sat (cw_done 으로 pop)" --> OP
  SATF -- "st_sat" --> CSR
  CSR -.-> |"run_i = busy, iter_max_i, et_mode_i"| CORE
  CORE -- "cw_done_o, st_iters / ok / nunsat / hchg / half" --> OP
  CORE -- "cw_done_o, st_*" --> CSR
  OP -- "hd_re_o / hd_raddr_o" --> CORE
  CORE -- "hd_rdata_o (P), un_sh_o" --> OP
  OP -.-> |"hd_free_o"| CORE
  CSR -- "op_out_addr_o, op_stat_addr_o, op_out_en/stat_en/out_info" --> OP
  OP -- "cmd_valid/addr/bytes, wd_valid/data" --> WR
  WR -.-> |"done_o -> wr_done_i"| OP
  WR <--> DDRW
  OP -.-> |"done_o (op_done)"| CC
  CC -.-> |"call_end_i"| CSR
  CSR --> IRQ
```

- `ldpc_dec_top`은 인스턴스, 배선, call control로만 이루어지고 알고리즘 로직은 없다(RTL 헤더). `sat FIFO`는 `sync_fifo`를 인스턴스한 것이다.
- core 쪽 포트 이름: `run_i`, `iter_max_i`, `et_mode_i`, `llr_we_i`, `llr_waddr_i`, `llr_wdata_i`, `llr_rdy_i`, `llr_rel_o`, `hd_re_i`, `hd_raddr_i`, `hd_rdata_o`, `hd_free_i`, `un_a_i`, `un_sh_o`, `cw_done_o`, `st_*_o`, `in_wait_o`, `hd_wait_o`.
- `in_wait_o`와 `hd_wait_o`는 CSR의 RD_STALL, WR_STALL event가 된다(그림에서는 `call control`의 stall event로 묶음). RD_RESP, WR_RESP, LLR_RANGE event는 각각 AXI 응답과 `llr_load`의 `range_ev_o`에서 CSR로 간다.
- `axi_rd_eng`와 `axi_wr_eng`의 `cfg_burst_i`, `cfg_outs_i`는 0(MAX_BURST 16, OUTS 4)으로 묶인다. 엔진 오류 출력(`err_cmd_o`)은 시뮬레이션 검사(`TOP_ENGCMD`)에만 쓰인다.

## 2. Data flow

한 call의 데이터 경로다. 형식은 `ip1_arch.md` 8.3, 비트폭은 RTL 포트다.

```mermaid
flowchart LR
  IN["DDR 입력<br/>codeword k = IN_ADDR + N_B * k<br/>byte j = 변수 j 의 LLR int8<br/>N_B = N bytes (m128 은 9,216 B)"]
  RD["axi_rd_eng<br/>read 명령 1 개 (N_B * NCW bytes)<br/>INCR, 64 bit beat"]
  LD["llr_load<br/>int8 -> W_CH(6) bit 포화<br/>열 조립"]
  BUF["core LLR buffer<br/>word = P*W_CH bit<br/>codeword k -> 반쪽 k mod 2"]
  CORE["ldpc_dec_core<br/>복호 (iteration, ET)"]
  HARD["core hard RAM 반쪽<br/>word = P bit"]
  OP["out_pack<br/>hard -> byte image (64 bit beat)<br/>+ 상태 record"]
  WR["axi_wr_eng<br/>codeword 마다 write 명령<br/>WSTRB"]
  OUTM["DDR 출력 hard image<br/>codeword k = OUT_ADDR + OS * k"]
  STM["DDR 상태 record<br/>STAT_ADDR + 8 k<br/>(word 0, word 1)"]

  IN --> RD -- "64" --> LD -- "P*W_CH" --> BUF --> CORE
  CORE --> HARD -- "P" --> OP --> WR
  WR --> OUTM
  WR --> STM
  LD -. "sat_cw_o (1 bit/codeword)" .-> SATF2["sat bit FIFO"] -. "st_sat" .-> OP
  CORE -. "st_iters, st_ok, st_nunsat, st_hchg" .-> OP
```

DDR 형식과 stride(`ip1_arch.md` 8.3, 8.6의 서술, `out_pack.sv`와 `ldpc_dec_csr.sv` 헤더와 일치).

| 버퍼 | 배치 | 비고 |
|---|---|---|
| 입력 | codeword k = `IN_ADDR + N_B k`, byte j = 변수 j의 LLR(int8) | 범위 밖(`|x| > 31`)은 `±31`로 포화하고 ERR.LLR_RANGE와 상태 bit 7을 세운다. `N / 8` beat/codeword, batch 전체를 read 명령 하나로 읽는다 |
| 출력 hard | codeword k = `OUT_ADDR + OS k`. codeword bit j = byte j/8의 bit j%8, little-endian 64 bit beat | `out_en`일 때만. `out_info`면 image는 K/8 byte(정보 열만). OB = N/8 또는 K/8 |
| 상태 | `STAT_ADDR + 8 k`, 1 beat. word 0 = [5:0] iters, [6] ok, [7] llr_sat, [26:16] nunsat. word 1 = [23:0] hchg | `stat_en`일 때만, write 명령 1개 |

- stride OS는 OB를 8의 배수로 올린 값이다(`out_pack.sv`: 명령 주소가 8 B 정렬이어야 함). m128과 s32는 OS = OB, 축소 code t8만 OB 12, OS 16이다(RTL 주석). CSR의 출력 버퍼 길이 검사도 `OS * NCW`로 한다(`ldpc_dec_csr.sv`의 `OS_F`, `OS_I`).
- 마지막 beat의 길이가 8의 배수가 아니면 `axi_wr_eng`가 WSTRB로 가린다(`axi_wr_eng.sv` 헤더).
- 입력, 출력, 상태 주소는 사용되는 것만 [2:0] = 0(8 B 정렬)이어야 한다(MISALIGN).
- sat bit는 `llr_load`의 `rdy_o`(codeword 적재 완료, load 순서)에서 FIFO에 들어가고 core의 `cw_done_o`(finish 순서, 같은 순서)에서 나와 `out_pack`의 `st_sat_i`와 CSR의 결과에 쓰인다(`ldpc_dec_top.sv` 헤더).
- 출력 hard 반쪽은 `out_pack`이 `hd_re_o`/`hd_raddr_o`로 읽고(P = Z일 때 `un_sh_i` 만큼 회전을 되돌려 natural order로) 다 읽으면 `hd_free_o`로 해제한다(`out_pack.sv` 헤더).

## 3. Control flow

### 3.1 한 call의 순서

`ldpc_dec_csr.sv`와 `ldpc_dec_top.sv` 헤더의 서술에서 옮겼다. cycle 표기는 그 헤더의 정의다(s = CTRL 쓰기 cycle, v = s + C_CHK, e = 종료 cycle, `C_CHK` 기본 2). RTL에서 확인한 이름은 flag 이름(`chk_q`, `busy_q`, `done_q`, `rcmd_q`)이며, 하나의 이름 붙은 FSM state enum은 CSR에 없다(검사 단계는 `chk_q`와 `ccnt_q` counter).

```mermaid
sequenceDiagram
  participant PS
  participant CSR as u_csr (ldpc_dec_csr)
  participant TOP as call control (top)
  participant RD as u_rd + u_ld
  participant CORE as u_core
  participant OP as u_op + u_wr

  PS->>CSR: descriptor 쓰기, CTRL (start = 1, op = 1)
  Note over CSR: s: idle 이면 수락(acc), descriptor latch,<br/>done_sticky / CYCLES / stall / 결과 clear
  Note over CSR: s + 1: 상수 곱과 33 bit 끝 주소 계산 (stage)
  Note over CSR: v = s + C_CHK: 판정
  alt BAD_DESC 또는 MISALIGN (독립으로 둘 다 가능)
    CSR-->>PS: ERR set, busy = 0 (v + 1부터), done 없음, CYCLES = C_CHK
  else 정상
    CSR->>TOP: start_o (v), busy = 1 (v + 1부터)
    TOP->>OP: start_i (주소 pointer 적재)
    TOP->>RD: rcmd_q: read 명령 (v + 1부터 accept 까지)
    loop codeword k = 0 .. NCW - 1
      RD->>CORE: LLR 적재 (rdy_o), sat bit push
      CORE->>CORE: 복호 (run_i = busy)
      CORE->>CSR: cw_done_o + st_* (결과 register 갱신, sat bit pop)
      CORE->>OP: cw_done_o + st_* (record)
      OP->>OP: hard image + 상태 write 명령과 data, 마지막 B 응답
      OP->>TOP: done_o (op_done)
    end
    Note over TOP: NCW 번째 op_done 의 cycle = e (call_end_i)
    TOP->>CSR: call_end_i
    Note over CSR: done_sticky, OPS 는 e + 1부터, CYCLES = e - s
    CSR-->>PS: irq_o = done_sticky
  end
```

- 오류 경로 요약(`ldpc_dec_csr.sv` 헤더): busy 중 `start = 1`은 `START_BUSY`로 무시(op가 1이 아니면 `BAD_OP`도). idle에서 `start = 1`이고 op가 1이 아니면 `BAD_OP`만 세우고 아무것도 바꾸지 않는다. `BAD_DESC` 조건: NCW 0 또는 > 65535, ITER_MAX 0 또는 > 63, et = 3, 쓰이는 버퍼의 끝 주소가 2^32 초과. AXI 응답 오류(`RD_RESP`, `WR_RESP`)는 ERR만 세우고 call은 끝까지 간다.
- 종료 e: 켜진 출력이면 그 codeword 마지막 명령의 B handshake cycle, `out_en = stat_en = 0`이면 `out_pack`이 반쪽을 해제하는 cycle(`ldpc_dec_top.sv` 헤더, `ip1_arch.md` 8.6).
- `irq_o = done_sticky`(level).

### 3.2 PS 호출 순서

`ip1_arch.md` 8.5의 서술이다(RTL이 아니라 스펙 서술 기준. PS 쪽 코드는 G5에서 만든다).

```mermaid
flowchart TD
  A["1. 입력 LLR (N_B * NCW byte) 을 DDR 에 쓰고<br/>Xil_DCacheFlushRange"] --> B["2. IN_ADDR, OUT_ADDR, STAT_ADDR,<br/>NCW, ITER_MAX, FLAGS 중 바뀐 것 쓰기"]
  B --> C["3. CTRL = 0x11 (start = 1, op = 1)"]
  C --> D{"4. STATUS polling<br/>busy = 0 ?"}
  D -- "아니오" --> D
  D -- "예" --> E{"done_sticky = 1 ?"}
  E -- "예 (정상)" --> F["5. ERR, CYCLES, CYCLES_HI, RD_STALL,<br/>WR_STALL, 결과 register 읽기"]
  E -- "아니오" --> G["ERR 읽고 원인 확인 (descriptor 오류 등)"]
  F --> H["6. Xil_DCacheInvalidateRange (출력, 상태)"]
```

- 이 순서는 스펙 서술이며 PS 소프트웨어는 아직 없다(G5 이전).
- `CTRL = 0x11`은 bit0 start와 [7:4] op = 1(`ldpc_dec_csr.sv`의 CTRL 정의)과 일치한다.

## 4. 이 문서가 다루지 않는 것

- 레지스터 전체 표는 `ip1_arch.md` 8.1과 `ldpc_dec_csr.sv` 헤더가 원본이다. 중복해서 옮기지 않았다.
- `llr_load`와 `out_pack` 내부 FSM, `axi_rd_eng`/`axi_wr_eng` 내부 구조는 RTL에서 state 이름을 확인하지 않아 그리지 않았다(포트 수준과 헤더 서술까지만).
- 파형, cycle별 trace, 처리율 수치.
