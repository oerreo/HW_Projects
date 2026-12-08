# IP1 마이크로아키텍처: LDPC layered min-sum decoder `ldpc_dec` (N4 설계 스펙)

상태: **초안** (2026-11-30, N4 시작 전). 구현(RTL)은 아직 없다. 12절의 열린 결정은 오케스트레이터가 확정한다. 본문의 "권고"는 확정 전 제안이다. 모듈 트리, 포트, golden 대응, TB 방식은 `hierarchy.md`가 원본이고, 이 문서는 구조 결정과 근거, 스케줄, 수치를 적는다.

- 근거 문서: `spec/scope.md`(3, 4, 5절, 11절과 결정 추가 1, 2), `spec/numeric.md`(4절 bit-exact 규칙), `spec/code.md`(2, 6절), `spec/n2b_results.md`(형식 결정, 평균 iteration), `model/src/dec_fix.c`, `model/code/qc_m128.txt`. 형식과 깊이의 기준은 앞 프로젝트 `llm-pim-soc`의 `arch.md`, `gemv_acc.md`.
- 형식(결정 추가 2): (w_ch, w_m, w_a) = (6, 7, 8), NMS 12/16(내림), EXACT APP 갱신, ET-A 기본, iteration 상한 레지스터(기본 20), layer 순서 0..7 고정.
- 표기: **[계산]** `docs/spec/ip1calc.py`(출력 `ip1calc.txt`, 사이클 표 `ip1sched.txt`) 또는 식에서 구한 값. **[추정]** 가정(LUT 매핑, 경험치)이 들어간 값. **[측정]** 실제 실행 결과: 이 문서에서는 golden C 실행 결과(`ip1perm.txt`)뿐이다. **[미확인]** 출처나 툴 동작을 확인하지 못한 것. 합성, Questa, 보드 결과는 하나도 없다.
- 전제: XC7Z020(LUT 53,200, BRAM36 140, DSP 220), PL 100 MHz 단일 클럭, HP 포트 64 bit(AXI3, LEN ≤ 15), PS가 호스트.

## 1. 요약

| 항목 | 값 | 근거 |
|---|---|---|
| 병렬도 | Z = 128 lane, 한 cycle에 block 열 하나(128 edge) | D1 |
| iteration당 cycle | 273(ET 끔), **276**(ET 판정 지연 3 cycle 포함) | [계산] 6.3절 |
| codeword당 cycle | ET로 N iteration에 정지: **276 N + 40**, 상한 N에 정지: 276 N(다음 codeword 읽기가 바로 시작) | [계산] 6.5절 |
| throughput(100 MHz, 평균 4.23 iteration) | 약 678 Mbps(정보). HP 입력 한계 711 Mbps(eta = 1) | [계산] 9.2절 |
| 메모리 | LLR buffer 12 + APP 16 + hard 2 + R 14 + Q ring 20 = **BRAM36 64**(parity 미사용), parity 사용 시 59 | [계산] 4절 |
| shifter | 읽기 쪽 하나(7단, 128 x 8 bit), 쓰기 shifter 없음(상대 shift), 1 bit 회전기 4개(syndrome 3, 출력 1) | 5절 |
| 조기 종료 | ET-A: incremental syndrome(쓰기마다 갱신, 판정은 마지막 쓰기 + 3 cycle). ET-B 병행 | 6.4절 |
| LUT | 22k~28k(42~52 %) | [추정] 9.1절 |
| DSP | 0 | [계산] 9.1절 |
| golden 대응 | 열 순서가 결과를 바꾸지 않음을 golden C로 확인: 1,303 frame x 4 순서, 불일치 0 | [측정] 7.2절 |

## 2. 연산과 값의 범위

`numeric.md` 4.4를 HW 단으로 나누면(edge e = layer r의 check i, block 열 c):

| 단 | 식 | 값 범위와 폭 [계산] |
|---|---|---|
| 읽기 | `a = APP[var(e)]`(shifter 출력, lane i) | `|a| ≤ amax = 127`, 8 bit |
| R_old | edge별 R 메모리, iteration 1이면 0(mask) | `|R| ≤ f(mmax) = (63·12) >> 4 = 47`, 7 bit |
| 차이 | `d = a − R_old` | `|d| ≤ 127 + 47 = 174`, 9 bit (w_a + 1) |
| Q | `Q = sat(d, 63)` | 7 bit, `mag = |Q|` 6 bit |
| CNU | `m1, m2, idx`(엄격 <, 앞선 edge 우선), `sg ^= Q<0`, `par ^= a<0` | m 6 bit, idx 6 bit(dc ≤ 35) |
| 보정 | `f1 = (3·m1) >> 2`, `f2 = (3·m2) >> 2` | 0..47, 6 bit |
| R_new | `m = (pos == idx) ? f2 : f1`, `R = (sg ^ (d<0)) ? −m : m` | 7 bit |
| APP | `APP = sat(d + R_new, 127)` (EXACT), `AUPD = 0`이면 `sat(Q + R_new, 127)` | 8 bit |
| hard | `h = APP < 0`, 이전 hard `ha = a < 0` | 변화 `δ = h ^ ha` |

- `Q < 0`와 `d < 0`는 같다(포화는 부호를 보존하고 0은 0). 그래서 phase 2는 Q를 따로 저장하지 않고 d의 부호로 `sq`를 얻는다.
- phase 2에서 이전 hard `ha`(= 읽은 a의 부호)가 필요하다: ET-A의 syndrome 갱신(6.4), ET-B의 변화 flag, hard 변화 계수(golden `hard_changes`). d에서 a의 부호를 되살릴 수 없으므로 Q ring에 1 bit를 더 싣는다(엔트리 = d 9 bit + ha 1 bit = 10 bit).

## 3. 구성 (계획, 구현 전)

```
            LLR int8 (HP read)                                            hard + status (HP write)
                 |                                                                ^
           llr_load: sat W_CH, 128 lane 조립                         out_pack: unload rotate, 64b beat
                 |  column 쓰기                                                   |  column 읽기
   +-------------v----------------------- ldpc_dec_core ---------------------------+----------+
   |  LLR buffer (2 cw) --+                                                     hard RAM (2 cw)
   |                      | iteration 1, 그 열의 첫 layer                         ^ h
   |  APP RAM ------------+--> read shifter (src select + 7단, 상대 shift) --> a  |
   |  R RAM ----------------------------------------------------> R_old --> cnu_array (P lane)
   |                                                                 d, ha |      | f1 f2 idx sgn par
   |                                                         Q ring (64) <-+      v
   |                                                           d, ha --> vnu_array --> APP RAM (같은 열, 쓰기 shifter 없음)
   |                                                                          +--> R RAM, hard RAM
   |  dec_ctrl + dec_rom: 읽기/쓰기 순서, scoreboard, Q ring, iteration, ET 판정 대기, codeword 전환   |
   |  et_unit: incremental syndrome S (1024 bit), ET-B flag, hard 변화 수, 불만족 check 수              |
   +-------------------------------------------------------------------------------------------------+
```

## 4. 메모리

### 4.1 BRAM 수는 포트 폭이 정한다
한 cycle에 block 열 하나(128 lane)를 읽고 하나를 쓴다. BRAM36 하나는 SDP에서 cycle당 64 bit(parity 포함 72 bit) 읽기와 64 bit 쓰기를 준다. 그래서 메모리마다 BRAM 수는 `ceil(폭 / 64)`이고 깊이(모두 512 이하)는 영향이 없다 [계산].

| 메모리 | 폭 x 깊이 | 접근 | BRAM36 parity 미사용 / 사용 [계산] |
|---|---|---|---|
| LLR buffer (codeword 2개) | 768(128 x 6) x 144 | 쓰기: 적재(16 beat마다 열 하나), 읽기: iteration 1의 첫 읽기 | 12 / 11 |
| APP | 1024(128 x 8) x 72 | 매 cycle 읽기 1 + 쓰기 1 | 16 / 15 |
| hard (codeword 2개) | 128 x 144 | phase 2 쓰기, 출력 읽기 | 2 / 2 |
| R (edge별) | 896(128 x 7) x 273 | phase 1 읽기, phase 2 쓰기 | 14 / 13 |
| Q ring | 1280(128 x 10) x 64 | phase 1 쓰기, phase 2 읽기 | 20 / 18 |
| 합 | 529,280 bit | | **64 / 59** (140 중 46 % / 42 %) |

- `scope.md` 결정 추가 2의 BRAM36 44는 (a) APP ping-pong을 깊이 144의 RAM 하나(15)로 셌고 (b) Q 폭을 9 bit로, (c) parity bit를 쓰는 72 bit 폭으로 셌다. (a)는 포트가 맞지 않는다: SDP RAM 하나는 쓰기 포트가 하나인데 decode(매 cycle 쓰기)와 다음 codeword 적재가 둘 다 쓰기 포트를 요구한다. 아래 4.2의 방식으로 바꾸고 (b), (c)를 반영한 값이 위 표다.
- 기본 구성은 **parity bit에 의존하지 않는다**(폭을 64의 배수로 셈). Vivado가 parity bit를 데이터로 쓰면 59로 줄 수 있으나 그것은 여유로만 본다(llm-pim-soc에서 parity 매핑이 미확인 위험으로 남았다).

### 4.2 APP 초기값: LLR buffer와 "첫 읽기" (권고)
- 문제: APP를 codeword 2개 ping-pong으로 두면 물리 RAM 2개(쓰기 포트 2개)가 필요해 APP만 BRAM36 32개다 [계산].
- 방식: APP RAM은 하나만 둔다. 입력 LLR은 따로 LLR buffer(6 bit, codeword 2개 깊이)에 적재한다. iteration 1에서 block 열 c를 처음 만나는 layer(`FIRST[c]`, ROM flag)는 APP 대신 LLR buffer를 읽는다(읽기 shifter 앞의 2:1 source 선택). 그 layer의 phase 2가 APP에 c를 쓰므로 이후 읽기는 모두 APP에서 온다. APP = 채널 LLR 초기화 단계가 사라져 codeword 사이 빈 cycle이 없다.
- 포트: LLR buffer는 적재가 쓰기 포트만, decoder가 읽기 포트만 쓴다. APP는 decoder만 쓴다. 출력은 hard RAM에서 읽으므로 APP 읽기 포트와 겹치지 않는다.
- 이전 codeword의 APP 내용은 새 codeword에서 한 번도 읽히지 않는다(첫 읽기는 LLR buffer, 이후 읽기는 새 codeword가 쓴 값). R은 iteration 1에서 mask(0)하므로 R RAM도 지우지 않는다.
- 비용: LLR buffer 12 + APP 16 = 28, ping-pong APP 32 대비 4 적다 [계산].

