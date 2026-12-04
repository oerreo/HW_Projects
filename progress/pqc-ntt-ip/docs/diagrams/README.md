# docs/diagrams

이 디렉토리의 그림 목록과 재생성 방법. Mermaid 문서(`00_hierarchy.md`, `l0_*.md`, `l2_ntt_ctrl.md`, `l3_ntt_core.md`)는 각 파일 머리에 출처가 있다.

## draw.io: architecture와 pipeline (2026-12-04, RTL commit `0ac9403`)

스킬 `hw-arch-drawio`(architecture)와 `hls-pipeline-drawio`의 그림 규칙(pipeline)으로 만들었다. `.drawio`는 손으로 고치지 않고 `gen/*.py`(spec)를 고쳐 다시 생성한다. RTL이 바뀌면 같은 커밋에서 그림도 고친다.

| 파일 | 내용 |
|---|---|
| `architecture.drawio` | 페이지 1 = 보드 위 전체 구조, 2..12 = 모듈별 내부 구조 |
| `pipeline.drawio` | 블록 단위, 기능 단위, cycle 단위(hand RTL, Catapult HLS) |
| `svg/architecture_p<N>.svg`, `svg/pipeline_p<N>.svg` | 페이지별 SVG |
| `gen/arch.py`, `gen/pipe.py` | 생성 스크립트(spec). 라이브러리는 저장소의 `.claude/skills/hw-arch-drawio/scripts/`를 상대 경로로 import |

### architecture.drawio

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 top | PS7(ARM, M_AXI_GP0, UART1, FCLK), DDR, axi_ic, rst_ps7, `pqc_ntt_axi_top`의 `u_axil` / `u_csr` / `u_core` 배선, 레지스터 맵 | `rtl/l4/pqc_ntt_axi_top.sv`, `fpga/vivado/create_project.tcl`, `fpga/vivado/src/pqc_ntt_axi_bd.v` |
| 2 axil_slave | AW / W / AR 1-entry buffer, write / read perform, B / R 응답 | `rtl/l4/axil_slave.sv` |
| 3 pqc_ntt_csr | 주소 decode, start_acc, 스트림 handshake, done_sticky, ERR, CYCLES, read mux | `rtl/l4/pqc_ntt_csr.sv` |
| 4 ntt_core | `u_ctrl`, `u_bank0` / `u_bank1`, `u_rom`, `u_bfu`와 datapath glue(A0..B1, R0 / R1, bfu 입력 mux, wdata_a mux) | `rtl/l3/ntt_core.sv` |
| 5 ntt_ctrl | FSM, counter, NTT / INTT 주소 생성, basemul program, issue stage, delay line(ex_dl, rom_dl, wb_dl), bank port decode | `rtl/l2/ntt_ctrl.sv` |
| 6 memory | `coef_ram`(256 x 12 TDP, port별 process, no-change read data), `zeta_rom`(ZETA_T, GAMMA_T, K2_C, kind mux, data_q) | `rtl/l2/coef_ram.sv`, `rtl/l2/zeta_rom.sv` |
| 7 bfu | pre(add / sub), PRE_REG, mod_mul, delay line, post(add / sub, half), OUT_REG, valid chain (SHARE_ADDSUB = 0) | `rtl/l1/bfu.sv` |
| 8 mod_mul, L0 | 곱셈기, MUL_REG, `mod_red` ALGO 분기, `mod_add` / `mod_sub` / `mod_half` | `rtl/l0/mod_mul.sv`, `mod_red.sv`, `mod_add.sv`, `mod_sub.sv`, `mod_half.sv` |
| 9..12 mod_red_* | Barrett, MONT12, SHIFTADD, K2RED 각 단계와 비트폭, mid reg(PIPE = 2) / out reg(PIPE >= 1) 위치 | `rtl/l0/mod_red_barrett.sv`, `mod_red_mont12.sv`, `mod_red_shiftadd.sv`, `mod_red_k2red.sv` |

### pipeline.drawio

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 block | AXI DIN / DOUT 경로, ntt_core datapath, 다항식 곱 op 순서와 op별 cycle(L = 0) | `rtl/l4`, `rtl/l3`, `rtl/l2`, `docs/spec/arch.md`, `docs/spec/l4_axi.md`(측정값) |
| 2 function | NTT(CT) / INTT(GS) butterfly, BASEMUL 5 op / 7 op, mod_mul, LOAD, UNLOAD, AXI 접근의 단계 | `rtl/l2/ntt_ctrl.sv`(bm_op), `rtl/l1/bfu.sv`, `rtl/l0/mod_mul.sv` |
| 3 cycle RTL | butterfly stream L = 0과 L = 5, layer 경계, BASEMUL L = 0 / L = 1, UNLOAD, AXI DIN write (한 칸 = 한 clock, 연속 iteration을 II만큼 밀어 그림) | `rtl/l2/ntt_ctrl.sv` 머리 주석의 I / E / W 타이밍, `rtl/l4/axil_slave.sv` |
| 4 cycle HLS | Catapult `mod_mul` CCORE p2 빌드: fpga 4종 공통, asic ALGO별 c-step 연산 배치 | `hls/l0/out/mod_mul_*_p2/cycle.rpt`, `hls/l0/run/.../schedule.gnt`(로컬 Catapult 프로젝트, 커밋 안 됨) |

수치 구분: cycle 수 중 "measured"는 `arch.md` / `l4_axi.md`에 기록된 시뮬레이션 실측, `[calc]`는 같은 문서의 식으로 계산한 값이다. HLS 페이지의 수치는 Catapult 추정이며 합성 결과가 아니다.

## 재생성

`docs/diagrams`에서 실행한다(공용 서버에서는 `.claude/rules/process-privacy.md`대로 job 파일로 실행).

```sh
python3 gen/arch.py architecture.drawio
python3 gen/pipe.py pipeline.drawio
S=../../../../.claude/skills/hw-arch-drawio/scripts
python3 $S/export_pages.py architecture.drawio svg --fmt svg
python3 $S/export_pages.py pipeline.drawio svg --fmt svg
# 렌더링 확인용 PNG(커밋하지 않음): 출력 디렉토리를 저장소 밖으로
python3 $S/export_pages.py architecture.drawio <scratch dir>
```

`export_pages.py`는 `drawio-cli`(headless draw.io)를 페이지마다 한 번씩 순차로 호출한다.
