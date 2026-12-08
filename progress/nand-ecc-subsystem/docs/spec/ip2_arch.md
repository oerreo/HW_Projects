# IP2 마이크로아키텍처: 감지 구간 index → LLR `llr_gen` (N4-11 설계 스펙)

상태: N4-11 (2026-12-04). 이 문서는 IP2의 입력 형식, LUT, IP1 입력단과의 결합(구조 선택과 근거), 레지스터 맵 변경, 오류 처리, 자원을 고정한다. 모듈 경계(포트, latency)는 `hierarchy.md` 3.3의 `llr_gen` 행이 원본이고, IP1 레지스터 맵 변경은 `ip1_arch.md` 8.1, 8.7에 반영했다.

- 근거: `hierarchy.md` 6.1(IP2 개요), `numeric.md` 3.3(read region), 5절(`llr_map`: `full[q] = lut[map[q]]`), `channel.md` 4절(구간 수), `scope.md` D6(DDR 입력 형식), 4.6(입력 한계), 4.7(IP2 자원 [추정]), `ip1_arch.md` 4.2(LLR buffer), 8.1~8.6(레지스터, 호출 규칙), `rtl/l1/llr_load.sv`(N4-7).
- 표기: [계산] 식이나 RTL 구조에서 센 값, [추정] LUT 매핑 등 가정이 들어간 값, [측정] Questa 실행 결과. 합성 결과는 없다.

## 1. 요약

| 항목 | 결정 |
|---|---|
| 입력 형식(FLAGS.fmt) | 0 = int8 LLR(기존, 8 셀/beat), 1 = read region 4 bit x 16 셀/beat, 2 = grid region 6 bit x 10 셀/beat, 3 = BAD_DESC |
| LUT | 64 항목 x W_CH bit(부호 있음), CSR 창 `0x100 + 4 i`(i = 0..63). 형식 1은 항목 0..15(index = read region r, 값 = `lut[r]`), 형식 2는 0..63(index = grid region q, 값 = `full[q]`) |
| 구조 | `llr_gen`(unpack + LUT + gearbox)을 `llr_load` **앞**에 두고, 세 형식이 모두 `llr_gen`을 지난다. 열 조립, 포화, credit, rdy, sat flag는 `llr_load` 하나가 그대로 맡는다(복제 없음). `llr_load`에 parameter `LPB`(입력 beat당 int8 lane 수, 8 또는 16)를 더했다 |
| `llr_gen` → `llr_load` | valid/ready, beat = LPB개의 int8 lane(`LPB` = Z가 16의 배수면 16, 아니면 8: m128/s32 16, t8 8) |
| 입력 한계(m128, AXI 1 beat/cycle) | 형식 0: 1,152 cycle/codeword(변화 없음), 형식 1: 576, 형식 2: 922 [계산] |
| 레지스터 맵 변경 | ID 0x4C44_0002(버전 2), CONFIG[30] = 1(형식 1, 2 지원), FLAGS[6:5] = fmt, ERR[7] = LUT_BUSY, LUT 창 0x100..0x1FC, 입력 버퍼 길이 검사가 형식별 |
| 자원 | LUT 레지스터 64 x 6 = 384 FF(CSR), 읽기 mux 64:1 x 60 + 16:1 x 36 [계산], gearbox 240 FF [계산]. LUT6 약 1.9k [추정] |

## 2. 입력 beat 형식 (DDR)

codeword마다 셀(= codeword bit, 변수) N = NB · Z개. 셀 j의 값은 codeword 안 셀 순서대로 beat에 채운다. 한 codeword는 beat 경계에서 시작한다(다음 codeword는 새 beat). 64 bit beat는 little-endian(byte i = bit [8i +: 8]).

| fmt | 이름 | beat당 셀 K | 셀 j의 위치(beat 안 lane l = j mod K) | codeword당 beat BPCW = ceil(N / K) | 마지막 beat |
|---|---|---|---|---|---|
| 0 | int8 LLR | 8 | byte l = `[8l +: 8]`, int8 | N / 8 (N은 8의 배수) | 항상 꽉 참 |
| 1 | read region | 16 | `[4l +: 4]`, region r = 0..15 | ceil(N / 16) | N mod 16 = 8이면 lane 8..15 무시 |
| 2 | grid region | 10 | `[6l +: 6]`, q = 0..63, bit [63:60] 무시 | ceil(N / 10) | lane (N mod 10)..9 무시(m128 6개 사용) |

