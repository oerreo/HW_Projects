# fpga/sys: 보드 빌드 A/F (N5)

빌드 A(`ldpc_dec_top` + `ldpc_enc_top`, DDR batch)와 빌드 F(`fer_top`, FER 깊이)를 Zybo Z7-20(XC7Z020-1CLG400C)에 올리고 시스템 프로그램(`sw/sys_a.c`, `sw/sys_f.c`)을 실행하는 데 필요한 것 전부. 구성의 원본은 `docs/spec/system.md`(1절 빌드 구성과 주소 맵, 7절 프로그램, 10절 로그 형식, 11절 보드 통과 기준, 14절 빌드 스크립트).

**이 디렉토리의 Tcl과 XSCT 스크립트는 준비 머신에서 Vivado, Vitis, XSCT로 실행하지 않았다(UNVERIFIED).** 준비 머신에서 확인한 것은 8절의 검사(Tcl stub 검사, filelist 대조, shell lint)와 N5-1의 RTL 시스템 TB, 호스트 테스트뿐이다.

## 1. 파일
| 경로 | 내용 |
|---|---|
| `create_project.tcl` | 프로젝트 + block design. `BUILD=A|F`. PS7(GP0, UART1, FCLK0, IRQ_F2P, 빌드 A는 HP0/HP1 64비트), `proc_sys_reset`, interconnect(GP0 1개 + HP 포트마다 1개), module reference, 주소 지정과 검사, validate, wrapper, `sys_build_config.txt` |
| `build.tcl` | 합성, 구현, bitstream, XSA, 리포트, `summary.txt` (한 명령) |
| `filelist.tcl` | 빌드별 RTL 목록(회귀의 `sim/tests/sys_a_<code>.cfg`, `sys_f_<code>.cfg`와 같은 목록, 같은 순서) + shell. code 변수(`m128` 기본, `s32`, `t8`) |
| `zybo_z7_20.xdc` | 제약. PS 핀만 쓰므로 비어 있다(이유는 파일 주석) |
| `src/ldpc_dec_bd.v`, `src/ldpc_enc_bd.v`, `src/fer_bd.v` | module reference용 Verilog-2001 shell. top의 포트를 1:1로 연결만 한다. 인터페이스 이름 `s_axi`(주소 16비트, top에는 하위 12비트), `m_axi`(dec/enc), `aclk`, `aresetn`, `irq`(level-high) |
| `sw/xsct_build.tcl` | Vitis classic platform + app 빌드(`BUILD=A|F`), JTAG로 PL 프로그래밍, PS 초기화, ELF 다운로드, 실행 |
| `test/stub_check.tcl` | Vivado/XSCT 명령을 stub으로 바꿔 세 스크립트를 실행하는 검사(`make -C fpga/sys/test stub`) |
| `test/flcheck.py` | `filelist.tcl`이 회귀의 RTL 목록과 같은지 검사(`make -C fpga/sys/test flcheck`, 인자 없음) |
| `test/lint.sh` | shell의 Questa lint(`./sim/run.sh lint`와 같은 옵션) |

### block design
| 빌드 | cell (shell) | GP0 창 | AXI master | IRQ_F2P (GIC ID) |
|---|---|---|---|---|
| A | `dec_0` (`ldpc_dec_bd`) | 0x43C0_0000, 64 KiB | `m_axi` → `ic_hp0` → S_AXI_HP0 (64비트) | [0] (61) |
| A | `enc_0` (`ldpc_enc_bd`) | 0x43C1_0000, 64 KiB | `m_axi` → `ic_hp1` → S_AXI_HP1 (64비트) | [1] (62), `xlconcat` `irq_cat` |
| F | `fer_0` (`fer_bd`) | 0x43C0_0000, 64 KiB | 없음 | [0] (61) |

