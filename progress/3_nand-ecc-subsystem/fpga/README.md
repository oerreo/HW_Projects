# fpga/: Zybo Z7-20 ARM baseline (N3)

Zynq PS(ARM Cortex-A9, bare-metal)에서 C golden model(`model/src`)을 그대로 돌려, 조건 6개(hard ±15와 +6 soft, raw BER 각 3점)마다 frame별 기능 검사(PC 기대값과 비교)와 kernel별 시간(채널 샘플, 감지, LLR, encoder, decoder(iteration당), syndrome, BCH), throughput(Mbps)을 UART로 출력하는 프로그램이다. 이 수치가 kernel 비중과 Amdahl 추정(`docs/spec/measure.md`)의 기준이 된다.
이 디렉토리는 **사용자가 자기 환경에서 실행**하는 스크립트와 PS 소프트웨어다. 준비한 서버에는 ARM cross compiler, Vivado, Vitis, XSCT, 보드가 없어 실행하지 않았다.

## 현재 상태 (2026-11-30)
- 확인한 것 [측정, PC]: 같은 소스를 호스트 플랫폼 계층(`bplat_host.c`)으로 PC(gcc 8.5, x86-64와 `-m32`)에서 빌드해 6조건, 실행 4종(E, P, F, B)의 frame 비교 3,900개가 PC 기대값과 일치(mismatch 0). `-m32` 로그는 시간 줄을 빼면 64비트 로그와 같다. 기대값은 model의 FER 시뮬레이터(`model/tools/fer`)가 같은 frame에서 낸 frame 오류, undetected, iteration 합, BCH frame 오류와 같다. 결함 주입(기대값 5곳 → mismatch 9, LLR 표 1곳 → `TAB corrupt`, code 표 1곳 → `CODE corrupt`) 검출, frame 수 축소 옵션, 로그 파서, Xilinx 헤더 stub으로 `bplat_xil.c` 문법 검사, XSCT 스크립트 stub 검사. 호스트 테스트 20항목 fail 0.
- 확인하지 않은 것: ARM에서의 컴파일과 실행, Xilinx API와 CP15 접근, Vitis 동작, float 참조 decoder가 ARM에서 PC와 bit가 같은지. 목록은 맨 아래 "미검증 항목".
- ARM 측정값은 아직 없다. 아래 출력 예시는 전부 호스트(x86)에서 만든 것이다.

## 디렉토리
| 경로 | 내용 |
|---|---|
| `sw/src/main.c` | 진입점. BEGIN/END, 빌드 정보, code 파싱과 검사, decoder/BCH 초기화, 조건 실행, RESULT |
| `sw/src/bench.c`, `bench.h` | 조건 하나의 실행 E, P, F, B, lap probe, 기대값 비교 |
| `sw/src/bplat.h` | 플랫폼 계층: 시간(global timer, PMU), UART, cache, 스택 위치 |
| `sw/src/bplat_xil.c` | Xilinx standalone 구현(Xilinx 헤더는 이 파일에만) |
| `sw/src/bplat_host.c` | 호스트 테스트 구현(보드 빌드에 넣지 않음) |
| `sw/src/out.c`, `out.h` | 로그 한 줄 출력(printf 없음, 64비트 정수와 소수 3자리) |
| `sw/src/expect.h`, `exp.c`, `nbtab.c` | 기대값 구조체, 생성 헤더 포함, 표와 code의 hash(PC 생성기와 공유) |
| `sw/src/bcfg.h` | 빌드 옵션(frame 수, 조건/실행 선택, arena 크기) |
| `sw/expect/exp_nb.h`, `exp_nb.sum` | PC 생성물(**커밋 대상**): code 표 텍스트, 조건별 감지 표/read map/LLR 표, frame별 기대값, 요약 |
| `sw/tools/gen_expect.c`, `nb.cfg` | 기대값 생성기와 조건 설정 |
| `sw/tools/parse_log.py` | UART 로그를 표와 CSV로, 일관성 검사 |
| `sw/tools/fercmp.py`, `fer_h.cfg`, `fer_s.cfg` | 기대값을 `model/tools/fer`와 교차 확인(호스트 테스트) |
| `sw/xsct_build.tcl` | Vitis classic XSCT: platform, app 생성(-O2, -O3), 다운로드와 실행 |
| `sw/test/` | 호스트 테스트(`Makefile`, `run.sh`, `stub_check.tcl`, `xilstub/`) |
| `results/` | 사용자가 돌려준 UART 로그를 두는 곳 |