| code | N | fmt 0 beat / B | fmt 1 beat / B | fmt 2 beat / B (마지막 beat 셀) |
|---|---|---|---|---|
| m128 | 9,216 | 1,152 / 9,216 | 576 / 4,608 | 922 / 7,376 (6) |
| s32 | 2,304 | 288 / 2,304 | 144 / 1,152 | 231 / 1,848 (4) |
| t8 | 96 | 12 / 96 | 6 / 48 | 10 / 80 (6) |
[계산] codeword k의 시작 = `IN_ADDR + 8 · BPCW · k`, call 전체 길이 `N_B · NCW`, `N_B = 8 · BPCW(fmt)`.

- 무시하는 비트(마지막 beat의 남는 lane, 형식 2의 [63:60])는 값과 관계없이 결과에 영향이 없다. PS는 0으로 채우기를 권한다. index 값 자체에는 범위 오류가 없다(4 bit와 6 bit의 모든 값이 LUT 항목을 가리킨다).
- 형식 1의 한계: read region은 16개(4 bit)까지. `channel.md` 4절의 구간 수 B · L + 1이 16을 넘는 설정(TLC MSB page L = 5, 7: 21, 29 구간)은 형식 2(grid region, 항상 ≤ 64)를 쓴다. LSB(L ≤ 7: 8 구간), CSB(L ≤ 7: 15), MSB L ≤ 3(13)은 형식 1이 된다 [계산].
- golden 대응: 형식 2의 셀 값 = `g_frame`의 q(`numeric.md` 3.2), 형식 1의 셀 값 = `g_ch_reg(q)`(= `map[q]`, 3.3). LLR = `full[q]` = `lut[map[q]]`(5절, `g_ch_llr(q)`).

## 3. LUT

- 64 항목, 항목마다 W_CH bit 부호 있는 정수(2의 보수). 레지스터 창 `LUT[i]` = 0x100 + 4 i(i = 0..63), RW, reset 0.
- 쓰기: `wr_data[7:0]`을 int8 x로 보고 golden 포화 규칙(`g_llr_sat`, `numeric.md` 4.1: `|x| ≤ 2^(W_CH−1) − 1`, −2^(W_CH−1)도 범위 밖)으로 포화해 저장한다. x가 범위 밖이면 포화값을 저장하고 ERR.LLR_RANGE를 세운다(int8 형식의 범위 밖 입력과 같은 bit). `wr_data[31:8]`은 무시한다.
- 읽기: 저장값을 32 bit로 부호 확장해 돌려준다(PS가 포화를 확인할 수 있다).
- 결과: LUT 값은 항상 `|v| ≤ 2^(W_CH−1) − 1`이므로 형식 1, 2의 codeword는 `llr_load`에서 포화되지 않는다. 상태 bit `llr_sat`은 형식 1, 2에서 항상 0이다.
- busy 중 쓰기: call이 진행 중(검사 s + 1 .. v 또는 v + 1 .. e − 1)인 LUT 쓰기는 **무시**하고 ERR.LUT_BUSY(bit 7)를 세운다. 진행 중인 call의 LLR이 중간에 바뀌지 않게 하는 규칙이다(descriptor 레지스터는 latch로 해결하지만 LUT 384 bit를 latch하는 것은 낭비). "idle"의 정의는 CTRL과 같다(검사도 call도 없거나 call_end_i cycle 자체). 범위 밖 값이면서 busy인 쓰기는 LUT_BUSY만 세운다(저장하지 않으므로 LLR_RANGE는 세우지 않음).
- 적재 방법: AXI4-Lite 쓰기 64번(형식 1은 16번). DDR에서 읽는 방식은 두지 않았다: call마다 표가 바뀌지 않고(page/read 설정마다 하나), CSR 쓰기 64번은 약 수 µs [추정]라 call 비용에 비해 작다. read 설정을 call마다 바꾸는 batch가 필요해지면 v2에서 descriptor에 LUT 주소를 더한다.
- LUT를 CSR(`ldpc_dec_csr`)에 두는 이유: 레지스터 저장과 read-back, busy 규칙이 다른 레지스터와 같은 틀(같은 strobe, 같은 idle 정의)이다. `llr_gen`은 `lut_i[64 · W_CH]` 벡터만 받는 datapath다.