### 4.3 R 메모리: edge별 대 압축 (D2 재검토)
| 방식 | 저장 | BRAM36 | 추가 logic | 비고 |
|---|---|---|---|---|
| (a) edge별 R (권고, D2 그대로) | 896 bit x 273 | 14 | 없음(R_old를 바로 읽음) | phase 1 읽기와 phase 2 쓰기가 같은 cycle 구조 |
| (b) check별 압축 + edge 부호 | 상태 19 bit x 1,024 check = 19,456 bit + 부호 128 bit x 273 | 상태 2 + 부호 2 = 4 | layer 상태 2,432 bit를 phase 1 내내 레지스터에 둬야 함: 다음 layer 상태를 앞 layer 동안 2 BRAM에서 19 cycle에 걸쳐 적재, staging 2 x 2,432 FF, lane마다 R_old 복원(idx 비교, f 선택, 부호) 약 10 LUT [추정] → 약 1.3k~2k LUT [추정] | 10 BRAM 절약 |
- [계산] `ip1calc.txt` [4]. 한 layer의 상태를 한 cycle에 읽는 LUTRAM 구성(2,432 bit 폭, 8 깊이)은 RAM32M 406개 = 1,624 LUT [추정]이라 고려하지 않았다.
- 권고: **(a)**. 이 IP에서 빠듯한 자원은 BRAM(64/140)이 아니라 LUT(42~52 % [추정])다. (b)는 LUT를 쓰고 BRAM을 아낀다. 시스템 BRAM이 모자라면(IP5와 합쳐 100을 넘으면) (b)를 v2로 둔다.

### 4.4 Q ring (EXACT)
- 엔트리: `d = a − R_old`(9 bit, 포화 전) + `ha`(1 bit). 128 lane x 10 = 1,280 bit. SAT 규칙(`AUPD = 0`)도 같은 d에서 phase 2가 `sat(d, 63)`을 만들므로 저장 형식은 같다.
- 주소: phase 1의 읽기 slot 순서로 ring에 쓰고, phase 2는 쓰기 순서(다른 순서)로 그 slot을 읽는다. FIFO가 아니라 RAM이다(`code.md` 6절 조건).
- 깊이 [계산]: 모델에서 동시에 살아 있는 엔트리 최대 49(L 6). ring 64면 stall 0, 48이면 iteration당 291, 40이면 355 cycle. **64로 둔다.**
- 대안: LUTRAM(RAM64M 64 x 3 per 4 LUT)으로 1,708 LUT [추정, Vivado 매핑 미확인]이면 BRAM36 20개를 아낀다. LUT가 더 빠듯하므로 권고하지 않는다.
- ET와 hard 변화 계수를 모두 빼면 Q는 1,152 bit(BRAM36 18)이다. ET-A가 기본이라 `ha`는 필요하다.

### 4.5 hard RAM과 출력
- phase 2가 APP와 같은 주소(열 c)에 128 bit(새 hard)를 쓴다. codeword마다 반쪽(깊이 72)을 번갈아 쓴다.
- 모든 열은 iteration마다 2~4번 쓰이므로(열 차수 2~4) 판정 시점의 hard RAM 반쪽은 마지막 iteration의 최종 hard다. 다음 iteration의 추측(speculative) 쓰기는 판정 전까지 막혀 있다(6.4).
- 출력(`out_pack`)은 끝난 codeword의 반쪽을 열 순서 0..71로 읽어 회전(5.1의 unload shift)한 뒤 64 bit beat 2개로 낸다. 반쪽 해제가 늦으면 두 codeword 뒤의 쓰기가 기다린다(WR_STALL).

### 4.6 BRAM 매핑 위험
- [위험] 깊이 64~144의 넓은 RAM은 Vivado가 LUTRAM으로 추론할 수 있다 [미확인]. LUT가 빠듯하므로 BRAM으로 강제해야 한다. 방법은 (1) 합성 Tcl/XDC에서 해당 메모리에 `RAM_STYLE = BLOCK`을 거는 것(적용 가능 여부 [미확인]) 또는 (2) 복사한 `ram_sdp`에 `STYLE` parameter와 속성을 붙인 generate 분기를 추가하는 것. (2)는 공용 leaf 수정이라 단독 TB를 다시 돌린다(`hierarchy.md` 5절).
- [계산] 위 수는 BRAM 하나를 512 x 64로 본 것이다. 깊이가 512를 넘는 것은 P < Z의 R(546, 1,092)뿐이고 이 경우 32 x 1024 등 좁은 구성으로 센다.

## 5. Shifter

### 5.1 읽기 shifter와 상대 shift (권고: 쓰기 shifter 없음)
- golden 규약: layer r의 lane i는 열 c의 변수 `(i + s(r, c)) mod Z`(`g_shift_fwd`: `lane[i] = blk[(i + s) mod Z]`).
- 상대 shift: APP RAM의 열 c를 **마지막으로 쓴 layer의 lane 순서 그대로** 저장한다(phase 2 출력을 회전하지 않고 씀). 다음에 c를 읽는 layer r은 `Δ = (s(r, c) − s(prev(r, c), c)) mod Z`만큼 회전한다(prev = c를 가진 직전 layer, 순환). iteration 1의 첫 읽기는 LLR buffer(자연 순서)라 `s(r, c)`를 쓴다. ROM의 읽기 엔트리가 두 값(`sh_first`, `sh_rel`)을 갖고 첫 읽기 flag로 고른다(`ip1calc.txt` [3] `ROM RD`).
- 효과: 쓰기 쪽 128 x 8 bit shifter(7,168 mux2 [계산], 약 4.1k LUT [추정])가 없다.
- golden 비교: shifter 출력(`lane_in`)과 phase 2 출력(`lane_out`, 역 shift 전)은 golden의 layer 방향 값과 그대로 같다. 메모리 내용만 열마다 마지막 layer 방향이라, iteration 끝의 APP를 비교할 때 TB가 열 c를 `UNL_SH[c] = (Z − s(LAST[c], c)) mod Z`만큼 되돌린다(`scope.md` 4.5가 "dump와 golden 비교가 어렵다"고 본 점은 TB의 회전 한 번으로 해결된다).
- 출력: hard RAM도 같은 방향이므로 `out_pack`이 1 bit x 128 회전기(896 mux2 [계산])로 `UNL_SH[c]`만큼 돌려 자연 순서로 낸다.

### 5.2 mux 수 [계산]과 LUT [추정]
| shifter | 구성 | mux2 [계산] | LUT [추정, LUT6 하나 = 4:1 mux = 2단] |
|---|---|---|---|
| 읽기 (P = 128, 8 bit) | source 선택 1단 + 회전 7단 | 8,192 | 4,096(4 단계 x 1,024) |
| (비교) 쓰기 역 shift | 7단 | 7,168 | 약 4,096 (상대 shift로 제거) |
| syndrome 회전기 x 3 (1 bit) | 7단 | 2,688 | 1,536 |
| 출력 회전기 (1 bit) | 7단 | 896 | 512 |
- 타이밍 [위험, 미측정]: BRAM 출력 → source 선택 + 7단(4 LUT 단계) → 레지스터. 100 MHz에서 빠듯할 수 있어 shifter 중간 레지스터 parameter(`SH_PIPE` 1..2)를 둔다. 6.2의 L이 1 늘어도 iteration당 cycle은 같다([계산] L 4..10에서 273/276).

### 5.3 lane 수 P < Z (Z의 약수, D = Z / P)
- check 집합 g(g = 0..D−1)를 `{i : i ≡ g (mod D)}`(lane u ↔ check `g + D·u`)로 잡고 APP 열을 D개 word로 strided 저장(word b = 변수 `t ≡ b (mod D)`, lane = `t div D`)하면, check 집합 g의 열 c 입력은 word `(g + s) mod D` 하나를 P lane 회전(`floor((g + s)/D)` mod P)한 것이다 [계산: 식 유도, 3.4절 모델로 확인]. 한 layer 안의 check 집합들은 변수를 공유하지 않으므로 순서를 바꿔도 golden과 같다.
- 상대 shift는 P < Z에서 같은 layer의 다른 check 집합이 아직 읽지 않은 word를 덮어쓴다(WAR). 그래서 P < Z는 자연 순서 저장 + 읽기 회전 + 쓰기 역회전(P lane)으로 한다(모델의 `abs`).
- 결과 [계산, `ip1calc.txt` [2]]: iteration당 549(P 64), 1,095(P 32) cycle, hazard 0. BRAM36 39(P 64), 28(P 32). LUT 15.7k~19.4k(P 64), 10.9k~13.6k(P 32) [추정]. syndrome 단(ET-A)의 P < Z 구조는 6.4.1(N4-5): S는 Z 폭 그대로, 쓰기 경로와 회전기는 P 폭.

## 6. 스케줄

### 6.1 열 순서 (D3 'split')와 ROM
- 읽기: layer r은 앞 layer와 공유하지 않는 열을 먼저, 공유하는 열을 나중에 읽는다(오름차순 안에서). 쓰기: 다음 layer가 읽는 열을 그 layer의 읽기 순서대로 먼저 쓰고, 나머지는 열 번호 순. phase 2는 R을 (f1, f2, idx, sgn)에서 다시 만들므로 쓰기 순서가 자유롭다.
- 실제 순서와 ROM 내용은 `ip1calc.txt` [3](`ORDER RD/WR`, `ROM RD/WR`, `ROM UNLOAD`). 엔트리 [계산]: 읽기 22 bit(열 7, `sh_first` 7, `sh_rel` 7, 첫 읽기 1), 쓰기 45 bit(열 7, `rpos` 6, 다른 layer 최대 3개 x (layer 3 + 상대 shift 7), 개수 2) x 273 = 18,291 bit + 출력 shift 72 x 7. LUT ROM 약 0.4k LUT [추정].

### 6.2 파이프라인과 control 규칙
읽기 주소 cycle t를 기준으로:

