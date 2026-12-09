# 시스템 통합과 FPGA 검증 환경 스펙: nand-ecc-subsystem (N5-1)

- 작성: 2026-12-09, N5-1. 갱신: 2026-12-09, N5-2(1.1 AXI3 변환, 1.3 segment, 12절 4~5, 14절 빌드 스크립트). 이 문서가 보드 빌드 A/F의 block 구성, 주소 맵, clock/reset/irq, 드라이버 API와 호출 순서, cache 규칙, 시스템 프로그램, 측정 분해, UART 로그 형식, 보드 통과 기준, 검증 방법(호스트 테스트, RTL 시스템 TB)의 원본이다. Vivado/XSCT 스크립트(N5-2)는 이 문서를 따른다.
- 근거: `plan.md` "N5 sub job"(빌드 A/F 분할 결정), `scope.md` 4.2(HP master), 5(FER loop), 7(측정 4~5단계), `measure.md`(시간 정의, Amdahl 식, 조건 H1~S3), `ip1_arch.md` 8(IP1 CSR, DDR 형식, PS 순서 8.5), `ip2_arch.md` 2, 3, 6(입력 형식 0/1/2, LUT), `ip3_arch.md` 6(IP3 CSR, 6.5), `fer_arch.md` 3, 10(계수기, FER CSR, 10.2 규칙, 10.3 PS 순서), `ip5_arch.md` 2, 3.2(셀 샘플, SOF). 앞 프로젝트 llm-pim-soc `docs/spec/system.md`의 hal 계층과 DPI co-sim 구조를 따랐다(같은 연구 공간의 자체 자산).
- 표기: [측정] = Questa 시뮬레이션 또는 이 서버의 호스트 실행에서 잰 값, [계산] = 식이나 구조에서 센 값, [추정] = 가정이 들어간 값, [정의] = 이 문서가 정한 규칙. 보드 측정값과 합성 수치는 없다(보드 실행 전, Vivado는 사용자 환경). **UNVERIFIED**는 이 서버에서 확인할 수 없어 보드에서 처음 확인되는 항목이다(11절 목록).

## 0. 요약

| 항목 | 결정 |
|---|---|
| 빌드 A (workload A, DDR batch) | `ldpc_dec_top`(IP1 + IP2) + `ldpc_enc_top`(IP3). GP0 AXI4-Lite로 CSR, HP0 = decoder AXI master, HP1 = encoder AXI master, irq 2개 |
| 빌드 F (workload B, FER 깊이) | `fer_top` 하나. GP0 AXI4-Lite, irq 1개, DDR 경로 없음 |
| SW 계층 | 프로그램(`sys_a.c`, `sys_f.c`) → 드라이버(`drv.c`) → hal(`hal.h`: 레지스터, DMA 버퍼, flush/invalidate, irq 수준, 설정). hal 구현 셋: 보드 `hal_xil.c`, 호스트 `hal_host.c`(IP C 모델 + cache 모델), RTL TB `hal_dpi.c`(DPI) |
| 보드 bit-exact 기준 | 빌드 A: codeword별 hard image, 상태 레코드 2 word, 결과 레지스터가 ARM golden(같은 frame, model 라이브러리)과 일치. IP3 codeword image도 일치. 빌드 F: 짧은 run의 계수기 8개 전부가 ARM replay(`fer.c` 루프)와 일치, 긴 run은 계수와 Wilson 구간만 |
| RTL 검증 | **드라이버 C 코드 자체를 DPI로 실행**하는 시스템 TB(`tb/sys_a`, `tb/sys_f`). 대체안(SV sequence + C 레지스터 모델)은 쓰지 않았다(9.2: co-sim이 성사됨) |
| 오프로드 단계 | 런타임 mask(bit0 IP1, bit1 IP2, bit2 IP3): 0 ARM만 → 1 IP1 단독 → 3 +IP2 → 7 +IP3 (`scope.md` 7절 4단계). FER loop은 빌드 F |

## 1. 빌드 구성

### 1.1 빌드 A
```
                    M_AXI_GP0 (32 bit AXI4-Lite 쪽)                          IRQ_F2P[0] <- ldpc_dec_top.irq_o
 PS7 ---------------> AXI interconnect (1 -> 2) --+--> ldpc_dec_top.s_axi    IRQ_F2P[1] <- ldpc_enc_top.irq_o
  |                                               +--> ldpc_enc_top.s_axi
  |  S_AXI_HP0 (64 bit) <-- (AXI4 -> AXI3) <-- ldpc_dec_top.m_axi  (read: LLR / 구간 index image, write: hard image, 상태)
  |  S_AXI_HP1 (64 bit) <-- (AXI4 -> AXI3) <-- ldpc_enc_top.m_axi  (read: 정보 image, write: codeword image)
  FCLK_CLK0 100 MHz -> clk (모든 PL), proc_sys_reset.peripheral_aresetn -> rst_n
```
- RTL top parameter(보드): `ldpc_dec_top` `FCLK_MHZ` 100, `P` = Z(128), `ADDR_W` 12, `IDW` 6(HP ID 폭), 나머지 기본값. `ldpc_enc_top` `FCLK_MHZ` 100, `ADDR_W` 12, `IDW` 6, `RG` 기본값(m128에서 2). code package는 m128(`rtl/gen/ldpc_code_pkg_m128.sv`).
- HP 포트를 IP마다 따로 둔 이유: 두 IP가 다른 시간에 쓰이지만(mask 7에서도 encoder call이 끝난 뒤 decoder call) 중재 logic을 두지 않기 위해서다. HP0/HP1은 Zynq-7000에서 DDR 쪽 포트를 공유하는지 [미확인](llm-pim-soc `system.md` 1.3과 같은 미확인)이나, 순차 사용이라 측정에 영향이 없다 [추정].
- AXI3 변환: 두 master는 AXI4 신호를 내지만 LEN ≤ 15(engine `MAX_BURST` 16), INCR만, 4 KiB 경계를 넘지 않음, ID는 항상 0(IDW 6)이다(`axi_rd_eng`/`axi_wr_eng`, 시스템 TB의 memory model이 `MAX_LEN` 15와 4 KiB 검사로 확인). HP 포트(AXI3) 앞에는 master마다 1 → 1 interconnect(`ic_hp0`, `ic_hp1`, 기본 SmartConnect, 선택 AXI Interconnect)를 두어 AXI4 → AXI3 변환(LEN/LOCK 폭, WID)을 맡긴다 [정의, N5-2: `fpga/sys/create_project.tcl`, llm-pim-soc와 같은 방식]. LEN ≤ 15라 변환기가 burst를 쪼갤 일이 없다. 변환기의 실제 동작은 **UNVERIFIED**(12절 5).
- 자원 [추정, 각 IP 문서]: IP1 22.3k~27.8k LUT, BRAM36 64(`ip1_arch.md` 9.1), IP2 약 1.9k LUT(`ip2_arch.md` 8), IP3 약 4.0k~4.2k LUT(`ip3_arch.md` 5.2, top 추가분 미확인). 합 약 28k~34k LUT(XC7Z020 53,200의 53~64 %). 합성 수치 없음.