`model/src`는 수정하지 않고 그대로 컴파일한다(XSCT 스크립트가 app의 `src/`로 복사, 호스트 테스트는 직접 컴파일). 채널 표와 LLR 표는 보드에서 만들지 않고(double, `erfc`, `log`) PC에서 만든 정수/double 값을 C 배열로 넣는다. 그래서 보드의 정수 경로는 libm과 무관하게 PC와 bit가 같아야 한다.

## 준비물
- Vitis classic 2019.2 ~ 2023.2(XSCT). 2024.1 이후는 아래 "Vitis Unified" 절차.
- XSA: PL을 쓰지 않으므로 **PS7에 DDR과 UART1이 켜진 Zynq-7000 설계라면 어떤 XSA든 된다**. CPU 클럭은 XSA의 PS7 설정을 따른다(Zybo board preset이면 667 MHz, 로그의 `CLK`로 확인).
  - 재사용: `progress/1_pqc-ntt-ip` 또는 `progress/2_llm-pim-soc` 빌드의 XSA. 그 설계의 PL은 프로그래밍하지 않는다(`BIT` 인자를 주지 않음).
  - 새로 만들 경우: Vivado에서 Zybo Z7-20 board part로 프로젝트를 만들고 block design에 ZYNQ7 Processing System 하나만 넣어 board preset 적용(Run Block Automation). wrapper 생성 후 bitstream 없이 `write_hw_platform -fixed -file ps_only.xsa`(2019.2 이상). 이 절차는 실행해 보지 않았다.
- 데이터: 받을 것이 없다. 필요한 표와 기대값은 `sw/expect/exp_nb.h`에 들어 있다(저장소).
- 보드: Zybo Z7-20, micro USB 1개(PROG/UART), 부팅 모드 점퍼 **JTAG**. 시리얼 115200 8N1, flow control 없음.

## 실행 순서
아래 `<repo>`는 프로젝트 최상위(`progress/3_nand-ecc-subsystem`)이다.

### 1. 생성물
- 기대값 헤더(`fpga/sw/expect/exp_nb.h`)는 저장소에 있다. 다시 만들지 않는다. `make -C fpga/sw/test gen`은 `model/src`나 `sw/tools/nb.cfg`가 바뀌었을 때 연구 서버에서만 실행한다.

### 2. 소프트웨어 빌드 (Vitis classic, XSCT)
```
xsct <repo>/fpga/sw/xsct_build.tcl XSA=<file.xsa>
```
| 인자 | 값 | 기본 |
|---|---|---|
| `XSA` | 하드웨어 플랫폼 | 필수 |
| `WS` | workspace | XSA 옆 `vitis_ws_ldpcb/` |
| `BUILDS` | 최적화 수준 목록. 수준마다 app 하나(`ldpcbase_o2`, `ldpcbase_o3`) | `"O2 O3"` |
| `FPU` | `-mfpu` 값 `neon` 또는 `vfpv3` | `neon` |
| `STACK`, `HEAP` | 스택, 힙 크기(아래 "메모리"). STACK은 0x20000 미만이면 거부 | `0x40000`, `0x10000` |
| `DEFS` | 추가 컴파일 심볼(공백 구분), 예 `"NF_MAX=50 NF_FLOAT_MAX=10"` | 없음 |
| `RUN` | 1이면 JTAG 다운로드와 실행 | 0 |
| `RUNOPT` | 실행할 빌드 | `O2` |
| `BIT` | 먼저 프로그래밍할 bitstream(필요 없음) | 없음 |

- 컴파일 옵션: Release, `-O2` 또는 `-O3`, `-mfpu=neon -mfloat-abi=hard -ffp-contract=off`, 심볼 `PLAT_ARENA`(model 메모리를 `main.c`의 정적 블록에서 받음), `BUILD_OPT=2|3`, `-lm`. `-ffast-math`는 넣지 않는다(float 참조 decoder가 PC와 같은 연산을 하도록).
- `DEFS`로 바꿀 수 있는 것(`src/bcfg.h`): `NF_MAX`(조건당 LDPC frame, 기본 200, 최대 200), `NF_FLOAT_MAX`(float 참조 frame, 기본 50), `NF_BCH_MAX`(BCH frame, 기본 200), `COND_MASK`(조건 선택 비트, bit i = 조건 i: H1, H2, H3, S1, S2, S3), `RUN_MASK`(1 E, 2 P, 4 F, 8 B), `ARENA_BYTES`.
- **float decoder가 너무 느리면** `DEFS="NF_FLOAT_MAX=10"`(또는 `RUN_MASK=0xB`로 F를 끔). 전체가 너무 길면 `NF_MAX=50`.
- linker script: 스크립트가 app의 `lscript.ld`에서 `_STACK_SIZE`, `_HEAP_SIZE`를 고치고 같은 크기를 `--defsym`으로도 준다. 패턴을 못 찾으면 WARNING을 출력하니 그때는 손으로 고친다.

