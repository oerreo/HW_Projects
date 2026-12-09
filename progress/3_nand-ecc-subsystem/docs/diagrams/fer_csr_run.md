# `fer_csr` run 제어 (start / stop / busy / done_sticky, busy 중 쓰기 규칙)

출처: `rtl/l3/fer_csr.sv`(2026-12-09, N4-14 G4 통과 시점), `docs/spec/fer_arch.md` 10.2. 신호 이름은 RTL 그대로다.
`busy_i`는 `fer_loop`의 `busy_o`(start 쓰기 cycle s의 다음 cycle s + 1부터 마지막 busy cycle e까지), `done_i`는 `fer_loop`의 `done_o`(cycle e + 1, 1 cycle)이다.
이 파일의 Mermaid 코드는 이 환경에서 렌더링해 확인하지 못했다(렌더러 없음). GitHub/Notion에서 열어 확인할 것.

## 1. run 상태 (CTRL 쓰기와 `fer_loop`)

```mermaid
stateDiagram-v2
    [*] --> IDLE
    IDLE --> BUSY: CTRL.start and cfg_ok, start_o in the write cycle s
    IDLE --> IDLE: CTRL.start and not cfg_ok, ERR.BAD_CFG
    IDLE --> IDLE: CTRL.stop, ignored with no error
    BUSY --> BUSY: CTRL.start, ERR.START_BUSY, ignored
    BUSY --> BUSY: CTRL.stop, stop_o one cycle, no new frame, started frames finish
    BUSY --> DONE_CYCLE: last frame result, end cycle e
    DONE_CYCLE --> IDLE: next cycle, done_i = 1 sets done_sticky
    note right of BUSY
        busy_i = 1 from s + 1 to e
        configuration, LUT and TAB writes are ignored
    end note
    note right of DONE_CYCLE
        busy_i = 0 and done_i = 1 in cycle e + 1
        STATUS.busy = busy_i or done_i = 1
    end note
```

- `cfg_ok` = ITER_MAX가 1..63이고 FLAGS의 et가 3이 아님(`cfg_ok = (itmax_r != 0) && (itmax_r <= 63) && (flags_r[1:0] != 3)`).
- 같은 CTRL 쓰기에 start와 stop이 같이 있으면 IDLE에서는 start만, BUSY에서는 stop과 START_BUSY(`stop_o = ctrl_wr && wr_data_i[1] && busy_i`).
- `RUNS`는 `done_i`마다 1 증가한다.

## 2. `done_sticky` (= `irq_o` 레벨)

```mermaid
stateDiagram-v2
    [*] --> CLEAR
    CLEAR --> SET: done_i
    SET --> CLEAR: any CTRL write while busy_i = 0 and done_i = 0
    SET --> CLEAR: accepted start in the done_i cycle
    SET --> SET: CTRL write while busy_i = 1
    note right of SET
        in the done_i cycle the set wins over a CTRL write
        only an accepted start of that cycle clears
    end note
```

- `STATUS` = `{err_any, done_sticky, busy_i || done_i}`이므로 STATUS.busy = 0이면 done_sticky = 1이다(PS polling이 끝과 done을 한 번에 본다). done cycle의 CTRL 쓰기는 start가 받아들여진 경우에만 done_sticky를 지운다(stop이나 0 쓰기는 지우지 못한다).
- PS의 irq 확인 응답(ack)은 CTRL = 0 쓰기(busy 아닐 때) 또는 다음 start다.

## 3. 쓰기 규칙: busy 중 무시와 ERR

```mermaid
flowchart TD
    W["AXI4-Lite write strobe"] --> A{"address"}
    A -->|"0x008 CTRL"| C{"busy_i"}
    C -->|"0, start = 1"| S1{"cfg_ok"}
    S1 -->|"yes"| S2["start_o, run starts"]
    S1 -->|"no"| S3["ERR.BAD_CFG, no start"]
    C -->|"1, start = 1"| S4["ERR.START_BUSY, ignored"]
    C -->|"1, stop = 1"| S5["stop_o"]
    C -->|"0, any value"| S6["done_sticky cleared"]
    A -->|"0x040..0x064 configuration"| D{"busy_i"}
    D -->|"0"| D1["register written"]
    D -->|"1"| D2["ignored, ERR.CFG_BUSY"]
    A -->|"0x100 + 4 i LUT"| L{"busy_i"}
    L -->|"0"| L1["int8 saturated to W_CH, ERR.LLR_RANGE if out of range"]
    L -->|"1"| L2["ignored, ERR.LUT_BUSY only"]
    A -->|"0x800 + 4 (64 s + j) TAB"| T{"busy_i"}
    T -->|"0, j != 63"| T1["tw_en_o, channel table written"]
    T -->|"1, j != 63"| T2["dropped, ERR.TAB_BUSY"]
    A -->|"0x010 ERR"| E["W1C, a set wins over a clear in the same cycle"]
    A -->|"other"| O["ignored, no error"]
```

- ERR bit: 0 START_BUSY, 1 BAD_CFG, 2 CFG_BUSY, 3 TAB_BUSY, 4 LUT_BUSY, 5 LLR_RANGE.
- busy 중 seed/f0/nfr/max_fe 쓰기도 막는다(`fer_loop`는 start에서 표본하므로 run에는 영향이 없지만 규칙을 하나로 두기 위함, `fer_arch.md` 10.2).
- 같은 cycle의 읽기는 쓰기 전 상태를 돌려준다. 정의되지 않은 주소는 0을 읽는다.
- 블록과 신호 배선: `architecture.drawio` 25쪽(`svg/architecture_p25.svg`).