### 1.2 빌드 F
```
 PS7 --M_AXI_GP0--> (AXI interconnect 1 -> 1) --> fer_top.s_axi        IRQ_F2P[0] <- fer_top.irq_o
  FCLK_CLK0 100 MHz -> clk, proc_sys_reset.peripheral_aresetn -> rst_n      (HP 포트 없음)
```
- RTL top parameter(보드): `fer_top` `FCLK_MHZ` 100, `ADDR_W` 12, `G` 10, `DW` 16, `SFD` 4, `P` = Z(128). code m128.
- 자원 [추정, `fer_arch.md` 8]: 33k~45k LUT(62~85 %). 넘치면 `fer_arch.md` 8의 대안(IP5 G 5, IP1 P 64)을 쓴다. 세 top을 한 bitstream에 넣지 않는 이유가 이것이다(`plan.md` 결정).

### 1.3 주소 맵 [정의] (`fpga/sys/sw/ipregs.h`)
| GP0 주소 | 크기 | 빌드 A | 빌드 F | ID(0x00) |
|---|---|---|---|---|
| 0x43C0_0000 | 64 KiB | `ldpc_dec_top` | `fer_top` | 0x4C440002 / 0x46450001 |
| 0x43C1_0000 | 64 KiB | `ldpc_enc_top` | 없음 | 0x4C450001 |
- IP의 레지스터 창은 4 KiB(`ADDR_W` 12)이고 segment 안의 위 주소는 alias다(top이 [11:0]만 본다). segment는 64 KiB로 고정한다 [정의, N5-2]: shell의 `s_axi` 주소는 16비트(`S_ADDR_W`)이고 top에는 하위 12비트만 연결한다. `create_project.tcl`이 offset과 range를 설정한 뒤 다시 읽어 확인한다.
- 빌드 F의 0x43C0_0000에 `fer_top`을 둔 것은 두 빌드의 프로그램이 다르고(`sys_a.elf`, `sys_f.elf`) 프로그램이 ID로 IP를 확인하기 때문이다(잘못된 bitstream이면 `HW ... status=mismatch`로 멈춤).
- DDR: IP가 접근하는 버퍼는 모두 hal의 DMA 영역(보드: `.bss`의 정적 배열 2 MiB, 64 B 정렬, `hal_xil.c` `DMA_BYTES`)에서 받는다. standalone BSP의 MMU table은 DDR을 평면 매핑하므로 HP 주소 = 물리 주소 = 프로그램 포인터 값이다 **UNVERIFIED**. model 라이브러리의 메모리는 N3와 같은 정적 arena 8 MiB(`PLAT_ARENA`, `main_a.c`/`main_f.c`).

### 1.4 clock, reset, interrupt [정의]
- 클럭 하나(FCLK_CLK0 100 MHz), CDC 없음. 프로그램은 PL 클럭을 각 IP의 CONFIG[7:0](FCLK_MHZ parameter)에서 읽어 CYCLES를 시간으로 바꾼다. 실제 FCLK가 100 MHz인지는 보드 로그(`PLAT`의 CPU 클럭과 run 시간 대 CYCLES의 비)로 확인한다 **UNVERIFIED**.
- reset: `rst_n` = `peripheral_aresetn`(PS의 FCLK_RESET0_N에서). soft reset은 IP에 없다(`ip1_arch.md` 8.2, O15). 걸린 call은 PL reset(보드에서는 다시 programming)으로 푼다.
- interrupt: 세 top의 `irq_o` = done_sticky(레벨). IRQ_F2P[0] = GIC ID 61, [1] = 62(Zynq-7000 TRM의 PL-PS interrupt 번호) **UNVERIFIED**. 프로그램은 handler를 두지 않고 **레벨을 기다리는 방식**을 쓴다: `hal_irq_setup`이 GIC distributor의 trigger type(ICDICFR)을 level-high로 두고, `hal_irq_level`이 pending bit(ICDISPR)를 읽는다. level-sensitive interrupt의 pending bit는 interrupt가 active가 아니면 선의 수준을 따른다(GIC v1 구조)는 전제다 **UNVERIFIED**. 대기 모드에서 irq가 보이지 않으면 대기는 시간 한도까지 간 뒤 STATUS를 읽고, 프로그램이 `irq_seen` 검사로 MIS를 낸다(그 보드 run은 FAIL로 나와 원인이 드러난다).
- irq 해제: IP1/IP3은 다음 start(done_sticky clear), fer_top은 CTRL = 0 쓰기(`fer_arch.md` 10.2)로 내려간다.

## 2. SW 구조 (`fpga/sys/`)