| 시점 | 동작 |
|---|---|
| t | APP(또는 LLR buffer)와 R RAM 주소. scoreboard 검사 |
| t + 1 | RAM 데이터 → source 선택 + shifter |
| t + 2 | shifter 출력 레지스터(`SH_PIPE` 1), R_old 정렬, lane: d, Q, mag |
| t + 3 (= t + A) | CNU 누산 레지스터 갱신, Q ring 쓰기 {d, ha} |
| r_end + A + 1 | layer(unit)의 마지막 읽기 뒤: f = (3m) >> 2 를 결과 레지스터 F에 |
| w − 2 (= w − B) | phase 2: Q ring 읽기 주소(쓰기 순서의 rpos slot), F → P2 |
| w − 1 | R_new 선택, d + R_new, 포화 |
| w | APP, R, hard RAM 쓰기(같은 cycle, 같은 열 c) |

- `L = A + 1 + B = 6`(A 3, B 2) [계획]. `SH_PIPE` 2면 A 4, L 7.
- control은 미리 계산한 cycle 표가 아니라 아래 규칙으로 동작한다(권고, 열린 결정 O12). `ip1calc.py`의 `Sim`이 같은 규칙의 모델이다.
  - R1 scoreboard: 열(P < Z면 word)마다 pending bit. 읽기가 set(그 layer가 나중에 쓸 것), 쓰기가 clear. pending인 열의 읽기는 기다린다. RAM은 read-first라 쓰기 다음 cycle부터 읽을 수 있다.
  - R2 읽기 1개/cycle(APP 또는 LLR buffer), 쓰기 1개/cycle. 한 layer의 쓰기는 연속, layer 순서대로.
  - R3 Q ring slot이 아직 phase 2에서 읽히지 않았으면 그 slot에 쓸 읽기가 기다린다.
  - R4 CNU 누산기 1벌, 결과 레지스터 F 1벌, phase 2 레지스터 P2 1벌: 다음 layer의 결과가 F에 들어가기 전에 앞 layer가 F를 P2로 옮겨야 한다.
  - R5 다음 iteration의 첫 쓰기는 ET 판정(마지막 쓰기 + ET_LAT) 뒤. 새 codeword의 첫 쓰기도 앞 codeword의 판정 뒤(같은 syndrome 레지스터를 씀).
  - R6 iteration 상한에 걸린 codeword는 추측 없이 다음 codeword를 바로 읽는다.

### 6.3 hazard 검증 [계산, `python3 -I -B docs/spec/ip1calc.py`의 실제 출력]
모델이 만든 모든 메모리 접근(APP, LLR, R, Q)을 cycle 순서로 재생해(같은 cycle은 읽기 먼저, read-first), 각 읽기가 보는 버전이 golden layered 순서(iteration, layer)가 요구하는 버전인지 독립 검사기(`check`)가 비교한다. port는 한 메모리에 같은 cycle 읽기 2개나 쓰기 2개가 있는지 센다.

```
    order  L   ET   ET_LAT  | cyc/iter  stall   hazard port
    split  4   off  -       | 273       0       0      0
    split  4   on   3       | 276       3       0      0
    split  6   off  -       | 273       0       0      0
    split  6   on   3       | 276       3       0      0
    split  10  off  -       | 273       0       0      0
    split  10  on   3       | 276       3       0      0
    nat    6   off  -       | 327       54      0      0
    nat    10  on   3       | 359       86      0      0
    lower bound (one block word per cycle): 273 cycles/iteration
    ET decision latency sweep (split, L 6): ET_LAT -> cycles/iteration
    0 -> 273, 1 -> 273, 2 -> 275, 3 -> 276, 4 -> 277, 5 -> 278, 6 -> 279
```
(L 4..10 전부가 같은 형태다. 전체 표는 `ip1calc.txt` [1].)

- **split 순서는 L 4~10에서 hazard 0, iteration당 273 cycle(하한)**. ET 판정 지연 ET_LAT 3을 넣으면 iteration 경계마다 3 cycle이 더해져 276이다. ET_LAT 1까지는 여유 cycle 하나로 흡수된다(273).
- 자연 순서는 L 6에서 327(`scope.md` 4.6의 327과 같다).
- 음성 대조(검사기의 민감도): scoreboard(R1)를 끄고 같은 순서로 돌리면 자연 순서 L 6에서 hazard 705, split + ET 판정 대기 L 6에서 71이 검출된다. split은 ET 대기가 없으면 L 6, 8, 12, 16에서 R1 없이도 0이다. 즉 **split 순서만으로는 ET 판정 대기(쓰기 지연)가 만드는 hazard를 막지 못하고, scoreboard가 필요하다.** scoreboard를 켜면 stall 없이(276) hazard 0이다.
- 여러 codeword(N = 1..20, ET 정지와 상한 정지, 섞은 순서 8개): hazard 0, port 0. P = 64, 32도 hazard 0, port 0.
- 한 iteration의 cycle 표: `ip1sched.txt`(열마다 읽기 layer, 열, Q slot, source, shift / 쓰기 layer, 열, rpos).

### 6.4 조기 종료
**ET-A (기본, golden `et = 1`)**: iteration 끝의 hard로 전체 syndrome이 0이면 정지. 권고 구현은 incremental syndrome이다.
- `et_unit`이 S(8 layer x 128 check = 1,024 bit)를 유지한다. phase 2의 열 쓰기마다 그 layer 방향의 변화 `δ = h ^ ha`(128 bit)를 자기 layer 행에 그대로, 열 c를 가진 다른 layer r2(최대 3개)의 행에는 `(s(r2, c) − s(r, c)) mod Z`만큼 회전해 XOR한다(ROM 쓰기 엔트리의 목록).
- 초기값: codeword의 iteration 1에서 열 c의 **첫 쓰기는 변화 대신 새 hard 전체**를 같은 경로로 넣고, codeword 시작에 S를 0으로 둔다. 그래서 별도의 초기 syndrome 계산(입력 적재 쪽 회전기)이 없다. iteration 1이 끝나면 모든 열이 한 번 이상 쓰였으므로 S = H · hard [계산: XOR의 교환법칙. 모든 열이 매 iteration 쓰임].
- 판정 시점: iteration의 마지막 쓰기 cycle w_last에서 δ → 회전(레지스터 1) → S 갱신 → 1,024 bit OR(2단) → **판정은 w_last + 3**(ET_LAT 3 [계획]). 다음 iteration의 읽기는 추측으로 이미 시작하고, 쓰기만 판정까지 기다린다(R5). 판정이 "정지"면 추측 읽기와 pending bit를 버리고 다음 codeword를 시작한다.
- 비용: iteration당 3 cycle(273 → 276) [계산], LUT 약 3.8k(회전기 1.5k + S 갱신 행 선택 2k + OR 0.2k) [추정], FF 1,024(+ 불만족 check 수용 snapshot 1,024).
- 대안(열린 결정 O6): 다음 iteration 동안 hard RAM 사본을 layer 순서로 다시 훑는 방식은 회전기 1개(약 0.8k LUT [추정])로 되지만, 판정이 한 iteration(약 273 cycle) 늦어 codeword마다 그만큼 버린다(평균 4.23 iteration에서 약 23 % [계산: 273 / (276 × 4.23 + 40)]). hard RAM 두 벌(iteration 짝/홀)도 필요하다.

**ET-B (golden `et = 2`)**: iteration 동안 모든 check의 `par`(phase 1에서 읽은 a 부호의 XOR)가 0이고 hard 변화가 하나도 없으면 정지. `par`는 CNU가 이미 갖는 1 bit 누산기, 변화는 δ의 OR. 비용 약 0.3k LUT [추정]. 추측으로 시작한 다음 iteration의 첫 layer 결과(par)가 판정 전에 나오므로 flag는 iteration 번호로 구분한 두 벌로 둔다.

**정지 없음(`et = 0`)**: 상한까지 돈 뒤 S = 0이면 ok.

- 불만족 check 수(`nunsat`, golden `code_syndrome`의 반환값): 판정 시점의 S를 snapshot하고 128 bit씩 8 cycle popcount [계획].
- hard 변화 수(`hchg`, golden `hard_changes`): 쓰기마다 popcount(δ)(128 bit, 파이프라인) 누산.

