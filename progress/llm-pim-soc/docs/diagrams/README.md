# docs/diagrams

이 디렉토리의 그림 목록과 재생성 방법. Mermaid 문서(`00_hierarchy.md`, `l*_*.md`, `system_overview.md`, `sw_executor.md` 등)는 각 파일 머리에 출처가 있다.

## draw.io: architecture와 pipeline (2026-12-04, commit `721e4a9`)

스킬 `hw-arch-drawio`(architecture)와 `hls-pipeline-drawio`의 그림 규칙(pipeline)으로 만들었다. `.drawio`는 손으로 고치지 않고 `gen/*.py`(spec)를 고쳐 다시 생성한다. RTL이나 `fpga/sys/sw`가 바뀌면 같은 커밋에서 그림도 고친다.

| 파일 | 내용 |
|---|---|
| `architecture.drawio` | 페이지 1 = block design과 두 빌드(A, P), 2..5 = L4 top과 IP 공용 틀, 6..18 = IP top과 하위 모듈, 19 = ARM 시스템 프로그램 |
| `pipeline.drawio` | 블록 단위(token 하나의 forward), 기능 단위(IP별 호출 하나), cycle 단위(GEMV, attention, vec) |
| `svg/architecture_p<N>.svg`, `svg/pipeline_p<N>.svg` | 페이지별 SVG |
| `gen/arch.py`, `gen/pipe.py` | 생성 스크립트(spec). 라이브러리는 저장소의 `.claude/skills/hw-arch-drawio/scripts/`를 상대 경로로 import |

### architecture.drawio

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 system | ps7(ARM, M_AXI_GP0, S_AXI_HP0..3, FCLK), DDR, ic_ctrl, ic_hp0..3, rst_ps7, sys_0 안의 u_xbar와 빌드 A / P의 IP 배치, slot 주소와 ID | `fpga/sys/create_project.tcl`, `fpga/sys/src/sys_a_bd.v`, `sys_p_bd.v`, `rtl/l4/sys_a_top.sv`, `sys_p_top.sv`, `docs/spec/system.md` 1.2~1.4 |
| 2 sys tops | sys_a_top, sys_p_top: u_xbar slot, u_ga / u_pi / u_at / u_ve와 parameter, HP 채널 묶음(tie-off 포함) | `rtl/l4/sys_a_top.sv`, `sys_p_top.sv`, `system.md` 1.7 |
| 3 axil_xbar | AW / W / AR accept, slot decode, write / read issue, B / R return(REG 1), 빈 slot 응답 | `rtl/l4/axil_xbar.sv` |
| 4 IP frame | 모든 L3 IP의 공용 틀: axil_slave, &lt;ip&gt;_csr(register file, call state, descriptor 검사, 카운터, ERR), core, engine. IP별 CSR 차이 표 | `rtl/l1/axil_slave.sv`, `rtl/l3/*_csr.sv`, `arch.md` 7.2 |
| 5 axi engines | axi_rd_eng(command, burst split, AR issue, u_binfo, u_rbuf), axi_wr_eng(u_wbuf, unc_q, AW issue, u_wq, W, u_bq) | `rtl/l1/axi_rd_eng.sv`, `axi_wr_eng.sv`, `hierarchy.md` 3.6 |
| 6 gemv_acc_top | slice(command sequencer, u_rd, read stream router, u_core), y merge, u_am, packer, u_wr, completion | `rtl/l3/gemv_acc_top.sv`, `docs/spec/gemv_acc.md` |
| 7 gemv_core | FSM, counters와 credit, cfg, x lane mask, u_xbuf, beat stage, u_mac(mac_row / dotp), wm_dl, u_scale(gemv_scale), u_yfifo | `rtl/l2/gemv_core.sv`, `rtl/l1/mac_row.sv`, `rtl/l0/dotp.sv`, `rtl/l1/gemv_scale.sv` |
| 8 pim_top | pim_csr(push 검사), u_cfifo, run control, u_core, u_rd, packer, u_wr, run end, 명령 128비트 필드 | `rtl/l3/pim_top.sv`, `rtl/l3/pim_csr.sv`, `docs/spec/pim.md` |
| 9 pim_core | u_ctrl, read stream router, u_gb, u_bank[0..3], gather mux, u_scale, u_yfifo | `rtl/l2/pim_core.sv` |
| 10 pim_ctrl | state_q(S_IDLE, S_LDATA, S_LFILL, S_XDATA, S_MAC), command regs, u_lmul, LDW word assembly, WRGB, MAC schedule, gather delay line, gather | `rtl/l1/pim_ctrl.sv` |
| 11 pim_bank+gb | pim_bank(u_ram 4096 x 144, wm tag, u_mac, MAC_REG), pim_gb(u_lo / u_hi, 반쪽 word 유효 비트) | `rtl/l1/pim_bank.sv`, `rtl/l1/pim_gb.sv` |
| 12 attn_top | attn_csr, engine(head sequencer es_q, u_rd, q assembly, u_core), KV_SRC 1 u_kvr / KV_SRC 0 u_kvs, KVW 경로, write arbiter, packer, u_wr | `rtl/l3/attn_top.sv`, `docs/spec/attn.md` |
| 13 attn_core | pass FSM st_q, cfg, u_score, u_pbuf, u_vbuf, u_exp, sum_q / g_q, u_div, u_vacc, u_ofifo | `rtl/l2/attn_core.sv` |
| 14 attn leaves | attn_score(stage A~D), exp_unit + lut_lerp EXP2N, attn_vacc(stage 1~6)의 단과 비트폭 | `rtl/l1/attn_score.sv`, `exp_unit.sv`, `rtl/l0/lut_lerp.sv`, `rtl/l1/attn_vacc.sv` |
| 15 kv source | kv_store(word packing 210비트, g_ram, g_port, u_f), kv_rd(request, command generator, data path, output regs) | `rtl/l2/kv_store.sv`, `rtl/l2/kv_rd.sv` |
| 16 vec_top | vec_csr, read / write sequencer, u_rd, u_core, packer(PK_Q, PK_S, PK_A, PK_D), u_wr, run end | `rtl/l3/vec_top.sv`, `rtl/l3/vec_csr.sv`, `docs/spec/vec.md` |
| 17 vec_core | call state, unpacker, u_buf(공유 front buffer), u_rms, u_swi, actq 입력 mux, u_aq, u_am | `rtl/l2/vec_core.sv` |
| 18 vec fronts | rms_front, swi_front, actq_core의 상태와 데이터패스 | `rtl/l1/rms_front.sv`, `swi_front.sv`, `actq_core.sv`, `rtl/l0/rsqrt_nr.sv`, `udiv_seq.sv` |
| 19 sw executor | sys_main -&gt; sbench -&gt; lm_h_forward_x -&gt; sx_exec(category, barrier, guard, IP call) -&gt; drv_* -&gt; drv_com -&gt; hal, cache 규칙과 옵션 비트 | `fpga/sys/sw/*.c`, `hal.h`, `scfg.h`, `ipregs.h`, `model/src/fwd_h.c`, `system.md` 2 |