```
sys_a.c / sys_f.c   빌드 A/F 프로그램: 설정, 조건 loop, frame 생성(ARM), IP call, golden 비교, 시간 분해, 로그
  drv.c (drv.h)     세 top의 드라이버: probe, descriptor(바뀐 레지스터만), start, 대기, 결과 읽기, ERR W1C,
                    LUT/TAB 적재, LO -> HI 쌍 읽기
  sys_com.c         설정(sc_l, sc_list), 로그 보조, code hash, bit pack, golden decoder, PL tick 환산, 결과 계수
  sysd.h            code 텍스트와 채널 조건: 보드 sysd_exp.c(N3의 exp_nb.h 표), 호스트/TB ../test/sysd_host.c
  hal.h             hal_xil.c (보드) | ../test/hal_host.c (호스트) | tb/sys_com/hal_dpi.c (RTL TB)
  fpga/sw/src       N3의 bplat.h/bplat_xil.c(시간, UART), out.c(로그 한 줄), exp.c/nbtab.c(표와 hash), 수정 없음
  model/src         plat rng code enc dec_fix chan sense llr (gapi는 호스트/TB의 sysd_host.c만), 수정 없음
main_a.c / main_f.c 보드 진입(arena 설정 후 sysa_main / sysf_main)
```
- 보드 ELF 두 개: 빌드 A = model 8개 + `bplat_xil.c out.c exp.c nbtab.c` + `hal_xil.c drv.c sys_com.c sysd_exp.c sys_a.c main_a.c`, 빌드 F는 `sys_a.c main_a.c` 대신 `sys_f.c main_f.c`. 컴파일 옵션은 N3와 같다(`-O2`, `-mfpu=neon -mfloat-abi=hard -ffp-contract=off`, `PLAT_ARENA`, `-lm`). XSCT 스크립트는 N5-2.
- 설정: `scfg.h`의 컴파일 기본값(`SA_*`, `SF_*`, XSCT `DEFS`로 바꿈). 호스트와 TB는 같은 이름의 환경변수 / plusarg가 우선한다(`hal_env`). 목록은 쉼표 구분.
- 데이터(`sysd.h`): 보드는 code m128과 조건 6개(H1 H2 H3 hard ±15, S1 S2 S3 +6 soft, LSB page, `measure.md` 1절 표, seed/point 포함)를 N3 생성 헤더에서 그대로 쓴다. 채널 표(T, read map, LUT)는 code와 무관하므로 t8/s32 시뮬레이션에서도 같은 6개를 쓴다. 호스트/TB는 `SYS_XCH`로 잡음이 큰 조건을 실행 중에 더 만들 수 있다(`g_ch_new`, `tb/fer_top`과 같은 설정; double/libm은 이 경로에만 있고 보드에는 없다). 조건마다 `nb_tab_hash`를 N3 기대값과 비교한다(`COND ... tab=ok`).

## 3. 레지스터 접근 규칙 (드라이버, [정의])
- descriptor 레지스터(0x40..0xBC)는 마지막으로 쓴 값을 shadow에 두고 **바뀐 것만 쓴다**(`ip_wr_desc`, `ip1_arch.md` 8.5 2단계 "중 바뀐 것"). 쓰지 않은 수는 `n_skip`. timeout 뒤에는 shadow를 버린다.
- start 직전 `hal_dsb()`(보드: `dsb`). flush의 완료와 descriptor 쓰기가 CTRL 쓰기보다 먼저 PL에 보이게 하는 순서다. Xilinx의 `Xil_Out32`가 device memory 쓰기라 순서가 지켜지는지, `Xil_DCacheFlushRange`가 끝에 자체 barrier를 두는지는 확인하지 않았다 **UNVERIFIED**(그래서 명시적 dsb).
- ERR은 call 뒤 읽고 읽은 bit를 W1C로 지운다(`ip_err_clear`). 0이 아니면 그 call의 MIS(`dec_err`, `enc_err`).
- 64 bit 값: IP1/IP3 `CYCLES`(LO 0x14, HI 0x2C)는 call 뒤에만 읽으므로 순서 무관. fer_top의 쌍(BE, ITERS, CYC)은 **LO를 먼저** 읽는다(LO 읽기가 HI를 shadow에 잡음, `fer_arch.md` 10.2).
- 대기(`ip_wait`): mode 0 = STATUS polling(busy = 0까지), mode 1 = irq 레벨 대기 후 STATUS. 한도는 PL cycle로 주고 `bp_tps`로 시간 환산한다: decoder `(ncw + 2)(300 it + N/4 + 400) · 4 + 20000`, encoder `(ncw + 2)(N/8 + 400) · 4 + 20000`, fer `(nfr + 4)(300 it + 1500) · 2 + 100000` cycle [정의: 최악 iteration과 AXI 지연을 넉넉히 잡은 상한, 측정 아님]. 넘으면 `ERROR what=*_timeout`, 그 run을 중단한다.

## 4. hal 계약 (`hal.h`)
| 함수 | 보드 (`hal_xil.c`) | 호스트 (`hal_host.c`) | RTL TB (`hal_dpi.c`) |
|---|---|---|---|
| `hal_rd/wr(addr)` | `Xil_In32/Out32` | 주소 segment로 C 모델(`ipm.c`) | exported task `sv_axil_rd/wr`: axil_bfm 트랜잭션 하나(시간 경과) |
| `hal_dma_alloc`, `hal_pa` | 정적 배열 2 MiB, PA = 포인터 | cache 모델(`hal_cache.c`): CPU view 4 MiB, PA 0x1000_0000~ | 같은 cache 모델. DDR image가 HP memory model의 저장소(`axi_mem_slave` `EXT_STORE` 1, `axm_rd64/wr64`) |
| `hal_flush/inval` | `Xil_DCacheFlushRange/InvalidateRange` | 32 B line 단위 CPU → DDR / DDR → CPU 복사 | 같음 |
| `hal_irq_level` | GIC ICDISPR bit | 모델의 done | exported `sv_irq`(top의 `irq_o`) |
| `hal_pause(n)` | 없음 | 없음 | exported `sv_wait(n)`(n cycle 진행) |
| `hal_env` | NULL | `getenv` | plusarg(`sv_plusarg`) |
| 시간(`bp_now`) | global timer(CPU/2) | `CLOCK_MONOTONIC` ns | 시뮬레이션 cycle(`sv_cycles`, `bp_tps` 1e8: tick = PL cycle) |

- cache 모델(`fpga/sys/test/hal_cache.c`): DMA 영역을 CPU view와 DDR image 두 벌로 두고, DDR은 0xA5, CPU는 0으로 시작한다. flush/invalidate가 빠지면 IP나 프로그램이 다른 값을 읽어 비교에서 드러난다(9.1 N1, N2, 9.2 `t8_noflush`, `t8_noinval`). 모든 line이 늘 cache에 있다고 보는 보수적 모델이다. 결함 주입(`SYS_FAULT`): `noflush`, `noinval`, `flipdec`(첫 decoder call의 hard image 1 bit 반전), `ferseed`(fer_top에 쓰는 SEED_LO bit 0 반전, 빌드 F 전용).

## 5. 드라이버 API와 호출 순서