- GP0: `M_AXI_GP0` → `ic_ctrl`(1 → 셀 수) → 각 `s_axi`. 클럭은 FCLK_CLK0 하나, reset은 `rst_ps7/peripheral_aresetn`.
- **HP 포트의 AXI3 처리**: IP master는 AXI4 신호(AWLEN 8비트, LOCK 1비트, QOS)를 내지만 burst는 16 beat 이하(`axi_rd_eng`/`axi_wr_eng` `MAX_BURST` 16, LEN ≤ 15), INCR만, 4 KiB 경계를 넘지 않고 ID는 항상 0(IDW 6)이다. HP 포트마다 1 → 1 interconnect(`ic_hp0`, `ic_hp1`, 기본 SmartConnect, `INTC=axi_interconnect`로 바꿈)를 두어 AXI4 → AXI3 변환을 맡긴다. LEN ≤ 15라 변환기가 burst를 쪼갤 일이 없다. 앞 프로젝트(llm-pim-soc)와 같은 방식이다.
- module reference parameter(나머지는 top 기본값):

| cell | parameter |
|---|---|
| `dec_0` | `FCLK_MHZ` = round(요청 FCLK), `P` = Z(m128 128, `DEC_P`로 바꿈), `IDW` 6, `S_ADDR_W` 16 |
| `enc_0` | `FCLK_MHZ`, `IDW` 6, `S_ADDR_W` 16 (`RG`는 top이 code package에서 정함) |
| `fer_0` | `FCLK_MHZ`, `G` 10(`FER_G`), `P` = Z(`FER_P`), `S_ADDR_W` 16 |

## 2. 준비물
- **Vivado / Vitis 2019.2 ~ 2023.2(Vitis classic)를 가정한다.** `write_hw_platform`이 2019.2부터, `sw/xsct_build.tcl`의 `platform`/`app` 명령이 Vitis classic이다. 2024.1 이후는 7절의 수동 절차.
- Digilent board files 권장(`BOARD=auto`가 찾으면 Zybo Z7-20 preset을 쓴다). 없으면 PS7을 수동 설정하는데 DDR 보드 지연값이 없어 불안정할 수 있다.
- 보드: Zybo Z7-20, micro USB(PROG/UART), 부팅 모드 점퍼 **JTAG**. 터미널 115200 8N1, flow control 없음. 출력 전체를 파일로 저장(예: `picocom -b 115200 --logfile uart_a.log /dev/ttyUSB1`).
- 받을 데이터 없음. 프로그램은 code m128과 조건 6개를 `fpga/sw/expect/exp_nb.h`(저장소)에서 쓴다.
- 권장 선행(필수 아님): N3 baseline(`fpga/README.md`)의 보드 실행. ARM 쪽 문제(UART, 타이머, 컴파일 옵션)를 먼저 가를 수 있다.

## 3. 실행 순서
`<repo>`는 프로젝트 최상위(`progress/3_nand-ecc-subsystem`). 빌드 A를 먼저 끝까지(1~4) 한 뒤 빌드 F를 한다.

### 3.1 빌드 A
**1. 프로젝트와 block design** (예상 [추정] 2~5분)
```
vivado -mode batch -source <repo>/fpga/sys/create_project.tcl -tclargs BUILD=A
```
끝에 `INFO: dec_0 GP0 window 0x43C00000 ...`, `INFO: dec_0/m_axi (HP0) DDR segment 0x00000000 range 0x40000000`, `FCLK_CLK0 requested 100 MHz, actual ... MHz`가 나온다. 프로젝트는 `<repo>/fpga/sys/build/sys_a_100m/`.

**2. 합성, 구현, bitstream, XSA** (예상 [추정] 30~90분. 사용률 50~65 % [추정]의 XC7Z020)
```
vivado -mode batch -source <repo>/fpga/sys/build.tcl -tclargs PROJ=<repo>/fpga/sys/build/sys_a_100m/sys_a_100m.xpr
```
- `JOBS=<n>`(기본 4): 병렬 run 수와 스레드(사용자 머신이라 제한 없음, Vivado 상한 8).
- 끝나면 `reports/summary.txt`를 먼저 본다. **`timing_met yes`(WNS ≥ 0, WHS ≥ 0)일 때만 3단계로 간다.** `no`면 보드에서 측정하지 말고 5절대로 리포트만 보낸다.

