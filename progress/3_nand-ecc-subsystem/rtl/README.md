# rtl: IP1 (LDPC decoder) RTL

계층과 모듈 경계의 원본은 `docs/spec/hierarchy.md`, 구조 결정은 `docs/spec/ip1_arch.md`.

| 디렉토리 | 내용 |
|---|---|
| `pkg/` | `ldpc_pkg.sv`: 형식 parameter(W_CH, W_M, W_A, NMS_NUM, AUPD)와 공통 상수(N4-0) |
| `gen/` | `model/tools/romgen.py`가 만든 code별 ROM package `ldpc_code_pkg_<m128/s32/t8>.sv`(package 이름은 모두 `ldpc_code_pkg`, 파일 목록으로 하나를 고름)와 같은 내용의 ROM text. 손으로 고치지 않는다(`make rom` in `model/`, 형식은 `model/README.md` "ROM 생성기"). `make test`가 최신인지 검사 |
| `l0/`, `l1/` | leaf와 L1 모듈. `l0/dec_rom.sv`, `l1/dec_ctrl.sv`는 `ldpc_code_pkg`를 import하므로 파일 목록에 code package 하나가 필요하다(lint는 m128) |
| `l2/` | `ldpc_dec_core.sv`: decoder core(N4-6). `dec_ctrl`, `ram_sdp` x 5, 읽기 `cyc_shift`, `cnu_array`, `vnu_array`, P < Z 쓰기 역회전 `cyc_shift`, `et_unit`의 인스턴스와 배선, 그리고 결과 레코드 control. `ldpc_code_pkg` import |

## 다른 프로젝트에서 복사한 파일 (N4-0, 2026-11-30)
같은 워크스페이스의 자작 코드(`progress/2_llm-pim-soc`)에서 복사했다. 각 파일 첫 줄에 출처와 원본 commit을 적었고 그 한 줄 외에는 바꾸지 않았다. 원본의 단독 TB도 함께 복사해 이 프로젝트의 회귀(`./sim/run.sh all`)에서 원본과 같은 run으로 다시 통과시켰다.

| 파일 | 원본 (`progress/2_llm-pim-soc/`) | 원본 commit | 수정 |
|---|---|---|---|
| `l0/sync_fifo.sv` | `rtl/l0/sync_fifo.sv` | dd4bf92 (2026-11-19) | 없음(첫 줄 출처 주석만) |
| `l0/ram_sdp.sv` | `rtl/l0/ram_sdp.sv` | dd4bf92 (2026-11-19) | 없음. BRAM 강제(`ip1_arch.md` 4.6)가 필요해지면 `STYLE` parameter를 추가하고 TB를 다시 돌린다 |
| `l1/axi_rd_eng.sv` | `rtl/l1/axi_rd_eng.sv` | dd3912e (2026-11-19) | 없음 |
| `l1/axi_wr_eng.sv` | `rtl/l1/axi_wr_eng.sv` | e9575ba (2026-11-19) | 없음 |
| `l1/axil_slave.sv` | `rtl/l1/axil_slave.sv`(원래 pqc-ntt-ip에서 온 것) | e9575ba (2026-11-19) | 없음 |

TB 쪽(같은 방식, 첫 줄 출처 주석만): `tb/sync_fifo`, `tb/ram_sdp`(dd4bf92), `tb/axi_rd_eng`, `tb/axi_wr_eng`, `tb/axil_slave`, `tb/common/axil_bfm.sv`(e9575ba), `tb/common/tb_util_pkg.sv`(4c2d053), `tb/common/axi_mem_slave.sv`(8297808), `sim/tests/<위 5개>.cfg`(첫 줄 주석만), `sim/common/batch.do`(그대로), `sim/run.sh`(수정 있음: 파일 머리 주석에 목록).
- 복사한 RTL과 TB 머리 주석의 `hierarchy.md`, `arch.md` 등 문서 참조는 원본 프로젝트의 문서를 가리킨다.