### 5.1 API (`drv.h`)
| 함수 | 내용 |
|---|---|
| `ip_open(d, name, base, irq, want_id)` | ID, CONFIG, CODE_ID, CODE_HASH 읽기. ID가 다르면 -1 |
| `ip_wait(d, mode, limit_cyc, w)` | 3절. `w`: status, polls, timeout, irq_seen |
| `dec_lut_load(d, v, n)` | LUT[0..n−1] = v, 나머지 0. 64개 read-back(부호 확장) 비교, 다른 수 반환 |
| `dec_go(d, desc)` / `dec_result(d, r)` | IN/OUT/STAT_ADDR, NCW, ITER_MAX, FLAGS, HCHG_TH(바뀐 것만), dsb, CTRL = 0x11 / STATUS, ERR(W1C), CYCLES(+HI), RD/WR_STALL, OPS, 결과 레지스터 0x60..0x7C |
| `enc_go(d, in, out, ncw)` / `enc_result(d, r)` | IN/OUT_ADDR, NCW, dsb, CTRL = 0x11 / STATUS, ERR, CYCLES, RD/WR_STALL, OPS, NCW_DONE |
| `fer_load(d, npt, ob, T, sof, full)` | TAB[s][j](s 0..7, j < npt: 8·npt번), CH_CFG, SOF, LUT[q] = full[q](q ≤ npt, 나머지 0), LUT read-back |
| `fer_config(d, c)` / `fer_start` / `fer_stop` / `fer_ack` | SEED/F0 쌍, NFR, MAX_FE, ITER_MAX, FLAGS(바뀐 것만) / CTRL = 1 / CTRL = 2 / CTRL = 0 |
| `fer_read(d, c)`, `fer_progress(d, &frames, &fe)` | STATUS, ERR, RUNS, 계수기(쌍은 LO → HI) / 진행 중 FRAMES, FE |

### 5.2 빌드 A의 call 순서 (`ip1_arch.md` 8.5, `ip3_arch.md` 6.5를 그대로)
1. (mask bit1, run 시작) `dec_lut_load`: fmt 1은 `lut[r]`(r < nreg ≤ 16), fmt 2는 `full[q]`(q ≤ npt). ERR(LLR_RANGE 등) 0 확인.
2. (bit2) 정보 image 쓰기 → `hal_flush(정보, IS·ncw)` → `enc_go` → `ip_wait` → `enc_result` → `hal_inval(codeword, OS·ncw)` → unpack.
3. 채널(ARM) → decoder 입력 image 쓰기 → `hal_flush(입력, N_B(fmt)·ncw)` → `dec_go`(FLAGS = et | out_en | stat_en | out_info? | fmt) → `ip_wait` → `dec_result` → `hal_inval(hard, OS·ncw)`, `hal_inval(상태, 8·ncw)`.
4. 비교(시간 밖).

### 5.3 빌드 F의 run 순서 (`fer_arch.md` 10.3)
1. (조건마다 한 번) `fer_load` + ERR 0 확인(ERR.LLR_RANGE 포함).
2. `fer_config` → ERR 0 확인 → `fer_start` → ERR.BAD_CFG면 시작 안 한 것.
3. (stop 시험) `fer_progress` n번 → `fer_stop` → STATUS가 busy 0이고 done 0이면 "늦은 stop"(아래).
4. `ip_wait` → `fer_read` → `fer_ack`(irq 내려감 확인 `irq_after_ack`).
- **늦은 stop** [정의, 이번에 정함]: run이 이미 끝난 뒤 도착한 CTRL = 2는 idle의 CTRL 쓰기라 done_sticky와 irq를 지운다(`fer_arch.md` 10.2, done cycle에 도착한 것만 예외). 그래서 stop 직후 STATUS = 0(busy 0, done 0)이면 run은 stop 전에 끝난 것이다: 프로그램은 기다리지 않고, 그 run에는 "stop이 없었던 run"의 종료 규칙(frames = NFR 또는 fe ≥ MAX_FE)과 STATUS = 0을 기대한다(`FRUN ... late_stop=1`). 호스트 모델에서 처음 드러났다(9.1).

## 6. cache 규칙 [정의]
1. ARM이 쓴 IP 입력(정보 image, decoder 입력 image)은 call 직전에 그 범위를 `hal_flush`(clean + invalidate).
2. IP 출력(codeword image, hard image, 상태 레코드)은 call이 끝나고(STATUS busy 0) ARM이 읽기 전에 그 범위를 `hal_inval`.
3. DMA 버퍼는 64 B 정렬, 크기를 64 B 배수로 올려 잡는다(`hal_dma_alloc`): 버퍼끼리, 또는 버퍼와 다른 데이터가 cache line을 공유하지 않으므로 부분 line invalidate의 동작(BSP는 끝 line을 flush로 처리한다고 알려져 있음 [미확인])이 결과에 영향이 없다.
4. ARM은 IP 출력 버퍼에 쓰지 않는다(출력 버퍼의 line은 늘 clean). 그래서 2의 invalidate가 ARM 데이터를 버리는 일이 없다.
5. 빌드 F는 DDR 경로가 없어 cache 규칙이 없다.

## 7. 시스템 프로그램

### 7.1 frame [정의] (`model/tools/fer.c`와 같은 frame)
frame f: `rng_seed(seed ^ (point << 48), f)` → K/32 word의 메시지(bit j = word j/32의 bit j%32) → encoder → codeword bit마다 셀 샘플(`chan_sample`, 같은 생성기 계속) → 입력. 정보 image(IP3 입력)는 메시지 word를 little-endian으로 늘어놓은 것과 같다(bit j = byte j/8 bit j%8).

### 7.2 빌드 A (`sys_a.c`)
- run = (조건, mask, fmt). mask bit1이 있으면 `SA_FMTS`의 형식마다(fmt 1은 nreg ≤ 16일 때만, 아니면 `SKIP`), 없으면 fmt 0. bit1만 있고 bit0이 없는 mask는 설정 오류.
- call: frame `ncw`개(목록 `SA_NCW`를 call마다 돌아가며, 최대 64). ITER_MAX(`SA_ITERS`), ET(`SA_ET`), 대기 방식(`SA_WAIT` 2 = poll/irq 교대)도 call마다 돌아간다.
- 각 call의 단계와 시간 범주(`TSPLIT`):