**3. PS 프로그램 빌드** (예상 [추정] 3~10분)
```
xsct <repo>/fpga/sys/sw/xsct_build.tcl BUILD=A XSA=<repo>/fpga/sys/build/sys_a_100m/reports/sys_bd_wrapper.xsa
```
| 인자 | 값 | 기본 |
|---|---|---|
| `BUILD` | `A` 또는 `F`. XSA와 같은 빌드여야 한다 | 필수 |
| `XSA` | 2단계의 `reports/sys_bd_wrapper.xsa`(bitstream 포함) | 필수 |
| `WS` | workspace | XSA 옆 `vitis_ws_sysa/`(F는 `vitis_ws_sysf/`) |
| `OPT` | `O0..O3`, `Os` | `O2` |
| `FPU` | `neon` 또는 `vfpv3` | `neon` |
| `STACK`, `HEAP` | 링커 스크립트 값. STACK은 0x20000 미만이면 거부(`enc_qc`의 32 KB frame, `fpga/README.md` "메모리") | `0x40000`, `0x10000` |
| `DEFS` | 프로그램 설정(`sw/scfg.h`의 `SA_*`, `SF_*`, 또는 `ARENA_BYTES`, `DMA_BYTES`), 공백 구분 `KEY=VALUE`. 목록은 쉼표(`SA_CONDS=0,3`). 스크립트가 `sys_defs.h`를 만들어 `-include`로 넣는다 | 없음(`scfg.h` 기본값 = 보드 기준 설정) |
| `RUN` | 1이면 4단계까지 | `0` |
| `BIT` | `RUN=1`에서 프로그래밍할 bitstream | platform 안의 것 |

컴파일 옵션은 N3 baseline과 같다: Release, `-O2`, `-mfpu=neon -mfloat-abi=hard -ffp-contract=off`, `PLAT_ARENA`, `BUILD_OPT=2`, `-lm`. 소스는 `system.md` 2절의 목록(model 8개, `fpga/sw/src`의 `bplat_xil.c out.c exp.c nbtab.c`, `fpga/sys/sw`의 `hal_xil.c drv.c sys_com.c sysd_exp.c sys_a.c main_a.c`, 각 디렉토리의 헤더, `exp_nb.h`)이고 app의 `src/`에 복사된다.

**4. 다운로드와 실행**: 터미널을 먼저 열고(로그 파일 `uart_a.log`) 같은 명령에 `RUN=1`을 붙인다.
```
xsct <repo>/fpga/sys/sw/xsct_build.tcl BUILD=A XSA=<...>/sys_bd_wrapper.xsa RUN=1
```
순서: `rst -system`, `fpga -file <bit>`(IP가 PL에 있으므로 필수), `loadhw`, `ps7_init`, `ps7_post_config`, ELF, `con`. 로그는 `SYSA END`로 끝난다. 예상 실행 시간 [추정, `system.md` 12절 8] 기본 설정에서 약 5~25초 + 채널/형식 변환/IP 시간. 2분이 지나도 `SYSA END`가 없으면 그때까지의 로그를 보낸다(조건과 run마다 줄이 나와 어디서 멈췄는지 보인다).

**4b. irq 대기 확인**(같은 bitstream, 프로그램만 다시 빌드): `DEFS="SA_WAIT=2" RUN=1`, 로그 `uart_a_irq.log`. polling과 irq 레벨 대기를 call마다 번갈아 쓴다(`system.md` 11절: irq 대기 빌드도 같은 결과여야 한다).

### 3.2 빌드 F
```
vivado -mode batch -source <repo>/fpga/sys/create_project.tcl -tclargs BUILD=F
vivado -mode batch -source <repo>/fpga/sys/build.tcl -tclargs PROJ=<repo>/fpga/sys/build/sys_f_100m/sys_f_100m.xpr
xsct <repo>/fpga/sys/sw/xsct_build.tcl BUILD=F XSA=<repo>/fpga/sys/build/sys_f_100m/reports/sys_bd_wrapper.xsa RUN=1
```
- 2단계 [추정] 40~120분(사용률 62~85 % [추정], 배치가 빡빡하다). 자원이나 timing이 안 되면 6절.
- 실행 로그 `uart_f.log`, `SYSF END`로 끝난다. 기본 설정(조건 6개 x 짧은 run 1개, 200 frame, ARM replay)의 예상 [추정, `system.md` 12절 8]: PL run은 ms 단위, ARM replay가 조건당 약 2.4~12초 → 전체 약 15~75초.
- 짧은 run이 통과한 뒤 FER 깊이 측정(긴 run): `DEFS="SF_LONG_NFR=1000000 SF_LONG_MAXFE=100" RUN=1`, 로그 `uart_f_long.log`. 길이는 `FLONG`/`FSTAT`의 frames/s를 보고 이쪽에서 다시 정해 요청한다(처음에는 `SF_LONG_NFR=100000`으로 시간만 본다).
- irq 대기 확인: `DEFS="SF_WAIT=2" RUN=1`, 로그 `uart_f_irq.log`.

