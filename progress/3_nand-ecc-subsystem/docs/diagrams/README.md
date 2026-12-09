# docs/diagrams

이 디렉토리의 그림 목록과 재생성 방법. Mermaid 문서(`c_model.md`, `system_plan.md`, `ip1_plan.md`, `ip1_core.md`, `ip1_top.md`, `fer_csr_run.md`)는 각 파일 머리에 출처와 시점이 있다.

## draw.io: architecture와 pipeline (2026-12-08, commit `e76caf3`)

스킬 `hw-arch-drawio`(architecture)와 `hls-pipeline-drawio`의 그림 규칙(pipeline)으로 만들었다. `.drawio`는 손으로 고치지 않고 `gen/*.py`(spec)를 고쳐 다시 생성한다. RTL이 바뀌면 같은 커밋에서 그림도 고친다.

| 파일 | 내용 |
|---|---|
| `architecture.drawio` | 페이지 1 = 시스템 빌드 A(IP1, IP2, IP3, PS7 포트, interconnect, DDR), 2..11 = IP1 top과 하위 모듈(IP2 `llr_gen` 포함), 12..13 = 공용 버스 모듈, 14..17 = IP3 top과 하위 모듈, 18 = L0 leaf, 19..22 = IP5 채널 에뮬레이터, 23..28 = FER loop top과 하위 모듈, 29 = 시스템 빌드 F(`fer_top`, PS7 GP0와 IRQ) |
| `pipeline.drawio` | 블록 단위(encode -> channel -> LLR 생성 -> decode), 기능 단위(호출 하나, codeword 하나), cycle 단위(core pipeline, layer/iteration 스케줄, 입출력과 encoder) |
| `svg/architecture_p<N>.svg`, `svg/pipeline_p<N>.svg` | 페이지별 SVG |
| `gen/arch.py`, `gen/pipe.py` | 생성 스크립트(spec). 라이브러리는 저장소의 `.claude/skills/hw-arch-drawio/scripts/`를 상대 경로로 import. `gen/pipe.py`는 `docs/spec/ip1sched.txt`를 읽는다 |

### architecture.drawio