## 4. `llr_gen`과 `llr_load`의 결합 (구조 선택)

### 4.1 비교
| 안 | 내용 | 열 조립/credit 복제 | 형식 1 입력 한계(m128) | `llr_load` 변경 | 판정 |
|---|---|---|---|---|---|
| A. 앞단, 8 lane | `llr_gen`이 index beat를 int8 x 8 beat로 바꿔 기존 `llr_load` 앞에 둠 | 없음 | 1,152 cycle(8 LLR/cycle에 묶임, DDR 바이트만 절반) | 없음 | 입력 한계가 그대로라 `scope.md` 4.6의 "구간 index 입력이면 한계 두 배"를 못 얻음 |
| B. 별도 모듈 | index → LUT → 자체 열 조립 + credit + LLR buffer 쓰기, top에서 `llr_load`와 쓰기 포트 mux | 있음(열 조립, staging, credit, rdy, sat FIFO 연결 두 벌) | 576 | 없음 | 규칙 위반(복제), 검증도 두 벌 |
| **C. 앞단, LPB lane (선택)** | `llr_gen` = unpack(형식별) + LUT + gearbox → LPB(16) lane int8 beat. `llr_load`는 parameter `LPB`로 beat당 lane 수만 일반화. 세 형식이 모두 `llr_gen`을 지남 | 없음 | 576 | `LPB` parameter(기본 8 = 기존과 같은 RTL 동작) | 채택 |

- 선택 근거: (1) 열 조립, W_CH 포화, credit, rdy, `sat_cw`, `range_ev`가 `llr_load` 한 곳에 남는다. (2) 형식 1에서 입력 한계가 576 cycle/codeword로 내려가 `scope.md` 4.6의 주장을 만족한다. ET-A N = 1 codeword의 decoder 주기 316 cycle(`ip1_arch.md` 6.5)보다는 여전히 크므로 낮은 raw BER에서 형식 1은 형식 0보다 throughput이 최대 2배 [계산]. (3) int8 형식도 같은 gearbox(8 lane 삽입)를 지나므로 top에 형식별 경로 mux가 없다.
- 비용: int8 형식 경로에 `llr_gen` 1 cycle(gearbox 레지스터)이 더해진다. 형식 0의 throughput은 그대로(입력 8 셀/cycle, `llr_load`가 16 lane beat를 2 cycle마다 받음).

### 4.2 `llr_gen` 구조
```
in beat (64b) --unpack(fmt)--> v[0..15] (int8 lane, kv개 유효) --insert at n_a--> buf (BL lane) --> out beat = buf[0 .. LPB-1]
                 fmt 0: byte l
                 fmt 1: sext(LUT[d[4l +: 4]])       kv = min(K, rem)
                 fmt 2: sext(LUT[d[6l +: 6]])
```
- `rem_q`: 현재 codeword에서 남은 셀 수(reset N). beat를 받을 때 `kv = min(K, rem_q)`개가 유효하고, `rem_q`는 `rem_q − kv`(0이 되면 N으로 되돌림).
- gearbox: `buf_q`(lane BL = LPB + 14개, lane마다 8 bit), `n_q` = 유효 lane 수. 출력 valid = `n_q ≥ LPB`, 출력 data = `buf_q`의 앞 LPB lane(레지스터 출력). `n_a = n_q − (출력 handshake ? LPB : 0)`. 입력 ready = `n_a < LPB`(출력 ready에 조합으로 의존. `llr_load`의 `in_ready_o`는 자기 상태만 보므로 루프 없음). 받은 beat의 kv lane은 `buf[n_a ..]`에 들어간다.
- 짝수성: N, K(8, 16, 10), 마지막 beat의 kv(N이 짝수라 rem은 항상 짝수), LPB가 모두 짝수라 `n_q`와 삽입 위치는 항상 짝수다. RTL은 lane 쌍(16 bit) 단위로 셈한다(`n_q`는 쌍 수, 삽입 위치 LPB/2 = 8가지). 최대 `n_q` = (LPB − 2) + 16 = LPB + 14 [계산].
- codeword 경계: N이 LPB의 배수(Z가 LPB의 배수)이므로 출력 beat 하나는 항상 한 codeword 안이다. 다음 codeword의 첫 셀은 앞 codeword 마지막 beat 바로 뒤 lane부터 이어진다(DDR에서는 새 beat에서 시작하지만 `llr_load`로 가는 lane 흐름에는 빈칸이 없다).
- throughput [계산]: 형식 1(K = 16 = LPB)은 매 cycle 입력 1 beat, 출력 1 beat. 형식 2(K = 10)는 입력이 매 cycle 받아지고(`n_a < LPB`가 항상 성립: 삽입 뒤 n ≤ LPB + 8, 출력 뒤 ≤ 8 < 16) 출력은 평균 10/16 beat/cycle. 형식 0(K = 8)은 입력 매 cycle, 출력 2 cycle에 1 beat. LPB = 8(t8)에서 형식 1은 입력 1 beat를 출력 2 beat로 내므로 입력이 2 cycle에 1 beat.
- latency: 입력 handshake t → 그 lane이 출력 beat에 실릴 수 있는 첫 cycle t + 1.
- `fmt_i`는 call 동안 고정(CSR latch). 시뮬레이션 검사 `LG_FMT`: codeword 중간(`rem_q ≠ N` 또는 `n_q ≠ 0`)에 `fmt_i`가 바뀜, 또는 fmt 3에서 beat를 받음.
- reset: `rem_q`, `n_q`만(control). `buf_q`는 datapath(enable, `n_q`로 의미 한정).