### 3. 다운로드와 실행
1. 부팅 모드 JTAG, USB 연결, 전원.
2. 시리얼 터미널을 열고 출력 전체를 파일로 저장(예: `picocom -b 115200 --logfile uart_o2.log /dev/ttyUSB1`).
3. `xsct <repo>/fpga/sw/xsct_build.tcl XSA=<file.xsa> RUN=1`(빌드가 끝난 workspace를 다시 쓰려면 같은 `WS`). `-O3`도 재려면 `RUNOPT=O3`로 한 번 더(로그 파일을 따로).
4. 로그가 `LDPCBASE END`로 끝날 때까지 기다린다.
- Vitis GUI로 할 경우: 위 스크립트가 만든 app을 열어 Run As > Launch Hardware(System Debugger)로 실행해도 된다.

### 4. 실행 시간 [추정]
보드 측정 전이다. PC 대비 16~31배로 보면 전체 1.5~3분(근거: `docs/spec/measure.md` 10절). 10분이 지나도 끝나지 않으면 로그 끝부분을 보내 주면 된다(조건 단위로 출력되어 어디까지 갔는지 보인다).

## UART 출력 형식
한 줄에 한 record, `KEY name=value ...`. 값에 공백 없음. 시간은 tick(global timer, `CLK tps` 초당 tick).

| KEY | 내용 |
|---|---|
| `LDPCBASE BEGIN fmt=1` / `LDPCBASE END` | 시작과 끝 |
| `BUILD` | 플랫폼, 최적화, NEON, hard float, 포인터 폭, frame 수 옵션, 조건/실행 mask, 컴파일러 |
| `PLAT` | timer 종류, CPU 클럭(BSP 값), SCTLR, L2 제어, FPSCR(부팅 시와 설정 후) |
| `CLK` | `cyc_per_100ms`: global timer 0.1초 동안의 PMU cycle(= CPU 클럭 / 10) |
| `OVH` | timer 읽기 한 쌍(`timer_pair`)과 lap probe 한 번(`lap`)의 비용 |
| `CODE` | 내장 code 표를 파싱한 결과의 hash와 PC 값, `status=ok/corrupt/parse_error` |
| `MEM` | arena 크기와 사용량, 초기화 시간, main의 스택 위치 |
| `DECCFG` | 고정소수점 형식과 float/BCH 설정 |
| `COND` | 조건: levels(1 hard, 7 soft), alpha x 1000, raw BER x 1e9, seed, point, 실행할 frame 수 |
| `TAB` | 조건의 감지/read/LLR 표 hash와 PC 값, `status` |
| `RUN` | 실행 하나: frames, ticks, ms_frame, mbps(정보 bit 기준). P는 chain 합, F는 float, B는 BCH 단계 복호 합 |
| `KERN` | 실행 P/F/B의 kernel 범주별 calls, ticks, us_frame, pct(그 실행의 범주 합 대비) |
| `DEC` | P 실행의 decoder 요약: iteration 합, 평균, us_iter, us_init, dec/read/chain Mbps |
| `CHECK` | 실행별 기대값 비교: compared, mismatches, 출력 오류 frame(fe), undetected, iteration 합(B는 실패 수) |
| `MIS` | 불일치 frame(최대 12줄): 얻은 값과 기대값 |
| `RESULT` | conds_run, mismatches, errors, `result=PASS/FAIL` |