수치 기준은 기본 빌드(code m128: MB 8, NB 72, Z 128, E 273; P = Z = 128, W_CH 6, W_M 7, W_A 8, IDX_W 6, QD 64, SH_PIPE 1, ET_LAT 3, LPB 16)이고, 비트폭은 RTL 식과 그 값(`[P*W_CH = 768]`)으로 적었다.

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 system (build A) | ARM, PS7 포트(M_AXI_GP0, S_AXI_HP0/HP1, IRQ_F2P[1:0], FCLK/reset), PL interconnect(`ic_ctrl` 1 -> 2, `ic_hp0`/`ic_hp1` 1 -> 1, `irq_cat`), DDR, IP3 `ldpc_enc_top`(= `enc_0`), IP1 `ldpc_dec_top`(= `dec_0`, 안의 IP2 `llr_gen`). **PS7, interconnect, 인터럽트, 주소는 `fpga/sys/create_project.tcl`(BUILD=A) 기준이며 Vivado에서 만들어 보지 않았다(보드 미검증, 그림에 표시).** IP 포트와 폭은 RTL에서 | `rtl/l3/ldpc_dec_top.sv`, `ldpc_enc_top.sv`, `fpga/sys/src/ldpc_dec_bd.v`, `ldpc_enc_bd.v`, `fpga/sys/create_project.tcl`, `docs/spec/system.md` 1, `hierarchy.md` 1, 6, `ip1_arch.md` 8, `ip3_arch.md` 6 |
| 2 ldpc_dec_top | u_axil, u_csr, call control(rcmd_q, ndone_q, nrdy_q, 종료와 stall event), u_rd, u_lg, u_ld, u_satf, u_core, u_op, u_wr | `rtl/l3/ldpc_dec_top.sv`, `hierarchy.md` 3.5, `ip1_arch.md` 8.6, 8.7 |
| 3 ldpc_dec_csr | 주소 decode, descriptor 레지스터, LUT(lut_q), latch, 검사 단(cmul, 끝 주소), call state, ERR, 카운터, 결과, read mux | `rtl/l3/ldpc_dec_csr.sv`, `ip1_arch.md` 8.1, 8.2, 8.6, `ip2_arch.md` 3 |
| 4 ldpc_dec_core | u_ctrl, RAM 5개(u_llr, u_app, u_r, u_q, u_hd), u_rsh, rold_q, u_cnu, u_vnu, g_wrot(P &lt; Z), u_et, 결과 레코드 | `rtl/l2/ldpc_dec_core.sv`, `hierarchy.md` 3.4, `ip1_arch.md` 6.8 |
| 5 dec_ctrl | read pointer와 rd_go(R1~R4), read pipeline, F record, plan/write pipeline(R5), sb_q, qlive_q/qdef_q, credit, ET 판정 큐, codeword done | `rtl/l1/dec_ctrl.sv`, `ip1_arch.md` 6.2, 6.7 |
| 6 cnu_lane | cnu_array와 cnu_lane: d, mag, min1/min2 누산, 정규화, F 레지스터, q_o, par_any_o | `rtl/l1/cnu_array.sv`, `rtl/l0/cnu_lane.sv` |
| 7 vnu_lane | vnu_array와 vnu_lane: P2, R 선택, APP 갱신(AUPD), 출력 레지스터 | `rtl/l1/vnu_array.sv`, `rtl/l0/vnu_lane.sv` |
| 8 et_unit | 회전기(OTH개), popcount, S 레지스터, hchg/chg, ET-B bank, snapshot, 판정, nunsat | `rtl/l1/et_unit.sv`, `ip1_arch.md` 6.4, 6.4.1 |
| 9 llr_gen | 형식별 unpack, LUT, gearbox(lane 쌍) | `rtl/l1/llr_gen.sv`, `ip2_arch.md` 2, 4.2 |
| 10 llr_load | 포화, beat 위치와 반쪽 credit, 열 조립, 쓰기 단 | `rtl/l1/llr_load.sv`, `hierarchy.md` 3.3 |
| 11 out_pack | 레코드 FIFO, 레코드 control, hard RAM 읽기, u_unrot, pk_q, 출력 beat, done | `rtl/l1/out_pack.sv`, `ip1_arch.md` 4.5, 8.3 |
| 12 axil_slave | AW/W/AR 버퍼, wr_en/rd_en, B/R 응답 | `rtl/l1/axil_slave.sv`(llm-pim-soc에서 복사) |
| 13 axi engines | axi_rd_eng(command, burst split, AR issue, u_binfo, u_rbuf), axi_wr_eng(u_wbuf, unc_q, AW issue, u_wq, W, u_bq) | `rtl/l1/axi_rd_eng.sv`, `axi_wr_eng.sv`(복사) |
| 14 ldpc_enc_top | u_axil, u_csr, call control(rcmd_q, wcmd_q, wptr_q 등), u_rd, u_core, u_wr | `rtl/l3/ldpc_enc_top.sv`, `ip3_arch.md` 3.3, 6 |
| 15 ldpc_enc_csr | 주소 decode, descriptor, latch, 검사 단, call state, ERR, 카운터, read mux | `rtl/l3/ldpc_enc_csr.sv`, `ip3_arch.md` 6.1, 6.2 |
| 16 ldpc_enc_core | 열 조립(g_wide), 열 레지스터, 상태 S_IN/S_WAIT/S_PAR, u_acc, parity beat 선택, u_of | `rtl/l2/ldpc_enc_core.sv`, `ip3_arch.md` 3.2, 4 |
| 17 enc_acc | group phase, 행 shifter(NR개), lam_q, parity 망, last_o | `rtl/l1/enc_acc.sv`, `ip3_arch.md` 3.1 |
| 18 L0 leaves | cyc_shift, popcnt, sync_fifo, ram_sdp, dec_rom | `rtl/l0/*.sv` |
| 19 chan_emu_core | IP5 stream core: issue control, bit buffer, 상태 buffer, `xo_gen`, `ce_lane` x G, sideband 지연선(PL), pack, 출력 FIFO | `rtl/l2/chan_emu_core.sv`, `ip5_arch.md` 3.5, 4 |
| 20 xo_gen | 재귀(J XOR 트리), word pipeline(NST단), scrambler, valid pipeline | `rtl/l0/xo_gen.sv`, `ip5_arch.md` 3.1 |
| 21 ce_lane | `ce_state`, 탐색 6단, `ce_tmem` 읽기 포트, 출력 레지스터 | `rtl/l1/ce_lane.sv`, `rtl/l0/ce_state.sv`, `ip5_arch.md` 3.2, 3.4 |
| 22 ce_tmem | 쓰기 decode, 탐색 단별 `ram_sdp` 6개 | `rtl/l0/ce_tmem.sv`, `ip5_arch.md` 3.3 |
| 23 fer_top | `axil_slave` + `fer_csr` + `fer_loop` 배선(자기 로직 없음) | `rtl/l3/fer_top.sv`, `fer_arch.md` 10 |
| 24 fer_loop | `dp_gen` x 2, state FIFO, 인코더, `chan_emu_core`, `llr_gen`, `llr_load`, 디코더, `out_pack`, `fer_cmp`, loop 제어 | `rtl/l3/fer_loop.sv`, `fer_arch.md` 2, 2.4 |
| 25 fer_csr | 주소 decode, 설정 레지스터, LUT, 표 쓰기 포트, run 제어, ERR, shadow, 읽기 mux | `rtl/l3/fer_csr.sv`, `fer_arch.md` 10.1, 10.2 |
| 26 dp_gen | seed 단, A 단(상태), B 단(메시지) | `rtl/l1/dp_gen.sv`, `fer_arch.md` 2.2 |
| 27 sm_seed | digit-serial `rng_seed` | `rtl/l0/sm_seed.sv`, `fer_arch.md` 2.1 |
| 28 fer_cmp | join, popcount, frame 결과, 계수기, 정지 규칙 | `rtl/l1/fer_cmp.sv`, `fer_arch.md` 2.3, 3 |
| 29 system (build F) | ARM, PS7 포트(M_AXI_GP0, IRQ_F2P[0], HP 미사용), `ic_ctrl` 1 -> 1, 셸 `fer_0`(`fer_bd`) 안의 `fer_top`(`axil_slave`, `fer_csr`, `fer_loop`). **1쪽과 같이 PS7과 interconnect는 스크립트(BUILD=F) 기준, 보드 미검증.** 한 bitstream에 다 넣지 않는 이유(FER loop 62~85 % [추정])는 그림 메모 | `rtl/l3/fer_top.sv`, `fpga/sys/src/fer_bd.v`, `fpga/sys/create_project.tcl`, `docs/spec/system.md` 1.2, 1.3 |