| 단계 | ARM이 할 때 | IP가 할 때 | 범주 |
|---|---|---|---|
| 메시지 | `rng_next` K/32번 | 같음(정보 image에 바로 씀) | `msg` |
| encoder | `enc_qc` | IP3 call | `enc` / `call_enc`(+ `flush`, `inval`), unpack `cvt` |
| 채널 | `chan_sample` | (빌드 F) | `chan` |
| LLR | `llr_map`(fmt 0 image 또는 ARM decode 입력) | fmt 1: `map[q]` 4 bit pack, fmt 2: q 6 bit pack (IP2가 LUT) | `llr` / `pack` |
| decoder | `dfix_decode` + `code_syndrome` | IP1 call | `dec`, `synd` / `call_dec`(+ `flush`, `inval`) |
| 비교 | golden(시간 밖) | | `chk` |
- golden(시간 밖, frame마다 한 번 계산해 저장): 같은 frame을 처음부터 다시 만든다(`enc_qc`, `chan_sample`, `llr_map`, `dfix_decode` IP1 형식 (6,7,8) NMS 12/16 EXACT, 그 call의 ITER_MAX와 ET). golden decoder 설정은 IP가 보고하는 CONFIG가 아니라 고정값이고, CONFIG는 그 값과 같은지 따로 검사한다(`HW ... bad`).
- 비교 항목(codeword마다): IP3 codeword image(OB byte), IP1 hard image(out_info면 K/8 byte), 상태 word 0(iters, ok, llr_sat 0, nunsat), word 1(hchg). call마다: STATUS = 0x2, ERR = 0, NCW_DONE = ncw, OPS = 이전 + 1, SUM_ITERS, NFAIL, MAX_ITERS, NSUSP(HCHG_TH 기준), SUM_HCHG, LAST_ST0/1이 golden에서 계산한 값과 같음, CYCLES > 0, RD/WR_STALL ≤ CYCLES, irq 대기에서 irq_seen. mask 0(또는 4)의 ARM decode 결과도 golden과 비교한다(결정성 확인).

### 7.3 빌드 F (`sys_f.c`)
- 조건마다 표 적재(`FTAB`) 뒤 짧은 run `SF_RUNS`개(NFR, MAX_FE, ITER_MAX, ET, zero_cw, stop, 대기 방식이 run마다 목록에서), 그리고 선택적으로 긴 run 하나(`SF_LONG_NFR`, `SF_LONG_MAXFE`).
- seed = (조건 seed 또는 `SF_SEED`) ^ (point << 48), 첫 stream F0 = `SF_F0` + r · 2^32(run마다 다른 frame).
- 짧은 run의 확인: 하드웨어 계수기(frames, fe, fe_info, undet, ok, be, iters, itmax_ok)가 ARM replay(frame 루프, `fer.c`의 계수와 정지 규칙: frame을 센 뒤 `max_fe ≠ 0 && fe ≥ max_fe` 또는 frames ≥ NFR이면 멈춤)와 같음. stop으로 끝난 run은 하드웨어가 센 frames만큼 replay한다(센 frame은 0..FRAMES−1의 앞쪽이므로). 그 밖에 STATUS(= 0x2, 늦은 stop은 0), ERR = 0, RUNS = 이전 + 1, RANGE = 0, frames ≤ NFR, stop이 없으면 종료 규칙, CYC > 0.
- replay 한도 `SF_REPLAY_MAX`(기본 100,000 frame). 넘는 run은 `FCHK ... result=not_replayed`.
- 긴 run(보드 FER 깊이): 계수, FER과 95 % Wilson 구간(`FSTAT fer lo95 hi95`), 평균 iteration, frames/s = frames · FCLK / CYC, cycle/frame.

## 8. 측정 분해 [정의] (`measure.md` 6절, `ip1_arch.md` 8.5)
| 기호 (`SPLIT` 키) | 정의 | `measure.md` |
|---|---|---|
| `pl` | Σ CYCLES / FCLK(IP3 + IP1, `pl_enc`, `pl_dec`) | `T_IP1`(+ IP3): 순수 연산 시간 |
| `mv` | `flush` + `inval`(ARM의 cache 유지 시간) | `T_move`의 ARM 쪽. HP 전송 시간은 `pl` 안에 있다(IP의 CYCLES가 DDR 읽기와 쓰기를 포함). 입력 한계 대기는 `IPSTAT rds_dec`(RD_STALL cycle)로 따로 본다 |
| `call` | (`call_enc` + `call_dec`) − `pl`: descriptor 쓰기, CTRL, 대기 granularity, 결과 읽기 | `T_call` |
| `arm` | `msg + enc + cvt + chan + llr + pack + dec + synd` | 오프로드하지 않은 kernel과 형식 변환 |
| `lut` | IP2 표 적재(run마다 한 번) | (설정 비용, `T_call`과 따로) |
| `total` | run 시간 − `chk` | workload A의 end-to-end |
- `call`은 polling 간격만큼의 측정 해상도를 갖고, 시뮬레이션에서는 AXI-Lite 트랜잭션 시간(BFM)이다. 보드 GP0 지연은 미측정이다.
- 오프로드 단계별 비교(`scope.md` 7절 5단계): 같은 조건의 mask 0, 1, 3, 7 run의 `RUN us_frame`과 `SPLIT`을 나란히 놓는다. mask 0의 `dec`가 ARM decoder 시간, mask 1의 `pl_dec + mv + call`이 그 대체다. Amdahl 추정(`measure.md` 6절 식)은 N3 ARM 비중과 이 `pl`로 계산하고, end-to-end 실측(`total`)과 분리해 쓴다.
- 시뮬레이션의 시간: ARM 쪽 일은 시뮬레이션 시간 0이라 `arm`, `mv`는 0이고 `call`은 AXI-Lite 시간, `pl`은 RTL CYCLES다. 호스트 테스트의 시간은 PC 시간이고 CYCLES는 C 모델의 닫힌 식 [추정]이라 의미가 없다(흐름 확인용).

## 9. 검증

### 9.1 호스트 테스트 (`fpga/sys/test/`, `make test`)
- 구성: 프로그램과 드라이버 소스 그대로 + `hal_host.c`(주소로 `ipm.c` 모델에 보냄) + `hal_cache.c` + `sysd_host.c`. `ipm.c`는 레지스터 맵, descriptor 검사, 입력 형식 0/1/2 해석, LUT 포화, 상태 word, 결과 레지스터, fer 계수기와 정지 규칙, 늦은 stop, LO/HI shadow를 IP 문서에서 옮긴 C 모델이다(데이터 경로는 model 라이브러리, 셀 샘플은 TAB/SOF/LUT 레지스터 값으로 `ip5_arch.md` 2절을 다시 씀). fer는 레지스터 접근마다 frame 3개씩 진행한다(stop이 중간에 도착하게).
- 항목(16개, `SYSHOST RESULT`): A1~A4 빌드 A(t8, s32, m128, out_info), A5 `-m32` 로그 동일, F1~F2 빌드 F(t8 noisy, s32, m128), F3 `-m32`, N1~N7 결함 주입(flush 누락, invalidate 누락, hard bit 반전 정확히 1 mismatch, 다른 code의 하드웨어, IP2 단독 mask, fer BE + 1 → run마다 1 mismatch, fer에 쓰는 seed bit 반전 → 모든 replay MISMATCH), X 보드 파일 문법 검사(stub BSP 헤더, `-fsyntax-only -Werror`, `PLAT_ARENA`).
- 결과 [측정, 호스트, 2026-12-09]: `SYSHOST items=16 fail=0`, `SYSHOST RESULT: PASS`. A1: codeword 816개(decoder 실패 198, irq 대기 112, fmt 1 skip 2), F1: replay run 30개, frame 1,066, 오류 frame 155, undetected 6, MAX_FE 종료 3, stop 5, 긴 run 5.
- 한계: C 모델은 RTL이 아니다. 통과는 SW의 흐름, 형식, 레지스터 순서, cache 규칙이 문서와 맞는다는 것만 보인다.

