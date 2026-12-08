# Decoder Player (`dec_player.html`)

IP1 decoder core `ldpc_dec_core`(`rtl/l2/ldpc_dec_core.sv`)가 codeword를 decode하는 동안의 RTL 시뮬레이션 trace를 cycle 단위로 재생하는 단일 HTML viewer다(N4-9).

## 여는 방법
`docs/viewer/dec_player.html`을 브라우저에서 바로 연다(`file://`). 외부 파일, 폰트, CDN, 네트워크 요청이 없다. 크기 약 0.6 MB(내장 JSON 약 0.57 MB). 라이트/다크는 OS 설정을 따르고 "테마" 버튼으로 바꿀 수 있다.

## 보여 주는 것
- **step 단위** (선택): 1 cycle / 읽기나 쓰기가 있는 cycle만 / iteration·판정 경계(codeword 시작, iteration 첫 읽기·첫 쓰기·마지막 쓰기, 판정, 중단, cw_done)만.
- **장면 2개**

| 장면 | run | code | codeword (decode 순서) | cycle 창 | step (cycle) |
|---|---|---|---|---|---|
| m128 | `ldpc_dec_core_m128` / `vt_m128` | m128 (Z 128, 8 x 72), P 128 | cw 0 `noise0`: 20 % 부호 오류, ET-A, 상한 3 -> 상한 정지(ok 0, nunsat 406). cw 1 `filt0`: ET-A, 상한 20 -> 4 iteration에서 ET 정지(ok 1), 추측 iteration 5 취소 | 72..2059 | 1,988 |
| t8 | `ldpc_dec_core_t8` / `vt_t8` | t8 (Z 8, 4 x 12), P 8 | cw 0 `filt0`: ET-A -> 3 iteration에서 ET 정지, 추측 iteration 4 취소. cw 1 `noise0`: ET-A, 상한 4 -> 상한 정지(ok 0, nunsat 5) | 12..364 | 353 |

  m128 장면은 상한 정지 뒤 다음 codeword를 바로 읽는 경우(R6), t8 장면은 'stop' 판정 뒤 추측 읽기를 버리고 다음 codeword로 가는 경우를 보여 준다. 두 run 모두 QD 64, SH_PIPE 1(A 3, B 2), ET_LAT 3, format (6,7,8), stall 없음(PROF 0).
- 화면
  - **base matrix 격자**(MB x NB, 0이 아닌 block과 shift 값): 이 cycle의 읽기 열과 쓰기 열, 같은 unit(layer)에서 이미 읽은 열과 쓴 열, scoreboard(R1)에서 pending인 열(격자 위 막대).
  - **Q ring**(QD slot): live slot, 해제 보류 slot(판정 전에 예측 plan된 쓰기의 slot), 다음 Q 쓰기 위치 qptr.
  - **현재 cycle**: 읽기 pointer(codeword, iteration, layer, slot, 열), 읽기의 출처(LLR buffer / APP RAM)와 추측 여부(판정 전 / 취소됨), 읽기가 없으면 대기 이유(입력 대기, R1 scoreboard, R3 Q ring, R4 F), 쓰기(codeword, iteration, layer, 열, rpos, hard 변화 수 = popcount(h ^ ha), hard 1 수, APP min/max, syndrome에 새 hard 삽입 여부), plan / P2 적재 / 보류 해제, scoreboard pending 수, Q ring 점유, F 상태와 미판정 iteration 수, LLR / hard half credit, 이 cycle의 사건(ET 판정과 정지/계속, nunsat, 중단, 쓰기 취소, iteration 끝, cw_done).
  - **CNU 결과**(가장 최근 unit): min1(f1)과 min2(f2)의 범위, 부호 곱이 1인 check 수, parity 불만족 check 수, 표본 lane 8개의 f1 / f2 / idx. 취소된 추측 iteration의 unit이면 표시한다.
  - **lane 표본**: 이 cycle의 CNU 입력 a(읽기 + A - 1 cycle, shift 뒤) 범위·음수 개수·R_old 범위와 표본 lane, 쓰기 APP 범위와 표본 lane. 표본 lane은 0, P/8, ..., 7P/8(t8은 lane 0..7 전부).
  - **타임라인**: 읽기(codeword 짝/홀 색, 추측 유지 / 취소 색), 쓰기, 판정(정지 / 계속)과 cw_done. 누르면 그 cycle로 이동.
  - **iteration 표**: codeword / iteration마다 읽기와 쓰기 cycle 범위, 추측 읽기 수, hard 변화 수, hchg 누적, 판정 cycle, syndrome 0 여부, nunsat, 판정. 취소된 추측 iteration은 따로 한 줄. 재생 위치보다 뒤의 값은 "·"로 가린다.
  - **codeword 결과 표**: frame, mode, 상한, 시작 / 최종 판정 / cw_done cycle, iterations, 종료 이유, ok, nunsat, hchg.
  - **player**: 장면, step 단위, 처음 / 한 step 뒤 / 재생·정지 / 한 step 앞 / 끝, 속도(2~300 step/s), scrubber. 키보드: space 재생/정지, 좌우 화살표 1 step, Home / End.