### 4.3 `llr_load`의 `LPB`
- `in_data_i[LPB · 8]`, beat 하나 = int8 lane LPB개(lane i = `[8i +: 8]`), 열당 beat BPC = Z / LPB. 검사: LPB ∈ {8, 16}, Z % LPB = 0. 그 밖(포화, `range_ev_o` = 받은 beat에 범위 밖 lane, credit, 쓰기 시점 "열의 마지막 beat + 1 + b", rdy와 sat)은 그대로. 기본값 LPB = 8에서 RTL 동작은 N4-7과 같다(기존 TB run이 그대로 통과).
- top의 `LPB` = (Z % 16 = 0) ? 16 : 8.

## 5. 출력 규약 (core LLR buffer 쪽)

`llr_load`가 그대로 맡는다(`hierarchy.md` 3.3 `llr_load` 행, 3.4 LLR 쓰기 포트).
- 쓰기: 반쪽 h = codeword 번호 mod 2, word h · NB · D + c · D + b, lane u = 변수 c · Z + b + D · u. 열의 마지막 beat + 1 + b cycle에 word b.
- credit: 적재 가능한 반쪽 수 reset 2, codeword 첫 beat가 하나를 잡고 core `llr_rel_o`가 돌려준다. `llr_gen`은 credit을 모른다: `llr_load`가 ready를 내리면 gearbox가 차고 `llr_gen`의 입력 ready가 내려간다.
- `rdy_o`: codeword 마지막 word 쓰기와 같은 cycle의 펄스. `sat_cw_o`: 그 codeword에 범위 밖 int8 lane이 있었음(형식 0에서만 가능, 3절).
- `range_ev_o` → ERR.LLR_RANGE: 형식 0의 범위 밖 byte. 형식 1, 2에서는 생기지 않는다.

## 6. IP1 descriptor와 레지스터 맵 변경 (`ip1_arch.md` 8.1, 8.7)

| offset | 이름 | 변경 |
|---|---|---|
| 0x00 | ID | 0x4C44_0002 (버전 2: 입력 형식과 LUT) |
| 0x04 | CONFIG | [30] = 1: 입력 형식 1, 2(`llr_gen`) 구현 |
| 0x10 | ERR | bit7 LUT_BUSY(busy 중 LUT 쓰기, 무시됨). W1C는 [7:0] |
| 0x54 | FLAGS | [6:5] fmt(0 int8, 1 region 4 bit, 2 grid 6 bit, 3 = BAD_DESC). 저장 [6:0], [31:7]은 0을 읽음. reset 0x0D(fmt 0) 그대로 |
| 0x100 + 4 i | LUT[i] | i = 0..63, RW, 3절. ADDR_W ≥ 9 필요(elaboration 검사) |