## 4. UART 로그에서 볼 줄
형식은 `system.md` 10절(한 줄에 record 하나, `KEY name=value ...`).

| 줄 | 빌드 | 기대 |
|---|---|---|
| `SYSA BEGIN` / `SYSF BEGIN` | A / F | 시작. 없으면 UART나 ELF 다운로드 문제 |
| `PLAT ...` | 둘 | CPU 클럭(667 MHz 근처), 타이머 tps |
| `HW ip=dec ... id=0x4c440002 ... code_hash=0x1f47bf3e want_hash=0x1f47bf3e fclk_mhz=100 status=ok bad=0x00000000` | A | dec, enc 두 줄 모두 `status=ok`. enc는 `id=0x4c450001` |
| `HW ip=fer ... id=0x46450001 ... status=ok` | F | `g=10`(`FER_G`를 바꿨으면 그 값) |
| `COND ... tab=ok` | 둘 | 조건 6개 모두 `tab=ok` |
| `CHECK c=.. m=.. fmt=.. cw=.. bad=0` | A | run마다 `bad=0` |
| `FCHK ... result=match` | F | 짧은 run마다 `match` |
| `MIS`, `MISCALL`, `ERROR` | 둘 | 없어야 한다. 있으면 처음 40개가 찍힌다 |
| `RESULT ... mismatches=0 errors=0 result=PASS` | 둘 | 통과 기준(`system.md` 11절). 빌드 A 기본 설정은 codeword 1,152개 비교 |
| `MEM arena_used=...` | 둘 | 8 MiB(`ARENA_BYTES`) 이하 |
| `SYSA END` / `SYSF END` | 둘 | 끝 |

`HW ... status=mismatch`면 bitstream과 프로그램의 빌드가 다르거나(ID), code가 m128이 아니거나(`bad` bit 1, 2), IP 형식이 다르다(bit 4). `CHECK ... bad>0`, `FCHK ... MISMATCH`, `RESULT ... FAIL`이 있으면 로그 전체를 그대로 보낸다(원인 분석은 이쪽에서 한다).

## 5. 돌려받을 것과 놓을 위치
`fpga/results/<날짜>_sys_<a|f>_<fclk>m/` 아래(빌드마다 하나, 예: `fpga/results/2026-12-15_sys_a_100m/`):
1. UART 로그 원본(가공하지 않은 것): 빌드 A `uart_a.log`, `uart_a_irq.log`, 빌드 F `uart_f.log`, `uart_f_irq.log`, (요청 시) `uart_f_long.log`.
2. `reports/`: `summary.txt`, `sys_build_config.txt`, `impl_util.rpt`, `impl_util_hier.rpt`, `impl_ram_util.rpt`(생겼으면), `impl_ram_cells.txt`, `impl_dsp_cells.txt`, `impl_timing_summary.rpt`, `impl_timing_paths.rpt`, `impl_drc.rpt`, `impl_methodology.rpt`, `synth_util.rpt`, `synth_util_hier.rpt`.
3. `notes.txt`: Vivado/Vitis 버전, board files 사용 여부, 각 UART 로그를 만든 `xsct_build.tcl` 인자, 스크립트가 낸 WARNING(특히 `could not set CONFIG.*`, `lscript.ld patched`), 실행 중 이상, 걸린 시간(대략).

**구현 실패 또는 `timing_met no`일 때**: 보드 실행은 하지 않는다. `reports/`(있는 것 전부, 특히 `summary.txt`, `synth_util_hier.rpt`, `impl_timing_summary.rpt`, `impl_timing_paths.rpt`, `impl_util_hier.rpt`)와 `notes.txt`, 실패한 run의 `runme.log` 끝 100줄(`<project>.runs/impl_1/runme.log` 또는 `synth_1/runme.log`)을 보낸다. 합성 리포트는 구현 전에 쓰이므로 구현이 실패해도 남는다.