## trace 출처
core TB `tb/ldpc_dec_core/tb_ldpc_dec_core.sv`(Questa, TB의 cycle 번호 = 검사와 `CYC` 줄의 번호)의 `+VTRACE=<file>` dump만 쓴다. viewer와 생성 스크립트는 decoder 연산을 다시 하지 않는다.

- `+VTRACE`(N4-9에서 TB 끝에 추가, 형식은 그 블록의 주석): DUT 신호만 읽어 negedge마다 쓴다. `Y`(매 cycle `dec_ctrl` 상태: 읽기 pointer, 읽기 조건 ok_new / ok_sb / ok_q / ok_f, qptr, credit, F / plan / P2 상태, 미판정 수, Q ring live / 보류 bit, scoreboard != 0 bit), `C`(cnu_array 입력 요약과 표본), `F`(CNU 결과 요약과 표본), `W`(쓰기: 열, rpos, popcount(dlt), popcount(h), APP 요약과 표본), `X`(쓰기 취소), `A`(중단), `D`(et_unit 판정), `N`(nunsat), `Z`(cw_done과 결과 레코드), 그리고 run 설정 `H`와 frame 목록 `K`(TB 설정).
  - dump는 아무것도 구동하지 않고 golden도 random도 쓰지 않으며 module의 마지막 process라, 켜고 끄는 것이 자극과 검사에 영향이 없다. 기존 core run 전부를 다시 돌려 PASS와 STATS 줄이 이전과 같음을 확인했다(아래).
- run: `sim/tests/ldpc_dec_core_m128.cfg`의 `vt_m128`(`+SEED=886 +KIND=640 +NFILT=1 +FILTN=4 +NNOISE=1 +ITMAX=3 +ETM=1 +SHUF=1 +PROF=0 +VTRACE=v_vt.txt`), `sim/tests/ldpc_dec_core_t8.cfg`의 `vt_t8`(`+SEED=924 +KIND=640 +NFILT=1 +FILTN=3 +NNOISE=1 +ITMAX=4 +ETM=1 +SHUF=1 +PROF=0 +VTRACE=v_vt.txt`). 이 두 run만 `+VTRACE`를 켠다. 검사는 다른 run과 같다(golden 대비 읽기, lane, CNU 결과, 쓰기, iteration 끝 메모리, 판정, nunsat, 결과, 출력). 산출물 `sim/<test>/v_vt.txt`, `sim/<test>/<label>.log`(커밋 제외).
- 생성 스크립트가 trace에서 하는 일: codeword 번호 매기기(codeword 시작 순서), iteration 끝과 판정·nunsat의 순서 짝짓기(et_unit은 순서대로 답한다), C / F 줄과 읽기의 cycle 정렬(t + A - 1, 마지막 읽기 + A + 1), 추측 읽기 분류(iteration i >= 2의 읽기가 iteration i - 1 판정 cycle 이전이면 추측, 그 판정이 'stop'이면 취소), 개수와 합(iteration별 읽기 수, hard 변화 합). 격자의 base matrix는 `rtl/gen/ldpc_code_pkg_<code>.sv`의 `SHIFT`.