- 길이 검사(BAD_DESC): `IN_ADDR + N_B(fmt) · NCW ≤ 2^32`, N_B(0) = N, N_B(1) = 8 · ceil(N / 16), N_B(2) = 8 · ceil(N / 10). 곱은 기존과 같이 상수 shift-add 3개를 s + 1에서 계산하고 fmt로 고른다(곱셈기 없음). read 명령 길이 `op_in_bytes_o`도 같은 값.
- `op_fmt_o[1:0]`: latch된 fmt(s + 1부터), top이 `llr_gen` `fmt_i`로 쓴다.
- fmt 3은 다른 BAD_DESC 원인과 독립(et = 3과 같은 방식).

## 7. 오류 처리

| 상황 | 동작 |
|---|---|
| fmt = 3 | BAD_DESC, call 시작 안 함(CYCLES = C_CHK) |
| 입력 버퍼가 2^32를 넘음(형식별 길이) | BAD_DESC |
| IN_ADDR [2:0] ≠ 0 | MISALIGN(형식과 무관) |
| busy 중 LUT 쓰기 | 무시, ERR.LUT_BUSY. 진행 중 call은 이전 LUT로 끝까지 |
| LUT 쓰기 값이 범위 밖 | 포화값 저장, ERR.LLR_RANGE |
| index 값 | 오류 없음(모든 값이 LUT 항목) |
| RRESP 오류 | 기존과 같음(ERR.RD_RESP, 데이터는 그대로 사용) |

## 8. 자원 (XC7Z020, W_CH = 6, LPB = 16)

| 부분 | [계산] 구조 | LUT6 [추정] | FF [계산] |
|---|---|---|---|
| LUT 레지스터(CSR) | 64 x 6 bit, 쓰기 포화(8 bit 비교 2개) | 약 30 | 384 |
| LUT read-back(CSR) | 64:1 x 6 | 약 100 | - |
| index 선택 | lane 0..9: 4 bit/6 bit 2:1 x 6 | 60 | - |
| LUT 읽기 | lane 0..9: 64:1 x 6 = 60개, lane 10..15: 16:1 x 6 = 36개 | 64:1 = 17, 16:1 = 4로 보면 1,164 | - |
| lane 값 선택 | lane 0..7: int8 byte 또는 sext(LUT) 2:1 x 8 | 64 | - |
| gearbox | 15 쌍 슬롯 x 16 bit, 슬롯마다 (유지, LPB 앞당김, 삽입 8가지) | 약 500 | 240 + 카운터 19 |
| 합 | | 약 1.9k | 약 640 |
- `scope.md` 4.7의 [추정] "1k 미만"보다 크다. 차이는 형식 2(10 lane이 LPB 16과 맞지 않아 gearbox 필요)와 LUT read-back이다. 형식 2를 빼면 gearbox가 형식 0의 8 lane 삽입(2가지)만 남아 약 1.3k [추정]. 시스템 LUT 여유(IP1 22.3k~27.8k [추정])에 비해 작다. 합성 수치는 없다.

## 9. golden 대응과 검증 (N4-11)

| 대상 | golden / 참조 | 비교 단위 |
|---|---|---|
| `llr_gen` 단독 | 채널 LUT: 형식 2 `gd_ch_llr(q)`, 형식 1 `gd_ch_lut(r)`(추가 wrapper), index는 `gd_frame`의 q와 `gd_ch_reg(q)`, 기대 lane = `gd_frame`의 llr(= golden `llr_map`). random LUT(모든 index 값 x random 내용): 정의 `out = sext(LUT[idx])`(TB 표 조회) | 출력 lane 전부(int8), beat 경계, 순서 |
| `llr_load`(LPB 16) | 기존 TB를 LPB로 일반화(포화 `gd_llr_sat`, 배치, 시점, credit) | LLR buffer word |
| IP1 top | 형식 1, 2: `gd_frame`의 q로 DDR을 만들고 golden LLR(`gd_frame` llr)을 `gd_decode`한 결과와 hard image, 상태 record, CSR 비교. random LUT call 포함. 형식 0 call과 섞음 | 기존 top TB의 비교 전부 |
- `gdpi.c` 추가(`model/src`는 바꾸지 않음): `gd_ch_info`, `gd_ch_reg`, `gd_ch_llr`, `gd_ch_lut`(`llrlut_t.lut[r]` 읽기).