### 9.2 RTL 시스템 TB (`tb/sys_a`, `tb/sys_f`, `sim/tests/sys_*.cfg`)
- **가부: 성사.** llm-pim-soc S5-3과 같은 구조로, `import "DPI-C" context task tb_c_main`이 보드 프로그램(`sys_a.c`/`sys_f.c`, 드라이버 `drv.c`, 수정 없는 같은 소스)을 돌리고, hal의 레지스터 접근은 exported task `sv_axil_wr/rd`(axil_bfm 트랜잭션, 시뮬레이션 시간 소비), 대기는 `sv_wait`, irq는 `sv_irq`, 설정은 `sv_plusarg`, 로그 줄은 `sv_line`($display)이다. 빌드 A의 HP0/HP1 memory model(`axi_mem_slave` `EXT_STORE` 1)은 C의 cache 모델 DDR image를 저장소로 쓰므로 RTL의 beat가 프로그램이 flush한 데이터를 읽고, 프로그램은 invalidate한 뒤 RTL이 쓴 데이터를 읽는다. 첫 시도에서 동작했다(대체안 불필요).
- 주소 decode: TB가 GP0 segment로 BFM을 고른다(BD interconnect 자리). 빌드 A는 BFM 2개(decoder, encoder), 빌드 F는 1개.
- TB 쪽 검사(프로그램의 golden 비교와 별도): 프로그램 결과(rc, mismatches, errors가 기대값, 최소 codeword/frame 수와 call/run 수), 버스에서 본 start 수 = irq 상승 수(빌드 A, IP별) 또는 fer_loop `done_o` 수(빌드 F) = 프로그램이 보고한 call/run 수, 빌드 F의 run 뒤 FRAMES 읽기 값 = fer_loop가 그 run에서 센 frame 결과 수(`u_loop.fr_cnt_o`), memory model 프로토콜 tag와 끝의 idle 검사, DMA 영역 밖 beat 0.
- watchdog(`TB_TIMEOUT`, `+WDOG` 기본 60,000 cycle): 진행 = HP handshake와 beat, decoder `cw_done`, encoder codeword beat, fer_loop frame 결과와 내부 stream handshake, irq 변화, **STATUS가 아닌** AXI4-Lite 트랜잭션. 그래서 STATUS polling이나 irq 레벨 대기만 계속되는 구간(일을 하지 않는 IP를 기다림)도 걸린다. 자체 시험: `t8_wdog`(HP0 read 응답 중지), `sys_f_t8/t8_wdog`(chan_emu 출력 ready를 0으로 force)에서 watchdog이 실제로 걸려야 PASS(`+EXP_TIMEOUT`).
- run 목록과 결과: 9.3.

### 9.3 결과 [측정, Questa 2024.2, 2026-12-09]
(N5-1 보고에 적은 값. 회귀 결과 줄은 `sim/regression_all.log`.)

| test | run | 내용 |
|---|---|---|
| `sys_a_t8` | 10 | q(잡음 2 + S3, mask 0/1/3/7, fmt 1/2, batch 1/3/4, PROF 1), mix(조건 10개, batch 1/2/3/7/16, ITER_MAX 20/1/63/8, ET 1/0/2, irq 대기, PROF 2), batch(batch 5/64, out_info, PROF 3), fast(stall 없음), P 4, 결함 주입 3(flipdec 정확히 1, noinval, noflush), watchdog 자체 시험, 프로그램 timeout 경로(`t8_hang`) |
| `sys_a_s32` | 3 | q, mix(PROF 2), P 16 + out_info + irq |
| `sys_a_m128` | 4 | q, **board**(scfg.h 기본값 그대로: 조건 6개 x mask 0/1/3/7 x fmt 1/2, 32 frame, batch 8), noisy(실패 frame), out_info |
| `sys_f_t8` | 7 | q(MAX_FE, stop, zero_cw, ET, 긴 run), mix(조건 6, ITER_MAX 1/63, ET 0/2), **board**(SF 기본값, NFR 200 x 6조건), G 5 + SFD 2, G 1 + DW 1, 결함 주입 ferseed, watchdog 자체 시험 |
| `sys_f_s32` | 2 | q, mix(긴 run 포함) |
| `sys_f_m128` | 3 | q, mix(잡음, MAX_FE, stop), board(NFR 60 x 6조건) |

- 새 test 6개, run 29개 전부 PASS. 전체 회귀 `REGRESSION: tier=all runs=652 fails=0 wall=1841.0s`(기존 623 + 새 29), `LINT: files=39 tops=35 warnings=0 errors=0`(RTL 변경 없음). 프로그램이 비교한 양 [측정]:
  - 빌드 A(정상 run 15개): codeword 비교 t8 4,010, s32 760, m128 1,296개(`m128_board` 1,152 = 보드 기본 설정 그대로, 조건 6 x run 6 x 32 frame, IP call 168), mismatch 0, errors 0. golden의 decoder 실패 frame: t8 382, s32 406, m128 50개(잡음 조건, `m128_noisy`는 run마다 6개 중 5개 실패). AXI memory model이 R 채널을 실제로 막은 cycle(stall 증거): 예 `t8_mix` HP0 17,203, `s32_mix` 94,527, `m128_board` 200,081.
  - 빌드 F(정상 run 10개): replay frame 3,363개(t8 2,737, s32 205, m128 421), 짧은 run 계수기 8개 전부 일치. 오류 frame 계 425, undetected 22(t8), stop으로 끝난 run 26, MAX_FE 종료 25. `t8_board`는 SF 기본값 그대로(6조건 x 200 frame).
  - 결함 주입: `t8_flip` mismatch 정확히 1(hard image 1 bit), `t8_noinval` 28, `t8_noflush` 23, `t8_seed` 12(계수기), 모두 프로그램이 FAIL로 보고하고 TB가 그것을 기대값으로 확인. `t8_hang`: 프로그램 자체 대기 한도가 `dec_timeout` 오류 1을 냄. `t8_wdog`(두 TB): TB watchdog이 STATUS polling만 남은 구간에서 실제로 걸림.
  - 늦은 stop(5.3)은 RTL run에서는 생기지 않았다(호스트 모델에서만). RTL에서는 stop이 항상 run 중에 도착했다.