## 6. 자원 초과 또는 timing 미달일 때의 대안
RTL parameter만 바꾸는 것(RTL 수정 없음)이다. 시뮬레이션 근거 열에 확인 범위를 적었다. 어느 것을 쓸지는 리포트를 보고 이쪽에서 정해 요청한다(사용자가 먼저 고를 필요 없음).

| 빌드 | 인자 (`create_project.tcl`) | 효과 [추정] | 시뮬레이션 근거 |
|---|---|---|---|
| F | `FER_G=5` (다음 `FER_G=2`) | IP5 lane 절반: IP5 [추정] 6.5k~10k LUT 중 약 절반 감소(`ip5_arch.md` 7.2), frame 생성 속도 절반 | `sys_f_t8` G 5, G 1, `fer_top_t8` G 1/5, `fer_loop` t8 G 1/2/5, s32 G 5, `chan_emu_core_m128` G 5 |
| F | `FER_P=64` | decoder lane 절반: CNU/VNU 배열과 shifter 축소, iteration당 cycle 약 2배 | `fer_top_m128`의 `m128_p64`(P 64, G 10), `m128_p64g5`(P 64, G 5): 계수기와 frame 결과가 golden과 mismatch 0(2026-12-09 추가). decoder 단독은 `ldpc_dec_top_m128` `p64` |
| A | `DEC_P=64` | 같음(IP1) | `ldpc_dec_top_m128` `p64`, `sys_a_t8` P 4 |
| 둘 | `FCLK_MHZ=50` | timing 여유 2배. IP 처리 시간 2배 | 클럭 무관(동기 설계, CDC 없음) |

- 프로젝트 이름이 바뀐다(예: `sys_f_g5_100m`, `sys_a_p64_100m`, `sys_f_50m`). 2~4단계의 경로를 그에 맞춘다.
- FCLK: PS PLL이 정확히 만들 수 있는 값만 쓴다(IO PLL 1000 MHz 기준 100, 50, 25 MHz 등). IP의 `FCLK_MHZ` parameter는 요청값을 반올림한 것이고 프로그램은 그 값(CONFIG[7:0])으로 CYCLES를 시간으로 바꾸므로, 실제 FCLK가 다르면 `create_project.tcl`이 WARNING을 낸다. 그때는 그 빌드를 측정에 쓰지 않는다.
- P를 줄이면 call의 PL cycle이 늘어 프로그램의 대기 한도(`system.md` 3절, P = Z 기준으로 넉넉히 잡은 값)의 여유가 줄어든다. `ERROR what=dec_timeout`/`fer_timeout`이 나오면 로그를 보낸다.

## 7. Vitis Unified (2024.1 이후, 확인하지 않음)
1. Platform component: XSA, standalone, ps7_cortexa9_0, BSP stdin/stdout `ps7_uart_1`.
2. Application component(빈 C). `src/`에 3.1절 3단계의 소스 목록(빌드 F는 `sys_a.c main_a.c` 대신 `sys_f.c main_f.c`).
3. 옵션: `-O2`, `-mfpu=neon -mfloat-abi=hard -ffp-contract=off`, 심볼 `PLAT_ARENA`, `BUILD_OPT=2`, 라이브러리 `m`. 설정을 바꿀 때는 심볼로 `SA_NF=8`처럼 준다(목록 값은 `SA_CONDS="0,3"`처럼 따옴표 포함). `lscript.ld`: `_STACK_SIZE` 0x40000, `_HEAP_SIZE` 0x10000.
4. 실행: FPGA 프로그래밍과 ps7_init을 켠 하드웨어 실행 설정, 또는 XSDB 콘솔에서 3.1절 4단계 순서.