#### 6.4.1 `et_unit` 구현 (N4-5, 2026-12-01)
포트와 규약은 `hierarchy.md` 3.3의 `et_unit` 행. RTL `rtl/l1/et_unit.sv`, TB `tb/et_unit`.
- 파이프라인(t = iteration의 마지막 쓰기, `iter_end_i`): t에 `ds = w_first ? h : h ^ ha`를 다른 layer 최대 OTH개로 회전(`cyc_shift` N = P, W 1, PIPE 1 x OTH)하고 `dc = h ^ ha`의 popcount(`popcnt` N = P, PIPE 1). t+1 끝에 S, hchg, chg(iteration 안의 hard 변화) 갱신. t+2에 S가 그 iteration의 최종 값: 행별 OR(Z bit), S snapshot, hchg snapshot, chg와 ET-B bank를 레지스터에 잡는다. t+3에 판정(행 OR MB개의 NOR, 내부 지연 3). 출력은 ET_LAT − 3개 레지스터를 더 지나 `dec_valid_o` = t + ET_LAT. nunsat는 t+3부터 snapshot의 행(Z bit)을 cycle마다 하나씩 `popcnt`(N = Z, PIPE 1)에 넣어 누산하고 t + MB + 4에 `nunsat_valid_o`(ET_LAT 3이면 판정 + MB + 1, m128에서 판정 + 9: 계획값과 같다).
- 다음 iteration의 쓰기가 iter_end 쓰기 바로 다음 cycle에 와도 판정, snapshot, hchg_o는 iter_end 쓰기까지만 반영한다(t+1의 쓰기는 t+3에 S에 들어감). 따라서 R5(쓰기를 판정까지 막음)는 APP/hard RAM을 위한 규칙이고 `et_unit`에는 필요 없다.
- ET-B bank: tag(1 bit)로 고르는 두 벌. iteration의 첫 unit(`par_first_i`)이 bank를 덮어쓰고 이후 unit은 OR. 지우는 시점이 따로 없어서 버린 추측 iteration의 par가 남아도 다음 사용에서 덮인다. 상한에 걸린 codeword(R6)는 다음 codeword의 iteration 1 읽기가 판정 전에 시작하므로 tag를 codeword마다 0부터 세면 같은 bank를 쓸 수 있다. 그래서 tag는 iteration을 시작할 때마다 바뀌는 전역 bit로 한다(규약 (1)).
- ok 판정(dec_ctrl, N4-4/N4-6 참고): golden `dfix_decode`는 ET-A에서 상한 iteration의 판정도 syndrome으로 하므로 ok = `synd_zero_o`, ET-B에서는 정지(etb 조건)일 때만 ok = 1이고 상한에서 etb 조건이 아니면 S = 0이어도 ok = 0, 정지 없음에서는 마지막 S = 0. 즉 ok = (mode = ET_NONE) ? `synd_zero_o` : `stop_o`(마지막 판정). 6.5의 "상한에 걸리면 ok는 S = 0 여부"는 ET-B에는 맞지 않는다 [확인: `model/src/dec_fix.c`의 종료 조건, N4-5 TB의 golden 정지 iteration 검사].
- **P < Z의 S 배치(설계, 구현)**: S는 Z 폭 그대로(MB x Z bit) 두고 쓰기 경로와 회전기만 P 폭이다. check set g(lane u ↔ check g + D·u, 5.3)에 맞춰 S를 MB·D개 word x P bit로 저장한다: word (r, g)의 bit u = S(r, g + D·u)(행 r은 연속한 Z bit). layer r, 열 c, check set g의 쓰기에서 lane u는 변수 (g + D·u + s(r, c)) mod Z이고, 열 c를 가진 다른 layer r2의 check는 i' = (변수 − s(r2, c)) mod Z = x + D·u (mod Z), x = (g − osh) mod Z, osh = (s(r2, c) − s(r, c)) mod Z(ROM `WR_OSH` 그대로) [계산: 식 유도, TB의 SHIFT 표 기반 참조 모델과 golden syndrome으로 확인]. 그래서 대상은 word (r2, x mod D)이고 lane은 k = x div D만큼 돈다: 대상 lane u' = 원 lane (u' − k) mod P, 즉 `cyc_shift`의 sh = (−k) mod P. P = Z(D = 1)이면 x = −osh, sh = osh로 위의 P = Z 구조와 같다. 자기 layer 행은 회전 없이 word (r, g). ROM은 P와 무관하고(쓰기 엔트리 그대로), x, k는 `w_set_i` − osh의 LZ bit 뺄셈과 bit 선택뿐이다. 판정은 iteration의 마지막 check set 쓰기 뒤, nunsat는 P와 무관하게 행(Z bit) 단위 MB cycle.
- 구조 기준 자원 [계산, 합성 수치 아님]: S FF MB·Z, snapshot MB·Z(m128 각 1,024), 회전기 mux2 OTH·P·log2 P(P 128: 2,688, P 64: 1,152, P 32: 480), S 갱신은 bit마다 (1 + OTH)개 후보의 선택 + XOR(MB·Z bit), popcount N = P와 N = Z 하나씩, 행 OR MB개.

### 6.5 iteration 상한, codeword 경계, cycle 식 [계산, `ip1calc.txt` [1]]
| N | ET로 N에 정지: 주기 / 지연 | 상한 N에 정지: 주기 / 지연 |
|---|---|---|
| 1 | 316 / 316 | 276 / 316 |
| 2 | 592 / 592 | 552 / 592 |
| 4 | 1,144 / 1,144 | 1,104 / 1,144 |
| 5 | 1,420 / 1,420 | 1,380 / 1,420 |
| 10 | 2,800 / 2,800 | 2,760 / 2,800 |
| 20 | 5,560 / 5,560 | 5,520 / 5,560 |
- 주기 = 한 codeword의 첫 읽기부터 다음 codeword의 첫 읽기까지(입력이 준비돼 있을 때). 지연 = 첫 읽기부터 판정(ok)까지.
- 닫힌 식: **ET 정지 276 N + 40**, **상한 정지 276 N**, 지연 276 N + 40. 40 = L 6 + 마지막 layer의 쓰기 34 + ET_LAT 3 − 3(마지막 iteration에는 판정 대기가 없음) [계산: 모델 값에서 확인한 분해]. 상한 정지는 다음 codeword 읽기가 마지막 layer의 쓰기와 겹치므로 꼬리가 없다.
- 적용 범위(N4-6 측정, 모델 사건 목록과 같음): 위 표의 값은 idle 뒤 codeword와 같은 종류가 이어지는 정상 상태의 값이다. ET 정지 codeword는 앞 codeword가 ET 정지이거나 없을 때 지연과 주기가 276 N + 40이고, 상한 정지 codeword 바로 뒤의 ET 정지 codeword는 앞 codeword의 꼬리 때문에 더 길다. 늘어나는 양은 앞 codeword의 조건에 따라 다르다: 모델 `m128_mix` cw 3은 605 = 592 + 13, viewer trace run(상한 3 정지 뒤 N 4 ET 정지)은 1,153 = 1,144 + 9 [측정, 두 경우만 확인, 일반식 없음]. 상한 정지가 이어지면 주기는 276 N으로 수렴하지만(앞 몇 개는 273 N 등으로 짧음) 지연은 276 N + 40에서 늘어나 276 N + 53에 머문다(N 1: 316, 319, ..., 329, N 3: 868 → 881, N 4: 1,144 → 1,157). RTL core와 모델(`ldsched.py` `Sim`)은 이 값까지 cycle 단위로 같다(6.8).
- 상한(`ITER_MAX`, 1..63)은 call마다 레지스터로 준다. 상한에 걸렸을 때의 ok는 mode에 따라 다르다: ET-A와 정지 없음은 S = 0 여부, ET-B는 마지막 iteration의 etb 조건(S = 0이어도 etb 조건이 아니면 ok = 0). 즉 ok = (mode = ET_NONE) ? `synd_zero_o` : 마지막 판정의 `stop_o`(6.4.1, golden `dec_fix.c`의 종료 조건으로 확인, 2026-12-02 수정).

### 6.6 출력 순서
codeword는 입력 순서대로 끝난다(decoder core 하나, 순차). codeword k의 hard는 `OUT_ADDR + k·1152`, 상태는 `STAT_ADDR + 8k`에 쓴다(8.3).

### 6.7 RTL 구현 규칙 (N4-4, `rtl/l1/dec_ctrl.sv`)
6.2의 규칙을 미리 계산한 표 없이 지역 상태로 구현했다. 모델(`model/tools/ldsched.py` `Sim`)은 unit의 쓰기 cycle을 그 unit의 마지막 읽기 때 미리 정하지만 RTL은 그 시점을 미리 알 수 없으므로, 모델과 cycle이 같아지도록 아래처럼 바꿔 적용했다. stall이 없을 때 사건 목록과 cycle 단위로 같음은 TB로 확인한다(`hierarchy.md` 4절).
- **R1**: 열(word)마다 pending bit가 아니라 2 bit 계수(읽기 +1, 쓰기 −1, 0일 때만 APP 읽기). 상한 정지 뒤 다음 codeword의 첫 layer는 LLR buffer에서 읽어 기다리지 않으므로, 앞 codeword의 마지막 쓰기와 새 codeword의 첫 쓰기가 같은 열에 동시에 걸릴 수 있다. bit 하나면 앞 쓰기가 새 pending을 지운다. 모델의 "가장 최근 생산자의 쓰기 뒤" 규칙과 계수 0 조건은 같다(쓰기는 순서대로).
- **R3 (plan 단)**: 모델은 Q slot을 이전 점유자의 phase 2 읽기 A cycle 전부터 다시 쓰게 허용하고(같은 cycle의 Q 쓰기와 읽기는 read-first), 이 여유가 m128 정상 상태에서도 실제로 쓰인다(여유를 0~2 cycle로 줄인 변형은 사건이 달라짐 [계산, 모델 변형 비교]). 그래서 쓰기마다 Q 읽기 A cycle 전의 plan cycle을 두고, slot은 plan 때 해제한다(같은 cycle의 읽기는 우회 경로로 그 slot을 쓸 수 있다). 쓰기 경로는 plan → A단 → Q 읽기(w − B) → VNU(w − 1) → 쓰기(w)의 고정 파이프라인이다.
- **R4**: unit의 마지막 읽기는 앞 unit의 P2 load(`vnu_load_o`)가 이미 일어난 뒤에만. 모델의 경계보다 보수적이지만 모든 시나리오에서 묶이지 않는다 [계산, 모델 변형 비교]. 모델의 R4 경계(`ws_prev − B − A − 1`)는 F가 덮인 다음 cycle의 P2 load를 허용하는 1 cycle 오차가 있었다(`cnu_lane` LAT_RES 2 기준). 결과가 바뀌지 않음을 확인하고 `ws_prev − B − A`로 고쳤다(N4-4).
- **R5 (예측 plan과 취소)**: 판정을 받은 뒤 plan하면 첫 쓰기가 판정 + L이 되어 iteration당 5 cycle이 늘어난다. 그래서 gate가 걸린 unit(ET 켬의 iteration ≥ 2 첫 unit, 둘째 이후 codeword의 첫 unit)은 앞 iteration 마지막 쓰기의 plan cycle에서 ET_LAT + 1 cycle 뒤부터 예측으로 plan한다(첫 쓰기 = 마지막 쓰기 + ET_LAT + 1 = 판정 + 1). 첫 쓰기 cycle에 판정이 아직 없으면(et_unit 지연) 그 unit의 쓰기를 모두 취소하고(쓰기 없음, P2는 그 unit을 유지) 판정 뒤 다시 plan한다(P2 재적재 없음). 판정 전에 plan한 쓰기의 Q slot 해제는 판정이 올 때까지 미룬다(취소되면 slot은 살아 있어야 하므로). 판정 대기 중에는 다음 unit을 plan하지 않는다. 판정 전 해제를 미루는 이 변형은 Q ring 64(m128, s32, t8), 48, 40(m128)에서 모델 사건을 바꾸지 않는다(TB로 cycle 단위 확인). Q ring을 더 줄이면(t8, QD 10) 이 미룸이 R3를 묶어 일부 읽기가 모델보다 몇 cycle 늦는다(codeword 시작과 판정 cycle은 같음). 미루지 않으면 판정이 늦을 때 취소된 쓰기의 Q entry가 덮인다(TB의 mutation으로 확인). 그래서 RTL은 미룸을 유지하고, 모델은 판정이 제때 온다는 가정의 스케줄로 둔다.
- **중단('stop')**: 판정 cycle d의 추측 읽기는 그대로 나가고 d + 1부터 다음 codeword를 읽는다(모델과 같음). 중단 때 scoreboard 계수, Q slot 상태, F/P2 상태, plan과 쓰기 파이프라인을 비운다. 이미 나간 추측 읽기의 phase 1(CNU, Q 쓰기)은 흘려보내고 결과는 쓰지 않는다. 그 사이 예측 plan된 phase 2 앞부분(Q 읽기, P2 load)이 판정 전에 나올 수 있으나 쓰기는 없다.
- ET 판정은 iteration 끝(`et_iter_end_o`)마다 하나씩 순서대로 온다고 가정한다(ET 끔이어도 et_unit이 S 판정을 낸다). 미판정 수(plan 기준)가 0이어야 gate가 열린다. 설정(`iter_max_i`, `et_mode_i`)은 codeword의 첫 읽기에서 표본한다.
- 경계: `P`가 Z의 약수가 아니거나 2의 거듭제곱이 아님, `QD`가 DC_MAX보다 작음(2의 거듭제곱일 필요 없음), `SH_PIPE` 1..2 밖, `ET_LAT` 1..14 밖, MB·D < 3, 열 3개 미만인 layer는 elaboration 실패.

### 6.8 core 통합 (N4-6, `rtl/l2/ldpc_dec_core.sv`)
포트는 `hierarchy.md` 3.4. 하위 모듈은 고치지 않고 배선했고, `dec_ctrl`에 et_unit 연결용 출력을 더했다.
- **dec_ctrl 추가 출력**: `et_set_o`(쓰기의 check set), `et_w_it_o`(쓰기의 iteration tag), `et_par_first_o`(CNU 결과 unit이 iteration의 첫 unit), `et_mode_o`(가장 오래된 미판정 iteration의 codeword mode), `cw_iters_o`. `et_unit_it_o`의 의미를 iteration LSB에서 tag로 바꿨다. tag는 읽기 pointer가 새 iteration으로 갈 때마다(다음 iteration, 상한에서 다음 codeword, 'stop' 뒤 다음 codeword, 한 cycle에 한 번) 바뀌는 1 bit다. LSB는 홀수 N에서 상한 정지한 codeword의 iteration N과 다음 codeword의 iteration 1이 같은 bank를 써서(다음 codeword의 첫 unit이 판정 전에 bank를 덮어씀) ET-B의 상한 판정을 깨뜨린다(et_unit 규약 (1)). mode는 판정 큐에 codeword별로 실어 다음 codeword의 mode가 바뀌어도 판정은 자기 mode를 쓴다.
- **결과**: 판정(et_unit `dec_valid_o`)마다 ok 후보 = (mode = ET_NONE) ? `synd_zero_o` : `stop_o`와 `hchg_o`를 잡고, dec_ctrl `cw_done`(판정 + 1)에서 iters/half와 함께 단계에 넣고, 같은 판정의 `nunsat_valid_o`(판정 + MB + 4 − ET_LAT) 다음 cycle에 `cw_done_o`. 판정 간격(≥ MB + 2)보다 nunsat가 먼저 오므로 큐가 필요 없다. 조건 ET_LAT ≤ MB + 2(nunsat가 cw_done 단계 뒤에 옴)는 elaboration에서 검사한다(t8은 ET_LAT 3..6).
- **datapath 배선**: 읽기 shifter의 d2 = LLR word의 W_A 부호 확장, R_old는 SH_PIPE개 레지스터(enable = 읽기 valid)로 shifter 출력에 맞춤, Q ring 쓰기 데이터 = `cnu_array` `q_o`(t + A), `vnu_array`의 q = Q ring 읽기 데이터(w − 1), et_unit `ha_i` = `h_o ^ dlt_o`. P < Z 쓰기 역회전은 {h, APP} 묶음 `cyc_shift`(PIPE 0, 회전량 (P − `wsh_o`) mod P) 하나. R RAM은 회전 없이 lane(check) 순서.
- **검증** (`tb/ldpc_dec_core`, `sim/tests/ldpc_dec_core_{m128,s32,t8}.cfg`): golden `gd_decode_trace`(ROM 순서)와 읽기마다 LI/ROLD/Q, unit마다 f1/f2/idx/sgn/par, 쓰기마다 APP/RNEW/h/δ와 RAM 쓰기 데이터, iteration 끝마다 APP RAM 전체와 hard 반쪽, 판정(synd_zero, etb_ok, stop, hchg, mode, 시점), nunsat, 결과 레코드, 출력 hard를 비교한다. 수치와 run 목록은 N4-6 보고.
- **cycle [측정, Questa]**: 모델 사건 목록(`model/build/rom/ev_*.txt`) 시나리오 21개(m128 15, s32 3, t8 3: ET 정지/상한 혼합, ET 끔, P 64/32/16/4, ET_LAT 5, SH_PIPE 2, QD 48/40)에서 frame을 시나리오의 iteration 수에 맞춰 골라 돌리면 모든 codeword의 시작과 판정 cycle이 모델과 같다. 닫힌 식: ET 정지(앞이 ET 정지 또는 idle) 지연 = 주기 = 276 N + 40(N 1, 2, 3, 4에서 확인), 상한 정지 첫 codeword 지연 276 N + 40, 상한 정지 정상 상태 주기 276 N과 지연 276 N + 53(6.5 끝). `cw_done_o` = 판정 + 10(m128/s32, ET_LAT 3). iteration 시작 간격(it ≥ 2): P 128에서 273 또는 276, P 64 546/549, P 32 1,092/1,095(정상 상태 276/549/1,095, 앞쪽 iteration은 읽기가 앞서 3 cycle 짧음).

## 7. golden과의 bit-exact 대응

### 7.1 연산 순서
| golden (`dec_fix.c`) | HW | 같음의 근거 |
|---|---|---|
| layer 0..7 순서, layer 안 check 순서 무관 | layer 0..7 순서, 128 check 병렬(P < Z면 check 집합 순차) | 한 layer 안에서 변수가 한 번만 나온다(`dfix_init` 확인) |
| check 안 edge를 열 오름차순으로 phase 1 | ROM 읽기 순서(split) | 7.2 |
| `R = r_of(압축 상태)` | edge별 R RAM에 R_new 저장 | `numeric.md` 4.2(압축과 edge별 저장이 같은 R) |
| phase 2 edge 순서 | ROM 쓰기 순서, R은 (f1, f2, idx, sgn)과 rpos에서 | 같은 layer의 phase 2는 서로 독립 |
| APP 갱신(다음 layer가 새 값을 읽음) | scoreboard(R1)가 읽기를 생산자 쓰기 뒤로 | 6.3 hazard 0 |
| ET-A: iteration 끝 `code_syndrome == 0` | incremental S == 0 | XOR 누산, 6.4 |
| `iters_used`, `ok`, `hard`, `hard_changes` | 상태 레코드(8.3) | |

### 7.2 열 순서 독립성 [측정, golden C 실행]
- 논증: 열 순서는 CNU의 min1 위치(idx)에만 영향을 준다(엄격 <, 동점이면 먼저 본 edge). idx가 달라지는 경우는 |Q| 최솟값이 동점인 경우뿐이고 그때 m1 = m2라 f1 = f2, 즉 모든 edge의 R이 같다. 부호 곱, par, min 값은 순서와 무관하다. 그래서 R_new, APP, hard, 다음 iteration까지 모두 같다.
- 확인: `docs/spec/ip1perm.c`가 같은 H를 check마다 edge 순서만 바꿔 만들고(`code_from_rows`), golden `dfix_decode`를 그대로 돌려 오름차순(기준)과 비교한다. 순서: rtl(`ip1calc.txt`의 ROM 순서), rev(내림차순), rnd1, rnd2(무작위). 비교: 모든 layer 뒤의 APP 전체(hash), phase 1 뒤 check 상태(f1, f2, sgn, 그리고 f1 ≠ f2일 때 idx의 열), 최종 hard, iters_used, ok, hard_changes. 실제 출력(`ip1perm.txt`, 발췌):

```
hard p 6.0e-3, ET-A 20, EXACT      frames  300 ... mismatching frames rtl 0 rev 0 rnd1 0 rnd2 0 | ties rtl 33661 ...
hard p 7.5e-3, ET-A 20, EXACT      frames  300  ref: frame errors  12 ... mismatching frames rtl 0 rev 0 rnd1 0 rnd2 0
AWGN 3.8 dB x1.5, ET-A 20, EXACT   frames  300  ref: frame errors   7 ... mismatching frames rtl 0 rev 0 rnd1 0 rnd2 0
hard p 6.0e-3, ET-B 20, EXACT      frames  200 ... mismatching frames rtl 0 rev 0 rnd1 0 rnd2 0
hard p 5.5e-3, no ET 40, EXACT     frames  100 ... mismatching frames rtl 0 rev 0 rnd1 0 rnd2 0
hard p 5.5e-3, no ET 40, SAT       frames  100  ref: frame errors  15, avg iter 40.00, avg hard changes 33997 ... mismatching frames rtl 0 ...
(erasure, all +-31, all +-1 세 줄 요약: 각 1 frame, mismatching frames 0)
negative control (rtl order, NMS 13/16 instead of 12/16, ...): mismatching frames 20 (must be > 0)
negative control (rtl order, SAT instead of EXACT, ...): mismatching frames 20 (must be > 0)
TOTAL frames 1303 x 4 orders: mismatching frames 0, layer APP states compared 459616, check states compared 58830848, ties 5589888 -> PASS
```
- 동점(idx가 달라지지만 f1 = f2)은 558만 번 일어났고 결과는 모두 같았다. 즉 RTL은 golden과 다른 idx를 가질 수 있으므로 **TB는 idx를 그대로 비교하면 안 되고**, f1 ≠ f2인 check에서만 idx(열로 환산)를 비교하거나 RTL 순서의 golden(아래 요구 G4)을 써야 한다.
- 사용한 model 소스의 sha256은 `ip1perm.txt` 끝에 있다. 실행: 7.3절.

### 7.3 실행 방법(재현)
프로젝트 루트에서(인자 없음, 이름은 환경변수):
```
python3 -I -B docs/spec/ip1calc.py > docs/spec/ip1calc.txt
gcc -O2 -std=gnu99 -Imodel/src -o <작업 디렉토리>/t docs/spec/ip1perm.c model/src/plat.c model/src/rng.c \
    model/src/code.c model/src/enc.c model/src/dec_fix.c -lm
CODE=model/code/qc_m128.txt ORD=docs/spec/ip1calc.txt <작업 디렉토리>/t > docs/spec/ip1perm.txt
```
(이번 실행은 `model/src` 사본을 작업 디렉토리에 복사해 빌드했고, 실행 시간은 계산 약 6초, 순서 시험 약 33초 [측정, core 1개].)

### 7.4 TB의 비교 지점 (`hierarchy.md` 4절)
- lane 단위: layer마다 shifter 출력(LI), Q(= sat d), R_old, check 상태(f1, f2, sgn, par, idx 규칙), R_new(RN), phase 2 출력(LO). golden `g_tr_lane`, `g_tr_cn`.
- iteration 단위: APP(열마다 UNL_SH 되돌림 후) = `g_tr_iter`, S = H · hard(행 단위, 요구 G1).
- codeword 단위: hard, iters_used, ok, nunsat, hchg.

## 8. 인터페이스

### 8.1 레지스터 맵 (AXI4-Lite, 32 bit, 공용 틀은 llm-pim-soc `arch.md` 7.2)
| offset | 이름 | 접근 | reset | 내용 |
|---|---|---|---|---|
| 0x00 | ID | R | 0x4C440002 | [31:16] 0x4C44("LD"), [15:0] 버전(1, N4-11부터 2: 입력 형식과 LLR 표, 8.7) |
| 0x04 | CONFIG | R | | [7:0] FCLK_MHZ, [11:8] W_CH, [15:12] W_M, [19:16] W_A, [23:20] log2 Z, [27:24] log2 P, [28] AUPD, [29] ET-A 구현 여부, [30] 입력 형식 1, 2 구현(N4-11) |
| 0x08 | CTRL | W | | bit0 start, [7:4] op(1 = DECODE, DDR batch. 2 = FER loop 예약, 지금은 BAD_OP). 읽으면 0 |
| 0x0C | STATUS | R | 0 | bit0 busy, bit1 done_sticky, bit2 err_any |
| 0x10 | ERR | R/W1C | 0 | bit0 START_BUSY, bit1 BAD_OP, bit2 BAD_DESC, bit3 MISALIGN, bit4 RD_RESP, bit5 WR_RESP, bit6 LLR_RANGE(범위 밖 int8 입력 또는 범위 밖 LUT 쓰기), bit7 LUT_BUSY(N4-11: busy 중 LUT 쓰기, 무시됨) |
| 0x14 | CYCLES | R | 0 | 마지막 call의 cycle 수 [31:0] |
| 0x18 | RD_STALL | R | 0 | core가 다음 codeword를 시작할 수 있는데 LLR 반쪽이 준비되지 않은 cycle 수(입력 한계) |
| 0x1C | WR_STALL | R | 0 | core의 쓰기가 hard RAM 반쪽 해제(출력)를 기다린 cycle 수 |
| 0x20 | OPS | R | 0 | 끝난 call 수 |
| 0x24 | CODE_ID | R | | [7:0] MB, [15:8] NB, [20:16] NMS_NUM |
| 0x28 | CODE_HASH | R | | shift 표(mb x nb 원소, int16 little-endian)의 FNV-1a 32. ARM이 같은 표를 쓰는지 확인 |
| 0x2C | CYCLES_HI | R | 0 | CYCLES [63:32] |
| 0x40 | IN_ADDR | RW | 0 | 입력 시작(8 B 정렬). 형식은 FLAGS.fmt |
| 0x44 | OUT_ADDR | RW | 0 | hard 시작(8 B 정렬, `out_en`일 때) |
| 0x48 | STAT_ADDR | RW | 0 | 상태 레코드 시작(8 B 정렬, `stat_en`일 때) |
| 0x4C | NCW | RW | 0 | 32 bit 그대로 저장. 유효 1..65535 |
| 0x50 | ITER_MAX | RW | 20 | 32 bit 그대로 저장(N4-8: NCW와 같은 이유로 64, 65가 0, 1로 aliasing되지 않게). 유효 1..63, core에는 [5:0] |
| 0x54 | FLAGS | RW | 0x0D | [1:0] et(0 none, 1 ET-A, 2 ET-B, 3 = BAD_DESC), [2] out_en, [3] stat_en, [4] out_info(1이면 정보 비트 1024 B만), [6:5] fmt(입력 형식, N4-11: 0 int8 LLR, 1 read region 4 bit x 16, 2 grid region 6 bit x 10, 3 = BAD_DESC). [31:7]은 저장하지 않고 0을 읽음 |
| 0x58 | HCHG_TH | RW | 4096 | 의심 계수 문턱(32 bit). call 시작(s)에 latch한 값으로 NSUSP를 센다(N4-8) |
| 0x60 | LAST_ST0 | R | 0 | 마지막 codeword의 상태 word 0(8.3) |
| 0x64 | LAST_ST1 | R | 0 | 상태 word 1 |
| 0x68 | SUM_ITERS | R | 0 | call 안의 iters_used 합 |
| 0x6C | NFAIL | R | 0 | ok = 0인 codeword 수 |
| 0x70 | MAX_ITERS | R | 0 | [5:0] call 안의 iters_used 최댓값 |
| 0x74 | NCW_DONE | R | 0 | 끝난 codeword 수(진행 표시) |
| 0x78 | NSUSP | R | 0 | ok = 1이면서 hchg ≥ HCHG_TH인 codeword 수(시험 모드의 undetected 의심 계수) |
| 0x7C | SUM_HCHG | R | 0 | hchg 합(32 bit 포화) |
| 0x100 + 4 i | LUT[i] | RW | 0 | i = 0..63, N4-11: 입력 형식 1, 2의 LLR 표(W_CH bit). 쓰기는 [7:0]을 int8로 받아 golden 포화(`g_llr_sat`)해 저장, 범위 밖이면 ERR.LLR_RANGE. 읽기는 부호 확장. busy 중 쓰기는 무시하고 ERR.LUT_BUSY(`ip2_arch.md` 3) |
- 정의되지 않은 주소는 0을 읽고 쓰기는 무시, 주소 [1:0]과 WSTRB 무시, 응답 OKAY(`axil_slave`, llm-pim-soc와 같음). NCW를 32 bit 그대로 두는 이유는 llm-pim-soc `gemv_acc.md` 2절(필드 절단 aliasing 방지)과 같다.
- undetected 관측: IP는 보낸 codeword를 모르므로 정확한 undetected는 ARM(DDR batch에서 golden과 비교)이나 FER loop의 비교기(IP5 단계)가 센다. IP 안에서는 golden과 bit-exact인 `hchg`(붕괴는 정보 비트 8,192개가 뒤집혀 hchg가 8,192 이상, `n2b_results.md` 1.4)를 상태에 싣고 문턱 계수 `NSUSP`를 둔다(열린 결정 O9).

### 8.2 호출 규칙 (llm-pim-soc `gemv_acc.md` 3절과 같은 틀)
- CTRL 쓰기 cycle s. idle에서 start = 1, op = 1이면 descriptor latch, done_sticky clear, CYCLES/RD_STALL/WR_STALL/결과 레지스터 0, busy. 검사는 s + 1 .. v(`C_CHK` = 2 [계획]: 상수 곱 `NCW · 9216 = (NCW << 13) + (NCW << 10)` 등과 32 bit 덧셈/비교를 레지스터 한 단으로).
- BAD_DESC: NCW 0 또는 > 65535, ITER_MAX 0 또는 > 63, et = 3, fmt = 3(N4-11), 버퍼가 2^32를 넘음(`IN_ADDR + N_B(fmt) NCW`, N_B = 9216 / 4608 / 7376(fmt 0/1/2, m128, 8.7), `out_en`이면 `OUT_ADDR + OB · NCW`(OB 1152 또는 1024), `stat_en`이면 `STAT_ADDR + 8 NCW`). MISALIGN: 쓰이는 주소의 [2:0] ≠ 0. 판정 v에서 오류면 시작하지 않는다(CYCLES = C_CHK).
- out_en = stat_en = 0도 허용한다(결과 레지스터만, 쓰기 트래픽 없는 throughput 측정).
- 종료 e: NCW개 codeword가 모두 판정되고, 켜진 출력의 마지막 B handshake가 끝난 첫 cycle. CYCLES = e − s(64 bit). done_sticky와 OPS는 e + 1부터.
- busy 중 start는 START_BUSY. 잘못된 op는 BAD_OP만(아무것도 바꾸지 않음).
- soft reset/중단은 v1에 두지 않는다(열린 결정 O15). 걸린 call은 PL reset으로 푼다.

### 8.3 DDR 형식
| 버퍼 | 배치 | 정렬과 길이 |
|---|---|---|
| 입력 | fmt 0: codeword k = `IN_ADDR + 9216 k`, byte j = 변수 j의 LLR(int8). 유효 범위 `|x| ≤ 2^(W_CH−1) − 1 = 31`. fmt 1, 2(N4-11): `IN_ADDR + N_B k`, 셀 index를 beat당 16개(4 bit) / 10개(6 bit), `ip2_arch.md` 2 | fmt 0 1,152 beat/codeword(fmt 1 576, fmt 2 922). 하나의 read 명령(`9216 NCW` B)으로 batch 전체를 연속으로 읽는다(engine이 4 KiB/16 beat로 분할) |
| 출력 hard | codeword k = `OUT_ADDR + 1152 k`(out_info면 1024 k), codeword bit j = byte j/8의 bit j%8(LSB 먼저), little-endian 64 bit beat | 144 beat(또는 128 beat)/codeword, codeword마다 write 명령 1개 |
| 상태 | `STAT_ADDR + 8 k`: word 0 = [5:0] iters_used, [6] ok, [7] llr_sat(이 codeword의 입력이 포화됨), [26:16] nunsat(0..1024); word 1 = [23:0] hchg | 1 beat/codeword, write 명령 1개 |
- 출력 hard의 codeword 간격(stride) OS는 image 길이 OB를 8 B의 배수로 올린 값이다(write 명령의 주소는 8 B 정렬이어야 함). m128(1,152 / 1,024)과 s32(288 / 256)는 OS = OB이고, 축소 code t8(OB 12)만 OS = 16이다. 버퍼 길이 검사(8.1 BAD_DESC)도 OS · NCW로 한다(N4-7에서 확인, `out_pack`).
- 범위 밖 입력: `±31`로 포화하고 ERR.LLR_RANGE와 상태 bit 7을 세운다. golden은 범위 안 입력을 전제하므로(`numeric.md` 4.1) 포화된 codeword는 golden 비교 대상이 아니다(TB는 포화 규칙만 따로 검사).
- batch: 지원. NCW개를 연속 주소로. 입력은 LLR buffer 두 반쪽으로 다음 codeword를 미리 적재하고, 출력은 hard RAM 두 반쪽으로 앞 codeword를 내보낸다.

### 8.4 오류 처리
- RRESP/BRESP 오류: ERR.RD_RESP/WR_RESP를 세우고 데이터는 그대로 쓰며 call은 끝까지 간다(llm-pim-soc 규칙). descriptor 검사가 engine의 거절 조건(정렬, 길이 0, 2^32 넘김)을 먼저 막는다.
- LLR 범위 밖: 위 8.3.
- 상한 도달(ok = 0)은 오류가 아니다(NFAIL과 상태 bit).

### 8.5 PS 호출 순서
1. 입력 LLR(9216 NCW B)을 쓰고 `Xil_DCacheFlushRange`.
2. `IN_ADDR`, `OUT_ADDR`, `STAT_ADDR`, `NCW`, `ITER_MAX`, `FLAGS` 중 바뀐 것.
3. `CTRL = 0x11`.
4. `STATUS` polling(busy = 0). done_sticky = 1이면 정상, 아니면 ERR.
5. `ERR`, `CYCLES`, `CYCLES_HI`, `RD_STALL`, `WR_STALL`, 결과 레지스터.
6. `Xil_DCacheInvalidateRange`(출력, 상태).
- 측정(`scope.md` 7절): (a) = CYCLES / f, (b) = 1, 6의 시간 + RD_STALL / f, (c) = 2~5의 ARM 시간에서 (a)를 뺀 값.

### 8.6 구현 보충 (N4-8, `rtl/l3/ldpc_dec_csr.sv`, `rtl/l3/ldpc_dec_top.sv`)
8.1~8.5에 없거나 해석이 필요했던 선택. 틀은 llm-pim-soc `gemv_acc_csr`/`gemv_acc.md` 3절과 같다.
- **검사 단(C_CHK 2)**: s에 descriptor를 latch, s + 1에 상수 곱(`N · NCW`, `OS · NCW`, `8 · NCW`, shift-add 함수, 곱셈기 없음)과 33 bit 끝 주소를 레지스터 한 단에, v = s + 2에 판정(끝 주소 ≤ 2^32). `C_CHK`는 2..15를 허용하고 판정만 늦어진다. 곱은 NCW[15:0]으로 하고, NCW > 65535는 범위 검사로 BAD_DESC이므로 결과에 영향이 없다. read 명령 길이 `op_in_bytes_o`는 이 곱을 그대로 쓴다(top에 곱을 다시 두지 않음).
- **BAD_DESC와 MISALIGN은 독립**으로 둘 다 set될 수 있다. 출력 버퍼 검사는 8.3대로 OS · NCW(OB가 아님, t8에서 차이).
- **ITER_MAX**: 32 bit 저장(8.1 표). **결과 레지스터**(0x60..0x7C)는 수락(s)에 0으로, codeword마다 core `cw_done`(그 codeword의 st_*)에서 갱신. LAST_ST0/1 = 그 codeword의 상태 word(llr_sat 포함), NSUSP = ok && hchg ≥ latch된 HCHG_TH, SUM_HCHG 32 bit 포화, MAX_ITERS [5:0].
- **종료 e** = NCW번째 `out_pack` `done_o`의 cycle: 출력이 켜져 있으면 그 codeword 마지막 명령의 B handshake cycle, 둘 다 꺼져 있으면 마지막 core `cw_done` + 2(`out_pack`이 반쪽을 해제하는 cycle). CYCLES(64 bit) = e − s, done_sticky와 OPS는 e + 1부터.
- **RD_STALL** = s + 1 .. e 중 core `in_wait_o`이면서 이번 call에서 적재 완료된 반쪽 수 < NCW인 cycle(마지막 codeword 시작 뒤의 대기는 세지 않음). **WR_STALL** = core `hd_wait_o`. RD_RESP/WR_RESP는 AXI 포트의 R beat / B 응답 handshake마다(engine sticky가 아님), LLR_RANGE는 `llr_load` `range_ev_o`.
- **core `run_i`** = CSR `busy_o`(v + 1 .. e), `iter_max_i`/`et_mode_i` = latch된 descriptor. call 중의 descriptor 레지스터 쓰기는 진행 중인 call에 영향이 없다.
- **llr_sat bit FIFO** (`sync_fifo` W 1, `SATF_D` 4): `llr_load` `rdy_o`에서 `sat_cw_o`를 넣고 core `cw_done_o`에서 뺀다(같은 codeword 순서). 항목은 codeword의 rdy부터 cw_done까지 산다. `llr_load`의 미해제 반쪽은 credit으로 2개 이하이고, codeword k + 1의 반쪽 해제(iteration 1의 마지막 읽기 다음 cycle)는 k의 cw_done 뒤다(k + 1의 iteration-1 쓰기는 k의 최종 판정을 기다리고(R5), 둘째 이후 unit의 마지막 읽기는 앞 unit의 P2 load를 기다림(R4); cw_done = 판정 + MB + 5 − ET_LAT). 그래서 동시에 3개(k, k + 1, k + 2)까지 [RTL 규칙에서 유도]. `sync_fifo`는 가득 찬 상태에서 같은 cycle pop이 있어도 push를 받지 않으므로 여유 1을 더해 4. top TB의 최대 level은 46 run 중 44개에서 3, NCW가 작은 2개에서 1이었다 [측정, 회귀 2026-12-02]. overflow/underflow는 시뮬레이션 검사 `TOP_SATF`.
- **engine 설정**: `cfg_burst_i`/`cfg_outs_i` = 0(MAX_BURST 16, OUTS 4). engine의 `err_clr_i` = start. descriptor 검사로 engine이 거절할 명령은 생기지 않는다(시뮬레이션 검사 `TOP_ENGCMD`).
- **codeword당 cycle [측정, Questa, top TB +MEAS, AXI stall 없음, NCW 16, cw_done 간격]**: m128(P 128): 오류 없음 ET-A(N 1) 1,152(입력 한계 1,152 beat, 9.2), ET-A N 5 1,420(= 276 · 5 + 40), ET-A 상한 5 정지 1,380(= 276 · 5), 정지 없음 상한 4 1,152(입력 한계). s32(P 32 = Z): ET-A N 1 316(= 276 + 40), N 5 1,420, ET-A 상한 5 1,380, 정지 없음 상한 4 1,095(= 273 · 4 + 3: ET 끔에서는 iteration당 273이고 codeword 경계의 판정 대기 3, 6.5의 식은 ET 켬의 값이라 적용 범위 밖). 6.5의 식은 decoder가 한계일 때의 간격과 같고, 입력(1,152 beat/codeword)이 더 느리면 입력 간격이 된다.

### 8.7 입력 형식과 LLR 표 (N4-11, IP2 `llr_gen`, 2026-12-04)
- 결정과 근거의 원본은 `ip2_arch.md`. 여기에는 IP1 쪽 변경만 적는다.
- 읽기 경로: `axi_rd_eng` → `llr_gen`(형식별 unpack + LLR 표 + gearbox, LPB lane int8 beat) → `llr_load`(`LPB` = Z가 16의 배수면 16, 아니면 8) → core. 형식 0도 `llr_gen`을 지난다(1 cycle 지연, throughput 그대로).
- 레지스터: ID 버전 2, CONFIG[30], FLAGS[6:5] fmt, ERR[7] LUT_BUSY, LUT 창 0x100..0x1FC(8.1 표). `ADDR_W` ≥ 9.
- 길이 검사와 read 명령 길이: `N_B(fmt) · NCW`, N_B(0) = N, N_B(1) = 8 ceil(N / 16), N_B(2) = 8 ceil(N / 10)(m128 9,216 / 4,608 / 7,376, s32 2,304 / 1,152 / 1,848, t8 96 / 48 / 80) [계산]. 상수 곱 3개를 s + 1에 계산하고 latch된 fmt로 고른다.
- 상태 bit `llr_sat`과 ERR.LLR_RANGE: 형식 1, 2의 LLR은 표 값이고 표는 저장할 때 포화되므로 `llr_load`에서 포화가 생기지 않는다(`llr_sat` = 0). 범위 밖 표 쓰기는 쓰는 시점에 ERR.LLR_RANGE를 세운다.
- 입력 한계(m128, AXI 1 beat/cycle) [계산]: fmt 0 1,152, fmt 1 576, fmt 2 922 cycle/codeword. 측정은 top TB `+MEAS`(`ip2_arch.md` 9).

## 9. 자원과 성능

### 9.1 자원 (P = 128) [`ip1calc.txt` [4], [5]]
| 항목 | 값 | 구분 |
|---|---|---|
| BRAM36 | 64(parity 미사용), 59(parity 사용 시) / 140 | [계산] |
| LUT: 읽기 shifter | 4,096 | [추정] |
| LUT: lane 128개 | 11.1k~14.8k(lane당 phase 1 45~60, 보정 12~16, phase 2 30~40) | [추정] |
| LUT: ET-A syndrome | 약 3.8k | [추정] |
| LUT: 출력 회전기, ET-B/popcount, control/ROM/CSR/AXI engine 2개/loader/packer | 0.5k, 0.25k~0.6k, 2.5k~4k | [추정] |
| LUT 합 | **22.3k~27.8k (42~52 %)** | [추정] |
| FF | 약 19.9k(lane당 약 110, S와 snapshot 2,048, 적재 staging 768) | [추정] |
| DSP | **0**: 곱셈은 NMS 상수 곱 `(m + 2m) >> 2`와 주소 stride 상수 곱(shift-add)뿐, runtime 곱셈기 없음 | [계산] |
- `scope.md` 4.5의 IP1 추정 20k~28k와 같은 범위다. 이번 값은 쓰기 shifter를 없앤 대신(−4.1k) ET-A syndrome(+3.8k)을 넣은 것이다.
- 주의: Vivado가 상수 곱을 DSP로 보내지 않게 RTL에서 shift와 덧셈으로 쓴다.

### 9.2 throughput (100 MHz) [계산, `ip1calc.txt` [2]]
| ET 정지 iteration N | cycle/codeword | decoder 정보 Mbps | HP 입력 한계 포함(1,152 beat, eta = 1) |
|---|---|---|---|
| 1 | 316 | 2,592 | 711 |
| 2 | 592 | 1,384 | 711 |
| 4 | 1,144 | 716 | 711 |
| 5 | 1,420 | 577 | 577 |
| 10 | 2,800 | 293 | 293 |
| 20 (상한) | 5,520 | 148 | 148 |
- 평균 iteration(`n2b_results.md`, ET-A) 3.77 / 4.23 / 5.52에서 약 1,081 / 1,207 / 1,564 cycle → 정보 711(입력 한계) / 678 / 524 Mbps [계산, 선형 보간]. 즉 동작 영역에서는 decoder와 HP 입력이 비슷한 한계다. 실제 HP 효율(eta)은 미측정이다.

### 9.3 lane 수 P (Z의 약수)
| P | iteration당 cycle | 평균 4.23 iteration의 정보 Mbps [계산] | BRAM36 | LUT [추정] |
|---|---|---|---|---|
| 128 | 276 | 678 | 64 | 22.3k~27.8k |
| 64 | 549 | 약 347 | 39 | 15.7k~19.4k |
| 32 | 1,095 | 약 175 | 28 | 10.9k~13.6k |
(P 64, 32의 Mbps는 [2]의 N 4, 5 값 사이 보간.)
- `scope.md` 결정 D1의 조건(LUT가 넘치면 Z의 약수로 줄임)을 parameter `P`로 지원한다. P < Z는 쓰기 회전기가 붙는 `abs` 저장(5.3)이고 ET-A 단의 P < Z 구조는 아직 설계하지 않았다.

## 10. 위험
| 위험 | 영향 | 대응 |
|---|---|---|
| LUT 예산(IP1 42~52 %, 시스템 합 [추정] 60 % 안팎) | 배치, 100 MHz | P parameter, ET-A 대안(O6), R 압축 대신 LUT를 쓰는 선택 회피 |
| 읽기 shifter(BRAM 출력 + 4 LUT 단계) 임계 경로 | 100 MHz 미달 | `SH_PIPE` 2(L 7, cycle 불변 [계산]) |
| S 갱신(1,024 bit, 4:1 선택 + XOR)과 1,024 bit OR | 타이밍 | ET_LAT를 4~5로 늘리면 iteration당 +1~2 cycle [계산] |
| 넓고 얕은 RAM의 LUTRAM 추론 | LUT 초과 | 4.6 |
| parity bit 매핑 | 59 대 64 | 64 기준으로 예산, parity는 여유로만 |
| idx 동점 규칙 | TB 오검출 | 7.2: 동점 인식 비교 또는 RTL 순서 golden |
| P < Z의 ET-A | 설계와 구현 완료(6.4.1), core에서 P 64/32 mismatch 0(N4-6) | 합성 수치는 없음 |
| HP 실효 대역폭 | 입력 한계(711 Mbps)가 더 낮을 수 있음 | RD_STALL로 분리 측정 |

## 11. 확인하지 못한 것
- 합성 결과 전부: LUT, FF, 100 MHz 타이밍, Vivado의 BRAM/LUTRAM 선택과 parity 사용, `RAM_STYLE`을 Tcl/XDC로 거는 방법.
- 스케줄은 Python 모델의 결과다. RTL이 같은 규칙으로 같은 cycle을 내는지는 N4에서 TB로 확인한다(`hierarchy.md` 4절의 `dec_ctrl` 비교).
- ET_LAT 3, L 6, C_CHK 2는 계획값이다(RTL 구조가 정해지면 바뀔 수 있음, cycle 영향은 6.3의 sweep으로 [계산]).
- P < Z에서의 ET-A syndrome 구조, llr_load/out_pack의 strided 배치 세부.
- HP 포트 실효 대역폭과 latency(보드 미측정). 출력 쓰기가 입력 읽기와 같은 HP 포트를 쓸 때의 상호 영향.
- 열 순서 독립성 시험은 m128 code, 1,303 frame(9개 조건)이다. s32/t8에서는 돌리지 않았다.

## 12. 열린 결정과 권고 (오케스트레이터 확정 대상)

| ID | 결정 | 선택지 | 장단점 | 권고 |
|---|---|---|---|---|
| O1 | APP 저장 방향 (P = Z) | (a) 상대 shift(쓰기 shifter 없음) (b) 자연 순서 + 쓰기 역 shift | (a) LUT −4.1k [추정], TB가 iteration APP를 열마다 되돌림, 출력 1 bit 회전기 필요. (b) 단순, LUT 큼 | (a) |
| O2 | APP 초기값과 입력 이중 버퍼 | (a) LLR buffer + iteration 1 첫 읽기 (b) APP ping-pong(물리 RAM 2개) | (a) BRAM 28, codeword 사이 공백 0. (b) BRAM 32, 구조 단순 | (a) |
| O3 | R 저장 (D2) | (a) edge별 (b) 압축 | (a) BRAM 14, logic 0. (b) BRAM 4, LUT 1.3k~2k, FF 4.9k [추정] | (a), BRAM이 모자라면 (b) |
| O4 | Q ring | (a) BRAM 20 (b) LUTRAM 약 1.7k LUT | LUT가 더 빠듯 | (a), 깊이 64 |
| O5 | parity bit | (a) 사용하지 않는 기준(64) (b) 사용 기준(59) | (b)는 Vivado 동작 미확인 | (a) |
| O6 | ET-A 구현 | (a) incremental syndrome (b) 다음 iteration 동안 재계산 | (a) iteration당 +3 cycle, LUT 약 3.8k. (b) LUT 약 0.8k, codeword마다 약 273 cycle(약 23 %) 손실, hard RAM 두 벌 | (a) |
| O7 | ET-B | RTL에 함께 둠 / 생략 | D12 결정(둘 다 parameter). 비용 약 0.3k LUT | 함께 둠(runtime FLAGS.et) |
| O8 | 출력 형식 | (a) 전체 1,152 B + 상태 8 B 배열 (b) 정보 1,024 B만 | (a) golden hard 전체와 바로 비교, undetected 분석 가능. (b) 쓰기 트래픽 −11 % | (a) 기본, (b)는 FLAGS.out_info |
| O9 | 시험 모드 undetected 관측 | (a) hchg + 문턱 계수 NSUSP, 정확한 계수는 ARM/FER loop (b) 참조 codeword를 읽어 IP가 직접 비교 | (b)는 읽기 트래픽 +12.5 %, 경로 추가 | (a). (b)는 FER loop(IP5) 단계의 비교기로 |
| O10 | lane 수 | P = 128 / 64 / 32 | 9.3 | 128, parameter로 64 지원(LUT 초과 시) |
| O11 | runtime 대 elaboration parameter | NMS_NUM, AUPD, 형식은 elaboration, ITER_MAX와 ET 종류는 레지스터 | runtime NMS(12/13)는 lane마다 상수 곱 선택 2개 = 약 2k LUT [추정] | 그대로 |
| O12 | 스케줄 control | (a) ROM 순서 + scoreboard 등 규칙(동적) (b) 미리 계산한 cycle 표 | (a) L, ET_LAT, 출력 stall이 바뀌어도 맞음, 작음(72 bit). (b) 모든 경우(iteration 1, 경계, 중단)를 표로 | (a) |
| O13 | 범위 밖 LLR | (a) 포화 + ERR (b) 하위 bit 절단 | (a)가 안전, golden은 범위 안 전제 | (a) |
| O14 | 추측 iteration | (a) 다음 iteration 읽기를 판정 전에 시작, 정지면 버림 (b) 판정까지 읽기도 대기 | (a) ET 정지 codeword당 손실 없음(쓰기만 3 cycle 대기) (b) iteration마다 약 40 cycle 손실 [계산: L + 34] | (a) |
| O15 | soft reset/중단 | v1 생략 / CTRL bit | 중단 시 engine 정리 경로가 필요 | 생략 |
| O16 | HLS 비교 | `cnu_array`/`vnu_array`를 Catapult로 같은 포트에 | D4 결정대로 IP1 G4 뒤 | 후보로만 |
| O17 | code 표 | ROM package를 표마다 생성(m128, s32, t8), 같은 RTL | s32(Z 32)와 t8(Z 8)로 빠른 TB | 그대로 |

### scope.md 변경 제안 (이 문서는 scope.md를 바꾸지 않았다)
1. 결정 추가 2의 "BRAM36 41 → 44": 4.1절의 이유로 **64(parity 미사용) / 59(parity 사용)**로 고친다.
2. 4.4절 표의 "APP (ping-pong 2 codeword) 15"와 "Q 버퍼 16": 위와 같이 LLR buffer 12 + APP 16 + hard 2, Q ring 20(d 9 bit + 이전 hard 1 bit, 깊이 64).
3. 4.5절 "쓰기 shifter를 없애는 방식은 dump 비교가 어려워 v1에서 쓰지 않는다": 상대 shift를 권고로 바꾼다(5.1: lane 값은 golden과 그대로 같고 메모리 비교는 열 회전 한 번).
4. 4.6절의 iteration당 273: ET-A 판정 지연을 넣으면 276, codeword당 식은 `iter x 273 + (L + 35)` 대신 ET 정지 276 N + 40, 상한 정지 276 N.
5. 3.1절 "RTL은 열 순서를 바꿔도 bit-exact": idx(min1 위치)는 동점에서 달라질 수 있고 R은 같다는 조건을 덧붙인다(7.2).

## 13. 결정 (오케스트레이터, 2026-11-30)
12절의 열린 결정 O1~O17을 권고대로 확정한다. 조건과 보충:
- 메모리 예산은 parity bit를 쓰지 않는 구성 기준 BRAM36 64/140 [계산]으로 한다. `scope.md`의 44는 APP 메모리의 쓰기 포트 요구를 빠뜨린 값이므로 폐기한다(12절 끝의 `scope.md` 변경 제안 5건 수용).
- 스케줄은 split 순서 + scoreboard(동적 hazard 방지)이다. split 순서만으로는 ET 판정 대기에서 hazard가 생기므로 scoreboard를 생략하지 않는다. RTL이 Python 스케줄 모델과 같은 cycle 수(ET 켬 276/iteration, codeword당 276N + 40)를 내는지를 N4의 검사 항목으로 둔다(CYCLES 닫힌 식).
- TB의 비교 규칙: min1 위치(idx)는 동점에서 순서에 따라 달라질 수 있으므로, RTL의 ROM 순서와 같은 순서의 golden(G4)을 만들어 그 순서에서는 idx까지 bit-exact로 비교하고, 순서 독립 비교(R, APP, hard)는 별도로 한다.
- golden 추가 API G1~G9는 N4-0에서 구현하고 `make test`에 넣는다(순서 독립성 시험 포함, s32와 t8에서도 실행).
- LUT [추정] 22.3k~27.8k는 IP1만의 값이다. 시스템 합이 넘칠 수 있으므로 lane 수 P parameter(64에서 549 cycle/iteration)를 처음부터 구현하고 TB에서 P 128과 64를 모두 돌린다.
- lane datapath는 RTL로 먼저 쓴다. HLS 비교는 IP1이 G4를 통과한 뒤의 선택 과제로 둔다.