- 1쪽과 29쪽(2026-12-09, N5-2 스크립트 기준): PS7 포트, interconnect, 인터럽트 연결, 주소는 `fpga/sys/create_project.tcl`과 `docs/spec/system.md` 1절에서 읽어 그렸고 Vivado에서 block design을 만들어 보지 않았다(`system.md` 12절 UNVERIFIED). IP 쪽 포트 이름과 폭은 RTL과 셸(`fpga/sys/src/*_bd.v`)에서 확인했다(셸의 `s_axi` 주소는 16비트, top에는 하위 12비트). 이전 1쪽의 IP5와 FER loop 점선 계획 상자는 지웠고 FER loop는 29쪽(빌드 F)과 23..28쪽에 있다. 19..28쪽의 출처는 2026-12-09 시점 RTL이다(커밋 id 없음, 각 페이지 머리 줄에 적음). 수치는 기본 빌드(G 10, WPS 4, OFD 16, DW 16, SFD 4, K 8192)이고 `[calc]`/`[measured]`는 `ip5_arch.md`, `fer_arch.md`의 표기를 따랐다.
- 합성하지 않았으므로 LUT, BRAM, timing 값은 그리지 않았다.

### pipeline.drawio

| 페이지 | 내용 | 근거 |
|---|---|---|
| 1 block | DDR batch 흐름(정보 비트 -> IP3 -> codeword image -> ARM 채널 모델 -> 입력 image -> IP2 -> IP1 llr_load, core, out_pack), FER loop(계획), codeword당 cycle | `ip1_arch.md` 6.5, 8.3, 8.6, `ip2_arch.md` 1, 2, `ip3_arch.md` 4 |
| 2 function | `ldpc_dec_top` DECODE 호출, core의 codeword 하나, `ldpc_enc_top` ENCODE 호출, `llr_gen` 입력 beat 하나의 단계 | `rtl/l3/*.sv`, `rtl/l2/*.sv`, `rtl/l1/dec_ctrl.sv`, `et_unit.sv`, `llr_gen.sv`, `llr_load.sv`, `out_pack.sv` |
| 3 cycle core | read path(II 1), unit 결과(F), write path(II 1), ET 판정(t + 3) | `rtl/l1/dec_ctrl.sv` pipeline offset, `cnu_lane.sv`, `vnu_lane.sv`, `et_unit.sv` |
| 4 cycle schedule | iteration 10의 layer별 read/write 구간(`docs/spec/ip1sched.txt`를 파싱), codeword 주기 276 N + 40의 분해 | `ip1sched.txt`(ip1calc.py 모델), `ip1_arch.md` 6.3, 6.5, 6.8 |
| 5 cycle IO | llr_load 열(LPB 16, II 8), out_pack 열(2 beat / 3 cycle), ldpc_enc_core 열(II 2)과 codeword 주기 146 | `rtl/l1/llr_load.sv`, `out_pack.sv`, `rtl/l2/ldpc_enc_core.sv`, `rtl/l1/enc_acc.sv`, `ip3_arch.md` 4.3 |

cycle 그림의 한 칸은 한 clock이고 칸 끝에 레지스터가 있다. 단 배치는 RTL의 레지스터 위치와 dec_ctrl의 offset(A = SH_PIPE + 2, B = 2)에서 읽었다. 4쪽의 막대는 칸이 아니라 cycle에 비례한 길이다(read/write 5 px, codeword 1.25 px, 5쪽 encoder codeword 8 px per cycle).

수치 구분: [calc]는 식 또는 `ip1calc.py` 모델 값(`ip1_arch.md` 6.3, 6.5, `ip2_arch.md` 4, `ip3_arch.md` 4.3)이고, [measured]는 스펙에 기록된 Questa 시뮬레이션 값(`ip1_arch.md` 6.8, 8.6, `ip3_arch.md` 4.3, 4.4; AXI 메모리 모델 latency 1, stall 없음)이며 보드 값이 아니다. out_pack의 2 beat / 3 cycle은 스펙대로 "RTL 구조에서 계산, 측정 안 함"으로 표시했다.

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