## 10. UART 로그 형식 [정의]
한 줄에 record 하나, `KEY name=value ...`(N3 `out.c`와 같은 형식, 값에 공백 없음, 줄 끝 CR LF). 시간은 tick(`PLAT tps`).

| KEY | 빌드 | 내용 |
|---|---|---|
| `SYSA BEGIN fmt=1` / `SYSF BEGIN fmt=1` | A / F | 시작 |
| `BUILD`, `PLAT`, `HAL` | 둘 | 컴파일 정보, 플랫폼(타이머, CPU 클럭), hal 이름과 데이터 출처, DMA 크기 |
| `CODE` | 둘 | n, k, mb, nb, z, shift 표 hash, status |
| `SET` | 둘 | 설정 요약 |
| `HW` | 둘 | IP마다 base, ID, CONFIG, CODE_ID, CODE_HASH, 기대 hash, FCLK, status(ok / mismatch), bad bit(1 CODE_ID, 2 hash, 4 CONFIG 형식, 8 FCLK 0) |
| `COND` | 둘 | 조건 index, 이름, levels, npt, nreg, seed, point, 표 hash와 `tab=ok|corrupt|unchecked` |
| `CALL` | A | call마다(`SA_VERBOSE`): ip, fmt, 첫 frame, ncw, it, et, cycles, rd/wr_stall, sum_iters, nfail, 대기 방식, polls, irq, status, err |
| `RUN`, `TSPLIT`, `SPLIT`, `IPSTAT` | A | run 시간과 us/frame, 범주별 tick(8절), pl/mv/call 분해, IP cycle과 stall 합 |
| `CHECK` | A | run마다 비교한 codeword 수, golden의 decoder 실패와 frame 오류 수, 차이 수(`bad`) |
| `SKIP` | A | fmt 1을 쓸 수 없는 조건(nreg > 16) |
| `FTAB` | F | 표 적재: npt, ob, 쓰기 수, tick, LUT read-back 차이, ERR |
| `FRUN`, `FLONG`, `FSTAT` | F | run 설정과 계수기 전부, CYC, pl/run tick, 늦은 stop / FER, Wilson 구간, 평균 iteration, frames/s, cycle/frame |
| `FCHK` | F | replay frame 수와 `result=match|MISMATCH|not_replayed` |
| `MIS`, `MISCALL`, `ERROR` | 둘 | 비교 차이(what, got, want), 차이가 난 call, 설정/프로토콜 오류(처음 40개) |
| `MEM` | 둘(보드) | arena 사용량, DMA 크기 |
| `RESULT` ... `result=PASS|FAIL`, `SYSA END` / `SYSF END` | 둘 | codeword(또는 replay frame), call(또는 run), 비교 수, mismatches, errors |

## 11. 보드 통과 기준 (G6, [정의])
- 빌드 A: `HW` 두 줄 `status=ok`, 모든 `COND tab=ok`, `RESULT mismatches=0 errors=0 result=PASS`(기본 설정: 6조건 x mask 0/1/3/7 x fmt 1/2, 조건당 32 frame = codeword 1,152개 비교). irq 대기(`SA_WAIT=2` 빌드)도 같은 결과.
- 빌드 F: `HW status=ok`, 모든 짧은 run의 `FCHK result=match`, `RESULT ... result=PASS`. 긴 run(`SF_LONG_NFR` 빌드)은 계수와 구간을 결과로 쓴다(bit-exact 주장은 짧은 run까지).
- 수치(가속비, FER 깊이)는 위 기준을 통과한 로그에서만 쓴다.

## 12. 확인하지 못한 것 (UNVERIFIED)
1. ARM cross 컴파일과 보드 실행 전체. `hal_xil.c`, `bplat_xil.c`, 프로그램은 stub BSP 헤더로 호스트 문법 검사만 했다.
2. GIC: IRQ_F2P[k] = ID 61 + k, ICDICFR level-high 설정, 처리기 없이 ICDISPR pending bit가 선의 수준을 따른다는 전제(1.4).
3. `Xil_Out32` 순서와 `dsb`, `Xil_DCacheFlushRange/InvalidateRange`의 L2(PL310) 처리, 부분 line 처리(6절 3으로 영향을 없앰).
4. DMA 영역(`.bss` 정적 배열)의 HP 주소 = 포인터 값(평면 MMU 매핑). HP DDR segment가 프로그램 영역 0x0010_0000~0x4000_0000(Zybo standalone 링커 스크립트 `ps7_ddr_0`)을 덮는지는 `create_project.tcl`이 `assign_bd_address` 뒤 검사하고, 아니면 멈춘다(N5-2). 검사 자체는 Vivado에서 실행 전이다.
5. AXI4 master → HP(AXI3) 변환: master마다 1 → 1 interconnect(SmartConnect 기본)를 두는 방식으로 정했다(1.1, N5-2). 변환기가 ID 6비트, LEN, LOCK을 실제로 처리하는지, validate가 통과하는지는 Vivado 실행 전이다.
6. FCLK_CLK0 = 100 MHz와 100 MHz timing closure(합성 전). CONFIG의 FCLK_MHZ는 parameter이지 실제 클럭이 아니다.
7. GP0 AXI4-Lite 지연(시뮬레이션의 `call`은 BFM 시간), HP 포트의 실제 대역과 지연(시뮬레이션 memory model은 지연 1 또는 random).
8. 보드 실행 시간 [추정]: 빌드 A 기본 설정은 ARM golden decode 192회 + mask 0 decode 192회(m128, `measure.md` 10절의 12~59 ms/frame [추정])로 약 5~25초에 채널, 형식 변환, IP 시간이 더해진다. 빌드 F 기본은 조건당 200 frame의 PL run(ms 단위 [계산: 약 922~5,520 cycle/frame])과 ARM replay 200 frame(약 2.4~12초/조건 [추정]).
9. 보드 arena 사용량(`MEM arena_used`로 보고). 8 MiB를 넘으면 `ARENA_BYTES`를 늘린다.