### 기대 출력 예시 (호스트 x86 실행, 일부, 시간 값은 보드와 다름)
```
LDPCBASE BEGIN fmt=1
BUILD plat=host opt=-1 optimize=1 neon=0 ptr_bits=64 nf_max=200 nf_float_max=50 nf_bch_max=200 cond_mask=0x000000ff run_mask=0x0000000f cc=8.5.0_20210514_(Red_Hat_8.5.0-30)
PLAT name=host timer=clock_monotonic_ns
CLK tps=1000000000 cyc_per_100ms=100000072 ticks=100000003
OVH kind=timer_pair n=2000 min_ticks=9 avg_ticks=10.360
OVH kind=lap n=2000 avg_ticks=10.653 avg_cyc=10.634
CODE n=9216 k=8192 edges=34944 hash=0x2648cafb want=0x2648cafb status=ok
MEM arena_cap=8388608 arena_used=1376400 init_ticks=1105141 sp_main=0x33d04e20
DECCFG wc=6 wm=7 wa=8 nms_num=12 iters=20 et=1 aupd=1 float=nms_layered float_iters=20 bch=1
COND i=0 c=H1 levels=1 alpha_m=1400 rber_e9=2626264 seed=501 point=0 nf=200 nf_float=50 nf_bch=200
TAB c=H1 hash=0x83de3ea0 want=0x83de3ea0 status=ok
RUN c=H1 run=E frames=200 ticks=150927925 ms_frame=0.755 mbps=10.856
CHECK c=H1 run=E what=fix compared=200 mismatches=0 fe=0 undet=0 iters=421
KERN c=H1 run=P k=msg calls=200 ...            (범주 8개)
KERN c=H1 run=P k=dec_iter calls=621 ticks=127188485 us_frame=635.942 pct=84.157
RUN c=H1 run=P frames=200 ticks=151132783 ms_frame=0.756 mbps=10.841
DEC c=H1 frames=200 iters=421 avg_it=2.105 us_iter=302.110 us_init=4.904 dec_mbps=12.783 read_mbps=12.569 chain_mbps=10.841
CHECK c=H1 run=P what=fix compared=200 mismatches=0 fe=0 undet=0 iters=421
KERN c=H1 run=F k=flt_llr ...
RUN c=H1 run=F frames=50 ticks=22279780 ms_frame=0.446 mbps=18.384
CHECK c=H1 run=F what=float compared=50 mismatches=0 fe=0 undet=0 iters=109
KERN c=H1 run=B k=bch_synd calls=200 ticks=145005389 us_frame=725.027 pct=37.920
RUN c=H1 run=B frames=200 ticks=175948170 ms_frame=0.880 mbps=9.312
CHECK c=H1 run=B what=bch compared=400 mismatches=0 fe=0 undet=0 fails=0
...                                            (H2, H3, S1, S2, S3)
RESULT conds_run=6 mismatches=0 errors=0 result=PASS
LDPCBASE END
```
- 보드에서 기대하는 것: 기능 줄(`CODE`, `TAB`, `CHECK`, `RESULT`)은 위와 같은 값(hash, iters, fe), 시간 줄만 다름. `CHECK`의 `fe`와 `iters`는 조건마다 PC와 같아야 한다(H1~S2 fe 0, S3 fe 3; iteration 합 H1 421, H2 709, H3 1074, S1 565, S2 701, S3 1063. `NF_MAX`를 줄이면 달라짐).

### 로그 해석
```
python3 -I <repo>/fpga/sw/tools/parse_log.py [--csv k.csv] uart_o2.log [uart_o3.log]
```
조건별 ms/frame, decoder 비중, us/iteration, Mbps, float ms/frame, kernel 비중 표, Amdahl 입력(f_A, f_B), BCH 단계 시간, 마지막 줄 `PARSE ... result=PASS|FAIL|INCOMPLETE`. 부팅 메시지와 앞선 불완전 실행은 무시하고 마지막 BEGIN~END 블록을 읽는다.

## 돌려받을 것과 놓을 위치
- `fpga/results/uart_o2.log`, `uart_o3.log`: 터미널 로그 전체(BEGIN 앞의 부팅 메시지가 섞여도 됨).
- 사용한 Vitis 버전, XSA 출처(어느 프로젝트의 것인지), `DEFS`를 바꿨다면 그 값.
- 스크립트가 WARNING(lscript 패턴)이나 오류를 냈다면 그 출력.

