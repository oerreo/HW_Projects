# tb/dpi: golden model DPI-C 연결 (N4-0)

- `gdpi.c`: `model/src/gapi.h`의 얇은 wrapper. 자체 연산은 없고 파일 읽기(QC 표, TLC parameter 표)와 SV open array ↔ C 버퍼 복사만 한다.
- `gdpi_pkg.sv`: import 선언과 상수(`G_N` 등 `gd_info` 키, trace 종류 `G_LI..G_LO`, `DF_*`).
- 빌드: cfg에 `DPI=1`이면 `sim/run.sh`가 Questa의 gcc로 `model/src/{plat,rng,code,enc,dec_fix,chan,sense,llr,gapi}.c`와 `gdpi.c`를 `dpi.so`로 만들고 `vsim -sv_lib dpi`로 올린다(인자 파일 `g.f`, 상대 경로).
- 연결 시험: `tb_dpi_smoke.sv`(`sim/tests/dpi_smoke.cfg`): t8 code의 golden decoder 전체를 DPI로 8 frame 돌려 native C 값(`model/tests/tn4.c`의 `DPIREF` 줄)과 비교. golden이나 frame 생성이 바뀌어 `DPIREF`가 바뀌면 TB의 `REF` 표를 같이 고친다.
- ROM 대조: `tb/rom_chk/tb_rom_chk.sv`(`sim/tests/rom_chk_<code>.cfg`)가 생성 package를 DPI golden 표에서 다시 계산한 값과 비교.

## 규약
- 핸들: `gd_open(qc 표 경로)` → `chandle`(code + decoder 설정, 기본 = IP1 형식 (6,7,8) NMS 12/16 ET-A 20 EXACT). `gd_ch_open(TLC 표 경로, ...)` → 채널 핸들. 경로는 `sim/<test>/` 기준 상대 경로(`../../model/code/qc_t8.txt`, `../../data/params/tlc_cui2021.txt`).
- 배열: SV 동적 배열(또는 고정 unpacked)을 호출자가 크기만큼 잡는다. `byte` = int8 LLR 또는 0/1 bit, `shortint` = int16 lane 값, `int` = 열 번호/상태. 출력 배열은 `inout`. 배열이 작으면 -1을 돌려주고 건드리지 않는다.
- 크기: n = `gd_info(g, G_N)`, k = `G_K`, m = `G_M`, Z = `G_Z`, dc = layer의 열 수(`gd_layer_cols` 반환값), layer 배열 = Z x dc(check i의 edge j가 `[i*dc + j]`, edge 순서 = 현재 순서).
- iteration 번호는 trace에서 0부터(`it`), 상태 레코드의 `iters`는 사용한 iteration 수(1부터).

## 함수와 다음 단계에서 쓸 곳
| 함수 | 반환 / 출력 | 쓸 단계 (hierarchy.md 2절) |
|---|---|---|
| `gd_open`, `gd_close`, `gd_cfg`, `gd_cfg_default`, `gd_info`, `gd_shift`, `gd_layer_cols` | 문맥, 설정, code 크기, shift 표 | 전부 |
| `gd_cfg_order(g, L, cols)`, `gd_layer_order` | (G4) layer L의 edge 순서를 RTL ROM 순서(`ldpc_code_pkg::RD_COL`)로. L = -1이면 오름차순 | N4-3 array, N4-6 core(idx까지 bit-exact) |
| `gd_shift_fwd(Z, s, blk, lane)`, `gd_shift_inv` | lane[i] = blk[(i + s) mod Z]와 역 | N4-1 `cyc_shift` |
| `gd_cnu(g, dc, a, rold, q, st[5])` | 한 check의 phase 1: Q, {f1, f2, idx, sgn, par} | N4-2 `cnu_lane` |
| `gd_rsel(f1, f2, idx, sgn, sq, j)`, `gd_app_upd(g, a, rold, q, rnew)`, `gd_corr(g, m)` | R 선택, APP 갱신(AUPD 규칙), 보정 f(m) | N4-2 `vnu_lane` |
| `gd_decode_trace`, `gd_tr_layer`, `gd_tr_lane(g, it, L, kind, j, v[Z])`, `gd_tr_cn` | layer별 LI/Q/ROLD/RNEW/LO, check 상태 | N4-3 `cnu_array`/`vnu_array`, N4-6 core monitor |
| `gd_tr_iter(g, it, app[n], hard[n])` | iteration 끝 APP(자연 순서)와 hard. RTL APP 메모리와 비교할 때는 열 c를 `UNL_SH[c]`만큼 되돌림 | N4-6 |
| `gd_syndrome_vec(g, x[n], s[m])` | (G1) check별 syndrome bit, 반환 = 불만족 수 | N4-5 `et_unit`(S 레지스터), N4-6 |
| `gd_tr_par(g, it, L, par[Z])`, `gd_tr_etb(g, it, st[4])` | (G3) layer별 par, iteration 끝 {etb_sat, etb_chg, 그 iteration hchg, 누적 hchg} | N4-5 `et_unit`(ET-B, hchg) |
| `gd_decode(g, llr, hard, iters, synd)`, `gd_hchg(g)` | codeword 결과 hard, iters, ok(반환), nunsat(= synd), (G2) hchg | N4-6 core, N4-8 top |
| `gd_pack_bits(bits, n, bytes)`, `gd_status(iters, ok, nunsat, hchg, sat, w0, w1)` | (G6) DDR hard byte image, 상태 word 2개 | N4-7 `out_pack`, N4-8 top |
| `gd_llr_sat(x, wc)`, `gd_llr_sat_vec(in, n, wc, out)` | (G7) 범위 밖 LLR 포화, 범위 밖 개수 | N4-7 `llr_load`, N4-8 |
| `gd_encode(g, u, cw)`, `gd_ch_open`, `gd_ch_close`, `gd_frame(g, h, seed, stream, zero_cw, u, cw, q, llr)`, `gd_hash(b, n)` | encoder, 채널 frame(`tools/fer.c`와 같은 frame), FNV-1a 32 | N4-6, N4-8 입력 생성과 비교 |
| `gd_ch_info(h, what)`(`CH_NPT`, `CH_NREG`, ...), `gd_ch_reg(h, q)`, `gd_ch_llr(h, q)`, `gd_ch_lut(h, r)` | (N4-11) 채널 표: grid 점 수, read region 수, `map[q]`, `full[q]`(`llr_map`), `lut[r]`(`llrlut_t.lut`). 범위 밖 index는 -1 / -128 | N4-11 `llr_gen`, top 형식 1, 2 |
| (파일) `model/build/rom/ev_<scenario>.txt` | 스케줄 사건 목록(cycle별 읽기/쓰기 주소), 형식 `model/README.md` "ROM 생성기" | N4-4 `dec_ctrl` |