## 13. 이번에 정한 것과 근거
| 결정 | 근거 |
|---|---|
| DPI로 드라이버 C 코드를 직접 실행(대체안 미사용) | llm-pim-soc S5-3에서 Questa의 context task + 시간 소비 exported task가 동작함을 확인했고, 이 프로젝트에서도 첫 run부터 동작. 보드에 올라갈 소스가 RTL을 직접 구동한다 |
| irq는 처리기 없이 레벨 대기 | IP irq가 레벨(done_sticky)이라 handler 없이도 의미가 같다. ISR/XScuGic 초기화가 없어 보드에서 실패할 지점이 적다. 실패하면 `irq_seen` MIS로 드러난다 |
| descriptor 레지스터는 바뀐 것만 씀 | `ip1_arch.md` 8.5 2단계. call 비용(`call`)을 보드에서 줄이고, shadow는 timeout 때 버린다 |
| golden decoder 하나를 두고 ITER_MAX/ET만 call마다 바꿈 | `dfix_decode`가 `cfg.iters`, `cfg.et`를 decode 시점에 읽는다(`dec_fix.c`). 보드 arena(free 없음)에서 decoder를 여러 개 만들지 않기 위해. 처음에는 (iters, et) 조합마다 decoder를 두었다가 slot 8개를 넘는 시뮬레이션 설정에서 golden이 없어 실패했다(9.3의 첫 run, 프로그램 결함, RTL 아님) |
| 늦은 stop 처리(5.3) | `fer_arch.md` 10.2의 규칙에서 나오는 보드의 실제 경쟁. 호스트 모델에서 드러났다 |
| 조건 6개를 code와 무관하게 공유, 시뮬레이션 전용 잡음 조건(`SYS_XCH`) | 채널 표는 code와 무관하다. 보드 조건은 오류가 드물어(`measure.md` 1절) t8/s32/m128 시뮬레이션에서 실패 frame과 undetected를 만들려면 잡음이 큰 조건이 필요했다. double 표 생성은 호스트/TB에만 둔다 |
| RTL과 `model/src` 수정 없음 | 통합 중 RTL 결함은 발견되지 않았다(N5-1 보고) |

## 14. 빌드 스크립트 (N5-2, `fpga/sys/`)
사용자 실행용이다. 이 서버에서는 Vivado/Vitis/XSCT를 실행하지 않았다(**UNVERIFIED**, 목록은 `fpga/sys/README.md` 9절). 실행 순서, 돌려받을 것, 대안은 `fpga/sys/README.md`.

| 파일 | 내용 |
|---|---|
| `create_project.tcl` | `BUILD=A|F`, `CODE=m128|s32|t8`(보드 프로그램은 m128만), `DEC_P`, `FER_G`, `FER_P`, `FCLK_MHZ`, `BOARD`, `INTC`. block design: PS7(GP0, UART1, FCLK0, IRQ_F2P, A는 HP0/HP1 64비트), `proc_sys_reset`, `ic_ctrl`(GP0 1 → 셀 수), `ic_hp<k>`(1 → 1), module reference `dec_0`/`enc_0`(A) 또는 `fer_0`(F), A의 irq는 `xlconcat`으로 IRQ_F2P[1:0]. 주소 1.3, DDR segment 검사(12절 4) |
| `build.tcl` | 합성 → 구현 → bitstream → 리포트(utilization 계층, RAM/DSP 셀, timing, power, DRC, methodology) → XSA(`write_hw_platform -fixed -include_bit`) → `summary.txt` |
| `filelist.tcl` | 빌드별 RTL 목록 = 회귀의 `sys_a_<code>.cfg` / `sys_f_<code>.cfg` `RTL_FILES`(같은 순서) + shell. `flcheck.py`가 대조 |
| `src/*_bd.v` | Verilog-2001 shell 3개(`ldpc_dec_bd`, `ldpc_enc_bd`, `fer_bd`): 포트 연결만. parameter는 dec `FCLK_MHZ P IDW S_ADDR_W`, enc `FCLK_MHZ IDW S_ADDR_W`, fer `FCLK_MHZ G P S_ADDR_W`(나머지는 top 기본값, package에서 유도) |
| `sw/xsct_build.tcl` | `BUILD=A|F`, platform + app(2절의 소스 목록), 컴파일 옵션은 N3와 같음, `DEFS`(scfg.h 설정 → 생성 헤더 `sys_defs.h`, `-include`), `RUN=1`이면 PL 프로그래밍 → ps7_init → ELF → 실행 |
| `test/stub_check.tcl`, `test/flcheck.py`, `test/lint.sh` | Vivado/XSCT stub 검사, filelist 대조, shell lint(결과는 `fpga/sys/README.md` 8절) |

결정과 근거:
| 결정 | 근거 |
|---|---|
| top마다 shell 하나(빌드 top RTL을 두지 않음) | 이 프로젝트에는 llm-pim-soc의 L4 top(`axil_xbar` 포함)이 없다. GP0 분기는 BD interconnect가 하고, shell은 포트 이름만 바꾼다. 시뮬레이션된 RTL(top)과 보드의 RTL이 같다 |
| HP 포트마다 1 → 1 interconnect로 AXI3 변환 | llm-pim-soc와 같은 방식(그쪽 `arch.md` 2.1). master가 LEN ≤ 15, INCR, ID 0만 내므로 변환이 burst를 바꾸지 않는다 |
| segment 64 KiB, shell 주소 16비트 | `ipregs.h`의 `SYS_SEG` 0x10000과 같게. 12비트 slave에 64 KiB range를 줄 때의 Vivado 동작을 피한다 |
| `FCLK_MHZ` parameter = round(요청값), 실제값이 다르면 WARNING | 프로그램이 CONFIG[7:0]로 CYCLES를 시간으로 바꾼다(1.4). PS PLL이 정확히 만드는 값(100, 50 MHz)만 쓰도록 README에 적었다 |
| `DEFS`는 생성 헤더로 | `scfg.h`의 목록 설정은 문자열이라 컴파일러 인자로 넘기면 따옴표가 셸/Vitis를 거친다. 헤더는 따옴표 문제가 없고, DEFS가 비면 쓰지 않는다 |