## 메모리
### 사용량 [측정, PC 호스트 빌드]
| 항목 | 크기 | 근거 |
|---|---|---|
| model 메모리(arena 사용량) | 1,376,400 B(약 1.31 MB) | `MEM arena_used`, 64비트와 `-m32` 같음. code(CSR 표), 고정소수점 decoder, float decoder(edge당 double 2개 = 559 KB), BCH 표 |
| arena(정적 `.bss`) | 8 MB(`ARENA_BYTES`) | 여유 6배. DDR 1 GB에서 문제없음 |
| 그 밖 `.bss` | 약 270 KB | frame 버퍼(`bench.c` 138 KB), `bch.c`의 정적 위치 표 128 KB |
| 코드 + 상수(text, rodata) | 약 120 KB(x86-32 기준) | 기대값과 표 헤더 포함. ARM에서 비슷한 크기 [추정] |
| 스택 | 가장 깊은 경로 약 34 KB | `-fstack-usage`(-m32): `enc_qc` 32,896 B(`lam[64][512]` 지역 배열), `dref_decode` 16,464 B, `run_b` 1,680 B, `bch_bm` 1,664 B. 경로 main → bench_cond → run_p → gen_frame → enc_qc [계산] |
| 힙 | 0 | 프로그램과 model은 malloc을 부르지 않는다(`PLAT_ARENA`) |
- 링커 설정: `STACK 0x40000`(256 KB, 필요의 약 7배), `HEAP 0x10000`. BSP 기본 스택(0x2000 = 8 KB)으로는 `enc_qc`에서 넘친다. 그래서 스크립트가 STACK을 0x20000 미만으로 받지 않는다.

## Vitis Unified (2024.1 이후)
XSCT 스크립트는 Vitis classic 명령이다. Unified에서는 손으로: (1) XSA로 platform(standalone, ps7_cortexa9_0, stdin/stdout `ps7_uart_1`) (2) 빈 C application (3) `fpga/sw/src/*.c, *.h`(`bplat_host.c` 제외), `fpga/sw/expect/exp_nb.h`, `model/src/*.c, *.h`를 app의 `src/`로 복사 (4) 컴파일 옵션 `-O2 -mfpu=neon -mfloat-abi=hard -ffp-contract=off`, 심볼 `PLAT_ARENA`, `BUILD_OPT=2`, 링크 `-lm` (5) linker script의 stack 0x40000, heap 0x10000 (6) 빌드, JTAG 실행. 이 절차는 실행해 보지 않았다.

## 호스트 테스트 (이 서버에서 가능)
```
make -C fpga/sw/test test        # 마지막 줄 HOSTTEST RESULT: PASS (20항목, 약 1분)
make -C fpga/sw/test gen         # 기대값 재생성 (model/src나 nb.cfg가 바뀌었을 때만)
```
1. 저장소의 기대값 = 새로 생성한 값. 2. 기대값 = `model/tools/fer`의 같은 frame 결과(6조건, 고정소수점/float의 frame 오류, undetected, iteration 합, BCH frame 오류). 3~4. 64비트, `-m32` 전체 실행 PASS, 두 로그의 기능 줄 동일. 5. 기대값 5곳 변조 → mismatch 정확히 9, FAIL. 6. LLR 표 변조(hash 유지) → `TAB c=S1 status=corrupt`, FAIL. 7. code 표 변조 → `CODE status=corrupt`, FAIL. 8. frame 수 축소 옵션. 9. 파서(잘린 로그, 부팅 잡음, kernel 시간 변조, CSV). 10. `bplat_xil.c` stub 헤더 문법 검사. 11. XSCT stub 검사(15 시나리오). 12. 스택과 arena(정보).

## 미검증 항목 (UNVERIFIED)
1. ARM 컴파일 자체(arm-none-eabi-gcc, `-std` 기본값). `model/src`는 C99 `-pedantic`으로 PC에서 경고 없이 컴파일되고 32비트(-m32)에서 같은 결과다.
2. Xilinx API와 레지스터 접근: `XTime_GetTime`, `COUNTS_PER_SECOND`, `Xil_DCacheFlush`, `outbyte`, global timer 시작(0xF8F00208), PMU 설정(PMCR, PMCNTENSET), FPSCR flush-to-zero 해제, `PLAT`의 SCTLR/L2 레지스터 읽기. llm-pim-soc baseline과 같은 접근이며 그쪽도 아직 보드 실행 전이다.
3. XSCT 명령: `platform create`의 domain 이름, BSP의 UART instance 이름(`ps7_uart_1`), app template 이름, `app config`의 키 이름(`define-compiler-symbols`, `linker-misc`), `lscript.ld`의 패턴, JTAG target filter 문자열.
4. float 참조 decoder(`dec_ref`, double)가 ARM VFP에서 PC와 bit가 같은지. 고정소수점 경로와 BCH는 정수만 쓰므로 해당 없음.
5. 시간 추정 전부([추정] 표시). 특히 PC 대비 16~31배라는 비.
6. 스택 요구: `-fstack-usage`는 x86-32 값이다. ARM의 frame 크기는 다를 수 있다(지역 배열이 대부분이라 비슷할 것으로 [추정]).
7. 출력 형식의 115200 baud 처리 시간(로그 약 25 KB) [추정] 2초.