## 8. 준비 머신에서 한 검사 (2026-12-09)
| 검사 | 명령(프로젝트 최상위 기준) | 결과 |
|---|---|---|
| filelist 대조 | `make -C fpga/sys/test flcheck`: 빌드 A/F x code m128/s32/t8의 목록 = `sys_<a|f>_<code>.cfg`의 `RTL_FILES`(순서 포함), 빌드 A = `ldpc_dec_top_<code>` ∪ `ldpc_enc_top_<code>`, 빌드 F = `fer_top_<code>`, 파일 존재, code package 하나, Z 표, shell의 module/instance 이름 | `FLCHECK items=25 fail=0`, `FLCHECK RESULT: PASS` |
| Tcl/XSCT stub | `make -C fpga/sys/test stub`: 세 스크립트를 BUILD A/F, code t8, `DEC_P`, `FER_G`/`FER_P`, `INTC`, `FCLK_MHZ`, board files 유무, 오류 인자 14종, XSCT의 소스 목록/심볼/`DEFS` 헤더/JTAG 순서/템플릿·domain 이름 대체로 실행 + 정적 대조(GP0 base, segment, IRQ 번호와 slot = `ipregs.h`, shell parameter 기본값과 포트 연결 = top) | `STUBCHECK runs=45 fail=0` |
| stub/flcheck 검출력 | 사본에 결함 6종(enc irq bit, dec P 고정, filelist 순서, shell irq 미연결, XSCT 소스에 `gapi.c` 추가, GP0 segment 크기)을 하나씩 넣음 | 6/6 검출 |
| shell lint | `test/lint.sh`(Questa `vlog -lint=full`: RTL `-sv` + shell Verilog, `vopt -lint=full -j 1`): `ldpc_dec_bd` 기본/`P=64 FCLK_MHZ=75`/t8 `P=8`, `ldpc_enc_bd` m128/t8, `fer_bd` 기본/`G=5 P=64`/t8 `P=8 G=2` (Questa 2024.2) | `BDLINT: configs=8 warnings=0 errors=0`(elaboration 8회 모두 완료) |

## 9. 미검증 사항 (UNVERIFIED)
"NEW"는 앞 프로젝트(llm-pim-soc) 스크립트에도 없던 것이다. 앞 프로젝트의 스크립트도 아직 Vivado에서 실행된 적이 없으므로, 같은 명령이라도 확인된 것은 아니다.
1. Vivado: `processing_system7` 속성 이름(`PCW_USE_S_AXI_HPn`, `PCW_S_AXI_HPn_DATA_WIDTH`, `PCW_ACT_FPGA0_PERIPHERAL_FREQMHZ`), PS7 automation 규칙, board part 이름.
2. NEW: PL → PS interrupt 속성 `PCW_USE_FABRIC_INTERRUPT`, `PCW_IRQ_F2P_INTR`, `IRQ_F2P` 핀 폭이 연결된 net(1비트 또는 `xlconcat` 2비트)을 따르는지, `xlconcat`의 `NUM_PORTS`, shell의 `irq` interrupt 인터페이스 속성.
3. SystemVerilog 하위 모듈을 가진 Verilog shell의 module reference, `CONFIG.<parameter>` 설정, 포트 이름으로 `s_axi`(AXI4-Lite, 주소 16비트), `m_axi`(AXI4, ID 6비트)가 추론되는지. NEW: 한 BD에 module reference 2개, GP0 interconnect 1 → 2.
4. HP 경로: interconnect(SmartConnect 또는 AXI Interconnect)의 AXI4 → AXI3 변환(ID 6비트, LEN, LOCK), 주소 segment 이름(`*dec_0*`, `*DDR*`), HP DDR segment가 0x0010_0000~0x4000_0000(프로그램의 `.bss` DMA 영역)을 덮는지(스크립트가 검사하고 아니면 멈춤).
5. 합성 결과 전부: 100 MHz timing, LUT/BRAM 수([추정] 빌드 A 28k~34k LUT, 빌드 F 33k~45k LUT), interconnect가 쓰는 자원.
6. XSCT/Vitis: platform/app 명령, domain과 template 이름, `bsp config`의 UART 이름, `lscript.ld` 패턴, JTAG target filter, `ps7_init.tcl`과 bitstream의 platform 안 위치. NEW: `DEFS`의 `compiler-misc -include <절대 경로>/sys_defs.h`(DEFS를 비우면 쓰지 않는다).
7. 보드: `system.md` 12절의 1~4, 6~9(ARM 컴파일, GIC 레벨 대기, cache 유지, 평면 MMU, FCLK, GP0/HP 지연, 실행 시간, arena).