## 재생성
```
# 1. trace (Questa, 2 run, m128 약 70 s, t8 약 30 s; T, ONLY는 환경변수로 넘긴다)
export T=ldpc_dec_core_m128 ONLY='^vt_'; ./sim/run.sh
export T=ldpc_dec_core_t8   ONLY='^vt_'; ./sim/run.sh
# 2. HTML 생성 + 대조 검사 (Python 3 표준 라이브러리만)
cd docs/viewer/tools && python3 build_viewer.py      # ../dec_player.html; VIEWER_JSON=<file>이면 JSON도 씀
# 3. 선택: 정적 검사 + headless Chrome 렌더 검사 (Node >= 22, Chrome 1개, 수 분)
node check_render.mjs        # 결과는 표준출력, 스크린샷은 $TMPDIR/v-*/ (확인 후 지움)
```
장면을 바꾸려면 cfg의 `vt_*` run 인자와 `build_viewer.py`의 `SCENES`를 고친다(P = Z run만 지원: 격자가 layer당 unit 하나를 가정).

## 확인한 것 (2026-12-03)
| 검사 | 도구 | 결과 |
|---|---|---|
| codeword 시작이 LLR buffer, iteration 1, layer 0, slot 0, parity = 번호 mod 2 | build_viewer.py | 4개 일치 |
| codeword별 시작 / 최종 판정 / cw_done cycle == 로그 `CYC` 줄 | build_viewer.py | 4개 일치 |
| 읽기, 쓰기, 취소된 추측 읽기 수 == 로그 `STATS` (m128 1,963 / 1,911 / 52, t8 242 / 231 / 11), `TB_RESULT: PASS` | build_viewer.py | 일치 |
| iteration 끝 == 판정 == nunsat 수(각 7), 판정 = 마지막 쓰기 + ET_LAT | build_viewer.py | 일치 |
| codeword별 쓰기 hard 변화(popcount(dlt)) 누적 합 == 판정의 et_unit hchg (iteration 14개) | build_viewer.py | 일치 |
| 결과 레코드 == 최종 판정(iterations, nunsat, hchg, ok = mode none ? synd_zero : stop) | build_viewer.py | 일치 |
| C 줄 2,205개가 읽기 + A - 1, F 줄 86개가 unit 마지막 읽기 + A + 1 | build_viewer.py | 일치 |
| 외부 참조 없음(SVG namespace 문자열 1개만), 내장 JSON 파싱, 페이지 script `node --check` | check_render.mjs | 통과 |
| headless Chrome: 두 장면의 모든 cycle step(2,341개)에서 cycle 표시, 격자의 읽기·쓰기 칸, scoreboard 막대 수, Q ring live / 보류 칸 수, 쓰기 문구의 hard 변화 수, 판정 사건과 정지/계속/상한 문구가 trace와 일치; step 단위 3개의 step 수; 키보드와 재생; 페이지 오류 없음; 400 px / 1300 px, 라이트 / 다크에서 가로 넘침 없음 | check_render.mjs | 18,574 검사, 불일치 0 |

## 한계
- 모든 값은 RTL 시뮬레이션 값이다(TB 환경: LLR 적재와 출력은 TB가 구동, stall 없음). 보드 측정값이 아니다.
- lane 값은 요약(최소, 최대, 개수)과 표본 lane 8개뿐이다. 전체 lane 값의 golden 비교는 TB가 한다(이 run의 CHECKS 줄).
- 쓰기 취소(`X`)는 et_unit 판정이 예정보다 늦을 때만 생긴다. 이 두 run에서는 생기지 않는다(viewer는 생기면 표시한다).
- Q ring의 phase 2 읽기 주소(w - B)는 dump하지 않았다. Q ring 그림은 live / 보류 bit와 qptr만이다.
- P < Z(한 layer에 check set 여러 개) run은 지원하지 않는다.
- 렌더링은 headless Chrome(Linux)에서만 확인했다. Firefox, Safari, 실제 휴대폰은 보지 않았다.