### pipeline.drawio

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 block | token 하나의 kernel 순서(EMBED, layer별 attention / FFN, final RMSNORM, cls, ARGMAX)와 mask 비트별 IP, 빌드 A / P의 호출 방식(DEFER_AT, PIM_BATCH, WRGB_SKIP, FUSE_AM, KVW), token당 PL cycle | `model/src/fwd_h.c`, `fpga/sys/sw/sx_exec.c`, `scfg.h`, `system.md` 1.2, 2.2, 4.4 |
| 2 function | gemv_acc_top 호출, pim_top run과 LDW, attn_top ATTN과 KVW, vec_top RMSNORM, ARM 드라이버 호출의 단계 | `rtl/l3/*_top.sv`, `*_csr.sv`, `rtl/l2/*_core.sv`, `rtl/l1/pim_ctrl.sv`, `fpga/sys/sw/drv_com.c` |
| 3 cycle GEMV | gemv_core weight beat(II 1)와 row tail(II = 1 + ceil(n/8)), pim_bank word(II 1), pim_core gather(bank당 1 cycle) | `rtl/l2/gemv_core.sv`, `mac_row.sv`, `dotp.sv`, `gemv_scale.sv`, `pim_bank.sv`, `pim_ctrl.sv`, `pim_core.sv` |
| 4 cycle ATTN | attn_core P1(attn_score), P2(exp_unit), P3(attn_vacc), hs 8에서 위치당 1 cycle | `rtl/l2/attn_core.sv`, `attn_score.sv`, `exp_unit.sv`, `lut_lerp.sv`, `attn_vacc.sv` |
| 5 cycle VEC | actq_core QUANT, rms_front P4, swi_front A / B | `rtl/l1/actq_core.sv`, `rms_front.sv`, `swi_front.sv`, `lut_lerp.sv` |

cycle 그림의 한 칸은 한 clock이고 칸 끝에 레지스터가 있다(PIPE parameter는 빌드 기본값: DOT_PIPE 2, SCALE_PIPE 3, SH_PIPE 1, RS_PIPE 1, LUT_PIPE 2). 연속 iteration 3개를 II만큼 밀어 그렸다. 단 배치는 각 RTL의 PIPE별 레지스터 위치와 LATENCY 식에서 읽었다.

수치 구분: cycle 수 중 "measured"는 `gemv_acc.md` 5, `pim.md` 6, `attn.md` 6, `vec.md` 6, `system.md` 4.4에 기록된 Questa 시뮬레이션 값(AXI 메모리 모델 latency 1, stall 없음)이고 보드 값이 아니다. `[calc]`는 같은 문서의 직선 맞춤이나 합으로 계산한 값이다. 자원(BRAM, DSP)과 timing은 합성하지 않았으므로 그리지 않았다.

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
